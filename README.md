# 🕒 timeout.sh - Lightweight POSIX Shell Timeout Command

[![Shellcheck](https://github.com/tclahr/timeout.sh/actions/workflows/shellcheck.yaml/badge.svg)](https://github.com/tclahr/timeout.sh/actions/workflows/shellcheck.yaml)
[![Tests](https://github.com/tclahr/timeout.sh/actions/workflows/tests.yaml/badge.svg)](https://github.com/tclahr/timeout.sh/actions/workflows/tests.yaml)
[![GitHub License](https://img.shields.io/github/license/tclahr/timeout.sh?color=blue)](https://github.com/tclahr/timeout.sh/blob/main/LICENSE)

A fast and portable `timeout` command written in POSIX-compliant shell script. Perfect for systems where GNU `timeout` isn't available or when a minimal dependency solution is preferred.

## 🧭 Overview

The `timeout.sh` script allows you to run any command with a time limit. If the command exceeds the specified duration, it is terminated with a configurable signal (default: `SIGTERM`). It is a drop-in replacement for GNU `timeout`, fully implemented in shell script, making it ideal for minimal or embedded environments.

Whether you're scripting automated jobs, running system diagnostics, or managing CI/CD pipelines, `timeout` provides a simple yet powerful way to manage long-running commands.

## ✨ Features

- ✅ Fully written in POSIX shell (only standard Unix utilities needed)
- ⏳ Accepts durations in seconds, minutes, hours, or days (`10`, `5m`, `2h`, `1d`)
- 🛑 Custom signal support: `--signal=SIGKILL`, `--signal=SIGTERM`, etc.
- 💣 Optional hard-kill after grace period via `--kill-after`
- 🌳 Signals the command and all its child processes (or only the command, with `--foreground`)
- 📨 Signals received by `timeout.sh` (`HUP`, `INT`, `QUIT`, `TERM`, `ALRM`) are sent to the command
- 📦 Minimal and portable — great for Docker, initramfs, or restricted environments

## 🚀 Usage

```sh
timeout.sh [OPTIONS] DURATION COMMAND [ARGS]...
```

### Options

- `-s, --signal=SIGNAL` — Signal to send on timeout (default: `TERM`); a name like `HUP`, `SIGHUP` or `hup`, or a number
- `-k, --kill-after=DURATION` — Send `KILL` after this delay if command is still running
- `-p, --preserve-status` — Exit with the same status as the command, even when it times out
- `-f, --foreground` — Send signals only to the command, not to its child processes
- `-v, --verbose` — Print to stderr any signal sent upon timeout
- `-h, --help` — Show help message
- `--version` — Show version

### Duration Formats

- `s` (seconds), `m` (minutes), `h` (hours), `d` (days)
- Default unit is seconds
- A duration of `0` disables the associated timeout

### Exit Codes

- `124` — Command timed out (and `--preserve-status` not given)
- `125` — Invalid usage or internal error
- `126` — Command found but cannot be executed
- `127` — Command not found
- `137` — Command was sent the `KILL` signal (128+9)
- Otherwise — Exit code of the command itself

### Examples

```sh
timeout.sh 10 sleep 5             # Success - finishes before timeout
timeout.sh 5 sleep 10             # Timeout - sleep killed after 5s
timeout.sh -s KILL 10 my_script   # Uses SIGKILL instead of SIGTERM
timeout.sh -k 2 10 long_task.sh   # Grace period before SIGKILL
```

## ⚙️ Requirements

- POSIX-compliant shell (e.g., `/bin/sh`)
- Basic Unix utilities: `expr`, `kill`, `ps`, `sed`, `sleep`, `tr`

## ⚠️ Limitations

- Child processes are found with `ps -A -o pid= -o ppid=`, `ps -P` (ESXi) or `/proc/*/stat` (Linux with BusyBox). Where none works, only the command itself is signaled.
- Signals received by `timeout.sh` are sent to the command only by shells whose `wait` is interrupted by a trapped signal. It is not in `ksh88` (AIX `/bin/sh`), FreeBSD 7 and NetScaler `/bin/sh`, NetBSD 6 `/bin/sh` and older BusyBox `ash` (1.21, OpenWrt 17): there the signal is handled only after the command exits.
- NetBSD 6 `/bin/sh` returns 0 from `wait` for any exit status, so the exit status of the command is lost: run `timeout.sh` with `/bin/ksh` there (whose only issue is that a signal received by `timeout.sh` makes it return 0).
- Shells start background commands with `INT` and `QUIT` ignored. `timeout.sh` restores them when `-s INT` or `-s QUIT` is given, or when stdin is a terminal (so that `Ctrl-C` is sent to the command), but many shells do not allow it (`dash`, BusyBox `ash`, `bash` as `sh`, Solaris and BSD `sh`), and then the command ignores those signals.

## 🧪 Tests

```sh
tests/run.sh dash bash zsh   # run the test suite with each shell given
```

## 🤝 Contributing

Contributions are welcome! To propose enhancements or fixes:

1. Fork the repository
2. Create a feature branch
3. Submit a pull request with a clear description

If you encounter bugs or have feature suggestions, please open an [issue](https://github.com/tclahr/timeout.sh/issues).

## 📜 License

This project is licensed under the **Apache 2.0 License** — see the [`LICENSE`](LICENSE) file for details.
