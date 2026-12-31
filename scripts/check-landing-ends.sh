#!/usr/bin/env bash
# check-landing-ends.sh — a fetch that lost only a ref's lock is tried again, and a merge never says "nothing done" once
# something merged (backlog item 1018: a landing whose PRs had all merged ended "not merged: … nothing done").
#
#   1. fetch_again (machine/fetch.sh) on real git: a fetch whose ref another fetch moved between its read and its write. Made to
#      happen every time by a reference-transaction hook of the scratch checkout, which runs the other fetch right before
#      the ref is locked. Then `repos.sh diff --fetch`, a real verb, through the same hook. A lock that stays held, a name in
#      the way and an origin that is gone still fail, with git's own words.
#   2. Every fetch of repos.sh and its machine/ files goes through fetch_again, defined once, and each machine/ file that
#      fetches has it when it is sourced alone.
#   3. merge.sh's endings: the real v_merge, with the reads it takes (collect.sh's), the locks, the lander and GitHub
#      played by this script, one step list per case.
#
# Scratch repositories only, no network, about 15 s. Needs a git whose reference-transaction hook has the 'preparing'
# phase (it says so otherwise, exit 2). Run it after touching fetch_again, a fetch, or machine/merge.sh.
# Usage: bash scripts/check-landing-ends.sh
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
POSIX="$HERE/plugins/jira-sdlc/skills/_shared/scripts/posix"
LAB=$(mktemp -d "${TMPDIR:-/tmp}/landing-ends.XXXXXX"); trap 'rm -rf "$LAB"' EXIT
export HOME="$LAB/home" XDG_CONFIG_HOME="$LAB/home/.config" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset JSW_ENTRY JSW_ENTRY_SECRET JSW_URL JSW_RUN JSW_USER_SH GIT_DIR GIT_WORK_TREE 2>/dev/null
mkdir -p "$HOME"
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/          /'; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "got:  $2
want: $3"; fi; }

echo "1. a fetch that lost a ref's lock"
git init -q --bare -b development "$LAB/o.git"
git clone -q "$LAB/o.git" "$LAB/w" 2>/dev/null
cd "$LAB/w" || exit 2
git checkout -q -b development
mkdir -p .jst stack.d
printf 'JIRA_PROJECT_KEY=XX\n' > .jst/jira-sdlc-tools.env
printf 'MEMBERS=none\nBASE_BRANCH=development\nPRODUCTION_BRANCH=main\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > stack.d/stack.conf
git add -A; git commit -q -m 0; git push -q origin development
git clone -q "$LAB/o.git" "$LAB/c"
moved() { git -C "$LAB/w" commit -q --allow-empty -m "$1"; git -C "$LAB/w" push -q origin development; }
# the other fetch, as a hook: right before this checkout's next ref is locked, once; or each time (lose always), the
# remote moving again after it, so each try has a ref to write and loses it
HOOK="$LAB/c/.git/hooks/reference-transaction"
cat > "$LAB/hook" <<E
#!/bin/sh
[ -z "\${INNER:-}" ] || exit 0
[ "\$1" = preparing ] || exit 0
[ -e "$LAB/lose" ] || exit 0
INNER=1; export INNER; unset GIT_DIR
echo x >> "$LAB/lost"
git -C "$LAB/c" fetch -q origin "+refs/heads/development:refs/remotes/origin/development"
if [ "\$(cat "$LAB/lose")" = always ]; then git -C "$LAB/w" commit -q --allow-empty -m again; git -C "$LAB/w" push -q origin development
else rm -f "$LAB/lose"; fi
E
chmod +x "$LAB/hook"; cp "$LAB/hook" "$HOOK"
lose() { : > "$LAB/lost"; echo "$1" > "$LAB/lose"; }
tip() { git -C "$LAB/c" rev-parse origin/development; }
want() { git -C "$LAB/w" rev-parse development; }

moved plain; lose once
said=$(git -C "$LAB/c" fetch -q origin 2>&1); rc=$?
[ -s "$LAB/lost" ] || { echo "check-landing-ends: $(git --version) runs no reference-transaction hook before it locks a ref (its 'preparing' phase): needs a newer git" >&2; exit 2; }
case "$rc:$said" in
  1:*"cannot lock ref 'refs/remotes/origin/development': is at $(want) but expected"*)
    ok "git alone: the loser fails, though the ref is where it wanted it" ;;
  *) no "git alone: the hook makes a fetch lose its lock" "exit $rc: $said" ;;
esac

. "$POSIX/machine/fetch.sh"   # fetch_again
sleep() { :; }   # the wait between two tries: not here
moved again; lose once
said=$(fetch_again git -C "$LAB/c" fetch -q origin 2>&1); rc=$?
is "fetch_again: lost once, tried again, nothing said" "$rc:$said:$(tip)" "0::$(want)"

moved bound; lose always
said=$(fetch_again git -C "$LAB/c" fetch -q origin 2>&1); rc=$?
n=$(grep -c . "$LAB/lost"); rm -f "$LAB/lose"
case "$rc:$said" in 1:*"cannot lock ref"*) ok "lost every time: the failure is told, in git's words" ;; *) no "lost every time: told" "exit $rc: $said" ;; esac
[ "$n" -ge 2 ] && [ "$n" -le 8 ] && ok "…after a bounded number of tries ($n)" || no "…a bounded number of tries" "$n"

rm -f "$HOOK"; git -C "$LAB/c" fetch -q origin
count_of() { echo 0 > "$LAB/calls"; said=$(fetch_again counting "$@" 2>&1); rc=$?; }
counting() { echo $(( $(cat "$LAB/calls") + 1 )) > "$LAB/calls"; "$@"; }
count_of git -C "$LAB/c" fetch -q "$LAB/gone.git"
is "an origin that is gone: not tried again" "$(cat "$LAB/calls"):$([ "$rc" -ne 0 ] && [ -n "$said" ] && echo told)" "1:told"
git -C "$LAB/w" push -q origin development:refs/heads/x; git -C "$LAB/c" fetch -q origin
git -C "$LAB/w" push -q origin :x; git -C "$LAB/w" push -q origin development:refs/heads/x/y
count_of git -C "$LAB/c" fetch -q origin
is "a branch's name in the way of another: not tried again" "$(cat "$LAB/calls"):$([ "$rc" -ne 0 ] && [ -n "$said" ] && echo told)" "1:told"
git -C "$LAB/c" fetch -q --prune origin
moved held; touch "$LAB/c/.git/refs/remotes/origin/development.lock"
count_of git -C "$LAB/c" fetch -q origin
rm -f "$LAB/c/.git/refs/remotes/origin/development.lock"
is "a lock file nobody lets go: tried again, then told" \
  "$([ "$(cat "$LAB/calls")" -gt 1 ] && echo again):$rc:$(printf '%s' "$said" | grep -c 'File exists')" "again:1:1"

# a real verb, `diff --fetch`
git -C "$LAB/c" checkout -q -b playground/p; git -C "$LAB/c" fetch -q origin
moved verb; cp "$LAB/hook" "$HOOK"; lose once
said=$(cd "$LAB/c" && bash "$POSIX/repos.sh" diff --fetch 2>&1); rc=$?
rm -f "$HOOK"
is "repos.sh diff --fetch: its fetch lost the lock once, the verb didn't" \
  "$(grep -c . "$LAB/lost"):$(tip):$(printf '%s' "$said" | grep -c "can't fetch")" "1:$(want):0"

echo "2. every fetch through it"
left=$(grep -nE 'git (-C "[^"]+" )?fetch ' "$POSIX/repos.sh" "$POSIX/_playground.sh" "$POSIX"/machine/*.sh "$POSIX"/strategies/*.sh \
       | grep -vE '^[^:]+:[0-9]+: *#' | grep -v 'fetch_again ')
is "no git fetch of repos.sh or its files outside fetch_again" "$left" ""
is "fetch_again is defined once" "$(cd "$POSIX" && grep -rlE '^ *fetch_again\(\)' .)" "./machine/fetch.sh"
alone=""
for f in $(grep -l 'fetch_again ' "$POSIX"/machine/*.sh); do
  bash -c 'unset -f fetch_again; SC_DIR=$2; . "$1"; command -v fetch_again >/dev/null' _ "$f" "$POSIX" 2>/dev/null || alone="$alone ${f##*/}"
done
is "each machine/ file that fetches has fetch_again when sourced alone" "$alone" ""

echo "3. merge.sh's endings"
# What v_merge calls, played: S is the case's folder. S/reads: one line per read, "<state> <repo:slug#n,…>" (the open
# PRs), "unknown <why>" or "refuse <why>" (MC_REFUSE); the last line answers every read after it. S/merges: how each
# GitHub merge ends, by "slug#n" (ok when unnamed): refused; lost (an error, and the PR can't be read back); or answered too
# late (JSW-179, item 1241): late (merged, and no answer), unmade (not merged, and no answer), other (merged meanwhile, on
# another head), already (the same, and the call ends well, as gh's does on a merged PR), unread (it ends well, and the PR can't
# be read back). S/found: a lander's commit whose push got no answer, found by the second read.
# S/advance: repos.sh advance's exit and output.
mkdir -p "$LAB/sc"; ln -s "$POSIX/machine" "$LAB/sc/machine"
cat > "$LAB/sc/repos.sh" <<'E'
[ "$1" = advance ] || exit 9
echo advance >> "$S/log"; sed 1d "$S/advance"; exit "$(head -1 "$S/advance")"
E
cat > "$LAB/sc/gh.sh" <<'E'
# pr merge <n> -R <slug> …
echo "merge $5#$3" >> "$S/log"
how=$(sed -n "s|^$5#$3 ||p" "$S/merges" 2>/dev/null)
case "$how" in
  ""|unread) ;;
  already) echo "! Pull request $5#$3 was already merged" >&2 ;;
  late|unmade) exit 124 ;;   # as `timeout` ends a call at its limit: no word
  lost) echo "HTTP 502" >&2; exit 1 ;;
  *) echo "GraphQL: Pull Request is not mergeable (mergePullRequest)" >&2; exit 1 ;;
esac
E
play() (   # play <case> — v_merge on S's script; its output, then exit=<code>
  export S="$LAB/case-$1"; shift
  ROOT="$LAB/w" SC_DIR="$LAB/sc" GH_SH="$LAB/sc/gh.sh" TMOUT_CMD="" ERRF="$S/err" MC_DIR="$S/mc" LAND_ROUNDS=3
  OPT_KEY=XX-5 OPT_ROLE=reviewer OPT_LANDFLAG="" JSW_USER_SH=1 MACHINE_JQ=""
  MC_REFUSE="" MLOCK_HELD="" MLOCK_MORE="" MLOCK_HOLD_FOR="" MLOCK_HOLD_END="" MLOCK_ERR="" LAND_C="" LAND_TRIED="" LAND_PUSHED="" LAND_LOST=0 RF_LOST="" L_REASON="" L_HOLD="" L_HOLD_NEW="" L_REFRESHED="" L_PRE=""
  mkdir -p "$MC_DIR"; : > "$ERRF"
  mc_err() { awk 'NF { print; exit }' "$ERRF"; }
  mc_requires() { :; }; mc_scratch() { :; }
  die_usage() { echo "usage: $1" >&2; exit 2; }
  mlock_take() { MLOCK_HELD=$1; }; mlock_release() { MLOCK_HELD=""; }; mlock_hold_end() { return 1; }
  land_hold_orphan() { return 1; }
  mc_collect() {
    MC_READ=$(head -1 "$S/reads"); [ "$(grep -c . "$S/reads")" -le 1 ] || sed -i.bak 1d "$S/reads"
    MC_REFUSE=""; case "$MC_READ" in "refuse "*) MC_REFUSE=${MC_READ#refuse }; return 0 ;; esac
    case "$MC_READ" in unknown*) ok=false prs="" ;; *) ok=true prs=${MC_READ#* } ;; esac
    [ "$prs" != "$MC_READ" ] || prs=""
    jq -nc --argjson ok "$ok" --arg prs "$prs" '{key: "XX-5", kind: "single", story: null, jira: {ok: true},
      repos: [{repo: ".", role: "root"}, {repo: "app", role: "member"}] | map(. as $r | . + {ok: $ok, slug: ("acme/" + (if .repo == "." then "parent" else .repo end)),
        prs: [$prs | split(",")[] | select(. != "") | split(":") as $p | select($p[0] == $r.repo)
              | {key: "XX-5", state: "OPEN", cross: false, number: ($p[1] | split("#")[1] | tonumber), head_oid: "aaaaaaaaaaaaaaaa", carry: null}]})}' \
      > "$MC_DIR/facts.json"
  }
  mc_read() { mc_collect "$@"; [ -z "$MC_REFUSE" ] || { printf 'error=%s\n' "$MC_REFUSE"; exit 1; }; }
  land_unit() {
    local st=${MC_READ%% *} why="as played"; [ "$st" != unknown ] || why=${MC_READ#unknown }
    jq -c --arg st "$st" --arg why "$why" '{state: $st, reason: $why, code: "-"}
      + (if $st == "approved" or $st == "merging" then {action: "merge", who: "user"} else {action: "-", who: "-"} end)
      + {rows: [.repos[] | {repo: .repo, review: "success", ci: "green", head: "aaaaaaaaaaaa"}]}' "$MC_DIR/facts.json"
  }
  land_act() {
    LAND_C=cccccccccccccccc; echo land >> "$S/log"; L_REASON=$(cat "$S/lander" 2>/dev/null)
    if [ -e "$S/found" ]; then LAND_TRIED="$LAND_C:feature/x"; return 75; fi
    if [ -z "$L_REASON" ]; then LAND_PUSHED=$LAND_C; else LAND_C=""; return 4; fi
  }
  land_found() { [ -n "$LAND_TRIED" ] && [ "$(cat "$S/found")" = yes ] || return 1; LAND_PUSHED=${LAND_TRIED%%:*}; LAND_TRIED=""; }
  land_pr_read() {
    local how; how=$(sed -n "s|^$1#$2 ||p" "$S/merges" 2>/dev/null)
    case "$how" in
      lost|unread) echo "HTTP 502 again" > "$ERRF"; return 1 ;;
      refused|unmade) printf 'h\tdevelopment\tfalse\t\taaaaaaaaaaaaaaaa\n' ;;
      other|already) printf 'h\tdevelopment\ttrue\tbbbbbbbbbbbbbbbb\tdddddddddddddddd\tada\n' ;;
      *) printf 'h\tdevelopment\ttrue\tbbbbbbbbbbbbbbbb\taaaaaaaaaaaaaaaa\n' ;;
    esac
  }
  . "$POSIX/machine/merge.sh"
  ( v_merge ) 2>"$S/stderr"; echo "exit=$?"
)
mk() { S="$LAB/case-$1"; mkdir -p "$S"; printf '%s\n' "$2" > "$S/reads"; printf '%s\n' "${3:-0
notice=XX-5 ready-for-done
state=merged}" > "$S/advance"; : > "$S/log"; }
LOCK="fetch failed: error: cannot lock ref 'refs/remotes/origin/development': is at 2185 but expected 7df7"

mk healthy "approved app:acme/app#11
landing .:acme/parent#4
merging .:acme/parent#4
merged"
H="key=XX-5
merged=app acme/app#11 bbbbbbbbbbbb
merged=. acme/parent#4 bbbbbbbbbbbb
landed=cccccccccccc
notice=XX-5 ready-for-done
state=merged
exit=0"
is "all merged, nothing failed" "$(play healthy)" "$H"

mk unread "approved app:acme/app#11
landing .:acme/parent#4
merging .:acme/parent#4
unknown $LOCK"
is "the read after the last merge fails (landing 130), advance reads again: merged, as healthy" "$(play unread)" "$H"

mk refuse "approved .:acme/parent#4
refuse stack.d/stack.conf can't be read"
is "…it is refused outright: merged" "$(play refuse)" "key=XX-5
merged=. acme/parent#4 bbbbbbbbbbbb
landed=-
notice=XX-5 ready-for-done
state=merged
exit=0"

mk both "approved .:acme/parent#4
unknown $LOCK" "4
error=$LOCK: read again"
is "…and advance fails too: merged, what failed in after=" "$(play both)" "key=XX-5
merged=. acme/parent#4 bbbbbbbbbbbb
landed=-
after=advance XX-5 answered exit 4 ($LOCK: read again): repos.sh advance XX-5
state=merged
exit=0"

mk adv "approved .:acme/parent#4
merged" "1
error=locked by someone"
is "only advance fails: merged, what failed in after=" "$(play adv | tail -3)" "after=advance XX-5 answered exit 1 (locked by someone): repos.sh advance XX-5
state=merged
exit=0"

mk opened "approved .:acme/parent#4
unknown $LOCK" "0
state=approved"
is "…advance reads a set that isn't merged (a PR opened since): no merged" "$(play opened | tail -2)" \
  "error=acme/parent#4 merged, but XX-5 reads approved now: run it again
exit=1"

mk partly "approved app:acme/app#11
unknown $LOCK"
is "a member merged, then the read fails: says which merged, never 'nothing done'" "$(play partly)" "key=XX-5
merged=app acme/app#11 bbbbbbbbbbbb
error=$LOCK: acme/app#11 merged, the rest of the set isn't known: run it again
exit=4"

mk lander "approved app:acme/app#11
landing .:acme/parent#4"; echo "the lander can't read app" > "$LAB/case-lander/lander"
is "a member merged, then the lander's read fails: the same" "$(play lander | tail -2)" \
  "error=the lander can't read app: acme/app#11 merged, the rest of the set isn't known: run it again
exit=4"

mk nothing "unknown $LOCK"
is "nothing merged, the first read fails: this call merged nothing" "$(play nothing)" "key=XX-5
error=$LOCK: this call merged nothing, run it again
exit=4"

mk refused "approved .:acme/parent#4"; echo "acme/parent#4 refused" > "$LAB/case-refused/merges"
is "GitHub refuses the merge: refused, as before" "$(play refused)" "key=XX-5
error=acme/parent#4: GitHub refused the merge (GraphQL: Pull Request is not mergeable (mergePullRequest) (acme/parent))
exit=1"

mk lost "approved .:acme/parent#4"; echo "acme/parent#4 lost" > "$LAB/case-lost/merges"
is "a merge's answer is lost and the PR can't be read: unknown, never refused" "$(play lost | tail -1):$(play lost | grep -c "whether it went through can't be read")" "exit=4:1"

# 29 December (JSW-179): no answer in time, whether GitHub did it or not
mk late "approved app:acme/app#11
landing .:acme/parent#4
merging .:acme/parent#4
merged"; echo "acme/app#11 late" > "$LAB/case-late/merges"
is "a merge went through, its answer came too late: told as merged once, and the set lands" \
  "$(play late):$(grep -c 'merge acme/app#11' "$LAB/case-late/log")" "$H:1"

mk unmade "approved app:acme/app#11"; echo "acme/app#11 unmade" > "$LAB/case-unmade/merges"
is "a merge got no answer, and GitHub doesn't show it: unknown, named, asked once" "$(play unmade):$(grep -c merge "$LAB/case-unmade/log")" "key=XX-5
unanswered=merge acme/app#11 aaaaaaaaaaaa
error=acme/app#11: no answer from GitHub in 30 s (acme/app), and GitHub doesn't show it as merged: it may still go through, run it again
exit=4:1"

mk unmade2 "merging .:acme/parent#4"; echo "acme/parent#4 unmade" > "$LAB/case-unmade2/merges"
is "…the workspace's, once the members have merged before: never refused" "$(play unmade2 | tail -1)" "exit=4"

mk other "approved app:acme/app#11
merging .:acme/parent#4
merged"; echo "acme/app#11 other" > "$LAB/case-other/merges"
is "it merged meanwhile on another head: not told as this call's, read again" "$(play other | grep merged=)" "merged=. acme/parent#4 bbbbbbbbbbbb"

mk already "approved app:acme/app#11
merging .:acme/parent#4
merged"; echo "acme/app#11 already" > "$LAB/case-already/merges"
is "…the call itself ends well: the same, and whose it is" "$(play already | grep -E '^(merged|other)=')" "other=app acme/app#11 dddddddddddd ada
merged=. acme/parent#4 bbbbbbbbbbbb"

mk endswell "approved app:acme/app#11"; echo "acme/app#11 unread" > "$LAB/case-endswell/merges"
is "the call ends well and the PR can't be read back: unknown, named, never told as merged" "$(play endswell)" "key=XX-5
unanswered=merge acme/app#11 aaaaaaaaaaaa
error=acme/app#11: the merge call ended well, and whether it went through can't be read (HTTP 502 again), run it again
exit=4"

mk found "approved app:acme/app#11
landing .:acme/parent#4
merging .:acme/parent#4
merged"; echo yes > "$LAB/case-found/found"
is "the lander's push got no answer, and the next read finds its commit: named as landed, all landed" "$(play found)" "$H"

mk notfound "approved app:acme/app#11
landing .:acme/parent#4
unknown no answer from GitHub in 30 s (acme/parent)"; echo no > "$LAB/case-notfound/found"
is "…and the next read gets no answer either: unknown, the member named, the commit too" "$(play notfound)" "key=XX-5
merged=app acme/app#11 bbbbbbbbbbbb
unanswered=land acme/parent cccccccccccc
error=no answer from GitHub in 30 s (acme/parent): acme/app#11 merged, the rest of the set isn't known: run it again
exit=4"

mk rerun "merged"
is "a second run once all merged: merged, nothing merged again" "$(play rerun):$(grep -c merge "$LAB/case-rerun/log")" "key=XX-5
landed=-
notice=XX-5 ready-for-done
state=merged
exit=0:0"

mk rerun2 "landing .:acme/parent#4
merging .:acme/parent#4
merged"
is "a second run once some merged: the lander, then only what is left" "$(play rerun2 | grep merged=):$(tr '\n' ' ' < "$LAB/case-rerun2/log")" \
  "merged=. acme/parent#4 bbbbbbbbbbbb:land merge acme/parent#4 advance "

echo
echo "check-landing-ends: $PASS ok, $FAIL failed"
[ "$FAIL" -eq 0 ]
