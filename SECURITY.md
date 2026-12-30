# Security policy

## Reporting a vulnerability

Please do not open a public issue. Use **Report a vulnerability** on the
[Security tab](https://github.com/patsch1/expipe/security) of the repository, which
sends a private report to the maintainer. Describe what an attacker controls, what
happens, and how to reproduce it with synthetic data. Include the output of
`expipe --version` and the operating system.

If you do not see that button, open an issue that only asks for a private contact, without
any details.

One person maintains expipe in private time, so reports are handled on a best-effort basis.

## Supported versions

Only the latest release gets fixes.

## What is a vulnerability here

expipe evaluates code that you type, with your privileges and without a sandbox. An
expression that deletes files or opens a connection does what it was told; that is
not a vulnerability. These promises are, if they can be broken:

- **Standard input is data.** It is never evaluated and never becomes part of code,
  a command line or the history.
- **No unintended execution.** The plugin does not run or change a line other than
  as documented. No code is loaded implicitly from the current directory.
- **The resident runtime is private.** Its socket is in a directory that only your user
  can enter, and it does not listen on a network. Another user must not be able to
  connect to it, replace it or read input through it. There is no such barrier between
  your own programs: any of them could connect, and can run code as you anyway. Each
  interactive shell has its own runtime, and `expipe` uses it only for calls that this
  shell itself started. That is a rule of the client; the runtime does not check who
  connects.
- **No traces of input.** expipe itself writes no input to disk, and its messages
  quote at most short parts of a value, on standard error.

Not in scope: programs that already run as your user, vulnerabilities in Elixir,
Erlang/OTP or Zsh (please report them there), and the documented
[known limitations](docs/TROUBLESHOOTING.md#known-limitations). The design is
described under [trust](docs/PROTOCOL.md#trust) and
[trust boundary](docs/USAGE.md#trust-boundary).

## How far to trust the code

AI coding agents wrote expipe, and AI systems reviewed it. There was no security audit by a
person, and no person has read all of the code. [How expipe was built](docs/AI_DEVELOPMENT.md)
describes the process and its limits.
