#!/usr/bin/env python3
"""Types lines into an interactive Zsh in a pseudo-terminal, as a person would, and prints
what the terminal showed.

usage: pty-session.py HOME ZSHRC_LINE LINE...

HOME is an empty directory: the home of the shell, and the place of its runtime. It stays
when this ends, and so does a runtime that is still there, so that the caller can look. Its
.zshrc holds ZSHRC_LINE. Every character of a LINE is sent as a key press, so "§" is the key
that the plugin binds. Enter follows each LINE. The last one has to end the shell.

The status is 0 only if the first prompt came, the next prompt came after every LINE but the
last, and the shell then ended with status 0. Otherwise it is 1, and a line on stderr says
what was missing. PTY_SESSION_TIMEOUT replaces the limits of each step, in seconds.
"""
import os, pty, select, signal, sys, time

home, rc, lines = sys.argv[1], sys.argv[2], sys.argv[3:]
given = os.environ.get("PTY_SESSION_TIMEOUT")
START, LINE, END = [int(given or seconds) for seconds in (30, 60, 10)]


class Failed(Exception):
    pass


class Ended(Exception):
    """The terminal is closed: the shell has ended."""


def prompt(number):
    # Each prompt has its number, because Zsh can draw one again before the command runs.
    return b"expipe-test-%d> " % number


with open(os.path.join(home, ".zshrc"), "w") as f:
    f.write("unsetopt PROMPT_SP\n" + rc + "\n"
            "_pty_session_prompt() { PS1=\"expipe-test-$(( ++_pty_session_n ))> \" }\n"
            "precmd_functions+=(_pty_session_prompt)\n")
locale = "en_US.UTF-8" if sys.platform == "darwin" else "C.UTF-8"
env = dict(os.environ, HOME=home, ZDOTDIR=home, XDG_RUNTIME_DIR=home, TERM="xterm",
           LC_ALL=locale, LANG=locale,
           # Ubuntu's startup file of Zsh runs compinit, unless this is set. That asks a
           # question if others may write to a directory in which Zsh looks for functions,
           # and would take the first key as the answer.
           skip_global_compinit="1")

# A signal from outside must not leave the shell behind either.
for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(number, lambda n, _: sys.exit(128 + n))

pid, fd = pty.fork()
if pid == 0:
    try:
        os.execvpe("zsh", ["zsh", "-i"], env)
    finally:
        os._exit(127)

out = b""
status = None  # of the shell, once it has ended


def read(seconds, until=None):
    """Collects output for `seconds`, or until `until` appears in the new output. Says
    whether it did."""
    global out
    end, start = time.monotonic() + seconds, len(out)
    while time.monotonic() < end:
        ready, _, _ = select.select([fd], [], [], 0.1)
        if ready:
            try:
                data = os.read(fd, 65536)
            except OSError:
                data = b""
            if not data:
                raise Ended
            out += data
        if until and until in out[start:]:
            return True
    return False


def write(data):
    try:
        os.write(fd, data)
    except OSError:
        raise Ended from None


def has_ended(seconds):
    """Waits until the shell has ended, and collects its status."""
    global status
    end = time.monotonic() + seconds
    while status is None:
        found, value = os.waitpid(pid, os.WNOHANG)
        if found:
            status = os.waitstatus_to_exitcode(value)
        elif time.monotonic() > end:
            return False
        else:
            time.sleep(0.05)
    return True


def session():
    try:
        if not read(START, prompt(1)):
            raise Failed(f"no first prompt within {START} seconds")
    except Ended:
        raise Failed("the shell ended before its first prompt") from None
    for number, line in enumerate(lines, 1):
        last = number == len(lines)
        try:
            for ch in line:
                write(ch.encode())
                time.sleep(0.02)
            read(0.5)
            write(b"\r")
            if last:
                # A terminal that somebody else still has open says nothing about the shell.
                end = time.monotonic() + END
                while not has_ended(0):
                    if time.monotonic() > end:
                        raise Failed(f"the shell did not end within {END} seconds")
                    read(0.1)
                read(1)
            elif not read(LINE, prompt(number + 1)):
                raise Failed(f"no prompt within {LINE} seconds after line {number}: {line}")
        except Ended:
            if not last:
                raise Failed(f"the shell ended after line {number}: {line}") from None
    if not has_ended(END):
        raise Failed(f"the shell did not end within {END} seconds")
    if status < 0:
        raise Failed(f"the shell was ended by signal {-status}")
    if status > 0:
        raise Failed(f"the shell ended with status {status}")


failure = None
try:
    session()
except Failed as error:
    failure = error
finally:
    # Like a terminal window that is closed. An interactive Zsh ignores SIGTERM.
    os.close(fd)
    if not has_ended(3):
        os.kill(pid, signal.SIGKILL)
        has_ended(3)
    sys.stdout.write(out.decode("utf-8", "replace").replace("\r", ""))
    sys.stdout.flush()
if failure:
    sys.exit(f"pty-session: {failure}")
