#!/usr/bin/env bash
# check-stack-processes.sh — which processes and which instance numbers a stack.d/lib.sh takes for its own (the stack
# plugin's, JSW backlog item 978): what stop signals, what start and teardown see as running, and the owner file.
#
#   1. a PID file whose number another process has now (after a crash, or before a restart of the PC): never signalled,
#      and start starts the service;
#   3. a service whose first process was killed while its child runs on: running, stopped whole, never started twice;
#   4. an owner file left empty by a crash: its number is free; of several checkouts taking one number, one gets it;
#   mixed: PID files an older lib.sh wrote, and an older lib.sh reading this one's.
# (2, a stop from another checkout, and 5, a verb without --instance in a worktree, are ./stack's: check-stack.sh.)
#
# Usage:  bash scripts/check-stack-processes.sh [<lib.sh>]     (default: the example's)
#         bash scripts/check-stack-processes.sh --bash32       the same under Docker's bash:3.2 (macOS's bash)
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout.
#
# Everything is in a throwaway folder. Every process is one it started, and ends by itself when that folder goes: the
# cleanup signals nothing. Each case also runs with no /proc (PROC_DIR elsewhere), as on macOS, where ps is asked; that
# half is skipped, saying so, where ps can't answer (busybox's).

set -u
HERE=$(cd "$(dirname "$0")/.." && pwd -P)
if [ "${1:-}" = --bash32 ]; then
  exec docker run --rm --init -v "$HERE:/repo:ro" bash:3.2 bash /repo/scripts/check-stack-processes.sh
fi
LIB=${1:-$HERE/plugins/stack/skills/_shared/examples/vite-spa/stack.d/lib.sh}
LIB=$(cd "$(dirname "$LIB")" && pwd -P)/$(basename "$LIB")

T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf -- "$T"' EXIT
unset STACK_PID_FILE
mkdir -p "$T/bin"
# idle runs until the throwaway folder goes; slow too, and takes 1.5 s to end on a TERM; parent PROGRAM FILE starts
# PROGRAM, writes its pid to FILE and waits for it (as a package manager's or a reloader's first process does).
printf '#!/bin/sh\nwhile [ -d "%s" ]; do sleep 0.1; done\n' "$T" >"$T/bin/idle"
printf '#!/bin/sh\ntrap "sleep 1.5; exit 0" TERM\n: >"%s/slow.ready"\nwhile [ -d "%s" ]; do sleep 0.1; done\n' "$T" "$T" >"$T/bin/slow"
printf '#!/bin/sh\n"$1" &\necho $! >"$2.new"; mv "$2.new" "$2"\nwait\n' >"$T/bin/parent"
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH"

PASS=0 FAIL=0 K=0 FIRST=1
# check NAME FUNCTION [no-proc]: FUNCTION in a subshell with set -e and its own RUN and LOGS. A section's cases run side
# by side (they mostly wait); section reports them, in order, with what a failed one said.
check() {
  K=$((K + 1)); D=$T/case$K; RUN=$D/run LOGS=$D/logs; mkdir -p "$RUN" "$LOGS"
  printf '%s\n' "$1" >"$D/name"
  (
    ( set -e; . "$LIB"; [ -z "${3:-}" ] || PROC_DIR=$T/no-proc; "$2" ) >"$D/said" 2>&1
    echo $? >"$D/rc"
  ) &
}
section() {   # section [TITLE]: the running cases' results, then the next section's title
  local d
  wait
  while [ "$FIRST" -le "$K" ]; do
    d=$T/case$FIRST; FIRST=$((FIRST + 1))
    if [ "$(cat "$d/rc" 2>/dev/null)" = 0 ]; then PASS=$((PASS + 1)); printf '  ok    %s\n' "$(cat "$d/name")"
    else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$(cat "$d/name")"; sed 's/^/          /' "$d/said"; fi
  done
  [ -z "${1:-}" ] || printf '== %s ==\n' "$1"
}
# check_both NAME FUNCTION: with /proc, then without
PS_OK=""; [ -z "$(ps -o lstart= -p $$ 2>/dev/null)" ] || PS_OK=1
check_both() {
  check "$1" "$2"
  if [ -n "$PS_OK" ]; then check "$1 (no /proc)" "$2" no-proc; else printf '  skip  %s (no /proc): this ps has no lstart\n' "$1"; fi
}
fail() { echo "-> $*"; exit 1; }

# running PID: it runs (a zombie doesn't)
running() {
  local s
  if [ -d /proc/$$ ]; then s=$(sed 's/^.*) \(.\).*/\1/' "/proc/$1/stat" 2>/dev/null || true); else s=$(ps -o stat= -p "$1" 2>/dev/null || true); fi
  case $s in '' | Z*) return 1 ;; esac
}
must_run() { running "$1" || fail "$2 (pid $1) was ended"; }
must_end() {
  local i
  for i in $(seq 50); do running "$1" || return 0; sleep 0.1; done
  fail "$2 (pid $1) still runs"
}
wait_file() { local i; for i in $(seq 50); do [ ! -s "$1" ] || return 0; sleep 0.1; done; fail "$1 was never written"; }
no_files() { [ -z "$(ls "$RUN")" ] || fail "left in run/: $(ls "$RUN" | tr '\n' ' ')"; }

# stranger [PROGRAM ARG...]: a process of somebody else's, leading its own group (OTHER)
stranger() { [ $# -gt 0 ] || set -- idle; setsid "$@" & OTHER=$!; sleep 1.1; }   # started in another second than the service (ps)
# reused NAME PID: NAME's files as after its service died and its number went to PID: every number in them is PID's
reused() {
  local f was
  launch "$1" "$T" idle; was=$(pid_of "$1")
  mkdir "$D/keep"; cp -p "$RUN/$1".* "$D/keep/"
  stop_svc "$1"; must_end "$was" "the service"
  for f in "$D/keep/"*; do sed "s/^$was/$2/" "$f" >"$RUN/${f##*/}"; done
  rm -r "$D/keep"
}
# orphan NAME PROGRAM: a service whose first process was killed while its child, PROGRAM, runs on (CHILD, LEADER)
orphan() {
  launch "$1" "$T" parent "$2" "$D/child"
  wait_file "$D/child"; CHILD=$(cat "$D/child")
  LEADER=$(pid_of "$1"); kill -KILL "$LEADER"; wait "$LEADER" 2>/dev/null || true
  must_run "$CHILD" "the child"
}
# older NAME: NAME's files as an older lib.sh wrote them: the PID file alone
older() { find "$RUN" -type f ! -name "$1.pid" -exec rm -f {} \; ; }

section "1. a PID file whose number is another process's now"
reused_stop() {
  stranger; reused api "$OTHER"
  stop_svc api; must_run "$OTHER" "an unrelated process"; no_files
}
reused_start() {
  stranger; reused api "$OTHER"
  ! alive api || fail "the unrelated process is taken for the service"
  launch api "$T" idle
  [ "$(pid_of api)" != "$OTHER" ] || fail "the service wasn't started"
  alive api || fail "the service isn't seen as running"
  stop_svc api; must_run "$OTHER" "an unrelated process"
}
reused_bare() {   # it leads no group of its own: a kill of the bare number would reach it
  idle & OTHER=$!; sleep 1.1
  reused api "$OTHER"; stop_svc api; must_run "$OTHER" "an unrelated process"
}
reused_orphans() {   # the number's last holder is gone too, its own children run on
  local child
  stranger parent idle "$D/other"; wait_file "$D/other"; child=$(cat "$D/other")
  kill -KILL "$OTHER"; wait "$OTHER" 2>/dev/null || true
  reused api "$OTHER"; stop_svc api; must_run "$child" "another program's child"
}
group_of_all() {   # a damaged PID file: -1 is every process of the user's, -0 this one's group. Nothing is signalled here
  local n sent=""
  kill() { case "$*" in *-TERM* | *-KILL*) sent="$sent [$*]" ;; esac; return 0; }   # says yes to everything, signals nothing
  sleep() { :; }
  for n in 1 0 -1 01 '' x; do echo "$n" >"$RUN/api.pid"; stop_svc api; done
  [ -z "$sent" ] || fail "signalled:$sent"
}
check_both "stop leaves another process group alone" reused_stop
check_both "stop leaves another process that leads no group alone" reused_bare
check_both "stop leaves another program's children alone" reused_orphans
check_both "start starts the service, whatever has its old number" reused_start
check "a PID file that names no service (1, 0, -1, 01, empty, a word): nothing is signalled" group_of_all

section "the usual life of a service"
usual() {
  local pid
  launch api "$T" parent idle "$D/child"; pid=$(pid_of api); wait_file "$D/child"
  sleep 1.1   # a clock of whole seconds moves on
  alive api || fail "the running service isn't seen as running"
  stop_svc api; must_end "$pid" "the service"; must_end "$(cat "$D/child")" "its child"
  ! alive api || fail "the stopped service is seen as running"
  no_files; stop_svc api
}
ended_at_once() {
  launch api "$T" true; wait "$(pid_of api)" 2>/dev/null || true; sleep 0.1
  ! alive api || fail "a service that ended is seen as running"
  stop_svc api; no_files
}
check_both "started, seen, stopped with its child, its files gone" usual
check_both "one that ends at once isn't running" ended_at_once

section "3. the first process is gone, its child runs on"
orphan_stop() {
  orphan worker idle
  alive worker || fail "reported as not running while its child (pid $CHILD) runs"
  stop_svc worker; must_end "$CHILD" "the child"; no_files
}
orphan_slow() {   # stop comes back once the whole group is gone
  launch worker "$T" parent slow "$D/child"; wait_file "$D/child"; CHILD=$(cat "$D/child")
  while [ ! -e "$T/slow.ready" ]; do sleep 0.1; done; rm "$T/slow.ready"
  stop_svc worker; ! running "$CHILD" || fail "stop came back while the service's child (pid $CHILD) still ran"
}
check_both "stop ends the child, and says so only then" orphan_stop
check "stop waits for the whole group" orphan_slow

section "4. the owner file"
# crash COMMAND...: COMMAND in a process that dies at its first write to a file (made, nothing in it)
crash() { ( trap '' XFSZ; ulimit -f 0; "$@" ) >/dev/null 2>&1 || true; }
auto() { STATE_DIR=$D/state ISSUE_RANGE=16-17 JOB_RANGE=4-5; mkdir -p "$STATE_DIR/i16" "$D/a" "$D/b"; }
crash_leaves_none() {
  auto; crash auto_instance issue "$D/a"
  [ ! -e "$STATE_DIR/i16/owner" ] || [ -s "$STATE_DIR/i16/owner" ] || fail "an empty owner file is left"
}
empty_is_free() {
  auto; : >"$STATE_DIR/i16/owner"
  n=$(auto_instance issue "$D/b"); [ "$n" = 16 ] || fail "--instance auto took $n: 16 is lost"
  [ "$(owner_at 16)" = "$D/b" ] || fail "the owner file doesn't name the checkout"
}
held_is_held() {
  auto; echo "$D/a" >"$STATE_DIR/i16/owner"
  n=$(auto_instance issue "$D/b"); [ "$n" = 17 ] || fail "took $n, which $D/a holds"
  [ "$(cat "$STATE_DIR/i16/owner")" = "$D/a" ] || fail "the owner file was changed"
}
race() {   # race FILE-STATE: ten rounds of six checkouts at once
  local r i won
  for i in 1 2 3 4 5 6; do mkdir -p "$D/racer$i"; done
  for r in 1 2 3 4 5 6 7 8 9 10; do
    mkdir -p "$D/h$r"; [ "$1" = none ] || : >"$D/h$r/owner"
    for i in 1 2 3 4 5 6; do ( take_owner "$D/h$r" "$D/racer$i" && : >"$D/h$r/won$i" ) & done; wait
    won=$(ls "$D/h$r" | grep -c '^won' || true)
    [ "$won" = 1 ] || fail "round $r: $won checkouts think they hold the number"
    i=$(head -1 "$D/h$r/owner"); [ -e "$D/h$r/won${i##*racer}" ] || fail "round $r: the owner file names another than the one that won"
    [ "$1" != none ] || [ "$(wc -l <"$D/h$r/owner" | tr -d ' ')" = 1 ] || fail "round $r: the owner file has more than its line"
  done
}
race_none() { race none; }
race_empty() { race empty; }
check "a crash while it is made leaves no empty one" crash_leaves_none
check "an empty one (an older ./stack's crash): the number is free" empty_is_free
check "one naming a checkout: held, left as it is" held_is_held
check "of six checkouts taking a free number at once, one gets it" race_none
check "  …and of six taking one left empty" race_empty

section "mixed: an older lib.sh's files, and an older one reading these"
older_file() {
  local pid
  launch api "$T" idle; pid=$(pid_of api); older api
  alive api || fail "a running service of an older lib.sh isn't seen"
  stop_svc api; must_end "$pid" "the service"; no_files
}
older_orphan() {
  orphan worker idle; older worker
  stop_svc worker; must_end "$CHILD" "the child"
}
older_bare() {   # setsid makes a service lead its group: what doesn't is no service, whoever wrote the file
  idle & OTHER=$!; sleep 0.2; echo "$OTHER" >"$RUN/api.pid"
  stop_svc api; must_run "$OTHER" "an unrelated process"
}
older_boot() {
  [ -r /proc/stat ] || return 0
  stranger; echo "$OTHER" >"$RUN/api.pid"; touch -t 200101010000 "$RUN/api.pid"
  stop_svc api; must_run "$OTHER" "an unrelated process"
}
older_restarted() {   # an older one stopped and started it again: it leaves this one's other files, about another pid
  local was
  launch api "$T" idle; was=$(pid_of api); mkdir "$D/keep"
  find "$RUN" -type f ! -name api.pid -exec cp -p {} "$D/keep/" \;
  stop_svc api; must_end "$was" "the service"
  launch api "$T" idle; was=$(pid_of api); older api; cp -p "$D/keep/"* "$RUN/" 2>/dev/null || true
  alive api || fail "the service an older lib.sh started isn't seen as running"
  stop_svc api; must_end "$was" "the service"; no_files
}
read_by_older() {   # every older reader takes the whole file for the number
  launch api "$T" idle
  p=$(cat "$RUN/api.pid"); [[ $p =~ ^[0-9]+$ ]] && kill -0 "$p" || fail "the PID file isn't one number: $p"
  stop_svc api
}
check_both "a service an older lib.sh started is seen, and stopped" older_file
check "  …its first process killed: its child is stopped" older_orphan
check "  …a process that leads no group is nobody's service" older_bare
check "  …nor is one written down before this PC started" older_boot
check "  …one an older lib.sh restarted, beside this one's leftover files" older_restarted
check "an older lib.sh still reads the PID file: one number, nothing else" read_by_older

section
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
