/*
 * expipe client: hands one call to the resident runtime of this shell
 * session, or replaces itself with the one-shot launcher.
 *
 *   printf abc | expipe '|>' 'String.upcase()'
 *
 * C99 and POSIX.1-2008 plus flock(2) and the peer credential calls, libc only.
 *
 * Rules this file must keep:
 *  - The one-shot launcher takes over only while the runtime has not accepted
 *    the request (no `A` frame) and not one byte of stdin has been read.
 *    After that a lost runtime is an error (status 69), never a second try.
 *    Its message says whether the expression may have run and, if not,
 *    whether any of stdin has been read.
 *  - Stdin is read only after the runtime has asked for it (an `R` frame) and
 *    only while nothing that the runtime has sent is waiting.
 *  - Input, expression and environment are opaque bytes. They are copied into
 *    frames, never parsed, printed or stored.
 *  - Every length that comes from the socket is checked against a fixed bound.
 */

#if defined(__linux__)
#define _GNU_SOURCE /* flock, struct ucred */
#elif defined(__APPLE__)
#define _DARWIN_C_SOURCE /* flock, getpeereid */
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#include <sys/select.h>
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif
#ifndef PIPE_BUF
#define PIPE_BUF 512
#endif

/* Bound of every frame, without the type byte. Part of the protocol; tests
 * compile a client with a smaller one, because a system's limit for arguments
 * and environment can be too low to reach this one. */
#ifndef EXPIPE_MAX_PAYLOAD
#define EXPIPE_MAX_PAYLOAD (1024 * 1024)
#endif

extern char **environ;

enum {
    PROTOCOL = 3,
    MAX_PAYLOAD = EXPIPE_MAX_PAYLOAD,
    MAX_DATA = 64 * 1024, /* of a D frame */
    MAX_INFO = 32 * 1024, /* of an I frame; far above its real size */
    HEADER = 5,           /* length and type */
    CONTROL_FRAME = HEADER + 4 /* S, T and U: magic and version */
};

enum {
    REPLY_MS = 2000,      /* for A or N, and for the reply to S and T */
    REPLACE_MS = 500,     /* for the reply to T sent to an outdated runtime */
    STOP_MS = 5000,       /* until a stopping runtime has removed its socket */
    START_S = 5,          /* default of EXPIPE_START_TIMEOUT */
    START_MAX_S = 3600,
    COOLDOWN_S = 60,      /* after a failed start, calls do not try again */
    START_ID = 64,        /* room for the id of a start */
    BUILD_ID = 112,       /* room for the id of a build */
    START_TRIES = 3,      /* of `--runtime start`, if others start theirs */
    RETRY_MS = 2,         /* between two connection attempts */
    STALE_TRIES = 5,      /* refused connections before a socket is stale */
    STALE_RETRY_MS = 10
};

enum { EXIT_LOST = 69, EXIT_NOT_FOUND = 127, EXIT_SIGPIPE = 141 };

struct connection {
    int fd;
    size_t pos, len; /* unread bytes are in[pos..len) */
    unsigned char in[HEADER + MAX_DATA];
};

static struct connection conn = { -1, 0, 0, { 0 } };
static char why[256]; /* why the runtime cannot be used, for EXPIPE_DEBUG */
static struct sigaction old_sigpipe;
static bool sigpipe_ignored;

/* ---- small helpers ---- */

#if defined(__GNUC__)
__attribute__((format(printf, 1, 2)))
#endif
static void because(const char *format, ...)
{
    va_list args;

    va_start(args, format);
    if (vsnprintf(why, sizeof why, format, args) < 0)
        why[0] = '\0';
    va_end(args);
}

static long long now_ms(void)
{
    struct timespec t;

    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) {
        (void)fputs("expipe: no monotonic clock\n", stderr);
        exit(1);
    }
    return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void sleep_ms(long ms)
{
    struct timespec t = { ms / 1000, (ms % 1000) * 1000000 };

    /* An early return after a signal only makes the caller look sooner. */
    (void)nanosleep(&t, NULL);
}

/* True if a switch variable is set to anything but the empty string and 0. */
static bool enabled(const char *name)
{
    const char *value = getenv(name);

    return value != NULL && value[0] != '\0' && strcmp(value, "0") != 0;
}

/* Writes to a dead peer must fail with EPIPE. The programs started from here
 * get the disposition this process was started with. */
static void ignore_sigpipe(void)
{
    struct sigaction ignore;

    if (sigpipe_ignored)
        return;
    memset(&ignore, 0, sizeof ignore);
    ignore.sa_handler = SIG_IGN;
    if (sigemptyset(&ignore.sa_mask) == 0 &&
        sigaction(SIGPIPE, &ignore, &old_sigpipe) == 0)
        sigpipe_ignored = true;
}

static void restore_sigpipe(void)
{
    if (sigpipe_ignored && sigaction(SIGPIPE, &old_sigpipe, NULL) == 0)
        sigpipe_ignored = false;
}

static void put32(unsigned char *to, size_t value)
{
    to[0] = (unsigned char)(value >> 24 & 0xff);
    to[1] = (unsigned char)(value >> 16 & 0xff);
    to[2] = (unsigned char)(value >> 8 & 0xff);
    to[3] = (unsigned char)(value & 0xff);
}

static uint32_t get32(const unsigned char *from)
{
    return (uint32_t)from[0] << 24 | (uint32_t)from[1] << 16 |
           (uint32_t)from[2] << 8 | (uint32_t)from[3];
}

static void put_header(unsigned char *to, char type, size_t payload)
{
    put32(to, payload + 1);
    to[4] = (unsigned char)type;
}

static void put_magic(unsigned char *to)
{
    to[0] = 'X';
    to[1] = 'P';
    to[2] = PROTOCOL >> 8;
    to[3] = PROTOCOL & 0xff;
}

/* ---- the launchers ---- */

/* A path of its file that is no link, so that what lies beside it is found, and
 * the file. Directories in the path can be links; the system follows them
 * before a "..", and so do the launchers. */
static char executable[PATH_MAX];
static struct stat executable_file;

/* Follows links of the file EXECUTABLE itself. The system does the rest, and
 * takes less time for it than realpath, which looks at every directory. */
static bool follow_links(void)
{
    char target[PATH_MAX];
    size_t keep;
    ssize_t n;
    int i;

    for (i = 0; i < 32; i++) {
        const char *slash = strrchr(executable, '/');

        if (slash == NULL || lstat(executable, &executable_file) != 0)
            return false;
        if (!S_ISLNK(executable_file.st_mode))
            return true;
        n = readlink(executable, target, sizeof target);
        if (n <= 0)
            return false;
        keep = target[0] == '/' ? 0 : (size_t)(slash - executable) + 1;
        if (keep + (size_t)n >= sizeof executable)
            return false;
        memcpy(executable + keep, target, (size_t)n);
        executable[keep + (size_t)n] = '\0';
    }
    return false;
}

static bool find_executable(const char *argv0)
{
    const char *path, *end;
    char candidate[PATH_MAX];
#if defined(__APPLE__)
    uint32_t size = sizeof executable;

    if (_NSGetExecutablePath(executable, &size) == 0 && follow_links())
        return true;
#elif defined(__linux__)
    ssize_t size = readlink("/proc/self/exe", executable, sizeof executable - 1);

    /* If the file has been replaced since, the name ends with a remark, and
     * there is no such file. */
    executable[size > 0 ? size : 0] = '\0';
    if (executable[0] == '/' && follow_links())
        return true;
#endif
    if (argv0 == NULL || argv0[0] == '\0')
        return false;
    if (strchr(argv0, '/') != NULL)
        return realpath(argv0, executable) != NULL;
    for (path = getenv("PATH"); path != NULL; path = *end ? end + 1 : NULL) {
        int length, n;

        end = path + strcspn(path, ":");
        if (end - path >= PATH_MAX)
            continue;
        length = (int)(end - path);
        n = snprintf(candidate, sizeof candidate, "%.*s/%s",
                     length ? length : 1, length ? path : ".", argv0);
        if (n > 0 && (size_t)n < sizeof candidate &&
            access(candidate, X_OK) == 0)
            return realpath(candidate, executable) != NULL;
    }
    return false;
}

/* Sets EXECUTABLE and EXECUTABLE_FILE, once. */
static bool executable_path(const char *argv0)
{
    static bool known;

    if (known)
        return true;
    if (!find_executable(argv0))
        return false;
    known = S_ISREG(executable_file.st_mode);
#if defined(__linux__)
    /* Found by another way, because the running file has been replaced. */
    known = known || stat("/proc/self/exe", &executable_file) == 0;
#endif
    known = known || stat(executable, &executable_file) == 0;
    return known;
}

/* True if this process may run PATH; FILE is what lstat says about it. The
 * mode decides where it can, because access(2) takes three times as long. */
static bool can_run(const char *path, struct stat *file)
{
    return lstat(path, file) == 0 &&
           ((S_ISREG(file->st_mode) && (file->st_mode & 0111) == 0111) ||
            access(path, X_OK) == 0);
}

/* Path of the launcher NAME: $EXPIPE_LIBEXEC, checkout, installed layout. FILE
 * as with can_run(). */
static bool find_launcher(const char *argv0, const char *name,
                          char out[PATH_MAX], struct stat *file)
{
    static const char *const places[] = { "../libexec",
                                          "../lib/expipe/libexec" };
    const char *override = getenv("EXPIPE_LIBEXEC");
    const char *slash;
    size_t i;
    int n;

    if (override != NULL && override[0] != '\0') {
        n = snprintf(out, PATH_MAX, "%s/%s", override, name);
        return n > 0 && n < PATH_MAX && can_run(out, file);
    }
    if (!executable_path(argv0))
        return false;
    slash = strrchr(executable, '/');
    if (slash == NULL)
        return false;
    for (i = 0; i < sizeof places / sizeof places[0]; i++) {
        n = snprintf(out, PATH_MAX, "%.*s/%s/%s",
                     (int)(slash - executable), executable, places[i], name);
        if (n > 0 && n < PATH_MAX && can_run(out, file))
            return true;
    }
    return false;
}

/* True if DIR has MODULE. */
static bool has_module(const char *dir, const char *module)
{
    char path[PATH_MAX];
    struct stat st;
    int n = snprintf(path, sizeof path, "%s/%s", dir, module);

    return n > 0 && (size_t)n < sizeof path && stat(path, &st) == 0 &&
           S_ISREG(st.st_mode);
}

/* The directory with the compiled code that the launcher NAME runs: of two the
 * first that has its MODULE. This must stay in step with the scripts in
 * libexec. */
static bool code_directory(const char *argv0, const char *name,
                           const char *module, char out[PATH_MAX])
{
    static const char *const places[] = { "../ebin",
                                          "../_build/prod/lib/expipe/ebin" };
    char launcher[PATH_MAX], real[PATH_MAX];
    const char *path = launcher;
    struct stat file;
    size_t i;
    int length, n;

    if (!find_launcher(argv0, name, launcher, &file))
        return false;
    if (S_ISLNK(file.st_mode)) {
        if (realpath(launcher, real) == NULL)
            return false;
        path = real;
    }
    length = (int)(strrchr(path, '/') - path);
    for (i = 0; i < sizeof places / sizeof places[0]; i++) {
        n = snprintf(out, PATH_MAX, "%.*s/%s", length, path, places[i]);
        if (n > 0 && n < PATH_MAX && has_module(out, module))
            return true;
    }
    return false;
}

/* The one directory with the code for both launchers. EXPIPE_EBIN is theirs in
 * any case, and then the launchers need not be looked for. */
static bool common_code(const char *argv0, struct stat *dir)
{
    static const char runtime[] = "Elixir.Expipe.Runtime.beam";
    static const char cli[] = "Elixir.Expipe.CLI.beam";
    const char *ebin = getenv("EXPIPE_EBIN");
    char first[PATH_MAX], second[PATH_MAX];
    struct stat other;

    if (ebin != NULL && ebin[0] != '\0')
        return has_module(ebin, runtime) && has_module(ebin, cli) &&
               stat(ebin, dir) == 0;
    if (!code_directory(argv0, "expipe-runtime", runtime, first) ||
        !code_directory(argv0, "expipe-oneshot", cli, second) ||
        stat(first, dir) != 0)
        return false;
    /* The same path is the same directory. */
    return strcmp(first, second) == 0 ||
           (stat(second, &other) == 0 && other.st_dev == dir->st_dev &&
            other.st_ino == dir->st_ino);
}

/* Which build of expipe this client belongs to, in two parts.
 *
 * Its own file, by device, inode and status change time. Every build has one
 * for itself, and it is the same through every symlink. The time is there
 * because the number of a deleted file is given to a new one; unlike the
 * modification time it cannot be set.
 *
 * The directory with the compiled code that the launchers would run, by
 * device and inode, because the same client can lead to other code: through
 * variables, a link that was changed, or as one file with several hard links.
 * A runtime keeps its directory open, so the number is not given to another
 * one while it lives, and notices by itself what changes in there.
 *
 * Empty, and the reason in WHY, if there is no such directory or each of the
 * two launchers has another one. Then no runtime can be the right one. */
static const char *build_id(const char *argv0)
{
    static char id[BUILD_ID];
    const struct stat *own = &executable_file;
    const struct timespec *changed;
    struct stat code;

    id[0] = '\0';
    if (!common_code(argv0, &code) || !executable_path(argv0)) {
        because("the launchers do not lead to one build of expipe");
        return id;
    }
#if defined(__APPLE__)
    changed = &own->st_ctimespec;
#else
    changed = &own->st_ctim;
#endif
    (void)snprintf(id, sizeof id, "%llx-%llx-%llx-%lx-%llx-%llx",
                   (unsigned long long)own->st_dev,
                   (unsigned long long)own->st_ino,
                   (unsigned long long)changed->tv_sec,
                   (unsigned long)changed->tv_nsec,
                   (unsigned long long)code.st_dev,
                   (unsigned long long)code.st_ino);
    return id;
}

/* Replaces this process with the one-shot launcher. ARGV[0] is overwritten;
 * the arguments after it are passed on unchanged. */
static int one_shot(const char *argv0, char **argv)
{
    static char launcher[PATH_MAX];
    struct stat file;

    if (enabled("EXPIPE_DEBUG"))
        (void)fprintf(stderr, "expipe: one-shot: %s\n", why);
    if (!find_launcher(argv0, "expipe-oneshot", launcher, &file)) {
        (void)fputs("expipe: cannot find the launcher expipe-oneshot; "
                    "run 'make build' or install expipe again\n", stderr);
        return EXIT_NOT_FOUND;
    }
    restore_sigpipe();
    argv[0] = launcher;
    (void)execv(launcher, argv);
    (void)fprintf(stderr, "expipe: cannot run %s: %s\n", launcher,
                  strerror(errno));
    return EXIT_NOT_FOUND;
}

/* ---- session: directory, socket, peer ---- */

enum attempt {
    CONNECTED,
    ABSENT,  /* no directory or no socket */
    REFUSED, /* a socket of ours that nobody listens on */
    UNUSABLE /* unsafe or failed; the runtime must not be used */
};

static bool socket_path_ok(const char *path)
{
    if (path == NULL || path[0] == '\0')
        because("EXPIPE_SOCKET is not set");
    else if (path[0] != '/')
        because("EXPIPE_SOCKET is not an absolute path");
    else if (strlen(path) >= sizeof((struct sockaddr_un *)0)->sun_path)
        because("EXPIPE_SOCKET is too long for a socket address");
    else
        return true;
    return false;
}

/* The directory must be a real directory of ours that nobody else can enter.
 * With CREATE a missing one is made. PATH has passed socket_path_ok. */
static enum attempt check_directory(const char *path, bool create)
{
    char dir[sizeof((struct sockaddr_un *)0)->sun_path];
    size_t length = (size_t)(strrchr(path, '/') - path);
    struct stat st;

    if (length == 0)
        length = 1; /* directly in the root directory */
    memcpy(dir, path, length);
    dir[length] = '\0';
    if (create && mkdir(dir, 0700) != 0 && errno != EEXIST) {
        because("cannot create the runtime directory: %s", strerror(errno));
        return UNUSABLE;
    }
    if (lstat(dir, &st) != 0) {
        because("runtime directory: %s", strerror(errno));
        return errno == ENOENT ? ABSENT : UNUSABLE;
    }
    if (!S_ISDIR(st.st_mode))
        because("the runtime directory is not a directory");
    else if (st.st_uid != geteuid())
        because("the runtime directory belongs to another user");
    else if ((st.st_mode & (S_IRWXG | S_IRWXO)) != 0)
        because("the runtime directory is open to other users");
    else
        return CONNECTED;
    return UNUSABLE;
}

static bool set_flags(int fd)
{
    int flags = fcntl(fd, F_GETFL);

    return flags != -1 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 &&
           fcntl(fd, F_SETFD, FD_CLOEXEC) != -1;
}

static bool peer_is_us(int fd)
{
#if defined(__linux__)
    struct ucred peer;
    socklen_t size = sizeof peer;

    return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0 &&
           size == sizeof peer && peer.uid == geteuid();
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || \
    defined(__NetBSD__) || defined(__DragonFly__)
    uid_t uid;
    gid_t gid;

    return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid();
#else
    (void)fd; /* the directory and socket checks have to do */
    return true;
#endif
}

static void disconnect(void)
{
    if (conn.fd >= 0)
        (void)close(conn.fd);
    conn.fd = -1;
    conn.pos = conn.len = 0;
}

/* One connection attempt with all checks. */
static enum attempt try_connect(const char *path)
{
    struct sockaddr_un address;
    struct stat st;
    enum attempt directory = check_directory(path, false);

    if (directory != CONNECTED)
        return directory;
    if (lstat(path, &st) != 0) {
        because("runtime socket: %s", strerror(errno));
        return errno == ENOENT ? ABSENT : UNUSABLE;
    }
    if (!S_ISSOCK(st.st_mode) || st.st_uid != geteuid()) {
        because("the runtime socket is not a socket of this user");
        return UNUSABLE;
    }
    disconnect();
    ignore_sigpipe();
    conn.fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (conn.fd < 0 || !set_flags(conn.fd)) {
        because("socket: %s", strerror(errno));
        disconnect();
        return UNUSABLE;
    }
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    memcpy(address.sun_path, path, strlen(path) + 1);
    /* Local connections succeed or fail at once. EAGAIN (Linux: the listen
     * queue is full) ends in the last branch. */
    if (connect(conn.fd, (struct sockaddr *)&address, sizeof address) != 0) {
        int error = errno;

        because("connect: %s", strerror(error));
        disconnect();
        return error == ENOENT ? ABSENT
             : error == ECONNREFUSED ? REFUSED : UNUSABLE;
    }
    if (!peer_is_us(conn.fd)) {
        because("the runtime belongs to another user");
        disconnect();
        return UNUSABLE;
    }
    return CONNECTED;
}

/* Like try_connect, but sure about REFUSED: some systems also refuse while
 * the listen queue is full, so one refusal does not make a socket stale. */
static enum attempt connect_or_stale(const char *path)
{
    enum attempt result;
    int tries;

    for (tries = 1; (result = try_connect(path)) == REFUSED &&
                    tries < STALE_TRIES; tries++)
        sleep_ms(STALE_RETRY_MS);
    return result;
}

/* ---- lazy start ---- */

/* Whether LOCK is still the lock file of the session. `--runtime stop` removes
 * the file, whoever holds the lock: that takes back every start that is in
 * progress or waits for the lock. */
static bool lock_is_current(int lock, const char *path)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];
    struct stat ours, current;

    (void)snprintf(name, sizeof name, "%s.lock", path);
    if (fstat(lock, &ours) == 0 && lstat(name, &current) == 0 &&
        ours.st_dev == current.st_dev && ours.st_ino == current.st_ino)
        return true;
    because("the runtime was stopped meanwhile");
    return false;
}

/* Takes the session lock. Returns the descriptor; -1 if there is no file
 * (without CREATE), no lock in time, or the file was removed meanwhile. */
static int lock_session(const char *path, bool create, long long deadline)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];
    int fd;

    (void)snprintf(name, sizeof name, "%s.lock", path);
    fd = open(name, O_RDWR | O_CLOEXEC | O_NOFOLLOW | (create ? O_CREAT : 0),
              0600);
    if (fd < 0) {
        because("lock file: %s", strerror(errno));
        return -1;
    }
    for (;;) {
        int locked = flock(fd, LOCK_EX | LOCK_NB), error = errno;

        if (!lock_is_current(fd, path))
            break;
        if (locked == 0)
            return fd;
        if (error != EWOULDBLOCK && error != EINTR) {
            because("flock: %s", strerror(error));
            break;
        }
        if (now_ms() >= deadline) {
            because("another call is still starting the runtime");
            break;
        }
        sleep_ms(RETRY_MS);
    }
    (void)close(fd);
    return -1;
}

static void remove_lock(const char *path)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];

    (void)snprintf(name, sizeof name, "%s.lock", path);
    (void)unlink(name);
}

/* The id in the lock file, made by the first start that uses the file. A VM
 * gets it when it is launched and serves the session only if the file has the
 * same id once it listens; see docs/PROTOCOL.md. */
static bool start_id(int lock, char id[START_ID])
{
    static const char digits[] = "0123456789abcdef-";
    ssize_t n = pread(lock, id, START_ID - 1, 0);
    struct timespec t;

    if (n > 0 && n < START_ID - 1) {
        id[n] = '\0';
        if (strspn(id, digits) == (size_t)n)
            return true;
    }
    if (clock_gettime(CLOCK_REALTIME, &t) != 0)
        return false;
    n = snprintf(id, START_ID, "%lx-%llx-%lx", (long)getpid(),
                 (long long)t.tv_sec, t.tv_nsec);
    return n > 0 && n < START_ID - 1 && ftruncate(lock, 0) == 0 &&
           pwrite(lock, id, (size_t)n, 0) == n;
}

/* Removes the lock file of a runtime that is gone, and with it a socket
 * nobody listens on. Does nothing while another call holds the lock. */
static void remove_leftovers(const char *path)
{
    struct stat st;
    /* Without a socket there is nothing to protect, so no new lock file. */
    int lock = lock_session(path, lstat(path, &st) == 0, now_ms());

    if (lock < 0)
        return;
    if (connect_or_stale(path) == REFUSED)
        (void)unlink(path);
    if (conn.fd < 0)
        remove_lock(path);
    disconnect();
    (void)close(lock);
}

/* In the child: nothing but /dev/null may stay open in the daemon. An open
 * copy of a pipe would keep the other end waiting for the end of file. */
static void drop_descriptors(void)
{
    DIR *dir;
    struct dirent *entry;
    int fd, null = open("/dev/null", O_RDWR);

    if (null < 0)
        _exit(EXIT_NOT_FOUND);
    for (fd = 0; fd <= 2; fd++)
        if (dup2(null, fd) < 0)
            _exit(EXIT_NOT_FOUND);
    dir = opendir("/dev/fd");
    if (dir != NULL) {
        while ((entry = readdir(dir)) != NULL) {
            fd = atoi(entry->d_name); /* 0 for "." and ".." */
            if (fd > 2)
                (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
        }
        (void)closedir(dir);
    } else {
        for (fd = 3; fd < 1024; fd++)
            (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
    }
}

static pid_t spawn_runtime(char *launcher, char *path, const char *id,
                           const char *build)
{
    static char start[] = "start";
    char *const args[] = { launcher, start, path, NULL };
    pid_t pid = fork();

    if (pid == 0) {
        /* Its own session: Ctrl+C in the terminal is not meant for it. */
        (void)setsid();
        drop_descriptors();
        restore_sigpipe();
        if (setenv("EXPIPE_START_ID", id, 1) == 0 &&
            setenv("EXPIPE_START_BUILD", build, 1) == 0)
            (void)execv(launcher, args);
        _exit(EXIT_NOT_FOUND);
    }
    return pid;
}

static long long start_timeout_ms(void)
{
    const char *value = getenv("EXPIPE_START_TIMEOUT");
    long seconds;
    char *end;

    if (value == NULL || value[0] < '0' || value[0] > '9')
        return START_S * 1000;
    errno = 0;
    seconds = strtol(value, &end, 10);
    if (errno != 0 || *end != '\0' || seconds < 1 || seconds > START_MAX_S)
        return START_S * 1000;
    return (long long)seconds * 1000;
}

/* The marker SOCKET.nostart: its age tells when a start has failed. */
static void nostart_name(const char *path,
                         char out[sizeof((struct sockaddr_un *)0)->sun_path + 8])
{
    (void)snprintf(out, sizeof((struct sockaddr_un *)0)->sun_path + 8,
                   "%s.nostart", path);
}

static void clear_failure(const char *path)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];

    nostart_name(path, name);
    (void)unlink(name);
}

/* Made anew, so that its time is the time of this failure. */
static void mark_failure(const char *path)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];
    int fd;

    nostart_name(path, name);
    (void)unlink(name);
    fd = open(name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd >= 0)
        (void)close(fd);
}

static bool failed_recently(const char *path)
{
    char name[sizeof((struct sockaddr_un *)0)->sun_path + 8];
    struct stat st;
    time_t now = time(NULL);

    nostart_name(path, name);
    if (lstat(name, &st) != 0 || !S_ISREG(st.st_mode) ||
        st.st_uid != geteuid() || st.st_mtime > now ||
        now - st.st_mtime >= COOLDOWN_S)
        return false;
    because("a start of the runtime failed less than %d seconds ago",
            (int)COOLDOWN_S);
    return true;
}

/* Starts the runtime unless another call has done so; connects to it. After
 * a failure only ASKED, an explicit `--runtime start`, tries again before
 * the cooldown is over: every call would wait for the whole timeout. */
static bool start_runtime(const char *argv0, const char *path, bool asked)
{
    char launcher[PATH_MAX], socket_name[sizeof((struct sockaddr_un *)0)->sun_path];
    char id[START_ID];
    const char *build;
    struct stat file;
    long long deadline = now_ms() + start_timeout_ms();
    enum attempt result;
    bool running = true, tried = false;
    pid_t pid;
    int lock;

    if (check_directory(path, true) != CONNECTED ||
        (!asked && failed_recently(path)))
        return false;
    lock = lock_session(path, true, deadline);
    if (lock < 0)
        return false;
    result = connect_or_stale(path);
    if (result == REFUSED && unlink(path) != 0 && errno != ENOENT) {
        because("cannot remove a stale socket: %s", strerror(errno));
        result = UNUSABLE;
    }
    if (result == CONNECTED || result == UNUSABLE)
        goto done;
    /* The call that held the lock until now may have failed. */
    if (!asked && failed_recently(path)) {
        result = UNUSABLE;
        goto done;
    }

    /* Again, because it may have waited for another start. */
    build = build_id(argv0);
    if (build[0] == '\0') {
        result = UNUSABLE;
        goto done;
    }
    tried = true;
    if (!find_launcher(argv0, "expipe-runtime", launcher, &file)) {
        because("cannot find the launcher expipe-runtime");
        result = UNUSABLE;
        goto done;
    }
    if (!start_id(lock, id)) {
        because("cannot write the lock file: %s", strerror(errno));
        result = UNUSABLE;
        goto done;
    }
    memcpy(socket_name, path, strlen(path) + 1);
    pid = spawn_runtime(launcher, socket_name, id, build);
    if (pid < 0) {
        because("fork: %s", strerror(errno));
        result = UNUSABLE;
        goto done;
    }
    for (;;) {
        int status = 0;
        pid_t ended;

        result = try_connect(path);
        if (result == CONNECTED || result == UNUSABLE ||
            !lock_is_current(lock, path))
            break;
        ended = running ? waitpid(pid, &status, WNOHANG) : 0;
        if (ended == pid) {
            running = false;
            if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
                because("the runtime launcher failed");
                result = UNUSABLE;
                break;
            }
        }
        if (now_ms() >= deadline) {
            because("the runtime did not start in time");
            break;
        }
        sleep_ms(RETRY_MS);
    }
done:
    if (result == CONNECTED)
        clear_failure(path);
    else if (tried) {
        mark_failure(path);
        /* Not after a stop. It removes the lock file before the marker, so
         * one of the two notices the other. */
        if (!lock_is_current(lock, path))
            clear_failure(path);
    }
    (void)close(lock);
    return result == CONNECTED;
}

/* ---- frames ---- */

/* Reads what is there into the buffer. 1: got bytes, 0: nothing yet,
 * -1: the connection has ended. */
static int fill(void)
{
    size_t unread = conn.len - conn.pos;
    ssize_t n;

    /* Everywhere pos <= len <= sizeof in. The comparison also covers a wrong
     * position, so that the size given to read cannot exceed the buffer. */
    if (unread >= sizeof conn.in)
        return unread == sizeof conn.in ? 1 : -1;
    if (conn.pos > 0)
        memmove(conn.in, conn.in + conn.pos, unread);
    conn.pos = 0;
    conn.len = unread;
    n = read(conn.fd, conn.in + unread, sizeof conn.in - unread);
    if (n > 0) {
        conn.len += (size_t)n;
        return 1;
    }
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK))
        return 0;
    return -1;
}

/* Sends from *DATA what the socket takes. False if the peer is gone. */
static bool send_some(const unsigned char **data, size_t *left)
{
    ssize_t n = write(conn.fd, *data, *left);

    if (n >= 0) {
        *data += n;
        *left -= (size_t)n;
        return true;
    }
    return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
}

/* Sends the first frame (*DATA, *LEFT) and waits for the header of the
 * reply, which it consumes. *TYPE is the reply's type, *SIZE its payload
 * length. A peer that does not take the whole frame may still answer. */
static bool exchange(const unsigned char **data, size_t *left, long long ms,
                     char *type, size_t *size)
{
    long long deadline = now_ms() + ms;
    bool sending = true;

    while (conn.len - conn.pos < HEADER) {
        struct pollfd p = { conn.fd, POLLIN, 0 };
        long long rest = deadline - now_ms();
        int ready;

        if (rest <= 0) {
            because("the runtime did not answer in time");
            return false;
        }
        if (sending && *left > 0)
            p.events |= POLLOUT;
        ready = poll(&p, 1, (int)rest);
        if (ready < 0 && errno != EINTR) {
            because("poll: %s", strerror(errno));
            return false;
        }
        if (ready <= 0)
            continue;
        if (sending && *left > 0)
            sending = send_some(data, left);
        if (fill() < 0) {
            because("the runtime closed the connection");
            return false;
        }
    }
    *size = get32(conn.in + conn.pos);
    *type = (char)conn.in[conn.pos + 4];
    conn.pos += HEADER;
    if (*size < 1 || *size > MAX_PAYLOAD + 1) {
        because("the runtime sent a malformed frame");
        return false;
    }
    *size -= 1;
    return true;
}

/* Waits until WANT payload bytes are buffered. WANT fits into the buffer. */
static bool wait_payload(size_t want, long long ms)
{
    long long deadline = now_ms() + ms;

    while (conn.len - conn.pos < want) {
        struct pollfd p = { conn.fd, POLLIN, 0 };
        long long rest = deadline - now_ms();
        int ready;

        if (rest <= 0)
            return false;
        ready = poll(&p, 1, (int)rest);
        if (ready < 0 && errno != EINTR)
            return false;
        if (ready > 0 && fill() < 0)
            return false;
    }
    return true;
}

/* Sends S or T and waits for the complete info block, which is then at
 * conn.in + conn.pos. */
static bool control(char type, long long ms, size_t *size)
{
    unsigned char frame[CONTROL_FRAME];
    const unsigned char *data = frame;
    size_t left = sizeof frame;
    char reply = 0;

    put_header(frame, type, sizeof frame - HEADER);
    put_magic(frame + HEADER);
    if (!exchange(&data, &left, ms, &reply, size))
        return false;
    if (reply != 'I' || *size > MAX_INFO || !wait_payload(*size, ms)) {
        because("the runtime sent no complete status");
        return false;
    }
    return true;
}

/* ---- evaluation ---- */

static bool grow(size_t *total, size_t bytes)
{
    if (bytes > MAX_PAYLOAD - *total)
        return false;
    *total += bytes;
    return true;
}

static unsigned char *put_bytes(unsigned char *to, const char *bytes)
{
    size_t length = strlen(bytes);

    put32(to, length);
    memcpy(to + 4, bytes, length);
    return to + 4 + length;
}

/* Entries that are not NAME=value cannot be set as variables. */
static bool is_variable(const char *entry)
{
    return entry[0] != '=' && strchr(entry, '=') != NULL;
}

/* The Q frame for ARGS, in memory from malloc. NULL if there is none. */
static unsigned char *build_request(const char *build, char **args,
                                    size_t *frame_size)
{
    char cwd[PATH_MAX];
    unsigned char *frame, *to;
    size_t total = 4 + 4 + 4; /* magic with version, argc, envc */
    size_t argc = 0, envc = 0, i;
    bool fits;

    /* Linux reports a directory outside the root as "(unreachable)/...". */
    if (getcwd(cwd, sizeof cwd) == NULL || cwd[0] != '/') {
        because("the working directory has no path");
        return NULL;
    }
    fits = grow(&total, 4 + strlen(build)) && grow(&total, 4 + strlen(cwd));
    for (i = 0; fits && args[i] != NULL; i++, argc++)
        fits = grow(&total, 4) && grow(&total, strlen(args[i]));
    for (i = 0; fits && environ != NULL && environ[i] != NULL; i++)
        if (is_variable(environ[i])) {
            fits = grow(&total, 4) && grow(&total, strlen(environ[i]));
            envc++;
        }
    if (!fits) {
        because("the arguments and the environment do not fit into one frame");
        return NULL;
    }
    frame = malloc(HEADER + total);
    if (frame == NULL) {
        because("out of memory");
        return NULL;
    }
    put_header(frame, 'Q', total);
    put_magic(frame + HEADER);
    to = put_bytes(frame + HEADER + 4, build);
    to = put_bytes(to, cwd);
    put32(to, argc);
    to += 4;
    for (i = 0; i < argc; i++)
        to = put_bytes(to, args[i]);
    put32(to, envc);
    to += 4;
    for (i = 0; environ != NULL && environ[i] != NULL; i++)
        if (is_variable(environ[i]))
            to = put_bytes(to, environ[i]);
    *frame_size = HEADER + total;
    return frame;
}

/* CONSUMED: at least one byte of stdin has been read. */
static int lost(bool sent_end, bool consumed)
{
    (void)fputs(sent_end
        ? "expipe: resident runtime lost; the expression may have run, "
          "not retried\n"
        : consumed
        ? "expipe: resident runtime lost before the expression ran; "
          "input was consumed, not retried\n"
        : "expipe: resident runtime lost before the expression ran; "
          "no input was consumed, not retried\n", stderr);
    return EXIT_LOST;
}

/* Waits until one of the three is ready, P[1] being stdin. On macOS poll does
 * not tell that all writers of a named pipe have gone; it would wait for good.
 * select does. Pipes without a name, which have no device, are not concerned.
 * While stdin is waited for, only the socket is as well, and only for reading.
 * A descriptor too large for select needs a caller that has a thousand open. */
static int wait_ready(struct pollfd p[3])
{
#if defined(__APPLE__)
    static int named = -1;

    if (p[1].fd >= 0 && named < 0) {
        struct stat st;

        named = fstat(p[1].fd, &st) == 0 && S_ISFIFO(st.st_mode) &&
                st.st_dev != 0;
    }
    if (p[1].fd >= 0 && named == 1 && p[0].fd < FD_SETSIZE) {
        fd_set ready;
        int count;

        FD_ZERO(&ready);
        FD_SET(p[1].fd, &ready);
        FD_SET(p[0].fd, &ready);
        count = select(p[0].fd + 1, &ready, NULL, NULL, NULL);
        if (count > 0) {
            p[0].revents = FD_ISSET(p[0].fd, &ready) ? POLLIN : 0;
            p[1].revents = FD_ISSET(p[1].fd, &ready) ? POLLIN : 0;
        }
        return count;
    }
#endif
    return poll(p, 3, -1);
}

/* After A: writes the runtime's output to stdout and stderr and, once the
 * runtime has asked for it, moves stdin to the runtime, until X. DATA and
 * LEFT are what the runtime has not taken of the request (normally nothing).
 * Returns the exit status.
 *
 * Stdin may be shared with programs that run after this one, so nothing is
 * taken from it that is not needed: not before R, and not while a frame that
 * could be X is waiting in the buffer or in the socket.
 *
 * Only the socket is non-blocking. The flag belongs to the open file, which
 * the standard descriptors share with other processes, so those are read
 * and written only after poll reported them. Until the end of stdin has
 * been sent, at most PIPE_BUF bytes are written at once: a pipe that is
 * ready takes that much without blocking. */
static int relay(const unsigned char *data, size_t left)
{
    static unsigned char chunk[HEADER + MAX_DATA];
    bool wanted = false;     /* R has arrived */
    bool consumed = false;   /* something was read from stdin */
    bool end_queued = false; /* Z is in DATA or already sent */
    bool sending = true;     /* false once the runtime takes nothing more */
    size_t output = 0;       /* rest of the current O or E payload */
    int output_fd = STDOUT_FILENO;

    for (;;) {
        struct pollfd p[3] = { { -1, 0, 0 }, { -1, 0, 0 }, { -1, 0, 0 } };
        bool sent_end = end_queued && left == 0;
        size_t buffered = conn.len - conn.pos;

        if (output == 0 && buffered >= HEADER) {
            const unsigned char *frame = conn.in + conn.pos;
            uint32_t size = get32(frame);

            if ((frame[4] == 'O' || frame[4] == 'E') && size >= 1 &&
                size <= MAX_PAYLOAD + 1) {
                output = size - 1;
                output_fd = frame[4] == 'O' ? STDOUT_FILENO : STDERR_FILENO;
                conn.pos += HEADER;
                continue;
            }
            if (frame[4] == 'R' && size == 1 && !wanted) {
                wanted = true;
                conn.pos += HEADER;
                continue;
            }
            if (frame[4] != 'X' || size != 2)
                return lost(sent_end, consumed);
            if (buffered > HEADER)
                return frame[HEADER];
        }

        if (output > 0 && buffered > 0) {
            p[2].fd = output_fd;
            p[2].events = POLLOUT;
        } else {
            p[0].fd = conn.fd;
            p[0].events = POLLIN;
        }
        if (sending && left > 0) {
            p[0].fd = conn.fd;
            p[0].events |= POLLOUT;
        } else if (sending && wanted && !end_queued && buffered == 0) {
            p[1].fd = STDIN_FILENO;
            p[1].events = POLLIN;
        }
        if (wait_ready(p) < 0) {
            if (errno == EINTR)
                continue;
            (void)fprintf(stderr, "expipe: poll: %s\n", strerror(errno));
            return 1;
        }

        /* Any event counts as ready: errors show in the read or write, and
         * macOS reports POLLNVAL for devices such as /dev/null. */
        if (p[2].revents != 0) {
            size_t size = buffered < output ? buffered : output;
            ssize_t n;

            if (!sent_end && size > PIPE_BUF)
                size = PIPE_BUF;
            n = write(output_fd, conn.in + conn.pos, size);
            if (n < 0 && errno != EINTR && errno != EAGAIN &&
                errno != EWOULDBLOCK) {
                if (output_fd == STDOUT_FILENO) {
                    if (errno == EPIPE)
                        return EXIT_SIGPIPE;
                    (void)fputs("expipe: cannot write to standard output\n",
                                stderr);
                    return 1;
                }
                n = (ssize_t)size; /* diagnostics nobody can receive */
            }
            if (n > 0) {
                conn.pos += (size_t)n;
                output -= (size_t)n;
            }
        }
        if (p[0].revents != 0) {
            if ((p[0].events & POLLOUT) != 0)
                sending = send_some(&data, &left);
            /* X may be waiting although the runtime takes no more input. */
            if ((p[0].events & POLLIN) != 0 && fill() < 0)
                return lost(end_queued && left == 0, consumed);
        } else if (p[1].revents != 0) {
            ssize_t n = read(STDIN_FILENO, chunk + HEADER, MAX_DATA);

            if (n >= 0) {
                consumed = consumed || n > 0;
                put_header(chunk, n > 0 ? 'D' : 'Z', (size_t)n);
                data = chunk;
                left = HEADER + (size_t)n;
                end_queued = n == 0;
            } else if (errno != EINTR && errno != EAGAIN &&
                       errno != EWOULDBLOCK) {
                (void)fprintf(stderr,
                              "expipe: cannot read standard input: %s\n",
                              strerror(errno));
                return 1;
            }
        }
    }
}

/* Whether the info block of SIZE bytes has a line that begins with TEXT and,
 * if WHOLE, ends there. */
static bool info_line(size_t size, const char *text, bool whole)
{
    const char *at = (const char *)conn.in + conn.pos, *end = at + size, *stop;
    size_t length = strlen(text);

    for (; at < end; at = stop + 1) {
        stop = memchr(at, '\n', (size_t)(end - at));
        if (stop == NULL)
            stop = end;
        if ((size_t)(stop - at) >= length && memcmp(at, text, length) == 0 &&
            (!whole || (size_t)(stop - at) == length))
            return true;
        if (stop == end)
            break;
    }
    return false;
}

static bool info_has(size_t size, const char *line)
{
    return info_line(size, line, true);
}

static bool same_protocol(size_t size)
{
    char ours[24];

    (void)snprintf(ours, sizeof ours, "protocol=%d", (int)PROTOCOL);
    return info_has(size, ours);
}

/* Why the runtime with this info block would refuse a call of a client of
 * BUILD, in one word, also if it had nothing else to do; "no" if it would not.
 * One that names no build takes calls of any. Without a build of its own the
 * client would not ask: "incomplete". */
static const char *refusal(size_t size, const char *build)
{
    char ours[sizeof "build=" + BUILD_ID];

    if (build[0] == '\0')
        return "incomplete";
    if (!same_protocol(size))
        return "protocol";
    if (info_has(size, "stopping=1"))
        return "stopping";
    (void)snprintf(ours, sizeof ours, "build=%s", build);
    if (!info_has(size, ours) && info_line(size, "build=", false))
        return "build";
    return info_has(size, "code_changed=1") ? "code" : "no";
}

/* Ends the runtime if no call uses it. *BUSY tells that one does. A call can
 * begin after the status said that there is none, and a T would cut it off if
 * it waits for a file. So the runtime decides, in one step, with U. One of
 * VERSION_2 does not know U. There a request of ours takes the slot first, and
 * the runtime is told to stop while we hold it. It asks for the input of that
 * request and does not get it, so nothing is evaluated. */
static bool end_idle(const char *path, bool version_2, long long ms, bool *busy)
{
    static const unsigned char take[] = {
        0, 0, 0, 39, 'Q', 'X', 'P', 0, 2,
        0, 0, 0, 1, '/',                                    /* directory */
        0, 0, 0, 2, 0, 0, 0, 2, '-', '-',                   /* arguments */
        0, 0, 0, 11, 'b', 'y', 't', 'e', '_', 's', 'i', 'z', 'e', '(', ')',
        0, 0, 0, 0                                          /* environment */
    };
    unsigned char ask[CONTROL_FRAME];
    const unsigned char *data = version_2 ? take : ask;
    size_t left = version_2 ? sizeof take : sizeof ask, size;
    char type = 0;
    bool ended;
    int held;

    *busy = false;
    if (try_connect(path) != CONNECTED)
        return true; /* gone since, or start_runtime tells why not */
    put_header(ask, 'U', sizeof ask - HEADER);
    put_magic(ask + HEADER);
    if (!exchange(&data, &left, ms, &type, &size))
        return false;
    if (type == 'N') {
        because("the runtime refused to end");
        *busy = size > 0 && wait_payload(1, ms) && conn.in[conn.pos] == 2;
        return false;
    }
    if (!version_2)
        return type == 'I';
    if (type != 'A') {
        because("the runtime sent an unexpected reply");
        return false;
    }
    held = conn.fd;
    conn.fd = -1;
    ended = try_connect(path) == CONNECTED && control('T', ms, &size);
    disconnect();
    (void)close(held);
    return ended;
}

/* Stops a runtime of another protocol version, so that the next call starts
 * ours. Not while it evaluates: see end_idle(). Not if another call has
 * replaced it since. */
static void retire(const char *path)
{
    size_t size;
    bool stop, version_2, busy;

    if (path == NULL || try_connect(path) != CONNECTED ||
        !control('S', REPLACE_MS, &size))
        return;
    stop = !info_has(size, "busy=1") && !same_protocol(size);
    version_2 = info_has(size, "protocol=2");
    disconnect();
    if (stop)
        (void)end_idle(path, version_2, REPLACE_MS, &busy);
}

/* The runtime said N. Names the reason; its text is shown only to people who
 * asked for it, and without control characters. */
static void refused(size_t size)
{
    char message[161];
    size_t i, length = size > 1 ? size - 1 : 0;
    int code;

    if (length > sizeof message - 1)
        length = sizeof message - 1;
    if (size < 1 || !wait_payload(1 + length, REPLACE_MS)) {
        because("the runtime refused the request");
        return;
    }
    code = conn.in[conn.pos];
    for (i = 0; i < length; i++) {
        unsigned char c = conn.in[conn.pos + 1 + i];

        message[i] = c < 0x20 || c == 0x7f ? ' ' : (char)c;
    }
    message[length] = '\0';
    because("the runtime refused the request (code %d): %s", code, message);
    if (code == 1) {
        char kept[sizeof why];

        memcpy(kept, why, sizeof kept);
        disconnect();
        retire(getenv("EXPIPE_SOCKET"));
        memcpy(why, kept, sizeof why);
    }
}

/* Whether this call may use the runtime (the conditions that need neither
 * the file system nor the runtime). */
static bool runtime_allowed(void)
{
    const char *session = getenv("EXPIPE_SESSION_PID");
    char parent[32];
    struct stat st;
    int fd;

    if (enabled("EXPIPE_ONESHOT")) {
        because("EXPIPE_ONESHOT is set");
        return false;
    }
    if (!socket_path_ok(getenv("EXPIPE_SOCKET")))
        return false;
    (void)snprintf(parent, sizeof parent, "%ld", (long)getppid());
    if (session != NULL && strcmp(session, parent) != 0) {
        because("not started by the interactive shell of the session");
        return false;
    }
    for (fd = 0; fd <= 2; fd++)
        if (fcntl(fd, F_GETFD) == -1) {
            because("descriptor %d is closed", fd);
            return false;
        }
    if (fstat(STDIN_FILENO, &st) != 0 || S_ISDIR(st.st_mode)) {
        because("standard input is a directory");
        return false;
    }
    return true;
}

/* Evaluates through the runtime. False: nothing has happened, stdin is
 * untouched, use the one-shot launcher. */
static bool evaluate(const char *argv0, char **args, int *status)
{
    const char *path = getenv("EXPIPE_SOCKET");
    const char *build = build_id(argv0);
    unsigned char *request;
    const unsigned char *data;
    enum attempt result;
    size_t left = 0, size = 0;
    char type = 0;
    bool accepted = false;

    if (build[0] == '\0')
        return false;
    request = build_request(build, args, &left);
    if (request == NULL)
        return false;
    data = request;
    result = try_connect(path);
    if (result == CONNECTED ||
        (result != UNUSABLE && start_runtime(argv0, path, false))) {
        if (exchange(&data, &left, REPLY_MS, &type, &size)) {
            if (type == 'A' && size == 0)
                accepted = true;
            else if (type == 'N')
                refused(size);
            else
                because("the runtime sent an unexpected reply");
        }
    }
    if (accepted)
        *status = relay(data, left);
    disconnect();
    free(request);
    return accepted;
}

/* ---- --runtime status, start, stop ---- */

/* The info block, and a line of the client: whether a call would be refused. */
static int runtime_status(const char *argv0, const char *path)
{
    size_t size;

    if (try_connect(path) != CONNECTED) {
        (void)puts("not running");
        if (enabled("EXPIPE_DEBUG"))
            (void)fprintf(stderr, "expipe: %s\n", why);
        return 1;
    }
    if (!control('S', REPLY_MS, &size)) {
        (void)fprintf(stderr, "expipe: %s\n", why);
        return 1;
    }
    if (fwrite(conn.in + conn.pos, 1, size, stdout) != size ||
        printf("refuses=%s\n", refusal(size, build_id(argv0))) < 0 ||
        fflush(stdout) != 0) {
        (void)fputs("expipe: cannot write to standard output\n", stderr);
        return 1;
    }
    return 0;
}

/* Success means that a runtime is there which takes calls of this client, one
 * at a time. So one that would refuse them is replaced, unless it evaluates;
 * see retire(). */
static int runtime_start(const char *argv0, const char *path)
{
    const char *build = build_id(argv0);
    size_t size;
    int tries;

    for (tries = build[0] != '\0' ? 0 : START_TRIES; tries < START_TRIES;
         tries++) {
        enum attempt result = try_connect(path);
        const char *refuses;
        bool version_2, busy;

        if (result == UNUSABLE ||
            (result != CONNECTED && !start_runtime(argv0, path, true)) ||
            !control('S', start_timeout_ms(), &size))
            break;
        refuses = refusal(size, build);
        if (strcmp(refuses, "no") == 0) {
            clear_failure(path);
            return 0;
        }
        busy = info_has(size, "busy=1");
        version_2 = info_has(size, "protocol=2");
        disconnect();
        if (busy || !end_idle(path, version_2, REPLY_MS, &busy)) {
            if (busy)
                because("one %s is evaluating a call",
                        strcmp(refuses, "code") == 0 ? "whose code was changed"
                        : strcmp(refuses, "stopping") == 0
                            ? "that is ending"
                            : "of another build");
            break;
        }
        disconnect();
        because("each new one refuses this client too; does the launcher run other code, or another build start its own?");
    }
    (void)fprintf(stderr, "expipe: cannot start the resident runtime: %s\n",
                  why);
    return 1;
}

static int runtime_stop(const char *path)
{
    struct stat before, current;
    long long deadline = now_ms() + STOP_MS;
    enum attempt result;
    size_t size;

    if (lstat(path, &before) != 0)
        memset(&before, 0, sizeof before);
    result = check_directory(path, false);
    if (result == CONNECTED) {
        /* First take back a start that is in progress, then look for a socket.
         * A VM does it the other way round: it listens, then looks for the lock
         * file. So either it finds none and ends, or its socket is found here. */
        remove_lock(path);
        result = try_connect(path);
    }
    if (result == UNUSABLE) {
        (void)fprintf(stderr, "expipe: cannot stop the resident runtime: %s\n",
                      why);
        return 1;
    }
    clear_failure(path);
    if (result == CONNECTED) {
        /* Without a reply the runtime may be on its way out already; what
         * counts is that its socket goes. */
        (void)control('T', REPLY_MS, &size);
        disconnect();
        while (lstat(path, &current) == 0 && current.st_ino == before.st_ino &&
               current.st_dev == before.st_dev) {
            if (now_ms() >= deadline) {
                /* One that could not remove its files has ended all the same. */
                result = connect_or_stale(path);
                if (result == REFUSED || result == ABSENT)
                    break;
                if (result == CONNECTED)
                    (void)control('T', REPLY_MS, &size);
                disconnect();
                (void)fputs("expipe: the resident runtime has not stopped yet\n",
                            stderr);
                return 1;
            }
            sleep_ms(RETRY_MS);
        }
    }
    remove_leftovers(path);
    return 0;
}

static int manage(const char *argv0, char **args)
{
    const char *path = getenv("EXPIPE_SOCKET");
    const char *command = args[0];
    int fd;

    /* Keep sockets and lock files off the standard descriptors. */
    do {
        fd = open("/dev/null", O_RDWR);
    } while (fd >= 0 && fd <= 2);
    if (fd >= 0)
        (void)close(fd);

    if (command == NULL || args[1] != NULL ||
        (strcmp(command, "status") != 0 && strcmp(command, "start") != 0 &&
         strcmp(command, "stop") != 0)) {
        (void)fputs("expipe: usage: expipe --runtime status|start|stop\n",
                    stderr);
        return 2;
    }
    if (!socket_path_ok(path)) {
        if (strcmp(command, "status") == 0)
            (void)puts("not running");
        (void)fprintf(stderr, "expipe: no runtime session: %s\n", why);
        return 1;
    }
    if (strcmp(command, "status") == 0)
        return runtime_status(argv0, path);
    if (strcmp(command, "start") == 0)
        return runtime_start(argv0, path);
    return runtime_stop(path);
}

int main(int argc, char **argv)
{
    static char *no_arguments[] = { NULL, NULL };
    const char *argv0 = argc > 0 ? argv[0] : NULL;
    int status;

    if (argc < 1)
        argv = no_arguments;
    if (argc > 1 && strcmp(argv[1], "--runtime") == 0)
        return manage(argv0, argv + 2);
    if (argc > 1 && strcmp(argv[1], "--one-shot") == 0) {
        because("--one-shot was given");
        return one_shot(argv0, argv + 1);
    }
    if (runtime_allowed() && evaluate(argv0, argv + 1, &status))
        return status;
    return one_shot(argv0, argv);
}
