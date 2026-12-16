#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# shellcheck disable=SC2003,SC2006

_usage() {
  printf "timeout.sh version 1.1.0

Usage: timeout.sh [OPTIONS] DURATION COMMAND [ARGS]...

Start COMMAND, and kill it if still running after DURATION.

OPTIONS:
  -f, --foreground       Send signals only to COMMAND, not to its children
  -k, --kill-after=DUR   Send KILL if COMMAND is still running DUR after
                         the initial signal was sent
  -p, --preserve-status  Exit with the same status as COMMAND, even when
                         the command times out
  -s, --signal=SIGNAL    Signal to send on timeout (default: TERM);
                         SIGNAL may be a name like 'HUP' or a number
  -v, --verbose          Print to stderr any signal sent upon timeout
  -h, --help             Display this help and exit
      --version          Display version information and exit

DURATION is an integer number with an optional suffix:
's' for seconds (the default), 'm' for minutes, 'h' for hours or 'd' for days.
A duration of 0 disables the associated timeout.

Upon timeout, send the TERM signal to COMMAND and to all its child processes,
if no other SIGNAL specified. The TERM signal kills any process that does not
block or catch that signal. It may be necessary to use the KILL signal, since
this signal can't be caught, in which case the exit status is 128+9 rather
than 124.

HUP, INT, QUIT, TERM and ALRM signals received by timeout.sh are sent to
COMMAND as well.

Exit codes:
  124  if COMMAND times out, and --preserve-status is not specified
  125  if the timeout command itself fails
  126  if COMMAND is found but cannot be invoked
  127  if COMMAND cannot be found
  137  if COMMAND (or timeout.sh itself) is sent the KILL signal (128+9)
  -    the exit status of COMMAND otherwise

Examples:
  timeout.sh 10 sleep 5           # Success - sleep finishes in 5s
  timeout.sh 5 sleep 10           # Timeout - sleep terminated with SIGTERM in 5s
  timeout.sh 60 long_command      # 60 seconds timeout with SIGTERM
  timeout.sh -s KILL 10 cmd       # Use SIGKILL instead of SIGTERM
  timeout.sh -k 2 10 sleep 30     # SIGTERM after 10s, SIGKILL after 2s more
"
}

_error() {
  printf "timeout.sh: %s\nTry 'timeout.sh --help' for more information.\n" "${1}" >&2
  exit ${__EXIT_INVALID_ARGS}
}

_parse_duration() {
  __pd_duration="${1}"

  if [ -z "${__pd_duration}" ]; then
    return 1
  fi

  __pd_number=`printf "%s\n" "${__pd_duration}" | sed -e 's|[smhd]$||'`

  case "${__pd_number}" in
    ''|*[!0-9]*) return 1 ;;
  esac

  # convert to seconds
  # (expr exits 1 when the result is 0, so its status is not returned)
  case "${__pd_duration}" in
    *"s"|*[0-9]) expr "${__pd_number}" \* 1 ;;
    *"m") expr "${__pd_number}" \* 60 ;;
    *"h") expr "${__pd_number}" \* 3600 ;;
    *"d") expr "${__pd_number}" \* 86400 ;;
    *) return 1 ;;
  esac
  return 0
}

_is_valid_signal() {
  __vs_signal="${1}"

  case "${__vs_signal}" in
    "HUP"|"INT"|"QUIT"|"ILL"|"TRAP"|"ABRT"|"IOT"|"EMT"|"BUS"|"FPE"|"KILL"|\
    "USR1"|"SEGV"|"USR2"|"SYS"|"PIPE"|"ALRM"|"TERM"|"STKFLT"|"CHLD"|"CLD"|\
    "CONT"|"STOP"|"TSTP"|"TTIN"|"TTOU"|"URG"|"XCPU"|"XFSZ"|"VTALRM"|"PROF"|\
    "WINCH"|"IO"|"POLL"|"PWR"|"INFO"|"LOST")
      return 0
      ;;
    [1-9]|[1-5][0-9]|6[0-4])
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# set __to_kill_signal from a signal name (any case, with or without SIG
# prefix) or number
_set_signal() {
  __ss_signal=`printf "%s\n" "${1}" \
    | sed -e 'y|abcdefghijklmnopqrstuvwxyz|ABCDEFGHIJKLMNOPQRSTUVWXYZ|' \
          -e 's|^SIG||'`

  if _is_valid_signal "${__ss_signal}"; then
    __to_kill_signal="${__ss_signal}"
  else
    _error "invalid signal '${1}'"
  fi
}

# set __to_kill_after from a duration
_set_kill_after() {
  if __to_kill_after=`_parse_duration "${1}"`; then
    true
  else
    _error "invalid time interval '${1}'"
  fi
}

# print 'PID PPID' for every process, or nothing if no method works
# (output lines are validated, as some ps ignore unknown options)
_ps_list() {
  # POSIX; on the BSDs 'ps -e' shows the environment, so use -A
  __pl_list=`ps -A -o pid= -o ppid= 2>/dev/null \
    | sed -n -e 's|^ *\([0-9][0-9]*\)  *\([0-9][0-9]*\) *$|\1 \2|p'`

  # ESXi: WID CID WorldName PCID
  if [ -z "${__pl_list}" ]; then
    __pl_list=`ps -P 2>/dev/null \
      | sed -n -e 's|^ *[0-9][0-9]*  *\([0-9][0-9]*\)  *[^ ][^ ]*  *\([0-9][0-9]*\) *$|\1 \2|p'`
  fi

  # Linux without a full ps (BusyBox): 'PID (COMM) STATE PPID ...'
  if [ -z "${__pl_list}" ] && [ -r /proc/1/stat ]; then
    __pl_list=`cat /proc/[0-9]*/stat 2>/dev/null \
      | sed -n -e 's|^\([0-9][0-9]*\) .*) [A-Za-z] \([0-9][0-9]*\) .*|\1 \2|p'`
  fi

  if [ -n "${__pl_list}" ]; then
    printf "%s\n" "${__pl_list}"
  fi
}

# _descendants all|deepest PID...
# all: print the given PIDs followed by all their descendants
# deepest: print only the deepest generation of descendants
# (only the given PIDs if processes cannot be listed)
_descendants() {
  __de_mode="${1}"
  shift
  __de_all="${*}"
  __de_new="${*}"
  __de_last="${*}"
  __de_ps=`_ps_list`

  # each pass finds the children of the previous pass with a single sed
  # script ('s/^\(CHILD\) PARENT$/\1/p' per parent), as BusyBox 1.38 ash
  # hangs on a 'while read' loop in a command substitution run by a trap
  while [ -n "${__de_ps}" ] && [ -n "${__de_new}" ]; do
    __de_script=""
    for __de_pid in ${__de_new}; do
      __de_script="${__de_script}s/^\([0-9][0-9]*\) ${__de_pid}\$/\1/p
"
    done
    __de_new=`printf "%s\n" "${__de_ps}" | sed -n -e "${__de_script}"`
    if [ -n "${__de_new}" ]; then
      __de_all="${__de_all} ${__de_new}"
      __de_last="${__de_new}"
    fi
  done

  if [ "${__de_mode}" = deepest ]; then
    # shellcheck disable=SC2086
    echo ${__de_last}
  else
    # shellcheck disable=SC2086
    echo ${__de_all}
  fi
}

# send a signal to the command and, unless --foreground, to its descendants
_signal_command() {
  __sc_signal="${1}"

  if [ "${__to_foreground}" = true ]; then
    kill -"${__sc_signal}" "${__rt_command_pid}" 2>/dev/null
  else
    for __sc_pid in `_descendants all "${__rt_command_pid}"`; do
      kill -"${__sc_signal}" "${__sc_pid}" 2>/dev/null
    done
  fi
}

# send a signal received by timeout.sh to the command
_forward_signal() {
  __rt_forwarded=true
  if kill -0 "${__rt_command_pid}" 2>/dev/null; then
    _signal_command "${1}"
  fi
}

# send a signal to the command upon timeout (run by the timer, whose
# stderr is fd 8)
_timeout_signal() {
  if [ "${__to_verbose}" = true ]; then
    printf "timeout.sh: sending signal %s to command '%s'\n" \
      "${1}" "${__rt_command_name}" >&8
  fi
  _signal_command "${1}"
}

# print an error about a command that cannot be run
_run_error() {
  printf "timeout.sh: failed to run command '%s': %s\n" "${1}" "${2}" >&2
}

# check that COMMAND can be run, as execvp(3) would find it: return 127 if
# it is not found, 126 if it is found but cannot be executed
# (shell builtins and functions are not commands, as for GNU timeout)
# checking beforehand also avoids shells (BusyBox ash, old dash, FreeBSD 7,
# NetBSD 6) that exit with 2 when 'exec' fails
_check_command() {
  __cc_command="${1}"

  case "${__cc_command}" in
    */*)
      if [ -f "${__cc_command}" ] && [ -x "${__cc_command}" ]; then
        return 0
      elif [ -f "${__cc_command}" ] || [ -d "${__cc_command}" ]; then
        _run_error "${__cc_command}" "Permission denied"
        return 126
      fi
      _run_error "${__cc_command}" "No such file or directory"
      return 127
      ;;
  esac

  # an empty PATH entry means the current directory
  __cc_path="${PATH:-}"
  case "${__cc_path}" in
    :*|*::*|*:)
      __cc_path=`printf "%s\n" "${__cc_path}" \
        | sed -e 's|^:|.:|' -e 's|::|:.:|g' -e 's|::|:.:|g' -e 's|:$|:.|'`
      ;;
  esac

  __cc_status=127
  __cc_ifs="${IFS}"
  IFS=":"
  set -f
  for __cc_dir in ${__cc_path}; do
    if [ -f "${__cc_dir}/${__cc_command}" ]; then
      if [ -x "${__cc_dir}/${__cc_command}" ]; then
        __cc_status=0
        break
      fi
      __cc_status=126
    fi
  done
  set +f
  IFS="${__cc_ifs}"

  case "${__cc_status}" in
    126) _run_error "${__cc_command}" "Permission denied" ;;
    127) _run_error "${__cc_command}" "No such file or directory" ;;
  esac
  return ${__cc_status}
}

_run_command_timeout() {
  __rt_timeout_duration="${1}"
  __rt_kill_signal="${2}"
  __rt_kill_after="${3}"
  shift 3
  __rt_command_name="${1}"

  # the timer notifies this shell with USR1 right before signaling the
  # command, so a timeout can be told apart from the command dying by itself
  __rt_timed_out=false
  trap '__rt_timed_out=true' USR1

  # start command in background
  # a non-interactive shell connects the stdin of background commands to
  # /dev/null, so hand the original stdin (if open) to the command explicitly
  # background commands also start with INT and QUIT ignored: restore them in
  # a subshell (some shells, such as dash, do not allow it) when they matter:
  # with '-s INT' or '-s QUIT', or when stdin is a terminal, so that a Ctrl-C
  # sent to the command works; not always, as FreeBSD 7 sh runs the command
  # of '( exec cmd ) &' as a child of the subshell, whose PID $! would be
  __rt_restore_int=false
  case "${__rt_kill_signal}" in
    INT|QUIT|2|3) __rt_restore_int=true ;;
    *) if [ -t 0 ]; then __rt_restore_int=true; fi ;;
  esac

  __rt_stdin_open=false
  if (: 9<&0) 2>&-; then
    __rt_stdin_open=true
    exec 9<&0
  fi

  if [ "${__rt_restore_int}" = true ] && [ "${__rt_stdin_open}" = true ]; then
    (
      trap - INT QUIT
      exec "$@"
    ) <&9 9<&- &
  elif [ "${__rt_restore_int}" = true ]; then
    (
      trap - INT QUIT
      exec "$@"
    ) &
  elif [ "${__rt_stdin_open}" = true ]; then
    "$@" <&9 9<&- &
  else
    "$@" &
  fi
  __rt_command_pid=$!

  if [ "${__rt_stdin_open}" = true ]; then
    exec 9<&-
  fi

  # from now on, signals received by timeout.sh are sent to the command
  __rt_forwarded=false
  trap '_forward_signal HUP' HUP
  trap '_forward_signal INT' INT
  trap '_forward_signal QUIT' QUIT
  trap '_forward_signal TERM' TERM
  trap '_forward_signal ALRM' ALRM

  # start timer in background (a duration of 0 disables the timeout)
  # sleep runs as a background child of the timer, so that the timer can be
  # stopped (see below) without leaving its sleep orphaned
  # the timer is stopped with USR2, which this shell does not trap: a USR2
  # that arrives before the timer sets its own trap kills it by default
  # (a signal this shell traps, such as TERM, could be lost in that window)
  # the timer runs with its output discarded, as shells print messages such
  # as 'User defined signal 2' when its sleep is killed; fd 8 is stderr
  # the trap uses $! (not a variable set after '&'), as USR2 may arrive
  # between the start of sleep and the assignment; until then $! is the
  # PID of the command, inherited from this shell, which is not killed
  __rt_timer_pid=""
  if [ "${__rt_timeout_duration}" -gt 0 ]; then
    (
      trap 'if [ "${!:-}" != "${__rt_command_pid}" ]; then kill "${!}" 2>/dev/null; fi; exit 0' USR2

      sleep "${__rt_timeout_duration}" >/dev/null 2>&1 &
      wait "${!}"

      # check if process still exists
      if kill -0 "${__rt_command_pid}" 2>/dev/null; then
        kill -USR1 $$ 2>/dev/null
        # send the specified signal (TERM by default)
        _timeout_signal "${__rt_kill_signal}"
        # if kill_after was specified, wait and send KILL signal
        if [ -n "${__rt_kill_after}" ] && [ "${__rt_kill_after}" -gt 0 ]; then
          sleep "${__rt_kill_after}" >/dev/null 2>&1 &
          wait "${!}"
          if kill -0 "${__rt_command_pid}" 2>/dev/null; then
            _timeout_signal KILL
          fi
        fi
      fi
    ) 8>&2 >/dev/null 2>&1 &
    __rt_timer_pid=$!
  fi

  # wait returns early (status > 128) when a trapped signal such as USR1
  # arrives, so keep waiting while the command is still alive
  # (output is discarded so that shells do not print messages such as
  # 'Terminated' or 'Killed' when the command dies by a signal: most print
  # them to stderr, FreeBSD 7 and NetScaler sh to stdout)
  wait "${__rt_command_pid}" >/dev/null 2>&1
  __rt_command_exit_code=$?
  while kill -0 "${__rt_command_pid}" 2>/dev/null; do
    wait "${__rt_command_pid}" >/dev/null 2>&1
    __rt_command_exit_code=$?
  done

  # after a signal was sent to the command from a trap, the wait above may
  # have returned without its status (ksh93 returns 1, Solaris 11 sh 0),
  # which a new wait gets; 127 means the status was already collected
  if [ "${__rt_forwarded}" = true ]; then
    wait "${__rt_command_pid}" >/dev/null 2>&1
    __rt_wait_status=$?
    if [ "${__rt_wait_status}" -ne 127 ]; then
      __rt_command_exit_code="${__rt_wait_status}"
    fi
  fi

  # ksh93 reports a death by signal N as 256+N
  if [ "${__rt_command_exit_code}" -gt 255 ]; then
    __rt_command_exit_code=`expr "${__rt_command_exit_code}" - 128`
  fi

  # stop timer if still running, by sending USR2 to the deepest processes
  # of the timer (its sleep): the timer then finds that the command is gone
  # and exits by itself; if processes cannot be listed, USR2 goes to the
  # timer, whose trap kills its sleep
  # (the trap is not enough alone: some shells do not run it until the wait
  # for sleep ends (NetScaler sh) or never (FreeBSD 7 sh); and a timer
  # killed by a signal makes some shells print a message on stdout)
  # waiting for it also guarantees a pending USR1 trap has already run
  if [ -n "${__rt_timer_pid}" ]; then
    for __rt_pid in `_descendants deepest "${__rt_timer_pid}"`; do
      kill -USR2 "${__rt_pid}" 2>/dev/null
    done
    wait "${__rt_timer_pid}" >/dev/null 2>&1
  fi

  if [ "${__rt_timed_out}" = true ] \
    && [ "${__to_preserve_status}" = false ] \
    && [ "${__rt_command_exit_code}" -ne 137 ]; then
    return ${__EXIT_TIMEOUT}
  fi

  return "${__rt_command_exit_code}"
}

# zsh splits unquoted expansions (as for PATH above) only when emulating sh
if [ -n "${ZSH_VERSION:-}" ]; then
  emulate sh
fi

# do not allow using undefined variables
set -u

# exit codes
__EXIT_SUCCESS=0
__EXIT_TIMEOUT=124
__EXIT_INVALID_ARGS=125

# signal handling until the command is started
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 131' QUIT
trap 'exit 143' TERM
trap 'exit 142' ALRM

__to_kill_signal="TERM"
__to_kill_after=""
__to_foreground=false
__to_preserve_status=false
__to_verbose=false

while [ $# -gt 0 ]; do
  case "${1}" in
    "-h"|"--help")
      _usage
      exit ${__EXIT_SUCCESS}
      ;;
    "--version")
      printf "timeout.sh version 1.1.0\n"
      exit ${__EXIT_SUCCESS}
      ;;
    "-f"|"--foreground")
      __to_foreground=true
      shift
      ;;
    "-p"|"--preserve-status")
      __to_preserve_status=true
      shift
      ;;
    "-v"|"--verbose")
      __to_verbose=true
      shift
      ;;
    "-s"|"--signal")
      if [ $# -lt 2 ]; then
        _error "option '${1}' requires an argument"
      fi
      _set_signal "${2}"
      shift 2
      ;;
    "--signal="*)
      _set_signal "`printf "%s\n" "${1}" | sed -e 's|^--signal=||'`"
      shift
      ;;
    "-s"*)
      _set_signal "`printf "%s\n" "${1}" | sed -e 's|^-s||'`"
      shift
      ;;
    "-k"|"--kill-after")
      if [ $# -lt 2 ]; then
        _error "option '${1}' requires an argument"
      fi
      _set_kill_after "${2}"
      shift 2
      ;;
    "--kill-after="*)
      _set_kill_after "`printf "%s\n" "${1}" | sed -e 's|^--kill-after=||'`"
      shift
      ;;
    "-k"*)
      _set_kill_after "`printf "%s\n" "${1}" | sed -e 's|^-k||'`"
      shift
      ;;
    "--")
      shift
      break
      ;;
    -?*)
      _error "invalid option '${1}'"
      ;;
    *)
      break
      ;;
  esac
done

if [ $# -lt 2 ]; then
  _error "insufficient arguments"
fi

if __to_duration=`_parse_duration "${1}"`; then
  true
else
  _error "invalid time interval '${1}'"
fi
shift

_check_command "${1}" || exit $?

_run_command_timeout "${__to_duration}" "${__to_kill_signal}" "${__to_kill_after}" "$@"
