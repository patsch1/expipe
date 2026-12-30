#!/usr/bin/env python3
"""Record the demonstration at the top of the README as an asciicast v2 file.

    make demo                             record and render (see CONTRIBUTING.md)
    python3 docs/demo/record.py OUT.cast  record only; run `make build` first

Types the keys below into a real interactive Zsh in a pseudo-terminal, with the
plugin loaded from a temporary install, and writes what the terminal received.
Nothing is simulated: every result comes from the command on the screen, and the
time between Enter and a result is the time it took. Only the typing speed and
the reading pauses are chosen here.

The bottom row is not the shell's. This script writes there which special key it
presses, because a key press leaves no visible trace of its own.

Standard library only. The home, the runtime directory and the install prefix are
temporary and are removed at the end.
"""

import fcntl
import json
import os
import pty
import random
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
COLS, ROWS = 92, 17
SHELL_ROWS = ROWS - 2  # the last two rows: an empty one and the key display
TIMEOUT = 30

GROUPS = '%{"down" => ["db", "search"], "up" => ["web", "cache", "auth"]}'


def script(s):
    """The session: what is typed, and what must appear."""
    s.pause(0.8)
    s.type("cat services.json")
    s.key("Enter", "\r")
    s.expect('"auth"')
    s.pause(2.0)

    s.type("cat services.json")
    s.pause(0.6)
    s.key("§", "§", hold=1.1)
    s.expect("|> ")
    s.type('json() |> Enum.group_by(& &1["status"], & &1["name"])')
    s.pause(0.7)
    s.key("Enter", "\r")
    s.expect(GROUPS)
    s.pause(2.4)

    s.key("↑", "\x1b[A", hold=1.0)
    s.type(' |> Map.get("down") |> Enum.join(", ")')
    s.pause(0.6)
    s.key("Enter", "\r")
    s.expect("\ndb, search\r")
    s.pause(0.5)


class Session:
    def __init__(self, tmp, run):
        self.events = []
        self.seen = 0  # start of the output that expect() has not matched yet
        self.text = ""
        self.partial = b""
        self.random = random.Random(1)
        elixir, erl = shutil.which("elixir"), shutil.which("erl")
        if not elixir or not erl:
            sys.exit("demo: elixir and erl must be on PATH")
        home = os.path.join(tmp, "home")
        work = os.path.join(tmp, "demo")
        os.mkdir(home)
        os.mkdir(work)
        shutil.copy(os.path.join(HERE, "services.json"), work)
        prefix = os.path.join(tmp, "prefix")
        subprocess.run(
            ["make", "-s", "-C", REPO, "install", "PREFIX=" + prefix],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        with open(os.path.join(home, ".zshrc"), "w") as f:
            f.write("PS1='%F{green}$%f '\n")
            f.write(f"source '{prefix}/share/expipe/expipe.plugin.zsh'\n")
        dirs = [prefix + "/bin", os.path.dirname(elixir), os.path.dirname(erl)]
        env = {
            "HOME": home,
            "PATH": ":".join(dirs + ["/usr/bin", "/bin"]),
            "XDG_RUNTIME_DIR": run,
            "TERM": "xterm-256color",
            "LC_ALL": utf8_locale(),
        }
        zsh = shutil.which("zsh")
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(work)
            size = struct.pack("HHHH", SHELL_ROWS, COLS, 0, 0)
            fcntl.ioctl(0, termios.TIOCSWINSZ, size)
            # -d: no system-wide startup files, only the .zshrc above.
            os.execve(zsh, ["zsh", "-d", "-i"], env)
        self.start = time.monotonic()
        # Keep the shell's scrolling out of the two rows below it.
        self.emit(f"\x1b[1;{SHELL_ROWS}r\x1b[H")
        self.expect("$")
        self.start = time.monotonic()
        self.events = [[0.0, "o", "".join(e[2] for e in self.events)]]

    def emit(self, text):
        self.events.append([round(time.monotonic() - self.start, 3), "o", text])

    def read(self, timeout):
        """Record what the terminal receives within the next `timeout` seconds."""
        if not select.select([self.fd], [], [], timeout)[0]:
            return
        try:
            data = self.partial + os.read(self.fd, 65536)
        except OSError:
            sys.exit("demo: the shell ended early")
        # A read can end inside a multibyte character.
        cut = len(data)
        while cut and len(data) - cut < 3 and data[cut - 1] & 0xC0 == 0x80:
            cut -= 1
        if cut and data[cut - 1] >= 0xC0:
            cut -= 1
        try:
            text, self.partial = data.decode(), b""
        except UnicodeDecodeError:
            text, self.partial = data[:cut].decode(), data[cut:]
        self.text += text
        if text:
            self.emit(text)

    def pause(self, seconds):
        end = time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            self.read(left)

    def expect(self, wanted):
        end = time.monotonic() + TIMEOUT
        while (at := self.text.find(wanted, self.seen)) < 0:
            if time.monotonic() > end:
                sys.exit(f"demo: {wanted!r} did not appear in {self.text!r}")
            self.read(0.1)
        self.seen = at + len(wanted)

    def type(self, text):
        for char in text:
            os.write(self.fd, char.encode())
            self.pause(self.random.uniform(0.035, 0.075))

    def key(self, name, data, hold=0.45):
        """Press a special key and show its name in the bottom row for a while."""
        self.show(f"\x1b[1;7m {name} \x1b[0m")
        self.pause(0.25)
        os.write(self.fd, data.encode())
        self.pause(hold)
        self.show("")

    def show(self, text):
        # Save the cursor, write the row, restore the cursor.
        self.emit(f"\x1b7\x1b[{ROWS};2H\x1b[2K{text}\x1b8")

    def close(self, run):
        """End the shell as a user would, and wait for its VM to stop."""
        os.write(self.fd, b"\x04")
        end = time.monotonic() + TIMEOUT
        while time.monotonic() < end:
            try:
                if select.select([self.fd], [], [], 0.1)[0]:
                    if not os.read(self.fd, 65536):
                        break
            except OSError:
                break
        else:
            os.kill(self.pid, signal.SIGHUP)
        os.waitpid(self.pid, 0)
        while time.monotonic() < end:
            if not any(files for _, _, files in os.walk(run)):
                return
            time.sleep(0.1)
        sys.exit(f"demo: the resident runtime did not stop, see {run}")


def utf8_locale():
    for name in ("C.UTF-8", "en_US.UTF-8"):
        result = subprocess.run(
            ["locale", "charmap"],
            env={"LC_ALL": name, "PATH": "/usr/bin:/bin"},
            capture_output=True,
            text=True,
        )
        if result.stdout.strip().upper().replace("-", "") == "UTF8":
            return name
    sys.exit("demo: no UTF-8 locale found")


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: record.py OUT.cast")
    tmp = tempfile.mkdtemp(prefix="expipe-demo.")
    # Of its own, because the address of a socket is limited to about 100 bytes.
    run = tempfile.mkdtemp(prefix="xd.", dir="/tmp")
    session = None
    try:
        session = Session(tmp, run)
        script(session)
        events = session.events
        # A recording must not show where, or by whom, it was made.
        for private in (tmp, run, os.path.expanduser("~"), os.uname().nodename):
            if private in "".join(e[2] for e in events):
                sys.exit(f"demo: the recording contains {private!r}")
    finally:
        if session:
            session.close(run)
        shutil.rmtree(tmp)
        shutil.rmtree(run)
    header = {"version": 2, "width": COLS, "height": ROWS, "title": "expipe"}
    with open(sys.argv[1], "w") as f:
        for item in [header] + events:
            f.write(json.dumps(item, ensure_ascii=False) + "\n")
    print(f"{sys.argv[1]}: {len(events)} events, {events[-1][0]:.1f} s")


if __name__ == "__main__":
    main()
