#!/usr/bin/env bash
# check-stack.sh — the stack plugin's checks (plugins/stack, JSW-131): ./stack's own instance numbers (stack contract 4),
# run against the example's ./stack (skills/_shared/examples/vite-spa), and the plugin's scripts.
#
#   1. --instance auto: an issue's and a job's N is the lowest free of its kind's range, recorded by its owner file; a
#      checkout that holds one gets it again (idempotent, no --kind needed); no --kind, a bad one, the main checkout:
#      refused, recording nothing; status names none, stop and teardown have nothing to do.
#   2. start --instance auto ends on {"instance": N, "urls": …}, which answers; status's first line names N; teardown
#      refuses while it runs, then frees N (its logs stay), and the next checkout takes it.
#      Another existing checkout's N is neither torn down nor stopped (item 978), from a worktree or the main checkout; an
#      orphan's is stopped from anywhere. Without --instance, a worktree is refused (exit 2), naming --instance auto.
#   3. Concurrent auto bootstraps: many checkouts get distinct Ns; one checkout's many runs end on one N, every time.
#   4. A full range refuses (exit 2), recording nothing. A checkout holding two Ns refuses auto.
#   5. A bad resources.conf: a misaligned range names the nearest aligned block; overlapping ranges refuse.
#   6. The members: the main checkout's verbs read stack.d/stack.conf's MEMBERS; without it they refuse (stack contract 4),
#      never reading a STACK.md line instead.
#   7. clone and discard (stack.d/main.sh), on a scratch main checkout whose member is named unlike its path (ported
#      from jira-sdlc's former instance checks' section 9, review runs 694, 696 and 698).
#   8. stack-worktree.sh: the folder, a new branch, continue, a dirty worktree, reset once delivered (merged, or
#      squashed), a moved base merged in, a conflict refused, a local base ahead of origin, a diverged one, a member
#      refused, a delivered member change (its checkout follows the recorded pointer). And stack-build.sh (JSW-137),
#      the build's routine steps: copy (the example's lib.sh and main.sh, unchanged); member (added at the recorded
#      commit, its empty folder removed; an earlier run's put on stack/build, or kept when continuing); their refusals
#      (the main checkout, no submodule there, another branch, a member's stack/build holding commits nothing else has,
#      a checkout that isn't the main checkout's member's worktree).
#      stack-release.sh (JSW-143): stack-worktree.sh release; copy (the release templates, release-all.yml in a
#      workspace only, unchanged; refused in the main checkout, off stack/release, with no document, or with no
#      `Branches: .` line, JSW-147: the repo's own branches printed as the copied release.sh reads them, a member's never
#      asked of the workspace's document); member (the pair put in a member on stack/release while it lacks the pair or
#      its own document's `Branches: .` line, then current once its recorded commit has both, the copied release.sh
#      reading the member's branches from its folder); the short document of a project with nothing to run (present to
#      stack-worktree.sh, copied for). stack-survey.sh move (stack contract 4, JSW-151): a contract-3 stack's marker set to
#      4, main.sh and the release files copied again, refused without a valid stack.conf or in the main checkout; in a
#      member's checkout too. stack-survey.sh member (JSW-152): a member of MEMBERS with a valid stack.conf at its
#      recorded commit current and untouched; one with none put on stack/survey, its pin moved once the skill commits
#      its stack.conf there; a MEMBERS path with no submodule, the main checkout: refused.
#   9. stack-resources.sh: propose's default layout (ranges 2-31; PORTS_PER_INSTANCE the services rounded up to a power
#      of two, PORT_COUNT 32 x it), clear of another project's block, past a transient listener, ignoring the project's
#      own instances' listeners (--current), keeping its block when it still fits (--keep-base), a grown range; check's
#      rows (a shared prefix through STACK_CONFS, a misaligned range, a grown range, PORTS_PER_INSTANCE not a power of two, or not a number: abc, 08);
#      another project's PORT_BASE or PORT_COUNT not a number (item 504): check's other_conf FAIL row naming the file,
#      propose's refusal, never a bash error.
#  10. stack-trial.sh: its refusals (no ./stack, an older marker (contract 3's too), no MEMBERS, no resources.conf at the
#      root or in a member (stack_resources_at: a workspace reads its one member's), a shared port nothing listens on,
#      an option without its value), then the example's whole trial: TRIAL PASSED, its claim on N released; two trials
#      at once on two Ns; a status naming N on its second line fails; a project with an uninitialised vendored
#      submodule passes.
#  11. stack.d/stack.conf (stack contract 4): the stack-conf cases through _stack.sh's and main.sh's reader, the block
#      byte-identical in _stack.sh, the example's main.sh and release.sh.
#  12. Which processes and owner files are a stack's own: scripts/check-stack-processes.sh (item 978).
#
# Review run 706's: 1 (a build's only change a member pointer, section 8), 2 (item 468: other deleted worktrees kept
# by the trial, section 10). Review run 704's findings each have a case: 1 (a squash-delivered or moved base, section 8), 2 (a vendored
# submodule's git dir, section 7), 3 (section 10), 5 (a delivered member change, section 8). Finding 4 is the build
# skill's prose (state=continue goes to the trial with two fresh rounds): nothing here can run it.
#
# Node and Yarn are faked (yarn dev serves the checkout with python3's http.server), so nothing but bash, git, jq, curl,
# ss, setsid and python3 is needed. Runs against a scratch HOME: real instance homes are never touched.
#
# Usage:  bash scripts/check-stack.sh
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout.

set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
SP="$ROOT/plugins/stack/skills/_shared"
SCRIPTS="$SP/scripts"
EX="$SP/examples/vite-spa"

LAB=$(cd "$(mktemp -d)" && pwd -P)
export HOME="$LAB/home"; mkdir -p "$HOME"
cleanup() {   # every fake dev server a failed check left running, then the lab
  local f p
  for f in "$HOME"/.local/state/*/i*/run/*.pid "$HOME"/.local/state/stack-trials/*/home/run/*.pid; do
    [ -f "$f" ] || continue; p=$(cat "$f"); [[ $p =~ ^[0-9]+$ ]] && kill -KILL -- "-$p" 2>/dev/null
  done
  rm -rf "$LAB"
}
trap cleanup EXIT
export GIT_AUTHOR_NAME=check GIT_AUTHOR_EMAIL=check@localhost GIT_COMMITTER_NAME=check GIT_COMMITTER_EMAIL=check@localhost
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always   # local submodule URLs
unset STACK_INSTANCE_HOME STACK_MAIN_CHECKOUT STACK_WORKTREES_DIR STACK_BASE STACK_CONFS

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$2')"; fi; }
has() { if grep -q -- "$2" "$3"; then ok "$1"; else no "$1 (no '$2' in: $(tr '\n' ' ' < "$3"))"; fi; }

# Fake Node and Yarn: install makes node_modules (FAKE_YARN_EXIT fails it with that code); dev serves the checkout.
BIN="$LAB/bin"; mkdir -p "$BIN"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/node"
cat > "$BIN/yarn" <<'EOF'
#!/usr/bin/env bash
case ${1:-} in
  dev) shift; h=127.0.0.1 p=""
       while [ $# -gt 0 ]; do case $1 in --host) h=$2; shift 2 ;; --port) p=$2; shift 2 ;; *) shift ;; esac; done
       exec python3 -m http.server "$p" --bind "$h" ;;
  *) [ -z "${FAKE_YARN_EXIT:-}" ] || exit "$FAKE_YARN_EXIT"; mkdir -p node_modules && touch node_modules/.yarn-integrity ;;
esac
EOF
chmod +x "$BIN/node" "$BIN/yarn"

# A scratch main checkout of the example, and worktrees of it.
M="$LAB/m"; STATE="$HOME/.local/state/vitespa"
git init -q -b development "$M"
cp -a "$EX/stack" "$EX/stack.d" "$M/"
printf '.env.local\nnode_modules/\n.stack/\n' > "$M/.gitignore"; echo 'A=1' > "$M/.env.local"
git -C "$M" add -A; git -C "$M" commit -qm example
wt() { git -C "$M" worktree add -q --detach "$LAB/w/$1" HEAD >/dev/null 2>&1; printf '%s\n' "$LAB/w/$1"; }
st() { local d=$1; shift; (cd "$d" && NODE_BIN="$BIN" ./stack "$@"); }
owners() { grep -lx "$1" "$STATE"/i*/owner 2>/dev/null | sed 's|.*/i\([0-9]*\)/owner|\1|' | sort -n | paste -sd' ' -; }

echo "== 1. --instance auto: the lowest free N of the kind's range =="
A=$(wt a) B=$(wt b) J=$(wt j) F=$(wt f)
st "$A" bootstrap --instance auto --kind issue 2>"$LAB/err"; rc=$?
is "an issue: exit 0, the lowest free N of ISSUE_RANGE" "$rc:$(owners "$A")" 0:16
has "  …and it says so" "instance 16: this checkout's (issue)" "$LAB/err"
st "$B" bootstrap --instance auto --kind issue 2>/dev/null
is "the next checkout: the next free N" "$(owners "$B")" 17
st "$J" bootstrap --instance auto --kind job 2>/dev/null
is "a job: the lowest free N of JOB_RANGE" "$(owners "$J")" 4
st "$A" bootstrap --instance auto --kind issue 2>/dev/null; rc=$?
is "again: the same N, still one" "$rc:$(owners "$A")" 0:16
st "$A" bootstrap --instance auto 2>/dev/null; rc=$?
is "a checkout that holds one needs no --kind" "$rc:$(owners "$A")" 0:16
st "$F" bootstrap --instance auto 2>"$LAB/err"; rc=$?
is "none held, no --kind: refused (exit 2), nothing recorded" "$rc:$(owners "$F")" 2:
has "  …naming --kind" "needs --kind issue|job" "$LAB/err"
st "$F" bootstrap --instance auto --kind trial 2>/dev/null; rc=$?
is "a kind other than issue or job: refused" "$rc:$(owners "$F")" 2:
st "$F" bootstrap --kind issue 2>/dev/null; rc=$?
is "--kind without --instance auto: refused" "$rc" 2
st "$M" start --instance auto --kind issue 2>/dev/null; rc=$?
is "the main checkout: refused, nothing recorded" "$rc:$(owners "$M")" 2:
out=$(st "$F" status --instance auto 2>/dev/null); rc=$?
is "status of a checkout holding none: 'instance: none', exit 1" "$rc:$out" "1:instance: none"
st "$F" stop --instance auto 2>/dev/null; rc1=$?; st "$F" teardown --instance auto 2>/dev/null; rc2=$?
is "stop and teardown of a checkout holding none: nothing to do" "$rc1:$rc2" 0:0
(cd "$M" && STACK_INSTANCE_HOME="$LAB" NODE_BIN="$BIN" "$A/stack" status --instance auto >/dev/null 2>&1); rc=$?
is "auto with STACK_INSTANCE_HOME set: refused" "$rc" 2

echo "== 2. start, status, teardown frees N =="
out=$(st "$A" start --instance auto 2>"$LAB/err"); rc=$?; line=$(printf '%s\n' "$out" | tail -1)
is "start --instance auto: exit 0, its last line names the instance" "$rc:$(jq -r .instance <<<"$line" 2>/dev/null)" 0:16
url=$(jq -r '.urls["web app"]' <<<"$line" 2>/dev/null)
is "  …and its URL, from N's ports" "$url" "http://127.0.0.1:$((24000 + 15 * 1))"
is "  …which answers" "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url")" 200
out=$(st "$A" status --instance auto 2>/dev/null); rc=$?
is "status names it on its first line" "$rc:$(head -1 <<<"$out")" "0:instance: 16 (owner: $A)"
st "$A" teardown --instance auto 2>/dev/null; rc=$?
is "teardown while it runs: refused (exit 3), N kept" "$rc:$(owners "$A")" 3:16
st "$A" stop --instance auto 2>/dev/null; rc=$?
is "stop: exit 0" "$rc" 0
st "$A" teardown --instance auto 2>/dev/null; rc=$?
is "teardown: exit 0, N freed" "$rc:$(owners "$A")" 0:
[ -d "$STATE/i16/logs" ] && ok "  …its logs kept" || no "  …its logs are gone"
st "$A" teardown --instance auto 2>/dev/null; rc=$?
is "teardown again: nothing to do" "$rc" 0
C=$(wt c); st "$C" bootstrap --instance auto --kind issue 2>/dev/null
is "the next checkout takes the freed N" "$(owners "$C")" 16
st "$B" teardown --instance 17 2>/dev/null; rc=$?
is "teardown --instance N from its own checkout frees it too" "$rc:$(owners "$B")" 0:
st "$C" teardown --instance 4 2>/dev/null; rc=$?
is "another existing checkout's N: refused (exit 2), kept" "$rc:$(owners "$J")" 2:4
# item 978: stop, too, is refused for another existing checkout's N, and stops an orphan's
line=$(st "$J" start --instance auto 2>/dev/null | tail -1); url=$(jq -r '.urls["web app"]' <<<"$line")
answers() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url"; }
st "$C" stop --instance 4 2>"$LAB/err"; rc=$?
is "stop of another existing checkout's N, from a worktree: refused (exit 2), it runs on" "$rc:$(answers)" 2:200
has "  …naming that checkout" "instance 4 is $J's (its owner file): run ./stack stop there" "$LAB/err"
st "$M" stop --instance 4 2>/dev/null; rc=$?
is "  …from the main checkout: refused the same" "$rc:$(answers)" 2:200
st "$J" stop --instance 4 2>/dev/null; rc=$?
is "  …from its own: stopped" "$rc:$(answers)" 0:000
st "$J" start --instance auto >/dev/null 2>&1; mv "$J" "$J.gone"
st "$C" stop --instance 4 2>/dev/null; rc=$?
is "an orphan's N (its checkout gone): stopped from another worktree" "$rc:$(answers)" 0:000
mv "$J.gone" "$J"
# …and a verb without --instance is the main checkout's
for v in status stop bootstrap; do
  st "$C" $v >"$LAB/out" 2>"$LAB/err"; rc=$?
  is "$v without --instance in a worktree: refused (exit 2), naming --instance auto" \
    "$rc:$(cat "$LAB/out"):$(grep -c "./stack $v --instance auto is this one's" "$LAB/err")" 2::1
done
is "  …nothing made there" "$([ -e "$C/.stack" ] && echo made)" ""
is "status in the main checkout: its own" "$(st "$M" status 2>/dev/null | head -1)" "instance: main"

echo "== 3. concurrent auto bootstraps =="
rm -rf "$STATE"
for i in $(seq 1 12); do wt "p$i" >/dev/null; done
for i in $(seq 1 12); do st "$LAB/w/p$i" bootstrap --instance auto --kind issue >/dev/null 2>&1 & done
wait
got=$(for i in $(seq 1 12); do owners "$LAB/w/p$i"; done)
is "12 checkouts at once: each holds one N" "$(grep -c '^[0-9]*$' <<<"$got")" 12
is "  …all distinct" "$(sort -un <<<"$got" | grep -c .)" 12
is "  …the lowest twelve" "$(sort -n <<<"$got" | paste -sd' ' -)" "$(seq 16 27 | paste -sd' ' -)"
S=$(wt same); bad=0
for t in $(seq 1 10); do
  rm -rf "$STATE"
  for i in $(seq 1 6); do st "$S" bootstrap --instance auto --kind issue >/dev/null 2>&1 & done
  wait
  [ "$(owners "$S")" = 16 ] || bad=$((bad + 1))
done
is "one checkout, 6 runs at once, 10 times: one N each time" "$bad" 0

echo "== 4. a full range; two Ns held =="
rm -rf "$STATE"
small() { printf 'NAME_PREFIX=vitespa\nISSUE_RANGE=2-3\nPLAYGROUND_RANGE=4-7\nJOB_RANGE=8-15\nTRIAL_RANGE=16-31\nPORT_BASE=24000\nPORT_COUNT=1000\nPORTS_PER_INSTANCE=4\nMAIN_WEB_PORT=5173\n' > "$1/stack.d/resources.conf"; }
F1=$(wt f1) F2=$(wt f2) F3=$(wt f3); small "$F1"; small "$F2"; small "$F3"
st "$F1" bootstrap --instance auto --kind issue 2>/dev/null; st "$F2" bootstrap --instance auto --kind issue 2>/dev/null
is "two issues in 2-3" "$(owners "$F1") $(owners "$F2")" "2 3"
st "$F3" bootstrap --instance auto --kind issue 2>"$LAB/err"; rc=$?
is "a third: refused (exit 2), nothing recorded" "$rc:$(owners "$F3")" 2:
has "  …saying the range is full" "full: no free instance in the issue range 2-3" "$LAB/err"
G=$(wt g); mkdir -p "$STATE/i20" "$STATE/i21"; echo "$G" > "$STATE/i20/owner"; echo "$G" > "$STATE/i21/owner"
st "$G" status --instance auto >/dev/null 2>"$LAB/err"; rc=$?
is "a checkout holding two Ns: auto refused (exit 2)" "$rc" 2
has "  …naming them" "holds several instances (20 21)" "$LAB/err"
rm -rf "$STATE"

echo "== 5. a bad resources.conf =="
BC=$(wt bad)
sed -i 's/^ISSUE_RANGE=.*/ISSUE_RANGE=1-150/' "$BC/stack.d/resources.conf"
st "$BC" status 2>"$LAB/err" >/dev/null; rc=$?
is "a misaligned range: exit 2" "$rc" 2
has "  …naming the nearest aligned block" "ISSUE_RANGE (1-150) in stack.d/resources.conf isn't an aligned power-of-two block: the nearest is 64-127" "$LAB/err"
sed -i 's/^ISSUE_RANGE=.*/ISSUE_RANGE=16-31/; s/^PLAYGROUND_RANGE=.*/PLAYGROUND_RANGE=24-31/' "$BC/stack.d/resources.conf"
st "$BC" status 2>"$LAB/err" >/dev/null; rc=$?
is "overlapping ranges: exit 2" "$rc" 2
has "  …naming both" "PLAYGROUND_RANGE (24-31) overlaps ISSUE_RANGE (16-31)" "$LAB/err"

echo "== 6. the members: stack.d/stack.conf's MEMBERS (stack contract 4) =="
cp "$M/stack.d/stack.conf" "$LAB/stack.conf.keep"
sed -i '/^MEMBERS=/d' "$M/stack.d/stack.conf"
st "$M" update >/dev/null 2>"$LAB/err"; rc=$?
is "no MEMBERS: the main checkout's verbs refuse (exit 2)" "$rc" 2
has "  …saying so" "sets no MEMBERS" "$LAB/err"
printf 'Members: none\n' >> "$M/stack.d/STACK.md"; cp "$LAB/stack.conf.keep" "$M/stack.d/stack.conf"
printf 'MEMBERS=none\n' >> "$M/stack.d/stack.conf"
st "$M" update >/dev/null 2>"$LAB/err"; rc=$?
is "MEMBERS twice: refused (exit 2), never a STACK.md line read instead" "$rc:$(grep -c 'MEMBERS is set twice' "$LAB/err")" 2:1
rm "$M/stack.d/stack.conf"
st "$M" clone x >/dev/null 2>"$LAB/err"; rc=$?
is "no stack.d/stack.conf: refused too, naming the survey" "$rc:$(grep -c 'run /stack:survey' "$LAB/err")" 2:1
cp "$LAB/stack.conf.keep" "$M/stack.d/stack.conf"; sed -i '/^Members: none$/d' "$M/stack.d/STACK.md"

echo "== 7. clone and discard (stack.d/main.sh) =="
# A scratch main checkout of the example, its origin a bare repo, Node and Yarn faked (FAKE_YARN_EXIT fails the
# install step with that code). Its member lib is named libname in .gitmodules, and is in stack.d/stack.conf's
# MEMBERS. The homes are under the scratch HOME's ~/.local/state/vitespa.
X="$LAB/ex"; XS="$STATE"; mkdir -p "$X/wts"
git init -q --bare -b development "$X/origin.git"
git init -q -b development "$X/main"; git -C "$X/main" remote add origin "$X/origin.git"
cp -a "$EX/stack" "$EX/stack.d" "$X/main/"
sed -i 's/^MEMBERS=none$/MEMBERS=lib/' "$X/main/stack.d/stack.conf"
printf '.env.local\nnode_modules/\n.stack/\n' > "$X/main/.gitignore"; echo 'A=1' > "$X/main/.env.local"
# A member whose submodule name isn't its path (libname, at lib: git keys its git dir and settings by the name), its
# base trunk (its own stack.d/stack.conf's BASE_BRANCH, stack contract 4; .gitmodules names no branch), which origin
# has apart from development.
git init -q --bare -b development "$X/lib.git"; git init -q -b development "$X/libsrc"
git -C "$X/libsrc" commit -q --allow-empty -m lib; git -C "$X/libsrc" remote add origin "$X/lib.git"
git -C "$X/libsrc" push -q origin development 2>/dev/null
git -C "$X/libsrc" switch -q -c trunk; mkdir -p "$X/libsrc/stack.d"
printf 'MEMBERS=none\nBASE_BRANCH=trunk\nPRODUCTION_BRANCH=main\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$X/libsrc/stack.d/stack.conf"
git -C "$X/libsrc" add stack.d; git -C "$X/libsrc" commit -q -m trunk; git -C "$X/libsrc" push -q origin trunk 2>/dev/null
TRUNK=$(git -C "$X/libsrc" rev-parse HEAD)
# and a release tag on a commit no remote branch holds (as jira-sdlc-plugin's lab tags): never a playground's work
git -C "$X/libsrc" switch -q -c release; git -C "$X/libsrc" commit -q --allow-empty -m release-only
git -C "$X/libsrc" tag v9.9.9-lab.1; git -C "$X/libsrc" push -q origin v9.9.9-lab.1 2>/dev/null
git -C "$X/libsrc" switch -q trunk; git -C "$X/libsrc" branch -q -D release
git -C "$X/main" submodule add -q --name libname "$X/lib.git" lib 2>/dev/null; git -C "$X/main/lib" checkout -q trunk
# and a vendored submodule that isn't a member (not in MEMBERS): review run 704's finding 2
git init -q --bare -b development "$X/vendor.git"; git init -q -b development "$X/vendorsrc"
git -C "$X/vendorsrc" commit -q --allow-empty -m vendor; git -C "$X/vendorsrc" remote add origin "$X/vendor.git"
git -C "$X/vendorsrc" push -q origin development 2>/dev/null
git -C "$X/main" submodule add -q --name vendored "$X/vendor.git" vendor 2>/dev/null
git -C "$X/main" add -A; git -C "$X/main" commit -qm example; git -C "$X/main" push -q -u origin development 2>/dev/null
# racy: a playground's own ./stack whose first bootstrap finds its N taken meanwhile by another existing checkout;
# allraced: one whose every bootstrap does
fake_stack() { # fake_stack <branch> <the line deciding the race>
  git -C "$X/main" switch -q -c "$1" development
  printf '%s\n' '#!/usr/bin/env bash' 'h="$HOME/.local/state/vitespa/i$3"; mkdir -p "$h"' "$2" \
    '( set -C; pwd -P > "$h/owner" ) 2>/dev/null || exit 3' > "$X/main/stack"
  git -C "$X/main" commit -qam "$1"; git -C "$X/main" push -q origin "$1" 2>/dev/null; git -C "$X/main" switch -q development
}
fake_stack racy 'if [ ! -e "$h/../raced" ]; then touch "$h/../raced"; echo "$OTHER" > "$h/owner"; exit 3; fi'
fake_stack allraced 'echo "$OTHER" > "$h/owner"; exit 3'
xs() { (cd "$X/main" && NODE_BIN="$BIN" STACK_WORKTREES_DIR="${XWTS:-$X/wts}" ./stack "$@" 2>"$LAB/xs.err"); }
json_ok() { printf '%s' "$1" | jq -e . >/dev/null 2>&1 && echo valid || echo "invalid: $1"; }

mkdir -p "$XS/i8"; : > "$XS/i8/owner"   # left empty by a crash: free (item 978)
out=$(xs clone one); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "clone: exit 0, the lowest free N of PLAYGROUND_RANGE, one left with an empty owner file" "$rc:$(printf '%s' "$out" | jq -r .playground.instance)" 0:8
is "  …recorded for its worktree" "$(owners "$X/wts/worktree-playground-one")" 8
is "  …a member named unlike its path, cut from its own base (its own stack.conf's BASE_BRANCH)" \
  "$(git -C "$X/wts/worktree-playground-one/lib" rev-parse HEAD)" "$TRUNK"
# a step's own exit 3 is a failed bootstrap, never "N held": one N, a valid line, discard leaves no owner
out=$(FAKE_YARN_EXIT=3 xs clone two); rc=$?; line=$(printf '%s\n' "$out" | tail -1)
is "a bootstrap step exiting 3: clone exits 1" "$rc" 1
is "  …its line is valid JSON" "$(json_ok "$line")" valid
is "  …naming the one N it took" "$(printf '%s' "$line" | jq -r .playground.instance)" 9
is "  …which is the only one it holds" "$(owners "$X/wts/worktree-playground-two")" 9
is "  …no other N claimed" "$(ls "$XS" | grep -c '^i')" 2
is "  …the step's failure named, with its code" "$(grep -c '^::step-failed::Prepare node_modules (exit 3)' "$LAB/xs.err")" 1
xs discard two --confirm >/dev/null; rc=$?
is "  …discard --confirm removes it, and its owner file" "$rc:$(owners "$X/wts/worktree-playground-two"):$(ls "$XS"/i*/owner | wc -l | tr -d ' ')" "0::1"
# N held by another existing checkout (taken since free_n read it): the next free N
OTHER="$LAB/co/other"; mkdir -p "$OTHER"; export OTHER
out=$(xs clone three --base racy); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "N taken meanwhile by another checkout: the next free N" "$rc:$(printf '%s' "$out" | jq -r .playground.instance)" 0:10
is "  …the other's left as it is" "$(cat "$XS/i9/owner")" "$OTHER"
rm -f "$XS/i9/owner"
# every free N taken meanwhile: nothing made, refused (exit 2), no line outside the contract's shape
before=$(ls "$XS"/i*/owner | wc -l)
out=$(xs clone eleven --base allraced); rc=$?
is "every N taken meanwhile: clone refuses (exit 2), printing no line" "$rc:$out" "2:"
is "  …its worktree and branch taken back" \
  "$([ -e "$X/wts/worktree-playground-eleven" ] && echo wt):$(git -C "$X/main" branch --list playground/eleven):$(git -C "$X/main" worktree list | grep -c eleven)" "::0"
is "  …and it holds no N" "$(owners "$X/wts/worktree-playground-eleven")" ""
grep -lx "$OTHER" "$XS"/i*/owner | xargs rm -f; unset OTHER
is "  …(the other checkout's, removed, leave the homes as they were)" "$(ls "$XS"/i*/owner | wc -l)" "$before"
# the folder deleted by hand; discard finishes from the main checkout, and only that worktree's git entry goes
xs clone four >/dev/null; W4="$X/wts/worktree-playground-four"; N4=$(owners "$W4")
echo x > "$W4/x.txt"; git -C "$W4" add x.txt; git -C "$W4" commit -qm unpushed
xs clone five >/dev/null; rm -rf "$W4" "$X/wts/worktree-playground-five"
out=$(xs discard four); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "its folder gone: discard still sees the unpushed commit (exit 3)" "$rc:$out" '3:{"would_lose": {".": {"uncommitted": 0, "unpushed": 1}}}'
out=$(xs discard four --confirm); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "  …--confirm finishes from the main checkout" "$rc:$out" "0:{\"discarded\": {\"name\": \"four\", \"path\": \"$W4\", \"instance\": $N4}}"
is "  …its instance torn down, N free" "$([ -e "$XS/i$N4/owner" ] && echo held)" ""
is "  …its worktree and branch gone" "$(git -C "$X/main" worktree list | grep -c playground-four):$(git -C "$X/main" branch --list playground/four)" "0:"
is "  …another deleted worktree's git entry kept" "$(git -C "$X/main" worktree list | grep -c playground-five)" 1
# with the folder gone, a member's commits are in its git dir, modules/<its submodule name>, on any ref
gone() { # gone <name> <git commands in the member, ;-separated>: a clone, the member's commit, its folder deleted
  local w="$X/wts/worktree-playground-$1"
  xs clone "$1" >/dev/null; (cd "$w/lib" && eval "$2") >/dev/null 2>&1; rm -rf "$w"
}
LIB='{"would_lose": {"lib": {"uncommitted": 0, "unpushed": 1}}}'
gone six 'git commit -q --allow-empty -m on-the-branch'
out=$(xs discard six); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "folder gone: a member named unlike its path, its commit on the branch counted (exit 3)" "$rc:$out" "3:$LIB"
gone seven 'git switch -q --detach && git commit -q --allow-empty -m detached'
out=$(xs discard seven); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "folder gone: a member's commit on a detached HEAD counted (exit 3)" "$rc:$out" "3:$LIB"
gone eight 'git switch -q -c side && git commit -q --allow-empty -m side'
out=$(xs discard eight); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "folder gone: a member's commit on another branch counted (exit 3)" "$rc:$out" "3:$LIB"
out=$(xs discard eight --confirm); rc=$?
is "  …--confirm discards it" "$rc:$(git -C "$X/main" worktree list | grep -c playground-eight)" 0:0
W9="$X/wts/worktree-playground-nine"; xs clone nine >/dev/null
(cd "$W9/lib" && git switch -q -c side && git commit -q --allow-empty -m side && git switch -q playground/nine)
out=$(xs discard nine); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "folder there: a member's other local branch counted too (its git dir goes with the worktree)" "$rc:$out" "3:$LIB"
# a member's tags aren't counted (lib's origin has a release tag on no branch), its stash is
W12="$X/wts/worktree-playground-twelve"; xs clone twelve >/dev/null
is "  (the member's git dir has the release tag)" "$(git -C "$W12/lib" tag --list v9.9.9-lab.1)" v9.9.9-lab.1
out=$(xs discard twelve); rc=$?
is "an untouched playground: a commit held only by a tag isn't counted, discard exits 0" "$rc:$(printf '%s\n' "$out" | tail -1 | jq -r 'keys[0]')" 0:discarded
gone thirteen 'true'
out=$(xs discard thirteen); rc=$?
is "  …its folder gone too" "$rc:$(printf '%s\n' "$out" | tail -1 | jq -r 'keys[0]')" 0:discarded
gone fourteen 'echo x > stashed.txt && git add stashed.txt && git stash -q'
out=$(xs discard fourteen); rc=$?
is "folder gone: a member's stash counted (exit 3)" "$rc:$(printf '%s\n' "$out" | tail -1 | jq -r '.would_lose.lib.unpushed > 0')" 3:true
xs discard fourteen --confirm >/dev/null
# the root left on a detached HEAD, its folder deleted: its commit counted, then its own git entry removed
W15="$X/wts/worktree-playground-fifteen"; xs clone fifteen >/dev/null
git -C "$W15" switch -q --detach; git -C "$W15" commit -q --allow-empty -m detached-root; rm -rf "$W15"
out=$(xs discard fifteen); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "the root detached, its folder gone: its commit counted (exit 3)" "$rc:$out" '3:{"would_lose": {".": {"uncommitted": 0, "unpushed": 1}}}'
out=$(xs discard fifteen --confirm); rc=$?
is "  …--confirm removes its own git entry" \
  "$rc:$(git -C "$X/main" worktree list | grep -c playground-fifteen):$(ls "$(git -C "$X/main" rev-parse --path-format=absolute --git-common-dir)/worktrees" | grep -c fifteen)" 0:0:0
# a path git still lists (an older worktree, its folder deleted: here a playground converted to an issue, its
# branches renamed, with an unpushed member commit) is never a clone's to remove
WC="$X/wts/worktree-playground-conv"; xs clone conv >/dev/null
git -C "$WC/lib" commit -q --allow-empty -m issue-work; SHA=$(git -C "$WC/lib" rev-parse HEAD)
git -C "$WC/lib" branch -q -m playground/conv feature/XX-1-conv; git -C "$WC" branch -q -m playground/conv feature/XX-1-conv
ADM="$(git -C "$X/main" rev-parse --path-format=absolute --git-common-dir)/worktrees/worktree-playground-conv"
rm -rf "$WC"
kept() { echo "$(git -C "$X/main" worktree list | grep -c 'playground-conv .*feature/XX-1-conv'):$(git --git-dir="$ADM/modules/libname" --work-tree="$ADM/modules/libname" cat-file -t "$SHA" 2>&1)"; }
out=$(xs clone conv); rc=$?
is "the path still listed: clone refuses (exit 2) before making anything, naming it, printing no line" \
  "$rc:$out:$(grep -c "git still lists a worktree at $WC" "$LAB/xs.err")" "2::1"
is "  …the older worktree's entry and its member's commit kept" "$(kept)" 1:commit
is "  …no playground/conv branch made" "$(git -C "$X/main" branch --list playground/conv)" ""
out=$(xs clone conv --base nope); rc=$?
is "  …and one whose fetch would fail: refused the same, the entry and the commit kept" "$rc:$(kept)" 2:1:commit
out=$(xs clone fetchfail --base nope); rc=$?
is "a failed fetch, nothing listed there: exit 1, nothing made" \
  "$rc:$([ -e "$X/wts/worktree-playground-fetchfail" ] && echo wt):$(git -C "$X/main" branch --list playground/fetchfail):$(git -C "$X/main" worktree list | grep -c fetchfail)" "1:::0"
# STACK_WORKTREES_DIR written with ..: a detached root, its folder deleted, is still matched by its path
WD="$X/wts/worktree-playground-dotdot"; xs clone dotdot >/dev/null
git -C "$WD" switch -q --detach; git -C "$WD" commit -q --allow-empty -m detached-root; rm -rf "$WD"
out=$(XWTS="$X/wts/../wts" xs discard dotdot); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "STACK_WORKTREES_DIR with ..: the detached root found, its commit counted (exit 3)" "$rc:$out" '3:{"would_lose": {".": {"uncommitted": 0, "unpushed": 1}}}'
out=$(XWTS="$X/wts/../wts" xs discard dotdot --confirm); rc=$?
is "  …--confirm removes its own git entry" "$rc:$(git -C "$X/main" worktree list | grep -c playground-dotdot)" 0:0
# A submodule that isn't a member (review run 704, finding 2): clone leaves it uninitialised; one a stack checked out
# in a playground whose folder is gone is counted by discard, under its path, and never refused.
WV="$X/wts/worktree-playground-vend"; xs clone vend >/dev/null
is "clone leaves a submodule that isn't a member uninitialised" "$([ -e "$WV/vendor/.git" ] && echo initialised || echo empty)" empty
git -C "$WV" submodule update -q --init vendor 2>/dev/null; git -C "$WV/vendor" commit -q --allow-empty -m vendor-work; rm -rf "$WV"
out=$(xs discard vend); rc=$?; out=$(printf "%s\n" "$out" | tail -1)
is "folder gone, a vendored submodule's git dir in it: its unpushed commit counted (exit 3)" "$rc:$out" '3:{"would_lose": {"vendor": {"uncommitted": 0, "unpushed": 1}}}'
out=$(xs discard vend --confirm); rc=$?
is "  …--confirm discards it (no 'matches no member' refusal)" "$rc:$(git -C "$X/main" worktree list | grep -c playground-vend)" 0:0
gone ten 'true'
git init -q --bare "$(git -C "$X/main" rev-parse --path-format=absolute --git-common-dir)/worktrees/worktree-playground-ten/modules/stray"
out=$(xs discard ten --confirm); rc=$?
is "folder gone: a git dir matching no member's name refuses (exit 2), even with --confirm" \
  "$rc:$(git -C "$X/main" worktree list | grep -c playground-ten):$(grep -c 'modules/stray matches no submodule' "$LAB/xs.err")" 2:1:1
out=$(cd "$X/main" && ./stack stop --instance 8 2>&1); rc=$?
is "the main checkout won't stop an existing checkout's instance" "$rc" 2
# a failed read is never "nothing to lose"
chmod 000 "$X/wts/worktree-playground-three/.git"
xs discard three --confirm >/dev/null; rc=$?
chmod 644 "$X/wts/worktree-playground-three/.git"
is "can't read what would be lost: discard refuses (exit 2), the worktree stays" "$rc:$(git -C "$X/main" worktree list | grep -c playground-three)" 2:1
# The playgrounds this section leaves held fill PLAYGROUND_RANGE (8-15, eight): free their Ns (nothing of theirs runs),
# so section 10's trials can clone one.
is "  (the playgrounds left: the whole of PLAYGROUND_RANGE 8-15)" "$(ls "$XS"/i*/owner | wc -l | tr -d ' ')" 8
rm -f "$XS"/i*/owner

echo "== 8. stack-worktree.sh =="
SW="$SCRIPTS/stack-worktree.sh"
R="$LAB/r"; git init -q --bare -b development "$LAB/r.git"; git init -q -b development "$R"
git -C "$R" remote add origin "$LAB/r.git"; git -C "$R" commit -q --allow-empty -m base; git -C "$R" push -q -u origin development 2>/dev/null
swv() { sed -n "s/^$1=//p" "$LAB/sw.out"; }
sw() { (cd "$R" && bash "$SW" "$@") >"$LAB/sw.out" 2>"$LAB/sw.err"; }
sw survey; rc=$?
is "no worktrees folder: exit 3, naming it" "$rc:$(swv missing)" "3:$R-worktrees"
sw survey --create-dir; rc=$?
is "--create-dir: a new branch from the base (origin's)" "$rc:$(swv state):$(swv branch):$(swv base_ref)" "0:new:stack/survey:origin/development"
WS=$(swv worktree)
is "  …in its own worktree, on the branch" "$WS:$(git -C "$WS" branch --show-current)" "$R-worktrees/worktree-stack-survey:stack/survey"
is "  …the base has no document and no stack" "$(swv doc):$(swv stack)" "absent:none"
mkdir -p "$WS/stack.d"; printf 'Members: none\n' > "$WS/stack.d/STACK.md"; git -C "$WS" add stack.d; git -C "$WS" commit -qm survey
sw survey; rc=$?
is "a commit on it: the next run continues" "$rc:$(swv state):$(swv commits)" "0:continue:1"
echo dirt > "$WS/dirt"
sw survey; rc=$?
is "uncommitted work in the worktree: refused (exit 2)" "$rc:$(grep -c 'holds uncommitted work' "$LAB/sw.err")" 2:1
rm "$WS/dirt"
git -C "$R" merge -q --ff-only stack/survey; git -C "$R" push -q origin development 2>/dev/null
sw survey; rc=$?
is "delivered (in the base): cut again from it" "$rc:$(swv state):$(swv commits):$(swv doc)" "0:reset:0:present"
# Review run 704, finding 1: delivered by a squash, the branch is cut again; a base that moved on is merged in.
printf 'Members: none\n# v2\n' > "$WS/stack.d/STACK.md"; git -C "$WS" commit -qam v2
git -C "$R" merge -q --squash stack/survey >/dev/null; git -C "$R" commit -qm "survey (squashed)"; git -C "$R" push -q origin development 2>/dev/null
sw survey; rc=$?
is "delivered by a squash: cut again from the base" "$rc:$(swv state):$(swv commits):$(git -C "$WS" rev-parse HEAD)" "0:reset:0:$(git -C "$R" rev-parse HEAD)"
echo notes > "$WS/notes.txt"; git -C "$WS" add notes.txt; git -C "$WS" commit -qm notes
echo base > "$R/base.txt"; git -C "$R" add base.txt; git -C "$R" commit -qm base-moved; git -C "$R" push -q origin development 2>/dev/null
sw survey; rc=$?
is "the base moved on, the branch's work not delivered: continued, the base merged in" "$rc:$(swv state):$(swv merged)" "0:continue:yes"
is "  …the worktree is the base plus the branch's work" "$(cat "$WS/base.txt" "$WS/notes.txt" | paste -sd' ' -):$(git -C "$WS" status --porcelain)" "base notes:"
sw survey; rc=$?
is "  …and the next run has nothing to merge" "$rc:$(swv state):$(swv merged)" "0:continue:no"
printf 'Members: none\n# the branch\n' > "$WS/stack.d/STACK.md"; git -C "$WS" commit -qam branch-side; before=$(git -C "$WS" rev-parse HEAD)
printf 'Members: none\n# the base\n' > "$R/stack.d/STACK.md"; git -C "$R" commit -qam base-side; git -C "$R" push -q origin development 2>/dev/null
sw survey; rc=$?
is "a conflict with the moved base: refused (exit 2), naming the file" "$rc:$(grep -c 'conflicts with development (stack.d/STACK.md)' "$LAB/sw.err")" 2:1
is "  …the branch as it was, no merge left in progress" "$(git -C "$WS" rev-parse HEAD):$(git -C "$WS" status --porcelain)" "$before:"
git -C "$R" branch -q -D stack/survey 2>/dev/null; git -C "$R" worktree remove --force "$WS"
git -C "$R" commit -q --allow-empty -m local-only
sw build; rc=$?
is "the local base ahead of origin: read there, its commits counted" "$rc:$(swv base_ref):$(swv ahead):$(swv branch)" "0:development:1:stack/build"
git -C "$R" push -q -f origin "$(git -C "$R" commit-tree -p "$(git -C "$R" rev-parse HEAD~1)" -m elsewhere "$(git -C "$R" rev-parse HEAD^{tree})"):refs/heads/development" 2>/dev/null
sw build; rc=$?
is "the local base and origin's diverged: refused (exit 2)" "$rc:$(grep -c 'have diverged' "$LAB/sw.err")" 2:1
(cd "$X/main/lib" && bash "$SW" survey) >/dev/null 2>"$LAB/sw.err"; rc=$?
is "run inside a member: refused (exit 2)" "$rc:$(grep -c 'is a member of the workspace' "$LAB/sw.err")" 2:1
# Review run 704, finding 5: a build that changed a member (its worktree in the build's, as build's step 5 makes it),
# delivered as the lander does (the root's branch merged, the member's merged with a merge commit, the new pointer
# recorded): the next run's worktree is clean, its member at the pointer the base records.
xw() { (cd "$X/main" && bash "$SW" build --dir "$X/sw" --create-dir) >"$LAB/sw.out" 2>"$LAB/sw.err"; }
xw; rc=$?; WB=$(swv worktree)
is "build in a workspace: ready" "$rc:$(swv state)" 0:new
LSHA=$(git -C "$WB" ls-tree HEAD -- lib | awk '{print $3}')
sb() { bash "$SCRIPTS/stack-build.sh" "$@" >"$LAB/sb.out" 2>"$LAB/sb.err"; }
sb member "$WB" lib; rc=$?
is "stack-build.sh member: the member added in it, on stack/build at the commit the root records" \
  "$rc:$(cat "$LAB/sb.out"):$(git -C "$WB/lib" branch --show-current)" "0:member=lib action=added sha=$LSHA:stack/build"
echo change > "$WB/lib/stack-change.txt"; git -C "$WB/lib" add stack-change.txt; git -C "$WB/lib" commit -qm "member change"
git -C "$WB" add lib; git -C "$WB" commit -qm "stack build: lib at its stack/build"
git -C "$X/main" -c submodule.recurse=false merge -q --no-ff -m deliver stack/build
git -C "$X/main/lib" merge -q --no-ff -m "deliver lib" stack/build; MSHA=$(git -C "$X/main/lib" rev-parse HEAD)
git -C "$X/main" add lib; git -C "$X/main" commit -qm "land lib"
xw; rc=$?
is "the next run after a delivered member change: exit 0, reset" "$rc:$(swv state):$(grep -c 'holds uncommitted work' "$LAB/sw.err")" 0:reset:0
is "  …its member at the pointer the base records, the worktree clean" "$(git -C "$WB/lib" rev-parse HEAD):$(git -C "$WB" status --porcelain)" "$MSHA:"
echo wip > "$WB/lib/wip.txt"
xw; rc=$?
is "uncommitted work inside a member checked out in it: refused (exit 2)" "$rc:$(grep -c "$WB/lib holds uncommitted work" "$LAB/sw.err")" 2:1
rm "$WB/lib/wip.txt"
# Review run 706, finding 1: a build whose only change is a member pointer (step 5 reusing the member worktree), not
# delivered, while the base gets an unrelated commit: kept and continued, never taken for delivered; delivered only
# once the pointer the base records contains the branch's member commit.
sb member "$WB" lib; rc=$?
is "stack-build.sh member: an earlier run's member, detached at the recorded commit, put on stack/build there" \
  "$rc:$(cat "$LAB/sb.out"):$(git -C "$WB/lib" branch --show-current)" "0:member=lib action=switched sha=$MSHA:stack/build"
echo change2 > "$WB/lib/stack-change2.txt"
git -C "$WB/lib" add stack-change2.txt; git -C "$WB/lib" commit -qm "member change 2"; L2=$(git -C "$WB/lib" rev-parse HEAD)
git -C "$WB" add lib; git -C "$WB" commit -qm "stack build: lib at its stack/build"
git -C "$X/main" commit -q --allow-empty -m unrelated
xw; rc=$?
is "only a member pointer moved, the base on: continued (the base merged in), not reset" "$rc:$(swv state):$(swv merged)" 0:continue:yes
is "  …the root still records the branch's member commit, and the member keeps it" \
  "$(git -C "$WB" ls-tree HEAD -- lib | awk '{print $3}'):$(git -C "$WB/lib" rev-parse HEAD):$(git -C "$X/main/lib" rev-parse stack/build)" "$L2:$L2:$L2"
git -C "$X/main/lib" merge -q --no-ff -m "deliver lib 2" stack/build; M2=$(git -C "$X/main/lib" rev-parse HEAD)
git -C "$X/main" add lib; git -C "$X/main" commit -qm "land lib 2"
xw; rc=$?
is "  …delivered once the base's pointer contains it: reset" "$rc:$(swv state)" 0:reset
is "  …its member at the base's pointer" "$(git -C "$WB/lib" rev-parse HEAD):$(git -C "$WB" status --porcelain)" "$M2:"
# stack-build.sh (JSW-137): /stack:build's routine steps, one literal call each (no variable, loop or substitution of
# the model's own, which would stop for a permission prompt).
sb copy "$WB"; rc=$?
is "stack-build.sh copy: the example's lib.sh and main.sh into <W>/stack.d/" "$rc:$(cat "$LAB/sb.out")" "0:copied=stack.d/lib.sh stack.d/main.sh"
is "  …unchanged" "$(cmp -s "$EX/stack.d/lib.sh" "$WB/stack.d/lib.sh" && cmp -s "$EX/stack.d/main.sh" "$WB/stack.d/main.sh" && echo same)" same
git -C "$WB" checkout -q -- stack.d
sb copy "$X/main"; rc=$?
is "copy into the main checkout: refused (exit 2)" "$rc:$(grep -c 'is the main checkout' "$LAB/sb.err")" 2:1
sb copy "$WB" extra; rc=$?
is "copy with a stray argument: a usage error (exit 2)" "$rc" 2
sb member "$WB" lib; rc=$?
is "member after a reset (detached at the recorded commit): switched" "$rc:$(cat "$LAB/sb.out")" "0:member=lib action=switched sha=$M2"
sb member "$WB" lib; rc=$?
is "member again (a continuing run, on stack/build): kept" "$rc:$(cat "$LAB/sb.out")" "0:member=lib action=kept sha=$M2"
# Review run 747, finding 1: a member commit the root never recorded, then the worktree run again (its member detached
# at the recorded commit): making stack/build there would leave that commit on no ref, so it is refused, kept.
echo unrecorded > "$WB/lib/unrecorded.txt"; git -C "$WB/lib" add unrecorded.txt; git -C "$WB/lib" commit -qm unrecorded
U=$(git -C "$WB/lib" rev-parse HEAD)
xw; rc=$?
is "a member commit the root never recorded, the worktree run again: the member detached at the recorded commit" \
  "$rc:$(git -C "$WB/lib" branch --show-current):$(git -C "$WB/lib" rev-parse HEAD)" "0::$M2"
sb member "$WB" lib; rc=$?
is "  …member: refused (exit 2), its stack/build kept, the member left detached" \
  "$rc:$(grep -c 'holds commits neither' "$LAB/sb.err"):$(git -C "$X/main/lib" rev-parse stack/build):$(git -C "$WB/lib" branch --show-current)" "2:1:$U:"
git -C "$X/main/lib" branch -q -f stack/build "$M2"; git -C "$WB/lib" switch -q stack/build
sb member "$WB" nope; rc=$?
is "member at a path the root records no submodule at: refused (exit 2)" "$rc:$(grep -c 'records no submodule there' "$LAB/sb.err")" 2:1
git -C "$WB/lib" switch -q -c elsewhere
sb member "$WB" lib; rc=$?
is "member on another branch: refused (exit 2), left there" "$rc:$(git -C "$WB/lib" branch --show-current)" 2:elsewhere
git -C "$WB/lib" switch -q stack/build; git -C "$WB/lib" branch -q -D elsewhere
git -C "$X/main/lib" worktree remove --force "$WB/lib"
STRAY=$(git -C "$X/main/lib" commit-tree -p "$M2" -m stray "$(git -C "$X/main/lib" rev-parse "$M2^{tree}")")
git -C "$X/main/lib" branch -q -f stack/build "$STRAY"
sb member "$WB" lib; rc=$?
is "member (not checked out) whose stack/build holds a commit nothing else has: refused (exit 2), the branch kept" \
  "$rc:$(grep -c 'holds commits neither' "$LAB/sb.err"):$(git -C "$X/main/lib" rev-parse stack/build):$([ -e "$WB/lib/.git" ] && echo made)" "2:1:$STRAY:"
git -C "$X/main/lib" branch -q -f stack/build "$M2"
git clone -q "$X/main/lib" "$WB/lib" 2>/dev/null
sb member "$WB" lib; rc=$?
is "member checked out in <W> as a repo of its own (git submodule update): refused (exit 2)" \
  "$rc:$(grep -c "isn't a worktree of" "$LAB/sb.err")" 2:1
rm -rf "$WB/lib"; mkdir "$WB/lib"
sb member "$WB" lib; rc=$?
is "member's empty folder (git's, before it is checked out): removed, the worktree added" \
  "$rc:$(cat "$LAB/sb.out"):$(git -C "$WB" status --porcelain)" "0:member=lib action=added sha=$M2:"
# stack-release.sh (JSW-143): /stack:release's routine steps, in its worktree on stack/release.
TPL="$SP/release"
srl() { bash "$SCRIPTS/stack-release.sh" "$@" >"$LAB/srl.out" 2>"$LAB/srl.err"; }
(cd "$X/main" && bash "$SW" release --dir "$X/sw") >"$LAB/sw.out" 2>"$LAB/sw.err"; rc=$?; WR=$(swv worktree)
is "stack-worktree.sh release: stack/release, in its own worktree" \
  "$rc:$(swv branch):$(git -C "$WR" branch --show-current):$(basename "$WR")" "0:stack/release:stack/release:worktree-stack-release"
# The values first (stack contract 4): the workspace's own stack.conf (it names no member's branches), refused without
# its branches.
cp "$WR/stack.d/stack.conf" "$LAB/wr.conf"; sed -i '/^BASE_BRANCH=/d' "$WR/stack.d/stack.conf"
srl copy "$WR"; rc=$?
is "stack-release.sh copy with no BASE_BRANCH of its own: refused (exit 2), nothing copied" \
  "$rc:$(grep -c 'write stack.d/stack.conf first (/stack:survey): stack.d/stack.conf sets no BASE_BRANCH' "$LAB/srl.err"):$([ -e "$WR/.github" ] && echo copied)" "2:1:"
cp "$LAB/wr.conf" "$WR/stack.d/stack.conf"
srl copy "$WR"; rc=$?
is "stack-release.sh copy in a workspace (MEMBERS=lib): the pair, release.sh and release-all.yml, its own branches" \
  "$rc:$(paste -sd' ' "$LAB/srl.out")" \
  "0:copied=.github/workflows/cut-release.yml .github/workflows/release.yml .github/release/release.sh .github/workflows/release-all.yml release_all=yes base=development production=main"
is "  …which the copied release.sh reads the same" "$(cd "$WR" && bash .github/release/release.sh branches | paste -sd' ')" \
  "base=development production=main"
same=yes; for f in workflows/cut-release.yml workflows/release.yml workflows/release-all.yml release/release.sh; do
  cmp -s "$TPL/$(basename "$f")" "$WR/.github/$f" || same=no
done
is "  …each one the template's, release.sh executable" "$same:$([ -x "$WR/.github/release/release.sh" ] && echo x)" yes:x
srl copy "$X/main"; rc=$?
is "copy into the main checkout: refused (exit 2)" "$rc:$(grep -c 'is the main checkout' "$LAB/srl.err")" 2:1
srl copy "$WB"; rc=$?
is "copy into a worktree on another branch (stack/build): refused (exit 2)" "$rc:$(grep -c "isn't on stack/release" "$LAB/srl.err")" 2:1
RSHA=$(git -C "$WR" ls-tree HEAD -- lib | awk '{print $3}')
srl member "$WR" lib; rc=$?
is "member without the pair: put on stack/release at the recorded commit, the pair copied in" \
  "$rc:$(cat "$LAB/srl.out"):$(git -C "$WR/lib" branch --show-current):$(cmp -s "$TPL/release.yml" "$WR/lib/.github/workflows/release.yml" && echo same)" \
  "0:member=lib action=added sha=$RSHA:stack/release:same"
# The pair committed, but no stack.conf of its own (taken out here): not current (its own release.yml would refuse the
# merge).
git -C "$WR/lib" rm -q stack.d/stack.conf; git -C "$WR/lib" add .github; git -C "$WR/lib" commit -qm "stack release: the release workflows"
git -C "$WR" add .github lib; git -C "$WR" commit -qm "stack release: the release workflows (workspace)"
LSHA=$(git -C "$WR/lib" rev-parse HEAD)
srl member "$WR" lib; rc=$?
is "  …its pair committed, no stack.conf of its own: not current, kept on stack/release" "$rc:$(cat "$LAB/srl.out")" \
  "0:member=lib action=kept sha=$LSHA"
# The skill writes the member's own stack.conf (and its short document), its branches its own (trunk and stable here).
mkdir -p "$WR/lib/stack.d"
printf '# Stack: lib\n\nA library: nothing to run.\n' > "$WR/lib/stack.d/STACK.md"
printf 'MEMBERS=none\nBASE_BRANCH=trunk\nPRODUCTION_BRANCH=stable\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$WR/lib/stack.d/stack.conf"
git -C "$WR/lib" add stack.d; git -C "$WR/lib" commit -qm "lib: its branches"
git -C "$WR" add lib; git -C "$WR" commit -qm "lib's branches"
srl member "$WR" lib; rc=$?
is "  …again, its recorded commit has the pair and its own branches: current, left alone" "$rc:$(cat "$LAB/srl.out")" "0:member=lib action=current"
is "  …the copied release.sh reads them from the member's folder, not the workspace's stack.conf" \
  "$(cd "$WR" && bash .github/release/release.sh branches lib | paste -sd' ')" "base=trunk production=stable"
srl member "$WR" nope; rc=$?
is "member at a path the root records no submodule at: refused (exit 2)" "$rc:$(grep -c 'records no submodule there' "$LAB/srl.err")" 2:1
git -C "$X/main/lib" worktree remove --force "$WR/lib"; git -C "$X/main" worktree remove --force "$WR"
S1="$LAB/single1"; git init -q -b development "$S1"; mkdir -p "$S1/stack.d"
# The short document (JSW-147): a project with nothing to run, only its type, branches and release; its values in its
# stack.conf (stack contract 4).
printf '# Stack: single1\n\nWritten by /stack:survey: the short document (nothing to run).\n\n## What it is\n\nA library.\n\n## Changes\n\n- written\n' \
  > "$S1/stack.d/STACK.md"
printf 'MEMBERS=none\nBASE_BRANCH=trunk\nPRODUCTION_BRANCH=stable\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$S1/stack.d/stack.conf"; git -C "$S1" add stack.d; git -C "$S1" commit -qm survey
(cd "$S1" && bash "$SW" release --create-dir) >"$LAB/sw.out" 2>"$LAB/sw.err"; WS1=$(swv worktree)
is "stack-worktree.sh on a short document: present" "$(swv doc)" present
srl copy "$WS1"; rc=$?
is "copy in a single repo with the short document (MEMBERS=none): the pair and release.sh, no release-all.yml" "$rc:$(paste -sd' ' "$LAB/srl.out"):$([ -e "$WS1/.github/workflows/release-all.yml" ] && echo all)" \
  "0:copied=.github/workflows/cut-release.yml .github/workflows/release.yml .github/release/release.sh release_all=no base=trunk production=stable:"
sed -i '/^PRODUCTION_BRANCH=/d' "$WS1/stack.d/stack.conf"; printf 'Branches: . base=trunk production=stable\n' >> "$WS1/stack.d/STACK.md"
srl copy "$WS1"; rc=$?
is "copy with no PRODUCTION_BRANCH for the repo itself: refused (exit 2), never read from STACK.md" "$rc:$(grep -c 'sets no PRODUCTION_BRANCH' "$LAB/srl.err")" 2:1
git -C "$WS1" checkout -q -- stack.d/stack.conf stack.d/STACK.md
git -C "$WS1" rm -q stack.d/stack.conf
srl copy "$WS1"; rc=$?
is "copy with no stack.d/stack.conf: refused (exit 2), pointing at the survey" "$rc:$(grep -c 'run /stack:survey' "$LAB/srl.err")" 2:1
# stack-survey.sh move (stack contract 4, JSW-151): one survey moves a repo whole. A contract-3 stack's marker set to 4,
# its main.sh and its release files copied again; refused without a valid stack.conf, off stack/survey, in the main
# checkout.
ssv() { bash "$SCRIPTS/stack-survey.sh" "$@" >"$LAB/ssv.out" 2>"$LAB/ssv.err"; }
(cd "$X/main" && bash "$SW" survey --dir "$X/sw") >"$LAB/sw.out" 2>"$LAB/sw.err"; rc=$?; WV=$(swv worktree)
is "stack-worktree.sh survey: stack/survey, in its own worktree" "$rc:$(git -C "$WV" branch --show-current)" "0:stack/survey"
sed -i '2s/.*/# stack-contract: 3/' "$WV/stack"; echo '# an older copy' >> "$WV/stack.d/main.sh"
mkdir -p "$WV/.github/release" "$WV/.github/workflows"; echo old > "$WV/.github/release/release.sh"
cp "$WV/stack.d/stack.conf" "$LAB/wv.conf"; sed -i '/^RELEASE_BUMP=/d' "$WV/stack.d/stack.conf"
ssv move "$WV"; rc=$?
is "stack-survey.sh move with an invalid stack.conf: refused (exit 2), nothing changed" \
  "$rc:$(grep -c 'write stack.d/stack.conf first: stack.d/stack.conf sets no RELEASE_BUMP' "$LAB/ssv.err"):$(sed -n 2p "$WV/stack")" "2:1:# stack-contract: 3"
cp "$LAB/wv.conf" "$WV/stack.d/stack.conf"
ssv move "$WV"; rc=$?
is "  …valid: the marker 4, main.sh and the release files (a workspace's release-all.yml too) copied again" \
  "$rc:$(paste -sd' ' "$LAB/ssv.out")" \
  "0:moved=stack stack.d/main.sh .github/release/release.sh .github/workflows/cut-release.yml .github/workflows/release.yml .github/workflows/release-all.yml stack=3-moved members=lib"
same=yes; cmp -s "$EX/stack.d/main.sh" "$WV/stack.d/main.sh" || same=no
for f in workflows/cut-release.yml workflows/release.yml workflows/release-all.yml release/release.sh; do cmp -s "$TPL/$(basename "$f")" "$WV/.github/$f" || same=no; done
is "  …each the plugin's, release.sh executable, the marker on line 2" "$same:$([ -x "$WV/.github/release/release.sh" ] && echo x):$(sed -n 2p "$WV/stack")" "yes:x:# stack-contract: 4"
ssv move "$WV"; rc=$?
is "  …again: nothing to move" "$rc:$(paste -sd' ' "$LAB/ssv.out")" "0:moved= stack=4 members=lib"
sed -i '2s/.*/# stack-contract: 2/' "$WV/stack"; ssv move "$WV"
is "  …an older contract's marker: left for /stack:build" "$(sed -n 's/^stack=//p' "$LAB/ssv.out"):$(sed -n 2p "$WV/stack")" "older:# stack-contract: 2"
ssv move "$X/main"; rc=$?
is "stack-survey.sh move in the main checkout: refused (exit 2)" "$rc:$(grep -c 'is the main checkout' "$LAB/ssv.err")" 2:1
# stack-survey.sh member (JSW-152): a workspace's survey gives each member of MEMBERS its own stack.conf. lib's recorded
# commit has a valid one: current, untouched. vendor (made a member here, as a survey may decide) has none: put in the
# survey's worktree on stack/survey at its recorded commit, for the skill to write and commit there, its pointer moved.
LREC=$(git -C "$WV" ls-tree HEAD -- lib | awk '{print $3}')
ssv member "$WV"; rc=$?
is "stack-survey.sh member: a member with a valid stack.conf at its recorded commit is current" "$rc:$(paste -sd' ' "$LAB/ssv.out")" \
  "0:member=lib action=current"
is "  …untouched: not checked out in the worktree, no stack/survey branch, its pointer where it was" \
  "$([ -e "$WV/lib/.git" ] && echo checked-out):$(git -C "$X/main/lib" branch --list stack/survey):$(git -C "$WV" ls-tree HEAD -- lib | awk '{print $3}')" \
  "::$LREC"
sed -i 's/^MEMBERS=lib$/MEMBERS=lib vendor/' "$WV/stack.d/stack.conf"
VREC=$(git -C "$WV" ls-tree HEAD -- vendor | awk '{print $3}')
ssv member "$WV"; rc=$?
is "  …a member with none: put on stack/survey at the recorded commit, with what it has (no document, no ./stack)" \
  "$rc:$(paste -sd' ' "$LAB/ssv.out"):$(git -C "$WV/vendor" branch --show-current)" \
  "0:member=lib action=current member=vendor action=added sha=$VREC doc=absent stack=none:stack/survey"
# The skill's part: the member's own stack.conf (its branches its own), committed there, its pointer staged in the root.
mkdir -p "$WV/vendor/stack.d"
printf 'MEMBERS=none\nBASE_BRANCH=development\nPRODUCTION_BRANCH=main\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$WV/vendor/stack.d/stack.conf"
# a contract-3 ./stack of the member's own: move runs in the member's checkout too
printf '#!/usr/bin/env bash\n# stack-contract: 3\n' > "$WV/vendor/stack"
ssv move "$WV/vendor"; rc=$?
is "  …move in the member's checkout (its own contract-3 ./stack): moved to 4 with its own values" \
  "$rc:$(paste -sd' ' "$LAB/ssv.out"):$(sed -n 2p "$WV/vendor/stack")" "0:moved=stack stack=3-moved members=:# stack-contract: 4"
git -C "$WV/vendor" add stack stack.d; git -C "$WV/vendor" commit -qm "stack survey: vendor's stack.d/stack.conf"
git -C "$WV" add vendor stack.d/stack.conf; git -C "$WV" commit -qm "stack survey: the members' records"
VNEW=$(git -C "$WV/vendor" rev-parse HEAD)
is "  …the workspace's survey commit moves its pin to the member's stack/survey commit" \
  "$(git -C "$WV" ls-tree HEAD -- vendor | awk '{print $3}'):$(git -C "$X/main/vendor" rev-parse stack/survey)" "$VNEW:$VNEW"
ssv member "$WV"; rc=$?
is "  …again: both current, nothing moved" "$rc:$(paste -sd' ' "$LAB/ssv.out"):$(git -C "$WV" status --porcelain -- vendor lib)" \
  "0:member=lib action=current member=vendor action=current:"
sed -i 's/^MEMBERS=lib vendor$/MEMBERS=lib nope/' "$WV/stack.d/stack.conf"
ssv member "$WV"; rc=$?
is "  …a member path the worktree records no submodule at: refused (exit 2)" \
  "$rc:$(grep -c 'nope: .* records no submodule there' "$LAB/ssv.err")" 2:1
git -C "$WV" checkout -q -- stack.d/stack.conf
ssv member "$X/main"; rc=$?
is "  …in the main checkout: refused (exit 2)" "$rc:$(grep -c 'is the main checkout' "$LAB/ssv.err")" 2:1
ssv member "$WV" lib; rc=$?
is "  …with a stray argument: a usage error (exit 2)" "$rc" 2
git -C "$X/main/vendor" worktree remove --force "$WV/vendor"
git -C "$X/main" worktree remove --force "$WV"

echo "== 9. stack-resources.sh =="
SR="$SCRIPTS/stack-resources.sh"
# This machine's own listeners would move the proposed block: a fake ss reports only FAKE_SS_PORTS's (space-separated),
# docker none.
mkdir -p "$LAB/noss"
printf '#!/usr/bin/env bash\nfor p in ${FAKE_SS_PORTS:-}; do echo "LISTEN 0 4096 127.0.0.1:$p 0.0.0.0:*"; done\n' > "$LAB/noss/ss"
printf '#!/usr/bin/env bash\nexit 1\n' > "$LAB/noss/docker"
chmod +x "$LAB/noss/ss" "$LAB/noss/docker"
SR_PATH="$LAB/noss:$PATH"
srp() { PATH=$SR_PATH bash "$SR" "$@"; }
val() { sed -n "s/^$1=//p" <<<"$2"; }
# another project, on an older contract's layout: 3000 ports from 20000
printf 'NAME_PREFIX=other\nISSUE_RANGE=64-127\nPLAYGROUND_RANGE=128-191\nJOB_RANGE=192-223\nTRIAL_RANGE=224-239\nPORT_BASE=20000\nPORT_COUNT=3000\nPORTS_PER_INSTANCE=10\n' > "$LAB/other.conf"
out=$(srp propose --prefix newone --other "$LAB/other.conf"); rc=$?
is "propose: exit 0, the default layout" "$rc:$(grep -c -e '^ISSUE_RANGE=16-31$' -e '^PLAYGROUND_RANGE=8-15$' -e '^JOB_RANGE=4-7$' -e '^TRIAL_RANGE=2-3$' <<<"$out")" 0:4
is "  …one service: 1 port per instance, a block of 32" "$(val PORTS_PER_INSTANCE "$out"):$(val PORT_COUNT "$out")" 1:32
is "  …the first port block clear of the other project's (20000-22999)" "$(val PORT_BASE "$out")" 23008
printf '%s\n' "$out" > "$LAB/new.conf"
out=$(srp check "$LAB/new.conf" --other "$LAB/other.conf"); rc=$?
is "check of what it proposed: exit 0" "$rc:$(grep -c '| FAIL |' <<<"$out")" 0:0
got=""
for k in 1 2 3 4 5 8 9; do out=$(srp propose --prefix newone --services "$k"); got+="$k:$(val PORTS_PER_INSTANCE "$out"):$(val PORT_COUNT "$out") "; done
is "--services K: PORTS_PER_INSTANCE is K rounded up to a power of two, PORT_COUNT 32 x it" "$got" "1:1:32 2:2:64 3:4:128 4:4:128 5:8:256 8:8:256 9:16:512 "
out=$(srp propose --prefix newone --services 5); printf '%s\n' "$out" > "$LAB/five.conf"
out=$(srp check "$LAB/five.conf"); rc=$?
is "  …check of a proposed block of 5 services (256 ports): exit 0" "$rc:$(grep -c '^| port_block | OK |' <<<"$out")" 0:1
# a range grown into the next aligned block: only the port block grows
out=$(srp propose --prefix newone --services 3 --range ISSUE=32-63); rc=$?
is "--range ISSUE=32-63: that range, the others the defaults, a block of 64 x 4" \
  "$rc:$(val ISSUE_RANGE "$out"):$(val PLAYGROUND_RANGE "$out"):$(val PORT_COUNT "$out")" 0:32-63:8-15:256
printf '%s\n' "$out" > "$LAB/grown.conf"
out=$(srp check "$LAB/grown.conf"); rc=$?
is "  …check accepts the grown range" "$rc:$(grep -c '| FAIL |' <<<"$out")" 0:0
sed 's/^PORT_COUNT=.*/PORT_COUNT=128/' "$LAB/grown.conf" > "$LAB/short.conf"
out=$(srp check "$LAB/short.conf"); rc=$?
is "  …but not with the block it had before (252 ports needed, 128)" "$rc:$(grep -c '^| port_block | FAIL | 252 ports needed, PORT_COUNT gives 128 |' <<<"$out")" 1:1
out=$(srp propose --prefix newone --range ISSUE=24-47 2>&1); rc=$?
is "  …a misaligned --range: refused (exit 2), naming the nearest" "$rc:$(grep -c 'the nearest is 32-47' <<<"$out")" 2:1
srp propose --prefix newone --services 0 >/dev/null 2>&1; rc1=$?; srp propose --prefix newone --range BOGUS=1-1 >/dev/null 2>&1; rc2=$?
is "  …--services 0, an unknown kind: refused (exit 2)" "$rc1:$rc2" 2:2
sed 's/^PORTS_PER_INSTANCE=.*/PORTS_PER_INSTANCE=3/' "$LAB/new.conf" > "$LAB/three.conf"
out=$(srp check "$LAB/three.conf"); rc=$?
is "check: PORTS_PER_INSTANCE not a power of two fails port_block" "$rc:$(grep -c '^| port_block | FAIL | PORTS_PER_INSTANCE (3) is not a power of two' <<<"$out")" 1:1
got=""
for v in abc 08 0 -4 4x; do
  sed "s/^PORTS_PER_INSTANCE=.*/PORTS_PER_INSTANCE=$v/" "$LAB/new.conf" > "$LAB/bad.conf"
  out=$(srp check "$LAB/bad.conf" 2>&1); rc=$?
  got+="$v:$rc:$(grep -c "^| port_block | FAIL | PORTS_PER_INSTANCE ($v) is not a power of two" <<<"$out"):$(grep -c 'syntax error\|value too great\|unbound' <<<"$out") "
done
is "  …abc, 08, 0, -4, 4x: a port_block FAIL row before any arithmetic (no bash error, exit 1)" "$got" "abc:1:1:0 08:1:1:0 0:1:1:0 -4:1:1:0 4x:1:1:0 "
sed 's/^PORT_BASE=.*/PORT_BASE=020000/' "$LAB/new.conf" > "$LAB/bad.conf"; out=$(srp check "$LAB/bad.conf" 2>&1); rc1=$?
r1=$(grep -c '^| port_block | FAIL | PORT_BASE (020000) is not a positive decimal integer' <<<"$out")
sed 's/^PORT_COUNT=.*/PORT_COUNT=many/' "$LAB/new.conf" > "$LAB/bad.conf"; out=$(srp check "$LAB/bad.conf" 2>&1); rc2=$?
r2=$(grep -c '^| port_block | FAIL | PORT_COUNT (many) is not a positive decimal integer' <<<"$out")
is "  …a PORT_BASE of 020000 or a PORT_COUNT of 'many': a port_block FAIL row too" "$rc1:$r1:$rc2:$r2" 1:1:1:1
# Item 504: another project's file with a PORT_BASE or PORT_COUNT that isn't a number: a row naming it, never a bash error.
printf 'NAME_PREFIX=badbase\nPORT_BASE=abc\nPORT_COUNT=100\n' > "$LAB/badbase.conf"
printf 'NAME_PREFIX=badcount\nPORT_BASE=26000\nPORT_COUNT=08\n' > "$LAB/badcount.conf"
out=$(STACK_CONFS="$LAB/badbase.conf:$LAB/badcount.conf" srp check "$LAB/new.conf" 2>&1); rc=$?
is "check, another project's PORT_BASE abc and PORT_COUNT 08 (STACK_CONFS): an other_conf FAIL row naming each file, the rest of the table, exit 1" \
  "$rc:$(grep -c "^| other_conf | FAIL | $LAB/badbase.conf: PORT_BASE (abc) is not a positive decimal integer" <<<"$out"):$(grep -c "^| other_conf | FAIL | $LAB/badcount.conf: PORT_COUNT (08) is not a positive decimal integer" <<<"$out"):$(grep -c -e '^| keys | OK' -e '^| port_block | OK' -e '^| others | INFO | 2 other' <<<"$out"):$(grep -c 'syntax error\|value too great\|unbound\|invalid arithmetic' <<<"$out")" \
  1:1:1:3:0
out=$(srp check "$LAB/new.conf" --other "$LAB/badbase.conf" 2>&1); rc=$?
is "  …through --other too" "$rc:$(grep -c "^| other_conf | FAIL | $LAB/badbase.conf" <<<"$out")" 1:1
out=$(srp propose --prefix newone --other "$LAB/badcount.conf" 2>&1); rc=$?
is "  …propose refuses (exit 2), naming the file, no bash error" \
  "$rc:$(grep -c "another project's resources.conf, $LAB/badcount.conf: PORT_COUNT (08)" <<<"$out"):$(grep -c 'syntax error\|value too great\|invalid arithmetic' <<<"$out")" 2:1:0
sed 's/^PORT_BASE=.*/PORT_BASE=x1/' "$LAB/new.conf" > "$LAB/badcur.conf"
out=$(srp propose --prefix newone --current "$LAB/badcur.conf" 2>&1); rc=$?
is "  …and a --current file whose PORT_BASE isn't a number: refused (exit 2), no bash error" \
  "$rc:$(grep -c 'must be positive decimal integers' <<<"$out"):$(grep -c 'syntax error\|value too great\|invalid arithmetic' <<<"$out")" 2:1:0
# a transient listener (an editor's) in the first candidate block moves the block on
out=$(FAKE_SS_PORTS="20010" srp propose --prefix newone); rc=$?
is "a lone listener in the first block (20010): moved on to the next, exit 0" "$rc:$(val PORT_BASE "$out")" 0:20032
# the project's own instances listening in its current block are its own, not a clash; its own file is never another's
printf 'NAME_PREFIX=mine\nISSUE_RANGE=64-127\nPLAYGROUND_RANGE=128-191\nJOB_RANGE=192-223\nTRIAL_RANGE=224-239\nPORT_BASE=20000\nPORT_COUNT=3000\nPORTS_PER_INSTANCE=10\nMAIN_WEB_PORT=5173\n' > "$LAB/mine.conf"
out=$(FAKE_SS_PORTS="20005 20630 21270" STACK_CONFS="$LAB/mine.conf" srp propose --prefix mine 2>&1); rc=$?
is "the project's own file in STACK_CONFS, without --current: its prefix refused (exit 1)" "$rc" 1
out=$(FAKE_SS_PORTS="20005 20630 21270" STACK_CONFS="$LAB/mine.conf" srp propose --prefix mine --current "$LAB/mine.conf"); rc=$?
is "  …with --current: exit 0, its own instances' listeners ignored, the first block taken" "$rc:$(val PORT_BASE "$out")" 0:20000
out=$(FAKE_SS_PORTS="20005 20630 21270" srp propose --prefix mine); rc=$?
is "  …(the same listeners, not its own: the block moves past 20005)" "$rc:$(val PORT_BASE "$out")" 0:20032
# --keep-base: a contract-3 stack's block is kept when the new one fits there, else a new one
printf 'NAME_PREFIX=mine\nISSUE_RANGE=16-31\nPLAYGROUND_RANGE=8-15\nJOB_RANGE=4-7\nTRIAL_RANGE=2-3\nPORT_BASE=21000\nPORT_COUNT=32\nPORTS_PER_INSTANCE=1\n' > "$LAB/mine3.conf"
out=$(FAKE_SS_PORTS="21015" srp propose --prefix mine --services 3 --current "$LAB/mine3.conf" --keep-base); rc=$?
is "--keep-base: past the headroom (3 services), the block kept where the larger one fits" "$rc:$(val PORT_BASE "$out"):$(val PORT_COUNT "$out")" 0:21000:128
printf 'NAME_PREFIX=near\nISSUE_RANGE=16-31\nPLAYGROUND_RANGE=8-15\nJOB_RANGE=4-7\nTRIAL_RANGE=2-3\nPORT_BASE=21100\nPORT_COUNT=32\nPORTS_PER_INSTANCE=1\n' > "$LAB/near.conf"
out=$(srp propose --prefix mine --services 5 --current "$LAB/mine3.conf" --keep-base --other "$LAB/near.conf"); rc=$?
is "  …a larger one that would overlap another project's: a new block" "$rc:$(val PORT_BASE "$out")" 0:20000
srp propose --prefix mine --keep-base >/dev/null 2>&1; rc=$?
is "  …--keep-base without --current: refused (exit 2)" "$rc" 2
sed 's/^NAME_PREFIX=.*/NAME_PREFIX=other/' "$LAB/new.conf" > "$LAB/same.conf"
out=$(PATH=$SR_PATH STACK_CONFS="$LAB/other.conf" bash "$SR" check "$LAB/same.conf"); rc=$?
is "another project's prefix, found through STACK_CONFS: FAIL (exit 1)" "$rc:$(grep -c '^| name_prefix | FAIL |' <<<"$out")" 1:1
sed 's/^ISSUE_RANGE=.*/ISSUE_RANGE=20-31/' "$LAB/new.conf" > "$LAB/mis.conf"
out=$(srp check "$LAB/mis.conf"); rc=$?
is "a misaligned range: the keys row fails" "$rc:$(grep -c '^| keys | FAIL | ISSUE_RANGE (20-31) is not an aligned power-of-two block: the nearest is 24-31 |' <<<"$out")" 1:1
out=$(srp propose --prefix other --other "$LAB/other.conf" 2>&1); rc=$?
is "propose refuses another project's prefix" "$rc" 1
timeout 10 bash "$SR" propose --prefix >/dev/null 2>&1; rc=$?
is "an option without its value: usage (exit 2), never a loop (item 464)" "$rc" 2

echo "== 10. stack-trial.sh =="
ST="$SCRIPTS/stack-trial.sh"
T="$LAB/t"; git init -q -b development "$T"; git -C "$T" commit -q --allow-empty -m empty
tr_run() { (cd "$T" && NODE_BIN="$BIN" bash "$ST" "$@") >"$LAB/tr.out" 2>"$LAB/tr.err"; }
tr_run; rc=$?
is "no ./stack: refused (exit 2)" "$rc:$(tail -1 "$LAB/tr.out")" "2:TRIAL FAILED: refused: HEAD has no ./stack"
(cd "$T" && timeout 10 bash "$ST" --ref) >/dev/null 2>&1; rc=$?
is "an option without its value: usage (exit 2), never a loop (item 464)" "$rc" 2
cp -a "$EX/stack" "$EX/stack.d" "$T/"; sed -i '2s/.*/# stack-contract: 2/' "$T/stack"
git -C "$T" add -A; git -C "$T" commit -qm old
tr_run; rc=$?
is "an older marker: refused (exit 2)" "$rc:$(grep -c "has no '# stack-contract: 4' on line 2" "$LAB/tr.out")" 2:1
sed -i '2s/.*/# stack-contract: 3/' "$T/stack"; git -C "$T" commit -qam contract3
tr_run; rc=$?
is "contract 3's marker: refused too (exit 2: /stack:survey moves it)" "$rc:$(grep -c "has no '# stack-contract: 4' on line 2" "$LAB/tr.out")" 2:1
cp "$EX/stack" "$T/stack"; sed -i '/^MEMBERS=/d' "$T/stack.d/stack.conf"; git -C "$T" commit -qam marker
tr_run; rc=$?
is "no MEMBERS in stack.d/stack.conf: refused (exit 2)" "$rc:$(grep -c "stack.d/stack.conf at HEAD sets no MEMBERS" "$LAB/tr.out")" 2:1
cp "$EX/stack.d/stack.conf" "$T/stack.d/stack.conf"; git -C "$T" rm -q stack.d/resources.conf; git -C "$T" commit -qam no-resources
tr_run; rc=$?
is "no stack.d/resources.conf, and no member with one: refused (exit 2)" "$rc:$(grep -c "no stack.d/resources.conf at HEAD" "$LAB/tr.out")" 2:1
git -C "$T" checkout -q HEAD~1 -- stack.d/resources.conf
echo 'SHARED_PORTS=1' >> "$T/stack.d/resources.conf"; git -C "$T" commit -qam shared
tr_run; rc=$?
is "a shared port nothing listens on: refused (exit 2)" "$rc:$(grep -c 'nothing listens on the main checkout.s shared port(s) 1' "$LAB/tr.out")" 2:1
[ ! -d "$HOME/.local/state/stack-trials" ] && ok "  …the refusals made no run folder" || no "  …a refusal made a run folder: $(ls "$HOME/.local/state/stack-trials")"
# The example's whole trial, in M (the example, committed): the instance's lifecycle, then clone, discard and update.
git -C "$M" checkout -q -- stack.d 2>/dev/null; git -C "$M" status --porcelain | grep -q . && no "M is dirty: $(git -C "$M" status --porcelain)"
(cd "$M" && NODE_BIN="$BIN" timeout 600 bash "$ST") >"$LAB/tr.out" 2>"$LAB/tr.err"; rc=$?
is "the example's trial: TRIAL PASSED (exit 0)" "$rc:$(tail -1 "$LAB/tr.out")" "0:TRIAL PASSED"
[ "$rc" = 0 ] || cat "$LAB/tr.out"
is "  …its status step named the instance" "$(grep -c '^| status | OK |' "$LAB/tr.out")" 1
is "  …and the main checkout's verbs ran" "$(grep -c -e '^| clone | OK' -e '^| discard | OK' -e '^| update | OK' "$LAB/tr.out")" 3
is "  …its claim on N released" "$(ls "$STATE" 2>/dev/null | grep -c '^i[23]$')" 0
# Two trials started together take two Ns (item 466: each claims its N in the usual home, which the other reads).
(cd "$M" && NODE_BIN="$BIN" timeout 600 bash "$ST") >"$LAB/tr1.out" 2>"$LAB/tr1.err" &
(cd "$M" && NODE_BIN="$BIN" timeout 600 bash "$ST") >"$LAB/tr2.out" 2>"$LAB/tr2.err" &
wait
n1=$(sed -n 's/.* as instance \([0-9]*\) .*/\1/p' "$LAB/tr1.err" | head -1); n2=$(sed -n 's/.* as instance \([0-9]*\) .*/\1/p' "$LAB/tr2.err" | head -1)
is "two trials at once: both pass" "$(tail -1 "$LAB/tr1.out"):$(tail -1 "$LAB/tr2.out")" "TRIAL PASSED:TRIAL PASSED"
[ -n "$n1" ] && [ "$n1" != "$n2" ] && ok "  …on two Ns ($n1, $n2)" || no "  …on one N: '$n1' and '$n2'"
# The status step reads the first line only (review run 704's non-blocking point).
cp -a "$EX/stack" "$EX/stack.d" "$T/"
sed -i '/printf .instance: %s (owner: %s)/i\      echo "a header line"' "$T/stack"
grep -q "a header line" "$T/stack" || no "the status variant wasn't made"
printf '.env.local\nnode_modules/\n.stack/\n' > "$T/.gitignore"; echo 'A=1' > "$T/.env.local"; git -C "$T" add -A; git -C "$T" commit -qm status-second-line
tr_run; rc=$?
is "status naming the instance on its second line: TRIAL FAILED: status" "$rc:$(tail -1 "$LAB/tr.out")" "1:TRIAL FAILED: status"
# Review run 704, finding 3: a vendored submodule (not a member) never initialised in the main checkout.
V="$LAB/v"; git init -q --bare -b development "$LAB/vend.git"; git init -q -b development "$LAB/vendsrc"
git -C "$LAB/vendsrc" commit -q --allow-empty -m v; git -C "$LAB/vendsrc" push -q "$LAB/vend.git" development 2>/dev/null
git init -q -b development "$LAB/vsrc"; cp -a "$EX/stack" "$EX/stack.d" "$LAB/vsrc/"
printf '.env.local\nnode_modules/\n.stack/\n' > "$LAB/vsrc/.gitignore"
git -C "$LAB/vsrc" submodule add -q "$LAB/vend.git" vendor 2>/dev/null; git -C "$LAB/vsrc" add -A; git -C "$LAB/vsrc" commit -qm vendored
git clone -q "$LAB/vsrc" "$V"; echo 'A=1' > "$V/.env.local"
is "  (its vendored submodule isn't initialised)" "$([ -e "$V/vendor/.git" ] && echo initialised || echo empty)" empty
(cd "$V" && NODE_BIN="$BIN" timeout 600 bash "$ST") >"$LAB/tr.out" 2>"$LAB/tr.err"; rc=$?
is "the trial of a project with an uninitialised vendored submodule: TRIAL PASSED" "$rc:$(tail -1 "$LAB/tr.out")" "0:TRIAL PASSED"
[ "$rc" = 0 ] || cat "$LAB/tr.out"
# Item 468 (review run 706, finding 2): the trial removes only its own worktrees. Another deleted worktree, holding an
# unpushed commit, of the root and of a member, keeps its git entry (a blanket prune would drop it, and the commit).
git -C "$X/main" worktree add -q --detach "$LAB/gone-root" HEAD 2>/dev/null
git -C "$LAB/gone-root" commit -q --allow-empty -m unpushed-root; rm -rf "$LAB/gone-root"
git -C "$X/main/lib" worktree add -q --detach "$LAB/gone-member" HEAD 2>/dev/null
git -C "$LAB/gone-member" commit -q --allow-empty -m unpushed-member; rm -rf "$LAB/gone-member"
(cd "$X/main" && NODE_BIN="$BIN" timeout 600 bash "$ST") >"$LAB/tr.out" 2>"$LAB/tr.err"; rc=$?
is "a workspace's trial (a member checked out in its checkout): TRIAL PASSED" "$rc:$(tail -1 "$LAB/tr.out")" "0:TRIAL PASSED"
[ "$rc" = 0 ] || cat "$LAB/tr.out"
is "  …another deleted worktree's entry kept, in the root and in the member" \
  "$(git -C "$X/main" worktree list | grep -c gone-root):$(git -C "$X/main/lib" worktree list | grep -c gone-member)" 1:1
is "  …and the trial's own entries gone" \
  "$(git -C "$X/main" worktree list | grep -c stack-trials):$(git -C "$X/main/lib" worktree list | grep -c stack-trials)" 0:0
# stack_resources_at (stack contract 4): a workspace whose instances are a member's has no resources.conf of its own;
# the trial (and a host's resources page) reads the one member's that has one.
sra() { ( . "$SCRIPTS/_stack.sh"; stack_resources_at "$X/main" "$1" "$LAB/sra.conf" lib ) 2>"$LAB/sra.err"; }
is "stack_resources_at: the root's own, when it has one" "$(sra HEAD):$(cmp -s "$LAB/sra.conf" "$X/main/stack.d/resources.conf" && echo same)" "stack.d/resources.conf:same"
cp "$X/main/stack.d/resources.conf" "$X/main/lib/stack.d/resources.conf"
git -C "$X/main/lib" add stack.d; git -C "$X/main/lib" commit -qm resources
git -C "$X/main" rm -q stack.d/resources.conf; git -C "$X/main" add lib; git -C "$X/main" commit -qm "the member's resources"
is "  …none at the root: the one member's that has one" "$(sra HEAD):$(cmp -s "$LAB/sra.conf" "$X/main/lib/stack.d/resources.conf" && echo same)" \
  "lib/stack.d/resources.conf:same"
is "  …none at the root and no member named with one: refused (exit 2)" \
  "$( ( . "$SCRIPTS/_stack.sh"; stack_resources_at "$X/main" HEAD "$LAB/sra.conf" ) 2>&1 >/dev/null; echo "rc=$?")" \
  "stack: no stack.d/resources.conf at the root or in a member
rc=2"

echo "== 11. stack.d/stack.conf (stack contract 4): the cases, through each copy of the reader =="
# One block, stackconf_read, byte-identical in _stack.sh, the example's main.sh (copied unchanged into every stack) and release.sh;
# its cases are contracts/stack-conf.txt (check-release.sh runs them through release.sh, check-contracts.sh through
# jira-sdlc's readers).
for f in "$SCRIPTS/_stack.sh" "$EX/stack.d/main.sh"; do
  while IFS= read -r line; do
    case $line in "ok "*) ok "${f#"$ROOT"/}: ${line#ok }" ;; *) no "${f#"$ROOT"/}: ${line#FAIL }" ;; esac
  done < <(bash "$ROOT/scripts/lib/stack-conf-cases.sh" "$f")
done
while IFS= read -r line; do
  case $line in "ok "*) ok "${line#ok }" ;; *) no "${line#FAIL }" ;; esac
done < <(bash "$ROOT/scripts/lib/stack-conf-cases.sh" --same "$SCRIPTS/_stack.sh" "$EX/stack.d/main.sh" "$SP/release/release.sh")

echo "== 12. which processes and owner files are a stack's own (item 978) =="
while IFS= read -r line; do
  case $line in "  ok "*) ok "${line#  ok    }" ;; "  FAIL "*) no "${line#  FAIL  }" ;; *) printf '%s\n' "$line" ;; esac
done < <(bash "$ROOT/scripts/check-stack-processes.sh" "$EX/stack.d/lib.sh" | sed '$d')

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
