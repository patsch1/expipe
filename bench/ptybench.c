/*
 * ptybench: times commands in a real interactive Zsh in a pseudo-terminal.
 *
 *   ptybench [-w SECONDS] [-d] VARIANT PLAN SHELL [ARG...] > samples.tsv
 *
 * Starts SHELL (e.g. `zsh -d -i`) with the caller's environment and working
 * directory, types the commands of the file PLAN and writes one line per
 * timed sample to stdout, tab-separated:
 *
 *   variant  case  index  first_ns  prompt_ns  status
 *
 * first_ns   from Enter to the first byte of the command's result
 * prompt_ns  from Enter to the complete next prompt
 *
 * PLAN has one step per line, seven tab-separated fields:
 *
 *   kind     time (emit samples) or run (same checks, nothing emitted)
 *   case     label
 *   count    repetitions
 *   status   exit status the prompt must show
 *   before   command typed before every repetition, untimed, which must
 *            print nothing and succeed; may be empty
 *   command  the line to type
 *   result   exact output without the final newline; empty: no output;
 *            A<TAB>B in one more field: either is accepted
 *
 * -w SECONDS  watchdog for each wait (default 60)
 * -d          print what the terminal showed for each command to stderr
 *
 * Exit status: 0 all samples valid; 1 a wrong result, wrong status, watchdog
 * or dead shell (the run stops there, no line is written for that sample);
 * 2 usage or setup error. A slow sample is never an error.
 *
 * How a sample is measured
 *
 * The command is typed without Enter. The driver waits, untimed, until the
 * echo of the whole line has arrived and the terminal is quiet, and then
 * forgets everything read so far. It reads the clock, writes "\r", and from
 * then on only blocks in poll() and read(), reading the clock right after
 * every read(). Nothing in the timed window sleeps or polls at an interval;
 * the poll() timeout is the watchdog, which ends the run. So no driver delay
 * is part of a time, except for waking up when data arrives.
 *
 * On Enter, Zsh may redraw the line (the expipe plugin rewrites it) before or
 * after it switches bracketed paste off, and then ends the line with
 * "\r\r\n". Only bytes after that sequence can be the result, so neither the
 * echo nor the redrawn line is ever taken for it, even if they contain the
 * same text. Before the next prompt Zsh prints its PROMPT_SP mark
 * (standout text and spaces); the bytes in between are the complete output of
 * the command and must equal the expected result exactly. All matching works
 * on the bytes collected during the sample and maps offsets back to the
 * read() that delivered them.
 *
 * The shell needs PS1='<<expipe-bench:%?>> ', a terminal type that knows
 * standout mode, and Zsh's defaults for PROMPT_SP and bracketed paste. A
 * command and its rewritten form must fit on one terminal line (COLS).
 */

#if defined(__APPLE__)
#define _DARWIN_C_SOURCE
#else
#define _XOPEN_SOURCE 700
#define _DEFAULT_SOURCE
#endif

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define COLS 200
#define ROWS 40
#define QUIET_MS 30 /* untimed: no output for this long means quiet */

#define PASTE_ON "\033[?2004h"
#define PASTE_OFF "\033[?2004l"
#define LINE_END "\r\r\n"
#define PROMPT_SP "\033[1m\033[7m"
#define PROMPT_HEAD "<<expipe-bench:"
#define PROMPT_TAIL ">> "

#define NONE ((size_t)-1)

typedef long long ns_t;

static int master = -1;
static pid_t shell_pid = -1;
static ns_t watchdog_ns = 60 * 1000000000LL;
static int debug;

/* Terminal output since the last forget(), and when each read() returned. */
static char buf[1 << 18];
static size_t len;
static struct {
  size_t end;
  ns_t at;
} reads[1 << 14];
static size_t nreads;

static ns_t now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (ns_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static void forget(void) { len = nreads = 0; }

static size_t find(size_t from, const char *what) {
  size_t n = strlen(what), i;
  for (i = from; i + n <= len; i++)
    if (memcmp(buf + i, what, n) == 0) return i;
  return NONE;
}

/* When the byte at this offset arrived. */
static ns_t arrival(size_t offset) {
  size_t i = 0;
  while (reads[i].end <= offset) i++;
  return reads[i].at;
}

static void show(void) {
  size_t i;
  fputs("  terminal: ", stderr);
  for (i = 0; i < len; i++) {
    unsigned char c = (unsigned char)buf[i];
    if (c == '\r') fputs("\\r", stderr);
    else if (c == '\n') fputs("\\n", stderr);
    else if (c < 32 || c == 127) fprintf(stderr, "\\x%02x", c);
    else fputc(c, stderr);
  }
  fputc('\n', stderr);
}

static int fail(const char *command, const char *why) {
  fprintf(stderr, "ptybench: %s\n  command: %s\n", why, command);
  show();
  return -1;
}

/* Wait at most timeout_ms for output and append it to buf.
   1: got some; 0: timeout; -1: the shell is gone, or too much output. */
static int receive(int timeout_ms) {
  struct pollfd p;
  ssize_t n;
  int r;
  if (len == sizeof buf || nreads == sizeof reads / sizeof reads[0]) return -1;
  p.fd = master;
  p.events = POLLIN;
  p.revents = 0;
  r = poll(&p, 1, timeout_ms);
  if (r < 0) return errno == EINTR ? 1 : -1;
  if (r == 0) return 0;
  n = read(master, buf + len, sizeof buf - len);
  if (n < 0 && errno == EINTR) return 1;
  if (n <= 0) return -1; /* EOF; Linux reports it as EIO */
  len += (size_t)n;
  reads[nreads].at = now();
  reads[nreads++].end = len;
  return 1;
}

/* The same with the watchdog, which counts from `since`. */
static int receive_until(ns_t since) {
  ns_t left = since + watchdog_ns - now();
  return left <= 0 ? 0 : receive((int)(left / 1000000) + 1);
}

static int send_bytes(const char *s, size_t n) {
  while (n > 0) {
    ssize_t w = write(master, s, n);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return -1;
    s += w;
    n -= (size_t)w;
  }
  return 0;
}

/* Untimed: read until nothing has arrived for QUIET_MS. */
static int quiet(void) {
  int r;
  while ((r = receive(QUIET_MS)) > 0) {}
  return r;
}

/* Are all characters of the line on the screen? Zsh may draw a character
   twice while typing (`p`, backspace, `pr`), but always in order. */
static int echoed(const char *line) {
  size_t i;
  for (i = 0; i < len && *line; i++)
    if (buf[i] == *line) line++;
  return *line == '\0';
}

/* Find the next complete prompt at or after `from`: its start in *begin, the
   end in *end, the exit status it shows as the return value; -1 if none. */
static int find_prompt(size_t from, size_t *begin, size_t *end) {
  size_t i;
  int status = 0;
  if ((*begin = find(from, PROMPT_HEAD)) == NONE) return -1;
  i = *begin + strlen(PROMPT_HEAD);
  for (; i < len && buf[i] >= '0' && buf[i] <= '9'; i++)
    status = status * 10 + (buf[i] - '0');
  if (i + strlen(PROMPT_TAIL) > len) return -1;
  if (memcmp(buf + i, PROMPT_TAIL, strlen(PROMPT_TAIL)) != 0) return -1;
  *end = i + strlen(PROMPT_TAIL);
  return status;
}

/* Is the output buf[from, to) this text plus a newline (or nothing)? */
static int same(size_t from, size_t to, const char *text) {
  size_t n = strlen(text);
  if (n == 0) return from == to;
  return to - from == n + 2 && memcmp(buf + from, text, n) == 0 &&
         memcmp(buf + from + n, "\r\n", 2) == 0;
}

/* Type one command at a ready prompt, press Enter, wait for the next prompt
   and check status and output. 0 if valid, else -1 (reported). */
static int command(const char *line, int want, const char *result,
                   const char *other, ns_t *first, ns_t *prompt) {
  size_t start = NONE, stop, begin = 0, end = 0;
  int status = -1, r = 1;
  ns_t t0 = now();

  /* Untimed: the line editor has started, then the line is echoed. */
  while (r > 0 && find(0, PASTE_ON) == NONE) r = receive_until(t0);
  if (r <= 0 || quiet() < 0) return fail(line, "the shell is not ready");
  forget();
  if (send_bytes(line, strlen(line)) < 0) return fail(line, "cannot type");
  while (r > 0 && !echoed(line)) r = receive_until(t0);
  if (r <= 0 || quiet() < 0) return fail(line, "the line was not echoed");
  forget();

  t0 = now();
  if (write(master, "\r", 1) != 1) return fail(line, "cannot press Enter");
  while (status < 0) {
    r = receive_until(t0);
    if (r == 0) return fail(line, "watchdog: no prompt after Enter");
    if (r < 0) return fail(line, "the shell exited, or too much output");
    if (start == NONE) {
      if ((start = find(0, PASTE_OFF)) != NONE) start = find(start, LINE_END);
      if (start == NONE) continue;
      start += strlen(LINE_END);
    }
    status = find_prompt(start, &begin, &end);
  }
  /* End of the timed window. */

  if (debug) {
    fprintf(stderr, "ptybench: %s\n", line);
    show();
  }
  if (status != want) return fail(line, "wrong exit status");
  stop = find(start, PROMPT_SP);
  if (stop == NONE || stop > begin) return fail(line, "no PROMPT_SP mark");
  if (!same(start, stop, result) && !(other && same(start, stop, other)))
    return fail(line, "wrong output");
  /* Without output the first thing to see is the prompt. */
  *prompt = arrival(end - 1) - t0;
  *first = start == stop ? *prompt : arrival(start) - t0;
  /* Keep what followed the prompt: the next call looks for PASTE_ON in it. */
  memmove(buf, buf + end, len - end);
  len -= end;
  nreads = 0;
  return 0;
}

static void start_shell(char **argv) {
  struct winsize size;
  const char *name;
  int slave;
  master = posix_openpt(O_RDWR | O_NOCTTY);
  if (master < 0 || grantpt(master) < 0 || unlockpt(master) < 0 ||
      (name = ptsname(master)) == NULL ||
      (slave = open(name, O_RDWR | O_NOCTTY)) < 0) {
    perror("ptybench: cannot open a pseudo-terminal");
    exit(2);
  }
  memset(&size, 0, sizeof size);
  size.ws_row = ROWS;
  size.ws_col = COLS;
  ioctl(slave, TIOCSWINSZ, &size);
  shell_pid = fork();
  if (shell_pid < 0) {
    perror("ptybench: fork");
    exit(2);
  }
  if (shell_pid == 0) {
    close(master);
    setsid();
    ioctl(slave, TIOCSCTTY, 0);
    dup2(slave, 0);
    dup2(slave, 1);
    dup2(slave, 2);
    if (slave > 2) close(slave);
    execvp(argv[0], argv);
    perror("ptybench: cannot start the shell");
    _exit(127);
  }
  close(slave);
}

/* Leave the shell; closing the terminal hangs up whatever still runs in it. */
static void stop_shell(int polite) {
  struct timespec tick = {0, 10000000L};
  int i;
  if (polite && send_bytes("exit\r", 5) == 0)
    for (i = 0; i < 200; i++) {
      forget();
      if (receive(10) < 0) break;
      if (waitpid(shell_pid, NULL, WNOHANG) == shell_pid) {
        close(master);
        return;
      }
    }
  close(master);
  for (i = 0; i < 200; i++) {
    if (waitpid(shell_pid, NULL, WNOHANG) == shell_pid) return;
    nanosleep(&tick, NULL);
  }
  kill(shell_pid, SIGKILL);
  waitpid(shell_pid, NULL, 0);
}

/* Split at tabs in place; empty fields count. Returns the number of fields. */
static int split(char *s, char **field, int max) {
  int n = 0;
  while (n < max) {
    field[n++] = s;
    if ((s = strchr(s, '\t')) == NULL) break;
    *s++ = '\0';
  }
  return n;
}

static int usage(void) {
  fputs("usage: ptybench [-w SECONDS] [-d] VARIANT PLAN SHELL [ARG...]\n",
        stderr);
  return 2;
}

int main(int argc, char **argv) {
  static char line[8192];
  const char *variant;
  FILE *plan;
  int i = 1, ok = 1;

  for (; i < argc && argv[i][0] == '-'; i++) {
    if (strcmp(argv[i], "-d") == 0) debug = 1;
    else if (strcmp(argv[i], "-w") == 0 && i + 1 < argc && atoi(argv[i + 1]) > 0)
      watchdog_ns = atoi(argv[++i]) * 1000000000LL;
    else return usage();
  }
  if (argc - i < 3) return usage();
  variant = argv[i];
  if ((plan = fopen(argv[i + 1], "r")) == NULL) {
    perror("ptybench: cannot read the plan");
    return 2;
  }
  fcntl(fileno(plan), F_SETFD, FD_CLOEXEC);
  start_shell(argv + i + 2);

  while (ok && fgets(line, sizeof line, plan)) {
    char *f[8] = {NULL};
    int count, want, k, n;
    ns_t first, prompt;
    line[strcspn(line, "\n")] = '\0';
    n = split(line, f, 8);
    if (n < 7 || (strcmp(f[0], "time") != 0 && strcmp(f[0], "run") != 0)) {
      fprintf(stderr, "ptybench: bad plan line: %s\n", line);
      stop_shell(0);
      return 2;
    }
    count = atoi(f[2]);
    want = atoi(f[3]);
    for (k = 1; ok && k <= count; k++) {
      if (*f[4] && command(f[4], 0, "", NULL, &first, &prompt) < 0) ok = 0;
      else if (command(f[5], want, f[6], f[7], &first, &prompt) < 0) ok = 0;
      else if (*f[0] == 't')
        printf("%s\t%s\t%d\t%lld\t%lld\t%d\n", variant, f[1], k, first, prompt,
               want);
    }
  }
  fclose(plan);
  stop_shell(ok);
  if (fflush(stdout) != 0 || ferror(stdout)) return 2;
  return ok ? 0 : 1;
}
