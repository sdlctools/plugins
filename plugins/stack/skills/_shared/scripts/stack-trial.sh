#!/usr/bin/env bash
# stack-trial.sh — try a project's ./stack through the contract's whole lifecycle,
# in a throwaway checkout, as one instance; report what happened.
#
#   stack-trial.sh [--ref <commit>] [--instance N] [--keep]
#
# Run from the project's main checkout. It makes a detached worktree at --ref
# (default HEAD; with member repos, each member a worktree of its own repo at the
# commit the ref records), picks a free instance N (default: the lowest free one
# of TRIAL_RANGE, stack contract 4), claims it in N's usual home while it runs (an owner
# file naming the trial's checkout: another trial, or any caller, sees N in use), gives it
# a private home, and runs, from that checkout:
#
#   bootstrap → start (+ its {"instance": N, "urls": …} line) → each URL answers → status (names N)
#   → start again
#   → teardown while running must exit 3 → stop (its ports free) → start (a
#   restart) → stop → teardown → teardown again → the leak check
#
# then the main checkout's verbs (stack contract 4), in a scratch main checkout at the ref whose origins (the
# repo's, each member's) are scratch bare repos:
#
#   clone <name> (its line; playground/<name> in every repo) → a commit there → discard must
#   refuse (exit 3, would_lose) → discard --confirm (the worktree, its branches, its N's owner
#   file gone) → a commit pushed to the scratch origin → update (it is pulled) → update again
#   (nothing)
#
# The leak check: no process from the checkout, nothing listening in N's ports,
# no container, network or volume named <NAME_PREFIX>-i<N>, nothing in the home
# but logs/. The first failing step ends the lifecycle; stop and teardown then
# run as cleanup, and the leak check still runs.
#
# The stack gets the contract's environment: STACK_INSTANCE_HOME (the trial's home)
# and STACK_MAIN_CHECKOUT (this checkout), plus the caller's own environment. The
# members are stack.d/stack.conf's MEMBERS, at the ref.
#
# Output: a markdown table (step | result | detail), then the logs' folder, then
# the last line: "TRIAL PASSED" or "TRIAL FAILED: <step>". The worktree is removed
# (--keep leaves it); the home and its logs stay.
#
# Exit 0 passed; 1 failed; 2 refused before starting (no ./stack, no marker, a bad
# resources.conf, no free N, or a SHARED_PORTS port of the main checkout's that nothing
# listens on: an instance can't start without those services, so the trial doesn't try). Ported from ControlFreak's pipeline/trial.py
# (controlfreak@7af306f). The contract: ../contract.md (the stack plugin's skills/_shared/contract.md).

set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_stack.sh"

usage() { sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }
REF=HEAD N="" KEEP=0
while [ $# -gt 0 ]; do
  case $1 in
    --ref) [ $# -ge 2 ] || usage; REF=$2; shift 2 ;;
    --instance) [ $# -ge 2 ] || usage; N=$2; shift 2 ;;
    --keep) KEEP=1; shift ;;
    *) usage ;;
  esac
done
T_BOOT=${STACK_TRIAL_TIMEOUT_START:-900} T_STOP=${STACK_TRIAL_TIMEOUT_STOP:-300}

refuse() { printf 'stack-trial: %s\n' "$*" >&2; echo "TRIAL FAILED: refused: $*"; exit 2; }
MAIN=$(git rev-parse --show-toplevel 2>/dev/null) || refuse "not in a git repository"
SHA=$(git -C "$MAIN" rev-parse --verify --short "$REF^{commit}" 2>/dev/null) || refuse "no commit $REF"
git -C "$MAIN" cat-file -e "$SHA:stack" 2>/dev/null || refuse "$REF has no ./stack"
[ "$(git -C "$MAIN" show "$SHA:stack" | sed -n 2p)" = "$STACK_MARKER" ] \
  || refuse "./stack at $REF has no '$STACK_MARKER' on line 2"
# Member repos: stack.d/stack.conf's MEMBERS, at the ref (the survey's decision, stack contract 4).
stack_values_at "$MAIN" "$SHA" "stack.d/stack.conf at $REF" || refuse "$SC_ERR"
MEMBERS=$SC_MEMBERS

# The resources: the ref's stack.d/resources.conf, or, in a workspace whose instances are a member's, that member's.
CONF_TMP=$(mktemp)
CONF_AT=$(stack_resources_at "$MAIN" "$SHA" "$CONF_TMP" $MEMBERS) || { rm -f "$CONF_TMP"; refuse "no stack.d/resources.conf at $REF (above)"; }
stack_conf "$CONF_TMP" || { rm -f "$CONF_TMP"; refuse "no valid $CONF_AT at $REF"; }
rm -f "$CONF_TMP"
stack_need NAME_PREFIX || refuse "resources.conf lacks NAME_PREFIX"
stack_ranges || refuse "resources.conf's instance ranges are bad (above)"
PREFIX=${CONF[NAME_PREFIX]}

# The main checkout's services every instance needs (SHARED_PORTS: a broker, the database a seed
# copies). Without them the lifecycle fails partway, and its cleanup can leave things behind.
if [ -n "${CONF[SHARED_PORTS]:-}" ]; then
  down=""
  for p in ${CONF[SHARED_PORTS]//,/ }; do
    [[ $p =~ ^[1-9][0-9]{0,4}$ ]] || refuse "SHARED_PORTS has '$p', not a port"
    [ -n "$(ports_busy "$p" "$p")" ] || down+="$p "
  done
  [ -z "$down" ] || refuse "nothing listens on the main checkout's shared port(s) ${down% } (SHARED_PORTS): start those services in the main checkout (stack.d/README.md, \"Shared services that must already run\"), then run the trial again"
fi

# The trial's folder, its own even for two trials started in the same second.
TRIALS=${XDG_STATE_HOME:-$HOME/.local/state}/stack-trials
mkdir -p "$TRIALS" && RUN_DIR=$(mktemp -d "$TRIALS/$PREFIX-$(date +%Y%m%d-%H%M%S)-XXXX") \
  || refuse "can't make the trial's folder under $TRIALS"
CHECKOUT=$RUN_DIR/checkout HOME_DIR=$RUN_DIR/home LOGS=$RUN_DIR/home/logs

n_free() {  # <N> → 0 when nothing holds N
  local n=$1 first last
  [ -s "$(stack_home "$n")/owner" ] && return 1   # an empty one is a crash's: free (n_claim)
  [ -n "$(docker_named "$PREFIX-i$n")" ] && return 1
  read -r first last < <(stack_ports "$n") || true
  [ -z "${first:-}" ] || [ -z "$(ports_busy "$first" "$last")" ]
}
# n_claim <N>: record N as the trial's in its usual home (an owner file naming the trial's checkout, linked in whole:
# of two callers, one gets N; one left empty is taken by a line added to it, the first line being the owner), though the trial's stack keeps its files in the trial's own home: so a trial started meanwhile, or any
# other caller, sees N in use. Released when the trial ends (CLAIMED); one killed outright leaves an orphan, which
# ./stack teardown --instance N from the main checkout removes.
CLAIMED=""
n_claim() {
  local home f; home=$(stack_home "$1") f=$RUN_DIR/owner
  mkdir -p "$home" 2>/dev/null && printf '%s\n' "$CHECKOUT" > "$f" || return 1
  if ! ln "$f" "$home/owner" 2>/dev/null; then
    [ -s "$home/owner" ] || sleep 0.5   # an older ./stack's take in flight writes it now
    [ ! -s "$home/owner" ] && cat "$f" >> "$home/owner" && [ "$(head -1 "$home/owner")" = "$CHECKOUT" ] || return 1
  fi 2>/dev/null
  rm -f "$f"
  CLAIMED=$1
}
release_claim() {
  local home
  [ -n "$CLAIMED" ] || return 0
  home=$(stack_home "$CLAIMED")
  [ "$(head -1 "$home/owner" 2>/dev/null)" != "$CHECKOUT" ] || rm -f "$home/owner"
  rmdir "$home" 2>/dev/null
  CLAIMED=""
}
trap 'release_claim' EXIT
# The trial's N: TRIAL_RANGE's lowest free one (stack contract 4), never an issue's, a playground's or a job's.
T_LO=${RANGE_LO[TRIAL]} T_HI=${RANGE_HI[TRIAL]}
if [ -z "$N" ]; then
  for ((n = T_LO; n <= T_HI; n++)); do n_free "$n" && n_claim "$n" && { N=$n; break; }; done
  [ -n "$N" ] || { rm -rf "$RUN_DIR"; refuse "no free instance in TRIAL_RANGE $T_LO-$T_HI"; }
else
  [[ $N =~ ^[1-9][0-9]*$ ]] && [ "$N" -ge "$T_LO" ] && [ "$N" -le "$T_HI" ] || { rm -rf "$RUN_DIR"; refuse "bad --instance $N (TRIAL_RANGE is $T_LO-$T_HI)"; }
  n_free "$N" && n_claim "$N" || { rm -rf "$RUN_DIR"; refuse "instance $N is in use"; }
fi
read -r PORT_FIRST PORT_LAST < <(stack_ports "$N") || true
mkdir -p "$LOGS" && chmod 700 "$HOME_DIR"


ROWS=() FAILED=""
row() { ROWS+=("| $1 | $2 | $3 |"); [ "$2" = FAIL ] && [ -z "$FAILED" ] && FAILED=$1; return 0; }

make_checkout() {
  git -C "$MAIN" worktree add --detach "$CHECKOUT" "$SHA" >/dev/null 2>"$LOGS/checkout.err" || return 1
  local m sha
  for m in $MEMBERS; do
    sha=$(git -C "$MAIN" ls-tree "$SHA" -- "$m" | awk '$1 == "160000" {print $3}')
    [ -n "$sha" ] || { echo "member $m: no gitlink at $SHA" >> "$LOGS/checkout.err"; return 1; }
    rmdir "$CHECKOUT/$m" 2>/dev/null || true
    git -C "$MAIN/$m" worktree add --detach "$CHECKOUT/$m" "$sha" >/dev/null 2>>"$LOGS/checkout.err" || return 1
  done
}
# drop_worktree <repo> <path>: remove that one worktree of <repo>, its git entry too, the folder there or gone (git
# removes an entry whose folder is gone, named as its list names it). Never a blanket `git worktree prune`: it would
# also drop every other deleted worktree's entry, with the unpushed commits its git dirs hold (item 468).
drop_worktree() {
  local repo=$1 path=$2 listed
  git -C "$repo" worktree remove --force "$path" >/dev/null 2>&1 && return 0
  rm -rf -- "$path"
  listed=$(git -C "$repo" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' \
    | while IFS= read -r w; do [ "$w" = "$path" ] || [ "$(readlink -m "$w")" = "$(readlink -m "$path")" ] && { echo "$w"; break; }; done)
  [ -z "$listed" ] || git -C "$repo" worktree remove --force "$listed" >/dev/null 2>&1
}
remove_checkout() {
  local m
  for m in $MEMBERS; do drop_worktree "$MAIN/$m" "$CHECKOUT/$m"; done
  drop_worktree "$MAIN" "$CHECKOUT"
  rm -rf -- "$CHECKOUT"
}

# verb <verb> <label> → runs ./stack <verb> --instance N; sets RC
verb() {
  local v=$1 label=$2 t=$T_STOP
  case $v in bootstrap | start) t=$T_BOOT ;; esac
  ( cd "$CHECKOUT" && STACK_INSTANCE_HOME=$HOME_DIR STACK_MAIN_CHECKOUT=$MAIN \
      timeout --kill-after=10 "$t" ./stack "$v" --instance "$N" ) >"$LOGS/$label.out" 2>"$LOGS/$label.err" </dev/null
  RC=$?
}
expect() {  # <verb> <label> <want> → records the step; 0 when it matched
  verb "$1" "$2"
  if [ "$RC" = "$3" ]; then row "$2" OK "exit $RC"; return 0; fi
  local why="exit $RC, expected $3" st
  [ "$RC" = 124 ] && why="timed out"
  st=$(grep '^::step-failed::' "$LOGS/$2.err" 2>/dev/null | tail -1 | sed 's/^::step-failed:://')
  [ -n "$st" ] && why="$why, in its step '$st'"
  row "$2" FAIL "$why (logs/$2.err)"; return 1
}
wait_ports_free() {  # N's port block and subnet address: prints what still listens
  [ -n "${PORT_FIRST:-}" ] || [ -n "${CONF[SUBNET]:-}" ] || return 0
  local i busy
  for ((i = 0; i < 30; i++)); do
    busy=""
    [ -z "${PORT_FIRST:-}" ] || busy=$(ports_busy "$PORT_FIRST" "$PORT_LAST")
    busy="$busy $(subnet_listeners "$N")"; busy=${busy# }; busy=${busy% }
    [ -z "$busy" ] && return 0; sleep 0.5
  done
  printf '%s' "$busy"; return 1
}

lifecycle() {
  expect bootstrap bootstrap 0 || return
  expect start start 0 || return
  local urls line name url code bad=""
  line=$(grep -v '^[[:space:]]*$' "$LOGS/start.out" | tail -1)
  urls=$(jq -r '.urls | to_entries[] | "\(.key)\t\(.value)"' <<< "$line" 2>/dev/null)
  [ -n "$urls" ] || { row urls FAIL 'start printed no {"urls": {...}} as its last stdout line'; return; }
  local detail=""
  while IFS=$'\t' read -r name url; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$url" 2>/dev/null); code=${code:-000}
    detail+="$name $url → $code; "
    { [ "$code" = 000 ] || [ "$code" -ge 500 ]; } && bad=1
  done <<< "$urls"
  if [ -n "$bad" ]; then row urls FAIL "${detail%; }"; return; else row urls OK "${detail%; }"; fi
  [ "$(jq -r '.instance // empty' <<< "$line" 2>/dev/null)" = "$N" ] \
    || { row urls FAIL "start's last line names no \"instance\": $N"; return; }
  expect status status 0 || return
  [[ $(head -1 "$LOGS/status.out") =~ ^instance:\ $N([^0-9].*)?$ ]] \
    || { row status FAIL "its first line doesn't name instance $N: $(head -1 "$LOGS/status.out")"; return; }
  expect start start-again 0 || return
  expect teardown teardown-while-running 3 || return
  expect stop stop 0 || return
  local busy where="${PORT_FIRST:+ports $PORT_FIRST-$PORT_LAST}"
  [ -z "${CONF[SUBNET]:-}" ] || where="${where:+$where, }$(cut -d. -f1-2 <<< "${CONF[SUBNET]}").$N.*"
  if busy=$(wait_ports_free); then row ports-free OK "nothing listens in ${where:-its ports}"
  else row ports-free FAIL "still listening: $busy"; return; fi
  expect start restart 0 || return
  expect stop stop-again 0 || return
  expect teardown teardown 0 || return
  expect teardown teardown-again 0
}

leak_check() {
  local problems="" procs busy dock files p
  procs=$(for p in /proc/[0-9]*; do
      [ "${p#/proc/}" = "$$" ] && continue
      c=$(readlink "$p/cwd" 2>/dev/null); cmd=$(tr '\0' ' ' 2>/dev/null < "$p/cmdline")
      case "$c/" in "$CHECKOUT"/*) echo "${p#/proc/}"; continue ;; esac
      case "$cmd" in *"$CHECKOUT/"*) echo "${p#/proc/}" ;; esac
    done | tr '\n' ' ')
  [ -n "${procs// }" ] && problems+="processes: $procs; "
  busy=$(wait_ports_free) || problems+="listening: $busy; "
  dock=$(docker_named "$PREFIX-i$N" | tr '\n' ',' | sed 's/,$//')
  [ -n "$dock" ] && problems+="docker: $dock; "
  files=$(ls -A "$HOME_DIR" | grep -v '^logs$' | tr '\n' ' ')
  [ -n "$files" ] && problems+="in the home: $files; "
  if [ -n "$problems" ]; then row leak-check FAIL "${problems%; }"; else row leak-check OK "nothing left behind"; fi
  for p in $procs; do kill -9 -- "-$(ps -o pgid= "$p" | tr -d ' ')" 2>/dev/null || kill -9 "$p" 2>/dev/null; done
}

# --- the main checkout's verbs (stack contract 4): clone, discard, update, in a scratch main checkout -------------
# A scratch main checkout at the ref, its origin and each member's a bare scratch repo (the member's own BASE_BRANCH
# at the commit the ref records), so clone's branches, discard's removals and update's pull touch nothing real. Its
# dependencies come from the real main checkout (STACK_MAIN_CHECKOUT); its playground's instance is PLAYGROUND_RANGE's
# lowest free N, in the real homes, and discard removes it.
SM=$RUN_DIR/main-phase/main SO=$RUN_DIR/main-phase/origin SW=$RUN_DIR/main-phase/worktrees PG_NAME="" PG_N=""
sgit() { GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always git "$@"; }
# The members only (stack.d/stack.conf's MEMBERS): a submodule that isn't one (a vendored library, maybe never
# initialised in the main checkout) is left alone, as ./stack leaves it.
make_scratch_main() {
  local m name sha mb
  mkdir -p "$SO" "$SW" || return 1
  sgit clone -q --bare "$MAIN" "$SO/root.git" && sgit -C "$SO/root.git" update-ref refs/heads/trial-main "$SHA" || return 1
  sgit clone -q -b trial-main "$SO/root.git" "$SM" || return 1
  for m in $MEMBERS; do
    name=$(git -C "$SM" config -f .gitmodules --get-regexp '^submodule\..*\.path$' \
      | awk -v p="$m" '$2 == p { k = $1; sub(/^submodule\./, "", k); sub(/\.path$/, "", k); print k; exit }')
    [ -n "$name" ] || { echo "member $m: not in .gitmodules at $SHA"; return 1; }
    sha=$(git -C "$MAIN" ls-tree "$SHA" -- "$m" | awk '$1 == "160000" {print $3}')
    # its base: its own stack.d/stack.conf's BASE_BRANCH at the pinned commit (stack contract 4), which clone reads too
    stack_values_at "$MAIN/$m" "$sha" "$m's stack.d/stack.conf at ${sha:0:12}" || { echo "member $m: $SC_ERR"; return 1; }
    mb=$SC_BASE
    sgit clone -q --bare "$MAIN/$m" "$SO/$name.git" && sgit -C "$SO/$name.git" update-ref "refs/heads/$mb" "$sha" || return 1
    sgit -C "$SM" config "submodule.$name.url" "$SO/$name.git"
    sgit -C "$SM" submodule update -q --init -- "$m" && sgit -C "$SM/$m" switch -q "$mb" || return 1
  done
}
# main_run <label> <seconds> <args…> → ./stack <args…> in the scratch main checkout; sets RC and LINE (its last line)
main_run() {
  local label=$1 t=$2; shift 2
  ( cd "$SM" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always \
      STACK_MAIN_CHECKOUT=$MAIN STACK_WORKTREES_DIR=$SW timeout --kill-after=10 "$t" ./stack "$@" ) \
    >"$LOGS/$label.out" 2>"$LOGS/$label.err" </dev/null
  RC=$?; LINE=$(grep -v '^[[:space:]]*$' "$LOGS/$label.out" | tail -1)
}
main_phase() {
  local wt n others
  if ! make_scratch_main 2>"$LOGS/main-phase.err"; then
    row main-checkout FAIL "the scratch main checkout: $(tail -2 "$LOGS/main-phase.err" | tr '\n' ' ')"; return
  fi
  row main-checkout OK "a scratch main checkout at $SHA, its origins scratch"
  PG_NAME="trial-$(date +%H%M%S)"
  main_run clone "$T_BOOT" clone "$PG_NAME"
  wt=$(jq -r '.playground.path // empty' <<< "$LINE" 2>/dev/null); n=$(jq -r '.playground.instance // empty' <<< "$LINE" 2>/dev/null)
  others=$(for m in $MEMBERS; do
      [ "$(git -C "$wt/$m" branch --show-current 2>/dev/null)" = "playground/$PG_NAME" ] || echo "$m"; done)
  if [ "$RC" = 0 ] && [ -n "$wt" ] && [ "$(git -C "$wt" branch --show-current 2>/dev/null)" = "playground/$PG_NAME" ] && [ -z "$others" ]; then
    PG_N=$n; row clone OK "playground/$PG_NAME in every repo, instance $n"
  else
    PG_N=$n; row clone FAIL "exit $RC; line: ${LINE:-none}${others:+; not on the branch: $others} (logs/clone.err)"; return
  fi
  sgit -C "$wt" -c user.name=trial -c user.email=trial@invalid commit -q --allow-empty -m "trial: unpushed work"
  main_run discard-refused "$T_STOP" discard "$PG_NAME"
  if [ "$RC" = 3 ] && jq -e '.would_lose["."].unpushed == 1' <<< "$LINE" >/dev/null 2>&1; then
    row discard-refused OK "exit 3, would lose 1 unpushed commit"
  else row discard-refused FAIL "exit $RC (expected 3); line: ${LINE:-none} (logs/discard-refused.err)"; return; fi
  main_run discard "$((2 * T_STOP))" discard "$PG_NAME" --confirm
  if [ "$RC" = 0 ] && jq -e '.discarded' <<< "$LINE" >/dev/null 2>&1 && [ ! -e "$wt" ] \
      && [ -z "$(git -C "$SM" branch --list "playground/$PG_NAME")" ] && [ ! -e "$(stack_home "$PG_N")/owner" ]; then
    PG_N=""; row discard OK "the worktree, its branches and its instance's owner file gone"
  else row discard FAIL "exit $RC; line: ${LINE:-none} (logs/discard.err)"; return; fi
  sgit clone -q -b trial-main "$SO/root.git" "$RUN_DIR/main-phase/pusher" \
    && sgit -C "$RUN_DIR/main-phase/pusher" -c user.name=trial -c user.email=trial@invalid commit -q --allow-empty -m "trial: a new commit" \
    && sgit -C "$RUN_DIR/main-phase/pusher" push -q origin trial-main
  main_run update "$T_BOOT" update
  if [ "$RC" = 0 ] && jq -e '.updated.repos["."]' <<< "$LINE" >/dev/null 2>&1; then row update OK "fast-forwarded the new commit"
  else row update FAIL "exit $RC; line: ${LINE:-none} (logs/update.err)"; return; fi
  main_run update-again "$T_BOOT" update
  if [ "$RC" = 0 ] && jq -e '.updated.repos == {}' <<< "$LINE" >/dev/null 2>&1; then row update-again OK "nothing new: nothing pulled"
  else row update-again FAIL "exit $RC; line: ${LINE:-none} (logs/update-again.err)"; fi
}
remove_scratch_main() {
  [ -z "$PG_NAME" ] || [ ! -d "$SM" ] || main_run cleanup-discard "$((2 * T_STOP))" discard "$PG_NAME" --confirm
  rm -rf "$RUN_DIR/main-phase"
}

trap 'row interrupted FAIL "the trial was interrupted"; verb stop cleanup-stop; verb teardown cleanup-teardown; [ "$KEEP" = 1 ] || remove_checkout; release_claim; exit 1' INT TERM

printf 'Trial of %s at %s as instance %s (%s-i%s)\n\n' "$(basename "$MAIN")" "$SHA" "$N" "$PREFIX" "$N" >&2
if make_checkout; then
  row checkout OK "$SHA${MEMBERS:+, members: $MEMBERS}"
  lifecycle
  if [ -n "$FAILED" ]; then
    verb stop cleanup-stop; verb teardown cleanup-teardown
    row cleanup INFO "stop and teardown ran after the failure (logs/cleanup-*.err)"
  fi
  leak_check
  if [ -z "$FAILED" ]; then main_phase; else row main-checkout INFO "not run: the instance's lifecycle failed first"; fi
  [ "$KEEP" = 1 ] || remove_scratch_main
else
  row checkout FAIL "$(tail -3 "$LOGS/checkout.err" | tr '\n' ' ')"
fi
[ "$KEEP" = 1 ] || remove_checkout

printf '| step | result | detail |\n| -- | -- | -- |\n'
printf '%s\n' "${ROWS[@]}"
printf '\nLogs: %s\n' "$LOGS"
if [ -z "$FAILED" ]; then echo "TRIAL PASSED"; exit 0; fi
echo "TRIAL FAILED: $FAILED"; exit 1
