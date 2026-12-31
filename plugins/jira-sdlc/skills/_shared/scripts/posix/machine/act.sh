# machine/act.sh — the story machine's verbs (stories-spec.md §5, §12): sourced by repos.sh.
#
#   next <KEY>     collect, decide, print one issue's state and next action (contracts/repos-next.txt)
#   story <KEY>    the same for a story, its features, its waits and findings (contracts/repos-story.txt)
#   advance <KEY>  collect, decide, then, under the story's lock, perform every due who=script action whose
#                  command exists at this step of the build (§17 step 2): cut the story's branch, cut a ready
#                  feature (its branch from the current story branch, its worktree, its members), cut the
#                  story's worktree for QA (from origin's story branch, never a stale local one), and correct
#                  a feature's parentbranch cache from Jira, and run the lander (machine/land.sh, JSW-88) for the
#                  issue, or any feature of its story, in state landing: a crash between a member merge and the
#                  pointers is finished here. It reads again after acting, up to three rounds, so a feature that
#                  became ready is cut in the same run. And refresh (machine/refresh.sh, JSW-89) where the rules ask
#                  the script for it: the story before a ready feature is cut (R1: whatever it finds, the cut
#                  proceeds from the current story branch), a feature behind its story's branch once no run holds its
#                  worktree (R2), the story before QA (R4). Never R5: that is the Land's (repos.sh land), never on
#                  every push to development. A refresh feature created ends the step (the next read finds it
#                  through the machine's record). Last, the Jira reconcile (JSW-91, stories-spec §11, D9): on a complete
#                  read of what the acts left, each issue of the read (the issue; a story and every feature) whose
#                  Jira status disagrees with its state is moved, In Progress or In Review only, so a run that
#                  stopped between a step and its own Jira move is repaired here; nothing ever moves an issue to
#                  Done, or out of it, or out of a status of the team's own: a merged one gets a "ready for Done"
#                  notice instead. An unknown read changes nothing (exit 4); a held lock changes nothing (exit 1).
#
#   record review approved|changes-requested [<KEY>]
#                  the reviewer's verdict as the jsw/review commit status on each open PR head (below). record qa,
#                  record finding, dismiss and fixes are story QA's (machine/qa.sh, JSW-90).
#
# advance prints `did=<what> <KEY> <detail>` per action taken (`did=jira <KEY> <status> -> <status>` per Jira move),
# then `notice=<KEY> ready-for-done` per issue merged and not Done yet (Done is the user's: stories-spec §11), then
# `remains=<KEY> <state> <action> <who>` per action left for someone else (who=model, user, or a script step not built
# yet), then `state=<the issue's state after it>`; error=<reason> and exit 1 when refused. It acts through git and
# GitHub (the lander opens the landing PR and posts jsw/land), and in Jira only through the reconcile's status moves.

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # github, fetch_again

# The machine's decide (JSW-103): answer.jq composes facts.jq's named facts, the ordered rules in rules/*.json and
# eval.jq (jq modules, found next to it); land.sh reads it through the same variable.
MACHINE_JQ="$SC_DIR/machine/answer.jq"

mc_requires() {
  command -v jq >/dev/null 2>&1 || die_usage "jq is required (the machine's decide is jq): install it"
  merge_tree_ok || die_usage "git $(git_version) is too old: the machine needs 2.38 or later (merge-tree --write-tree)"
}

mc_scratch() { MC_DIR=$(mktemp -d "${TMPDIR:-/tmp}/repos-machine.XXXXXX"); }

# mc_hold_left — on a refusal's way out: a hold this Land took at R5 (land.sh's L_HOLD_NEW) whose refresh wrote nothing
# is dropped, or the error says it is still held and how to clear it (JSW-115: a refused R5 push, then a failed read of
# a member's checkout, left user.sh land's hold in place, silent; every other landing refused until JST_QA_HOLD_TTL).
mc_hold_left() {
  [ -n "${L_HOLD_NEW:-}" ] && land_hold_orphan || return 0
  if mlock_hold_end "$OPT_KEY"; then printf '; the landing hold it took for %s was dropped' "$OPT_KEY"
  else printf '; the landing hold it took for %s could not be dropped (%s): it is still held, until JST_QA_HOLD_TTL, or user.sh release-hold %s releases it' "$OPT_KEY" "$MLOCK_ERR" "$OPT_KEY"; fi
}

# mc_read <KEY> <verb> — collect into $MC_DIR/facts.json; refusals end the run with error=, exit 1, never with a hold a
# Land took at R5 for a refresh that wrote nothing (mc_hold_left).
mc_read() {
  mc_collect "$1" "$2"
  [ -z "$MC_REFUSE" ] || { printf 'error=%s%s\n' "$MC_REFUSE" "$(mc_hold_left)"; exit 1; }
  # JSW_MACHINE_FACTS=<file>: a copy of the facts, for a fixture or a bug report.
  [ -z "${JSW_MACHINE_FACTS:-}" ] || cp "$MC_DIR/facts.json" "$JSW_MACHINE_FACTS"
}

# mc_render <view> — decide's answer as the contract's text; the exit= line becomes the exit code.
mc_render() {
  local out rc
  out=$(jq -r -f "$MACHINE_JQ" --arg view "$1" "$MC_DIR/facts.json") || { echo "repos: decide failed (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)" >&2; exit 7; }
  rc=$(printf '%s\n' "$out" | tail -n 1 | sed -n 's/^exit=//p')
  printf '%s\n' "$out" | sed '$d'
  exit "${rc:-7}"
}

v_next()  { mc_requires; mc_scratch; mc_read "$OPT_KEY" next;  mc_render next; }
v_story() { mc_requires; mc_scratch; mc_read "$OPT_KEY" story; mc_render story; }

# --- advance's acts: each idempotent, each run only when decide said so ------------------------------------

ACT_DID=""
act_did() { ACT_DID="${ACT_DID}did=$*
"; }

# act_local_branch <branch> — the local branch at origin's tip: created when missing, moved when it is
# behind (never when it has commits origin lacks: refused). The audit's bug was a worktree started on a
# stale local story branch (§2): this is the fix, for every cut advance makes.
act_local_branch() {
  local b="$1" o
  o=$(git -C "$ROOT" rev-parse -q --verify "refs/remotes/origin/$b") || fail "origin has no $b"
  if ! git -C "$ROOT" rev-parse -q --verify "refs/heads/$b" >/dev/null; then
    git -C "$ROOT" branch -q --track "$b" "refs/remotes/origin/$b" 2>"$ERRF" || fail "can't create $b: $(awk 'NF{print; exit}' "$ERRF")"
    return 0
  fi
  [ "$(git -C "$ROOT" rev-parse "refs/heads/$b")" != "$o" ] || return 0
  git -C "$ROOT" merge-base --is-ancestor "refs/heads/$b" "$o" \
    || fail "the local $b has commits origin/$b lacks: push or drop them, then advance again"
  if git -C "$ROOT" worktree list --porcelain | grep -qxF "branch refs/heads/$b"; then
    fail "the local $b is behind origin/$b and checked out in a worktree: pull it there, then advance again"
  fi
  git -C "$ROOT" branch -q -f "$b" "$o" 2>"$ERRF" || fail "can't move $b to origin's: $(awk 'NF{print; exit}' "$ERRF")"
}

# act_cut_story <STORY> — the story's branch in the root, from origin/<base> (R1 is step 3c's).
act_cut_story() {
  local s="$1" summary b
  summary=$(jq -r --arg k "$s" '.jira.issues[] | select(.key == $k) | .summary' "$MC_DIR/facts.json")
  b="feature/$s-$(slugify "$summary")"
  mc_tip "$ROOT" "$BASE_BRANCH" >/dev/null || fail "origin has no $BASE_BRANCH"
  git -C "$ROOT" rev-parse -q --verify "refs/heads/$b" >/dev/null || git -C "$ROOT" branch -q --no-track "$b" "refs/remotes/origin/$BASE_BRANCH" 2>"$ERRF" \
    || fail "can't create $b: $(awk 'NF{print; exit}' "$ERRF")"
  git -C "$ROOT" push -q -u origin "$b" 2>"$ERRF" || fail "created $b, but the push failed: $(awk 'NF{print; exit}' "$ERRF")"
  git -C "$ROOT" config "branch.$b.parentbranch" "$BASE_BRANCH"
  act_did "cut $s $b"
}

# What the last cut made, for repos.sh cut to print as it is (JSW-93: never parsed back out of the did= line, which a
# path with a space would cut short): ACT_CUT_BRANCH, ACT_CUT_WT, ACT_CUT_MEMBERS.
ACT_CUT_BRANCH=""; ACT_CUT_WT=""; ACT_CUT_MEMBERS=""
# act_cut_feature <FEATURE> <story-branch> — its branch from origin's story branch (pushed), its worktree,
# the story's members provisioned in it. cut_worktree and cut_provision run in $(…), where their fail only ends the
# subshell: their error= is raised again here, whole, so neither cut nor advance carries on past it.
act_cut_feature() {
  local f="$1" sb="$2" summary b wt members="" m=""
  summary=$(jq -r --arg k "$f" '.jira.issues[] | select(.key == $k) | .summary' "$MC_DIR/facts.json")
  b=$(jq -r --arg k "$f" '[.repos[] | select(.role == "root") | .branches[] | select(.key == $k and .tip != null) | .name] | first // ""' "$MC_DIR/facts.json")
  if [ -z "$b" ]; then
    b="${sb%%/*}/$f-$(slugify "$summary")"
    git -C "$ROOT" rev-parse -q --verify "refs/heads/$b" >/dev/null || git -C "$ROOT" branch -q --no-track "$b" "refs/remotes/origin/$sb" 2>"$ERRF" \
      || fail "can't create $b: $(awk 'NF{print; exit}' "$ERRF")"
    git -C "$ROOT" push -q -u origin "$b" 2>"$ERRF" || fail "created $b, but the push failed: $(awk 'NF{print; exit}' "$ERRF")"
  else
    act_local_branch "$b"
  fi
  git -C "$ROOT" config "branch.$b.parentbranch" "$sb"
  members=$(jq -r '[.repos[] | select(.role == "member" and .ok and .story_branch != null) | .repo] | join(" ")' "$MC_DIR/facts.json")
  wt=$(cut_worktree "$b" "$f") || fail "${wt#error=}"
  if [ -n "$(jq -r '[.repos[] | select(.role == "member")] | length' "$MC_DIR/facts.json" | grep -v '^0$')" ]; then
    m=$(cut_provision "$wt" "$members") || fail "${m#error=}"
  fi
  ACT_CUT_BRANCH=$b; ACT_CUT_WT=$wt; ACT_CUT_MEMBERS=$m
  act_did "cut $f $b worktree=$wt${m:+ members=$m}"
}

# act_story_worktree <STORY> <story-branch> — the story's worktree for QA, on origin's story branch: cut when there is
# none, brought to origin's tip when there is one (act_story_ff).
act_story_worktree() {
  local s="$1" sb="$2" wt m=""
  wt=$(jq -r --arg b "$sb" '.worktrees[$b] // ""' "$MC_DIR/facts.json")
  if [ -n "$wt" ] && [ "$(jq -r --arg b "$sb" '.worktree_heads[$b] // ""' "$MC_DIR/facts.json")" != "$(git -C "$ROOT" rev-parse -q --verify "refs/remotes/origin/$sb^{commit}")" ]; then
    act_story_ff "$s" "$sb" "$wt"; return 0
  fi
  act_local_branch "$sb"
  git -C "$ROOT" config "branch.$sb.parentbranch" "$BASE_BRANCH"
  wt=$(cut_worktree "$sb" "$s") || fail "${wt#error=}"
  if [ "$(jq -r '[.repos[] | select(.role == "member")] | length' "$MC_DIR/facts.json")" != 0 ]; then
    m=$(cut_provision "$wt" "") || fail "${m#error=}"
  fi
  ACT_CUT_BRANCH=$sb; ACT_CUT_WT=$wt; ACT_CUT_MEMBERS=$m
  act_did "cut $s $sb worktree=$wt${m:+ members=$m}"
}

# act_wt_clean <worktree> <dir> <label> — refused unless <dir> has no change to a tracked file (untracked ones stay)
act_wt_clean() {
  local st
  st=$(git -C "$2" status --porcelain --untracked-files=no --ignore-submodules=all 2>"$ERRF") \
    || fail "the story's worktree $1: $3 can't be read: $(mc_err)"
  [ -z "$st" ] || fail "the story's worktree $1 has local changes in $3 ($(printf '%s\n' "$st" | cut -c4- | head -3 | paste -sd' ' -)): commit or drop them there, then advance again (it is never reset)"
}
# act_wt_ff_ok <worktree> <dir> <label> <from> <to> <branch> — refused unless <to> contains <from>
act_wt_ff_ok() {
  git -C "$2" merge-base --is-ancestor "$4" "$5" 2>"$ERRF" \
    || fail "the story's worktree $1: $3 has commits origin/$6 lacks, or can't say ($(mc_err)): push or drop them there, then advance again (it is never reset)"
}
# act_story_ff <STORY> <story-branch> <worktree> — the story's QA worktree brought to origin's story branch before a QA
# round (JSW-117, R4's "the story worktree moved to it"): a feature merged since it was cut (a fixes feature) left it
# behind, and nothing else moves it; jira-task-qa runs where it is. Its root fast-forwarded to origin's tip; each member
# checked out there on the story's branch fast-forwarded to its origin's, each other one (pinned) checked out at the
# commit the root now records. Every repo is checked before any moves, and none is ever reset: local changes, commits
# origin lacks, or a run's lease on the worktree refuse, naming it.
act_story_ff() {
  local s="$1" sb="$2" wt="$3" held o h m mb mo mh todo="" pinned="" onb="" moved="" x
  held=$(jq -r --arg p "$wt" 'if .here == $p then "" else (.leases[$p] // "") end' "$MC_DIR/facts.json")
  [ -z "$held" ] || fail "the story's worktree $wt is behind origin/$sb, and $held holds it: advance again once that run ends"
  o=$(git -C "$ROOT" rev-parse -q --verify "refs/remotes/origin/$sb^{commit}") || fail "origin has no $sb"
  h=$(git -C "$wt" rev-parse -q --verify "HEAD^{commit}") || fail "the story's worktree $wt can't be read"
  if [ "$h" != "$o" ]; then act_wt_clean "$wt" "$wt" "its root"; act_wt_ff_ok "$wt" "$wt" "its root" "$h" "$o" "$sb"; fi
  for m in $(jq -r '.repos[] | select(.role == "member") | .repo' "$MC_DIR/facts.json"); do
    [ -e "$wt/$m/.git" ] || continue   # not checked out there
    mb=$(git -C "$wt/$m" symbolic-ref -q --short HEAD 2>"$ERRF"); case $? in 0|1) ;; *) fail "the story's worktree $wt: $m can't be read: $(mc_err)" ;; esac
    if [ "$mb" = "$sb" ]; then
      onb="${onb:+$onb }$m"
      github "$wt/$m" fetch_again git -C "$wt/$m" fetch -q origin "+refs/heads/$sb:refs/remotes/origin/$sb" 2>"$ERRF" \
        || fail "the story's worktree $wt: $m can't fetch origin/$sb: $(mc_err)"
      mo=$(git -C "$wt/$m" rev-parse -q --verify "refs/remotes/origin/$sb^{commit}") || fail "$m: origin has no $sb"
      mh=$(git -C "$wt/$m" rev-parse -q --verify "HEAD^{commit}") || fail "the story's worktree $wt: $m can't be read"
      [ "$mh" != "$mo" ] || continue
      act_wt_clean "$wt" "$wt/$m" "$m"; act_wt_ff_ok "$wt" "$wt/$m" "$m" "$mh" "$mo" "$sb"
      todo="$todo $m:$mh:$mo"
    else
      act_wt_clean "$wt" "$wt/$m" "$m"; pinned="$pinned $m"
    fi
  done
  if [ "$h" != "$o" ]; then
    git -C "$wt" merge -q --ff-only "$o" 2>"$ERRF" || fail "the story's worktree $wt can't fast-forward to origin/$sb: $(mc_err)"
    moved="root ${h:0:12}..${o:0:12}"
  fi
  for x in $todo; do
    m=${x%%:*}; mh=${x#*:}; mh=${mh%%:*}; mo=${x##*:}
    git -C "$wt/$m" merge -q --ff-only "$mo" 2>"$ERRF" || fail "the story's worktree $wt: $m can't fast-forward to origin/$sb: $(mc_err)"
    moved="${moved:+$moved,}$m ${mh:0:12}..${mo:0:12}"
  done
  for m in $pinned; do
    git -C "$wt" submodule update -q --init -- "$m" 2>"$ERRF" || fail "the story's worktree $wt: $m can't be checked out at the commit its root records: $(mc_err)"
  done
  ACT_CUT_BRANCH=$sb; ACT_CUT_WT=$wt; ACT_CUT_MEMBERS=$onb
  act_did "update $s $sb worktree=$wt ${moved:-current}"
}

# act_land <KEY> <unit> — the lander (machine/land.sh) for one issue or feature in state landing, under the
# project-wide landing lock beside the story's. 0 when it did something (or must read again), 1 when it didn't, 4 when
# a git read of its failed (ACT_ERR: advance's unknown, JSW-105).
ACT_ERR=""
act_land() {
  local rc
  # a hold on the landing lock (JST_STORY_QA_ON_REFRESH=hold) never refuses its story's own work: the story's, its
  # features' (fixes and refresh features included); the story's own landing ends it
  MLOCK_HOLD_FOR=$(jq -r '.story // .key' "$MC_DIR/facts.json")
  mlock_take landing; rc=$?
  case "$rc" in 0) ;; 4) ACT_ERR="land $1: $MLOCK_ERR"; return 4 ;; *) printf 'repos: land %s: %s\n' "$1" "$MLOCK_ERR" >&2; return 1 ;; esac
  land_act "$1" "$2"; rc=$?
  [ "$rc" -ne 0 ] || [ "$1" != "$MLOCK_HOLD_FOR" ] || MLOCK_HOLD_END=$1
  mlock_release_one landing
  case "$rc" in
    0)  act_did "land $1 ${L_COMMIT:0:12} on $L_BRANCH members=${L_MEMBERS// /,} pr=$L_PR"; return 0 ;;
    75) return 0 ;;   # the branch moved: the next round reads again and lands again
    10) return 1 ;;
    4)  ACT_ERR="land $1: $L_REASON"; return 4 ;;
    *)  printf 'repos: land %s: %s\n' "$1" "$L_REASON" >&2; return 1 ;;
  esac
}

# act_refresh <KEY> — refresh KEY (machine/refresh.sh) from this round's facts. 0 it wrote something (or a push was
# refused: read again), 4 an unknown read, 1 nothing written (said on stderr when refused).
ACT_STOP=""
act_refresh() {
  local rc
  # the story's QA record over a clean refresh (R4, JSW-90): kept under keep-if-clean, else QA again
  RF_QA_KEEP=""; [ "$MC_QA_ON_REFRESH" != keep-if-clean ] || RF_QA_KEEP=1
  refresh_act "$1"; rc=$?
  [ -z "$RF_CREATED" ] || ACT_STOP=1   # a refresh feature created: the step ends here
  case "$rc" in
    0)  act_did "refresh $1 $RF_DID"; return 0 ;;
    75) return 0 ;;
    4)  # a pending create holds the create, never the rest of the step (§8: a story's conflict never blocks new cuts)
        [ -z "$RF_PENDING" ] || { printf 'repos: refresh %s: %s\n' "$1" "$RF_REASON" >&2; return 1; }
        return 4 ;;
    10) return 1 ;;
    *)  printf 'repos: refresh %s: %s\n' "$1" "$RF_REASON" >&2; return 1 ;;
  esac
}

# act_round — one pass: decide, then every due script action this step has. Prints how many it took.
act_round() {
  local d sk sb st ac f n=0 b pb r1 rc
  d=$(jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json") || fail "decide failed (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)"
  ACT_DECISION=$d
  case "$(printf '%s' "$d" | jq -r .state)" in unknown) return 4 ;; esac
  # a lander's commit of the round before whose push got no answer, on its branch by this read: this call did it (JSW-179)
  if land_found; then
    land_named "$L_KEY"; act_did "land $L_KEY ${L_COMMIT:0:12} on $L_BRANCH members=${L_MEMBERS// /,} pr=$L_PR"; n=$((n + 1))
  fi
  # The lander: the issue itself (a single issue, a story past its gate), or any of its story's features.
  if [ "$(printf '%s' "$d" | jq -r .state)" = landing ] && [ "$(printf '%s' "$d" | jq -r .kind)" != feature ]; then
    act_land "$(printf '%s' "$d" | jq -r .key)" "$d"; rc=$?
    [ "$rc" -eq 4 ] && return 4
    [ "$rc" -eq 0 ] && n=$((n + 1))
  fi
  # A verdict carried over a verified clean refresh and not posted on it yet (a re-post GitHub refused, a run stopped
  # after its push): posted now, so the next read finds it on the head (JSW-89, finding 4 of run 493).
  for f in $(jq -r '[.repos[] | select(.ok) | .prs[] | select(.state == "OPEN" and .carry != null) | .key] | unique | .[]' "$MC_DIR/facts.json"); do
    RF_OUT="" RF_REASON=""
    if rf_carry "$f"; then [ -z "$RF_OUT" ] || { act_did "kept $f $(printf '%s' "$RF_OUT" | sed -n 's/^kept=//p' | paste -sd, -)"; n=$((n + 1)); }
    else printf 'repos: %s\n' "$RF_REASON" >&2; fi
  done
  # The story's QA record carried over a verified clean refresh, not posted on it yet (a keep GitHub refused): posted now.
  if jq -e '[.repos[] | select(.ok and .story_qa_carry != null)] | length > 0' "$MC_DIR/facts.json" >/dev/null; then
    RF_OUT="" RF_REASON=""
    if rf_carry_qa; then act_did "kept $(jq -r '.story // .key' "$MC_DIR/facts.json") $(printf '%s' "$RF_OUT" | sed -n 's/^kept=//p' | paste -sd, -)"; n=$((n + 1))
    else printf 'repos: %s\n' "$RF_REASON" >&2; fi
  fi
  [ "$(printf '%s' "$d" | jq -r '.kind')" = single ] && { ACT_N=$n; return 0; }
  for f in $(printf '%s' "$d" | jq -r '.story_read.features[] | select(.state == "landing") | .key'); do
    act_land "$f" "$(printf '%s' "$d" | jq -c --arg k "$f" '.story_read.features[] | select(.key == $k)')"; rc=$?
    [ "$rc" -eq 4 ] && return 4
    [ "$rc" -eq 0 ] && n=$((n + 1))
  done
  sk=$(printf '%s' "$d" | jq -r '.story_read.story'); sb=$(printf '%s' "$d" | jq -r '.story_read.branch // ""')
  st=$(printf '%s' "$d" | jq -r '.story_read.state'); ac=$(printf '%s' "$d" | jq -r '.story_read.action // ""')
  [ "$(printf '%s' "$d" | jq -r '.story_read.state')" != unknown ] || return 4
  # A story that has landed (merged: a root-only one has no lander to end it) or closed without landing: its hold on the
  # landing lock ends (stories-spec §10).
  if [ "$st" = merged ] || [ "$st $(printf '%s' "$d" | jq -r '.story_read.code // "-"')" = "stopped done-not-merged" ]; then
    mlock_hold_end "$sk"
    case $? in
      0) act_did "release-hold $sk $st" ;;
      2) printf 'repos: the landing hold for %s (%s) could not be released: %s\n' "$sk" "$st" "$MLOCK_ERR" >&2 ;;
    esac
  fi
  if [ "$st" = planned ] && [ "$ac" = cut ]; then act_cut_story "$sk"; n=$((n + 1)); ACT_N=$n; return 0; fi
  # A feature's parentbranch is a cache of its Jira parent's branch (gap 9): corrected, never trusted.
  while IFS=$'\t' read -r f b; do
    [ -n "$b" ] && [ -n "$sb" ] || continue
    pb=$(git -C "$ROOT" config "branch.$b.parentbranch" 2>/dev/null)
    case $? in 0|1) ;; *) printf 'repos: branch.%s.parentbranch can'"'"'t be read: left as it is\n' "$b" >&2; continue ;; esac
    if git -C "$ROOT" rev-parse -q --verify "refs/heads/$b" >/dev/null && [ "$pb" != "$sb" ]; then
      git -C "$ROOT" config "branch.$b.parentbranch" "$sb"; act_did "parentbranch $f $b ${pb:-unset} -> $sb"
    fi
  done <<EOF
$(printf '%s' "$d" | jq -r '.story_read.features[] | select(.branch != null) | [.key, .branch] | @tsv')
EOF
  # Refresh, where the rules ask the script (stories-spec §7). The story first, before QA (R4): the next round reads it
  # again. Its refresh before it lands (R5, who=user) is the Land's: repos.sh land.
  if [ "$st" = refresh ] && [ "$ac" = refresh ] && [ "$(printf '%s' "$d" | jq -r '.story_read.who')" = script ]; then
    act_refresh "$sk"; rc=$?
    [ "$rc" -eq 4 ] && return 4
    [ "$rc" -eq 0 ] && { ACT_N=$((n + 1)); return 0; }
  fi
  # R1: the story refreshed before a ready feature is cut. Whatever it finds (clean, a conflict that becomes its refresh
  # feature, a lease), the cut proceeds from the current story branch: the next round when the refresh wrote, now when
  # it didn't.
  r1=$(printf '%s' "$d" | jq -r '[.story_read.features[] | select(.state == "ready" and .answer.action == "refresh") | .key] | join(" ")')
  if [ -n "$r1" ]; then
    act_refresh "$sk"; rc=$?
    [ "$rc" -eq 4 ] && return 4
    [ "$rc" -eq 0 ] && { ACT_N=$((n + 1)); return 0; }
  fi
  [ -z "$ACT_STOP" ] || { ACT_N=$n; return 0; }
  for f in $(printf '%s' "$d" | jq -r '.story_read.features[] | select(.state == "ready" and .action == "cut") | .key'); do
    act_cut_feature "$f" "$sb"; n=$((n + 1))
  done
  # R2: each feature behind its story's branch (eager), its worktree free (the rules leave a leased one alone).
  for f in $(printf '%s' "$d" | jq -r '.story_read.features[] | select(.state != "ready" and .answer.action == "refresh" and .answer.who == "script") | .key'); do
    act_refresh "$f"; rc=$?
    [ "$rc" -eq 4 ] && return 4
    [ "$rc" -eq 0 ] && n=$((n + 1))
  done
  if [ "$st" = qa ] && [ "$ac" = cut ]; then act_story_worktree "$sk" "$sb"; n=$((n + 1)); fi
  ACT_N=$n
}

# act_jira <decision> — the Jira reconcile (JSW-91, D9): each issue of the decision whose status isn't what its state
# says, moved there: in-progress (and a story collecting, refreshing, in QA or failed QA) → STATUS_IN_PROGRESS; in-review,
# approved, merging, landing → STATUS_IN_REVIEW; a conflict → the one it came from. Only out of STATUS_TODO,
# STATUS_IN_PROGRESS or STATUS_IN_REVIEW: never out of Done (nor into it: merged is a notice, the user moves it), never out
# of a status of the team's own. The decision is a complete read (advance checked it). A move Jira refuses because the
# issue is already there (its search hadn't caught up with an earlier move) is nothing; any other failure is said on stderr
# and left to the next advance.
act_jira() {
  local d="$1" ip ir td k cls cur done want rc now
  ip=$(cfg STATUS_IN_PROGRESS || true); ip=${ip:-In Progress}
  ir=$(cfg STATUS_IN_REVIEW || true); ir=${ir:-In Review}
  td=$(cfg STATUS_TODO || true); td=${td:-To Do}
  while IFS=$'\t' read -r k cls; do
    [ -n "$k" ] && [ "$cls" != - ] || continue
    cur=$(jq -r --arg k "$k" '[.jira.issues[] | select(.key == $k)] | first // {} | .status // ""' "$MC_DIR/facts.json")
    done=$(jq -r --arg k "$k" '[.jira.issues[] | select(.key == $k)] | first // {} | .done // false' "$MC_DIR/facts.json")
    [ "$done" = false ] || continue
    want=$ip; [ "$cls" = progress ] || want=$ir
    [ "$cur" != "$want" ] || continue
    [ "$cur" = "$td" ] || [ "$cur" = "$ip" ] || [ "$cur" = "$ir" ] || continue
    bash "$JIRA_SH" --role "$OPT_ROLE" issue transition "$k" --to "$want" >/dev/null 2>"$ERRF"; rc=$?
    case "$rc" in
      0) act_did "jira $k $cur -> $want" ;;
      8) # no transition to it from where it is: already there (a search not caught up), or a workflow without that move
         now=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue view "$k" --fields status 2>/dev/null | jq -r '.fields.status.name // ""' 2>/dev/null)
         [ "$now" = "$want" ] || printf 'repos: jira %s: no transition from %s to %s in its workflow: move it by hand\n' "$k" "${now:-its status}" "$want" >&2 ;;
      *) printf 'repos: jira %s: the move to %s failed (%s): the next advance tries again\n' "$k" "$want" "$(mc_err)" >&2 ;;
    esac
  done <<EOF
$(printf '%s' "$d" | jq -r '
  def cls: if .state == "in-progress" then "progress"
           elif (.state == "in-review" or .state == "approved" or .state == "merging" or .state == "landing") then "review"
           elif .state == "conflict" then (if .from == "in-progress" then "progress" else "review" end)
           # R5: its own PRs open and only behind its base, the Land refreshes it: still in review, unless changes
           # requested and no head moved since (layer 1: changes, changes-moved, JSW-93)
           # (no jq variable here: this program is in an unquoted heredoc)
           elif .state == "refresh" and .who == "user" then
             ([.rows[]? | select(.state == "OPEN") | .review]
              | if index("failure") != null and index("none") == null then "progress" else "review" end)
           elif (.state == "collecting" or .state == "refresh" or .state == "qa" or .state == "failed") then "progress"
           else "-" end;
  (if .story_read then [.story_read | {key: .story, state, from, who, rows}] + [.story_read.features[] | {key, state, from}]
   else [{key, state, from}] end)[] | [.key, cls] | @tsv')
EOF
}

# act_notices <decision> — `notice=<KEY> ready-for-done` per issue of the decision merged and not Done in Jira.
act_notices() {
  printf '%s' "$1" | jq -r '
    (if .story_read then [.story_read | {key: .story, notice}] + [.story_read.features[] | {key, notice}]
     else [{key, notice}] end)[] | select(.notice == "ready-for-done") | "notice=\(.key) ready-for-done"'
}

ACT_DECISION="" ACT_N=0
v_advance() {
  local key lock round rc d
  mc_requires; mc_scratch
  mc_read "$OPT_KEY" advance
  lock=$(jq -r '.story // .key' "$MC_DIR/facts.json")
  jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0)' "$MC_DIR/facts.json" >/dev/null \
    || { printf 'error=%s: read again (an unknown read changes nothing)\n' "$(jq -r -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json" | jq -r .reason)"; exit 4; }
  mlock_need "$lock"
  for round in 1 2 3; do
    act_round; rc=$?
    [ "$rc" -eq 0 ] || { mlock_release; printf '%s' "$ACT_DID"; printf 'error=%s: read again (an unknown read changes nothing)\n' "${ACT_ERR:-$(printf '%s' "$ACT_DECISION" | jq -r '.story_read.reason // .reason')}"; exit 4; }
    [ "$ACT_N" -gt 0 ] || break
    [ -z "$ACT_STOP" ] || { mc_collect "$OPT_KEY" advance; break; }   # a refresh feature created: the next advance cuts it
    mc_collect "$OPT_KEY" advance
  done
  # The Jira reconcile, on what the acts left (the last read, past every act): only on a complete read of it.
  d=$(jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json") || { mlock_release; fail "decide failed (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)"; }
  if [ "$(printf '%s' "$d" | jq -r '.story_read.state // .state')" != unknown ] && [ -z "$MC_REFUSE" ] \
     && jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0)' "$MC_DIR/facts.json" >/dev/null; then
    act_jira "$d"
  else
    printf 'repos: the Jira reconcile waits for a complete read: advance again\n' >&2
    d=$ACT_DECISION
  fi
  mlock_release
  printf '%s' "$ACT_DID"
  act_notices "$d"
  printf '%s' "$d" | jq -r '
    (if .story_read then
       ([.story_read | select(.action != "-") | "remains=\(.story) \(.state) \(.action) \(.who)"]
        + [.story_read.features[] | select(.action != "-") | "remains=\(.key) \(.state) \(.action) \(.who)"])
     else [select(.action != "-") | "remains=\(.key) \(.state) \(.action) \(.who)"] end)[]'
  printf 'state=%s\n' "$(printf '%s' "$d" | jq -r .state)"
  exit 0
}

# --- record review: the reviewer's verdict as a commit status (stories-spec.md §10, §11) -------------------------
#
# The model decides, the script records: `jsw/review` on every open PR head of the issue's set, success for approved,
# failure for changes requested, its description naming the run (contracts/record-review.txt). Only what the
# reviewer read is recorded: each head must be the HEAD checked out here, in its repo of this worktree (a push since
# the review is code it never saw). Under the story's lock (the issue's, for one with no story), like every write;
# the release keeps each status posted in the ledger (machine/lock.sh). Act trusts its own write's answer and ends
# there: the next read decides, and reads it unknown while GitHub still answers the older status.
# Every head of the set is tried, whatever came of the one before (JSW-179). A post GitHub refused or didn't answer is read
# back before it is called missing: this run's own verdict there, posted by this account, counts as recorded. Said per head,
# `recorded=<label> <sha, 12 hex> <state> <when>`, then `missing=<label> <sha, 12 hex> <why>` and, when it can't be read
# back, `unknown=<label> <sha, 12 hex> <why>`; `record=` only once every head has it. Exit 1 when GitHub refused one, 4
# when one isn't known (no answer included), the error= naming both sides; the same command again is safe, and the way on.
# Safe, since it never takes back a later verdict (rec_newer): another run's, recorded after this run's on any head of the
# set, refuses the command before any post.

REC_RUN="" REC_ERR=""
# rec_run — the run the record names: the web app's (JSW_RUN, set on every run it starts) or this Claude Code
# session's (CLAUDE_CODE_SESSION_ID, headless). Neither → refused: an unnamed record can't be told from a look-alike.
rec_run() {
  case "${JSW_RUN:-}" in
    '') ;;
    *[!0-9]*) REC_ERR="JSW_RUN isn't a run id (got '$JSW_RUN')"; return 1 ;;
    *) REC_RUN="app:$JSW_RUN"; return 0 ;;
  esac
  if printf '%s' "${CLAUDE_CODE_SESSION_ID:-}" | grep -Eqx '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'; then
    REC_RUN="session:$CLAUDE_CODE_SESSION_ID"; return 0
  fi
  REC_ERR="no run to name: neither JSW_RUN (a run the web app started) nor CLAUDE_CODE_SESSION_ID (a Claude Code session) is set"
  return 1
}

# rec_there <slug> <sha> <state> <description> — this run's verdict is on that commit, as GitHub has it: 0 (REC_AT: when),
# 1 it isn't (nothing, another run's, another account's, this run's other verdict), 4 it can't be read (ERRF).
REC_AT=""
rec_there() {
  local st
  REC_AT=""
  st=$(mc_commit_status "$1" "$2" jsw/review) || return 4
  REC_AT=$(printf '%s' "$st" | jq -r --arg s "$3" --arg d "$4" '.viewer as $v | .status
    | select(. != null and .state == $s and .description == $d and $v != "" and .creator == $v) | .created') || return 4
  [ -n "$REC_AT" ]
}

# rec_newer <slug> <sha> — another run's verdict is on that commit, recorded after one of this run's: 0 (REC_BY: its words),
# 1 there is none, 4 it can't be read (ERRF). GitHub keeps every status of a commit and lists the newest first; only this
# account's count, as everywhere.
REC_BY=""
rec_newer() {
  local out
  REC_BY=""
  out=$(github "$1" bash "$GH_SH" api "repos/$1/commits/$2/statuses?per_page=100" 2>"$ERRF") || return 4
  REC_BY=$(printf '%s' "$out" | jq -r --arg run "$REC_RUN" '
    def ours: .description // "" | split(" · run ") | (.[1] // "") | split(" ")[0] == $run;
    [.[] | select(.context == "jsw/review")] | (first(.[] | select(ours)) // null) as $mine
    | if $mine == null then "" else first(.[] | select(.creator.login == $mine.creator.login)) | if ours then "" else .description end end' 2>/dev/null) \
    || { echo "answered no list of statuses" > "$ERRF"; return 4; }
  [ -n "$REC_BY" ]
}

v_record_review() {
  local key state desc d st code lock heads repo slug n sha label dir here out created id rc why refused="" on="" not="" unk="" lines="" unread=" "
  mc_requires
  key=$OPT_KEY
  [ -n "$key" ] || key=$(mc_branch_key "$(git -C "$ROOT" branch --show-current 2>/dev/null)")
  [ -n "$key" ] || fail "no issue key: the root isn't on an issue branch here, so name the key (record review <verdict> <KEY>)"
  rec_run || fail "$REC_ERR"
  case "$OPT_VERDICT" in
    approved) state=success; desc="v1 approved · reviewer · run $REC_RUN" ;;
    *)        state=failure; desc="v1 changes requested · reviewer · run $REC_RUN" ;;
  esac
  mc_scratch
  mc_read "$key" record
  d=$(jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json") || fail "decide failed (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)"
  st=$(printf '%s' "$d" | jq -r .state); code=$(printf '%s' "$d" | jq -r '.code // "-"')
  if [ "$st" = unknown ] || ! jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0)' "$MC_DIR/facts.json" >/dev/null; then
    printf 'error=%s: read again (an unknown read records nothing)\n' "$(printf '%s' "$d" | jq -r .reason)"; exit 4
  fi
  [ "$st" != stopped ] || [ "$code" = record-invalid ] || fail "$key is stopped ($code: $(printf '%s' "$d" | jq -r .reason)): the user decides first"
  [ "$st" != conflict ] || [ "$OPT_VERDICT" != approved ] || fail "$key conflicts with its base ($(printf '%s' "$d" | jq -r .reason)): resolve it before approving"
  heads=$(jq -r --arg k "$key" '.repos[] | select(.ok) | . as $r | .prs[] | select(.key == $k and .state == "OPEN" and (.cross | not))
            | [$r.repo, $r.slug, (.number | tostring), .head_oid,
               "\(if $r.role == "root" then ($r.slug | split("/") | last) else $r.repo end)#\(.number)"] | @tsv' "$MC_DIR/facts.json")
  [ -n "$heads" ] || fail "$key has no open PR to record a verdict on ($st: $(printf '%s' "$d" | jq -r .reason))"
  # The exact commit reviewed: each head is what this worktree has checked out in that repo.
  while IFS=$'\t' read -r repo slug n sha label; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    here=$(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null)
    [ "$here" = "$sha" ] || fail "$label's head ${sha:0:12} isn't the HEAD checked out here (${here:0:12}): review what is pushed (pull it), then record"
  done <<EOF2
$heads
EOF2
  lock=$(jq -r '.story // .key' "$MC_DIR/facts.json")
  mlock_need "$lock"
  # A repeat (a head was missing the first time) never replaces what another reviewer recorded since: read under the lock
  # every verdict takes, on every head, before any post.
  while IFS=$'\t' read -r repo slug n sha label; do
    [ -n "$repo" ] || continue
    rec_newer "$slug" "$sha"
    case $? in
      0) why="another run's verdict was recorded after this run's on $label ($REC_BY)"; mlock_release
         fail "$why: nothing is recorded over it, review again in a new run" ;;
      4) why=$(mc_err); unread="$unread$label "; unk="$unk${unk:+, }whether it is on $label isn't known ($why)"; lines="${lines}unknown=$label ${sha:0:12} $why
" ;;
    esac
  done <<EOF2
$heads
EOF2
  while IFS=$'\t' read -r repo slug n sha label; do
    [ -n "$repo" ] || continue
    case "$unread" in *" $label "*) continue ;; esac   # what is on it isn't known: nothing is posted over it
    out=$(github "$slug" bash "$GH_SH" api -X POST "repos/$slug/statuses/$sha" -f state="$state" -f context=jsw/review -f description="$desc" 2>"$ERRF"); rc=$?
    if [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e --arg s "$state" --arg d "$desc" '.state == $s and .context == "jsw/review" and .description == $d' >/dev/null 2>&1; then
      created=$(printf '%s' "$out" | jq -r '.created_at // ""'); id=$(printf '%s' "$out" | jq -r '.id // "-"')
    else
      if [ "$rc" -eq 0 ]; then why="GitHub's answer to the post isn't the status sent: $(printf '%s' "$out" | head -c 200 | tr '\n' ' ')"; else why=$(mc_err); fi
      rec_there "$slug" "$sha" "$state" "$desc"
      case $? in
        0) created=$REC_AT id=- ;;
        1) case "$rc" in 0|124) why="$why, and GitHub doesn't show it" ;; *) refused=1 ;; esac
           not="$not${not:+, }$label ($why)"; lines="${lines}missing=$label ${sha:0:12} $why
"; continue ;;
        *) why=$(mc_err); unk="$unk${unk:+, }whether it is on $label isn't known ($why)"; lines="${lines}unknown=$label ${sha:0:12} $why
"; continue ;;
      esac
    fi
    mlock_posted "$sha jsw/review $id $created"
    printf 'recorded=%s %s %s %s\n' "$label" "${sha:0:12}" "$state" "$created"; on="$on${on:+, }$label"
  done <<EOF2
$heads
EOF2
  mlock_release
  [ -n "$lines" ] || { printf 'record=%s\n' "$desc"; exit 0; }
  why=""; [ -z "$on" ] || why="the verdict is on $on"
  [ -z "$not" ] || why="${why:-the verdict is}$( [ -z "$on" ] || echo " and") not on $not"
  [ -z "$unk" ] || why="${why:-of the verdict}$( [ -z "$on$not" ] || echo " and") $unk"
  printf '%serror=%s: run the same command again, it is safe\n' "$lines" "$why"
  [ -z "$refused" ] || exit 1
  exit 4
}
