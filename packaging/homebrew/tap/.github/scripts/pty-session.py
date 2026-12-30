#!/usr/bin/env python3
"""Types lines into an interactive Zsh in a pseudo-terminal, as a person would, and prints
what the terminal showed.

usage: pty-session.py ZSHRC_LINE LINE...

The shell gets a temporary home whose .zshrc holds ZSHRC_LINE. Every character of a LINE is
sent as a key press, so "§" is the key that the plugin binds. Enter follows each LINE.
"""
import os, pty, select, shutil, sys, tempfile, time

rc, lines = sys.argv[1], sys.argv[2:]
PROMPT = b"expipe-test> "  # a prompt that no output contains, to see when a line is done
home = tempfile.mkdtemp()
with open(os.path.join(home, ".zshrc"), "w") as f:
    f.write("PS1='" + PROMPT.decode() + "'\nunsetopt PROMPT_SP\n" + rc + "\n")
locale = "en_US.UTF-8" if sys.platform == "darwin" else "C.UTF-8"
env = dict(os.environ, HOME=home, ZDOTDIR=home, XDG_RUNTIME_DIR=home, TERM="xterm",
           LC_ALL=locale, LANG=locale)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe("zsh", ["zsh", "-i"], env)

out = b""

def read(seconds, until=None):
    """Collects output for at most `seconds`, or until `until` appears in the new output."""
    global out
    end, start = time.time() + seconds, len(out)
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.1)
        if ready:
            try:
                data = os.read(fd, 65536)
            except OSError:
                return
            if not data:
                return
            out += data
        if until and until in out[start:]:
            return

read(30, PROMPT)
for line in lines:
    for ch in line:
        os.write(fd, ch.encode())
        time.sleep(0.02)
    read(0.5)
    os.write(fd, b"\r")
    read(5 if line == "exit" else 60, PROMPT)
time.sleep(0.5)
read(1)
try:
    os.kill(pid, 15)
except ProcessLookupError:
    pass
shutil.rmtree(home, ignore_errors=True)
sys.stdout.write(out.decode("utf-8", "replace").replace("\r", ""))
