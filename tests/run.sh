#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# shellcheck disable=SC2003,SC2006
#
# Test suite for timeout.sh.
#
# Usage: tests/run.sh [SHELL]...
#
# Runs every test with each SHELL given (default: sh). Each SHELL must be
# installed. Exits 0 if all tests pass, 1 otherwise.

__ts_dir=`dirname "${0}"`
__ts_script=`cd "${__ts_dir}/.." && pwd`/timeout.sh
__ts_tmp=`mktemp -d 2>/dev/null || echo "/tmp/timeout_sh_tests.$$"`
mkdir -p "${__ts_tmp}"
trap 'rm -rf "${__ts_tmp}"' EXIT

__ts_pass=0
__ts_fail=0
__ts_skip=0

# _run SHELL ARGS... : run timeout.sh, set __rc, __out (stdout), __elapsed
_run() {
  __r_shell="${1}"
  shift
  __r_start=`date +%s`
  "${__r_shell}" "${__ts_script}" "$@" >"${__ts_tmp}/out" 2>"${__ts_tmp}/err"
  __rc=$?
  __r_end=`date +%s`
  # Solaris 10 has no 'date +%s': do not check times there
  case "${__r_start}${__r_end}" in
    *[!0-9]*) __elapsed=0 ;;
    *) __elapsed=`expr "${__r_end}" - "${__r_start}"` ;;
  esac
  __out=`cat "${__ts_tmp}/out"`
  __err=`cat "${__ts_tmp}/err"`
}

# _run_bg SHELL SIGNAL ARGS... : start timeout.sh in background, send it
# SIGNAL once the command has created the file ${__ts_tmp}/ready (at most
# 20s) and set __rc
_run_bg() {
  __rb_shell="${1}"
  __rb_signal="${2}"
  shift 2
  rm -f "${__ts_tmp}/ready"
  "${__rb_shell}" "${__ts_script}" "$@" >"${__ts_tmp}/out" 2>"${__ts_tmp}/err" &
  __rb_pid=$!
  __rb_n=0
  while [ ! -f "${__ts_tmp}/ready" ] && [ "${__rb_n}" -lt 20 ]; do
    sleep 1
    __rb_n=`expr "${__rb_n}" + 1`
  done
  sleep 1
  kill -"${__rb_signal}" "${__rb_pid}"
  wait "${__rb_pid}"
  __rc=$?
}

# _wait_interruptible SHELL : true if a trapped signal interrupts 'wait' in
# SHELL (not in ksh88, NetScaler, FreeBSD 7, NetBSD 6 sh, BusyBox 1.21 ash),
# which timeout.sh needs to send the signals it receives to the command
_wait_interruptible() {
  # shellcheck disable=SC2016
  __wi_out=`"${1}" -c 'sleep 3 & c=$!
    trap "kill -0 \$c 2>/dev/null && echo alive; kill \$c 2>/dev/null" HUP
    ( sleep 1; kill -HUP $$ ) &
    wait $c' 2>/dev/null`
  [ "${__wi_out}" = alive ]
}

# _int_restorable SHELL : true if SHELL can restore INT in a background
# subshell (not dash, BusyBox ash...), which '-s INT' needs
_int_restorable() {
  # shellcheck disable=SC2016
  __ir_out=`"${1}" -c '( trap - INT QUIT; exec sleep 3 ) & p=$!
    sleep 1; kill -INT $p; wait $p; echo $?' 2>/dev/null`
  [ "${__ir_out}" != 0 ]
}

# _expect_err NAME TEXT : stderr contains TEXT ('' means stderr is empty)
_expect_err() {
  if [ -z "${2}" ] && [ -n "${__err}" ]; then
    _ko "${1}" "stderr is not empty"
  elif [ -n "${2}" ] && printf "%s\n" "${__err}" | grep -F -- "${2}" >/dev/null; then
    _ok "${1}"
  elif [ -n "${2}" ]; then
    _ko "${1}" "stderr does not contain '${2}'"
  else
    _ok "${1}"
  fi
}

_skip() {
  __ts_skip=`expr "${__ts_skip}" + 1`
  printf "  skip  %s (%s)\n" "${1}" "${2}"
}

_ok() {
  __ts_pass=`expr "${__ts_pass}" + 1`
  printf "  ok    %s\n" "${1}"
}

_ko() {
  __ts_fail=`expr "${__ts_fail}" + 1`
  printf "  FAIL  %s (%s)\n" "${1}" "${2}"
  if [ -s "${__ts_tmp}/err" ]; then
    sed -e 's|^|        stderr: |' "${__ts_tmp}/err"
  fi
}

# _expect NAME EXPECTED_RC [EXPECTED_OUT [MAX_ELAPSED]]
# (EXPECTED_OUT '*' means any output)
_expect() {
  if [ "${__rc}" -ne "${2}" ]; then
    _ko "${1}" "rc=${__rc}, expected ${2}"
  elif [ $# -ge 3 ] && [ "${3}" != "*" ] && [ "${__out}" != "${3}" ]; then
    _ko "${1}" "stdout='${__out}', expected '${3}'"
  elif [ $# -ge 4 ] && [ "${__elapsed}" -gt "${4}" ]; then
    _ko "${1}" "took ${__elapsed}s, expected at most ${4}s"
  else
    _ok "${1}"
  fi
}

# _sleep_running N : true if a process "sleep N" exists
# (ps -A: POSIX and BSD, ps -c: ESXi, ps: BusyBox; NetBSD pads with spaces)
# shellcheck disable=SC2009
_sleep_running() {
  { ps -A -o args=; ps -c; ps; } 2>/dev/null | grep "sleep ${1} *\$" >/dev/null 2>&1
}

# _kill_sleep N : kill processes "sleep N", where ps allows it
_kill_sleep() {
  for __ks_pid in `ps -A -o pid= -o args= 2>/dev/null | sed -n -e "s|^ *\([0-9][0-9]*\) sleep ${1} *\$|\1|p"`; do
    kill "${__ks_pid}" 2>/dev/null
  done
}

_tests() {
  __t_sh="${1}"

  _run "${__t_sh}" 5 sh -c 'exit 3'
  _expect "exit status of command is returned" 3

  # shellcheck disable=SC2016
  _run "${__t_sh}" 5 sh -c 'echo "${1}|${2}"' sh 'a b' 'c'
  _expect "arguments with spaces are preserved" 0 "a b|c"

  printf 'hello\n' >"${__ts_tmp}/in"
  _run "${__t_sh}" 5 cat <"${__ts_tmp}/in"
  _expect "stdin is passed to command" 0 "hello"

  _run "${__t_sh}" 30 true
  _expect "fast command does not wait for timer" 0 "" 3

  _run "${__t_sh}" 1 sleep 10
  _expect "timeout returns 124" 124 "" 6

  _run "${__t_sh}" 10 sh -c 'kill -SEGV $$'
  _expect "command killed by itself is not a timeout" 139 "" 6

  _run "${__t_sh}" 10 sh -c 'exit 130'
  _expect "exit status above 128 is not a timeout" 130

  _run "${__t_sh}" -k 1 1 sh -c 'trap "" TERM; exec sleep 10'
  _expect "kill-after sends KILL to command ignoring TERM (137)" 137 "" 7
  _expect_err "nothing is printed to stderr by default" ""

  _run "${__t_sh}" 1 sh -c 'trap "exit 7" TERM; sleep 10 & wait'
  _expect "timeout returns 124 even if command handles TERM" 124 "*" 6

  _run "${__t_sh}" 177 true
  if _sleep_running 177; then
    _ko "no orphan sleep after command exits" "sleep 177 still running"
  else
    _ok "no orphan sleep after command exits"
  fi

  _run "${__t_sh}" 5 timeout_sh_no_such_command
  _expect "command not found returns 127" 127

  printf '#!/bin/sh\n' >"${__ts_tmp}/noexec"
  chmod 644 "${__ts_tmp}/noexec"
  _run "${__t_sh}" 5 "${__ts_tmp}/noexec"
  _expect "command not executable returns 126" 126

  _run "${__t_sh}" 5 "true;touch ${__ts_tmp}/injected"
  if [ -f "${__ts_tmp}/injected" ]; then
    _ko "command name is not evaluated by the shell" "injected code ran"
  else
    _expect "command name is not evaluated by the shell" 127
  fi

  _run "${__t_sh}" 5x true
  _expect "invalid duration returns 125" 125

  _run "${__t_sh}" -s FOO 5 true
  _expect "invalid signal returns 125" 125

  _run "${__t_sh}" -s HUP 1 sleep 10
  _expect "custom signal is sent on timeout" 124 "" 6

  if _int_restorable "${__t_sh}"; then
    _run "${__t_sh}" -s INT 1 sleep 10
    _expect "-s INT is sent on timeout" 124 "" 6
  else
    _skip "-s INT is sent on timeout" "INT cannot be restored in ${__t_sh}"
  fi

  _run "${__t_sh}" -s KILL 1 sleep 10
  _expect "-s KILL returns 137" 137 "" 6

  _run "${__t_sh}" -s sighup 1 sleep 10
  _expect "signal name is case insensitive with SIG prefix" 124 "" 6

  _run "${__t_sh}" -s 1 1 sleep 10
  _expect "signal number is accepted" 124 "" 6

  _run "${__t_sh}" -sKILL -k1 1 sleep 10
  _expect "attached option values (-sKILL -k1)" 137 "" 6

  _run "${__t_sh}" --signal=HUP --kill-after=1 1 sleep 10
  _expect "long options with values" 124 "" 6

  _run "${__t_sh}" -p 1 sleep 10
  _expect "--preserve-status returns command status" 143 "" 4

  _run "${__t_sh}" --preserve-status 10 sh -c 'exit 3'
  _expect "--preserve-status without timeout" 3

  _run "${__t_sh}" -v -k 1 1 sh -c 'trap "" TERM; exec sleep 10'
  _expect_err "--verbose reports TERM" "sending signal TERM to command 'sh'"
  _expect_err "--verbose reports KILL" "sending signal KILL to command 'sh'"

  _run "${__t_sh}" 0 sleep 2
  _expect "duration 0 disables the timeout" 0 "" 4

  _run "${__t_sh}" -k 0 1 sleep 10
  _expect "kill-after 0 is disabled" 124 "" 6

  _run "${__t_sh}" 1m true
  _expect "duration with suffix" 0

  _run "${__t_sh}" -s
  _expect "-s without argument returns 125" 125

  _run "${__t_sh}" -k
  _expect "-k without argument returns 125" 125

  _run "${__t_sh}" --kill-after=abc 1 true
  _expect_err "invalid kill-after is reported" "'abc'"

  _run "${__t_sh}" --bogus 1 true
  _expect "invalid option returns 125" 125

  _run "${__t_sh}" --version
  _expect "--version" 0 "timeout.sh version 1.1.0"

  _run "${__t_sh}" 5 true <&-
  _expect "works with stdin closed" 0

  # env: sleep is a builtin in ksh93, which would not show as "sleep N"
  # env: sleep is a builtin in ksh93, which would not show as "sleep N"
  _run "${__t_sh}" 1 sh -c 'env sleep 178 & wait'
  if _sleep_running 178; then
    _ko "children of command are signaled" "sleep 178 still running"
  else
    _expect "children of command are signaled" 124 "" 6
  fi

  _run "${__t_sh}" -f 1 sh -c 'env sleep 13 & wait'
  if _sleep_running 13; then
    _expect "--foreground signals only the command" 124 "" 6
    _kill_sleep 13
  else
    _ko "--foreground signals only the command" "child was signaled"
  fi

  if _wait_interruptible "${__t_sh}"; then
    # shellcheck disable=SC2016
    _run_bg "${__t_sh}" HUP 30 sh -c 'touch "${0}"; exec sleep 30' "${__ts_tmp}/ready"
    _expect "HUP received is sent to command" 129

    # shellcheck disable=SC2016
    _run_bg "${__t_sh}" TERM 30 sh -c 'trap "exit 5" TERM; touch "${0}"; sleep 30 & wait' "${__ts_tmp}/ready"
    _expect "TERM received is sent to command" 5
  else
    _skip "HUP received is sent to command" "wait is not interrupted by traps in ${__t_sh}"
    _skip "TERM received is sent to command" "wait is not interrupted by traps in ${__t_sh}"
  fi
}

if [ $# -eq 0 ]; then
  set -- sh
fi

for __ts_shell in "$@"; do
  printf "%s\n" "${__ts_shell}:"
  _tests "${__ts_shell}"
done

# make sure nothing leaked from the orphan test
for __ts_n in 177 178 13; do
  _kill_sleep "${__ts_n}"
done

printf "\n%s passed, %s failed, %s skipped\n" "${__ts_pass}" "${__ts_fail}" "${__ts_skip}"
[ "${__ts_fail}" -eq 0 ]
