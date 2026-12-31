# machine/merge.sh — the user's merge, Land and relink (stories-spec.md §11, D7, D12, D16; JSW-91): sourced by repos.sh,
# run only through user.sh (contracts/user-commands.txt), which sets JSW_USER_SH for the call: no skill pre-approves
# user.sh, so a merge is always a permission the user grants (a prompt in a terminal; inside an app run user.sh refuses).
#
#   merge <KEY> --role <role> [--land]
#       Merge KEY's PR set (an issue's, or a feature's into its story's branch) in the machine's order, only what a jsw/review
#       success covers: each PR pinned to the head the read saw (gh pr merge --match-head-commit), so a push since is
#       refused by GitHub. Read in full first (next's read: CI included), on a complete read only, under the project's
#       landing lock (a QA hold refuses it as it refuses the lander, item 254's end of a landed story's hold included):
#         approved, merging   the member PRs first, in the project's member order, then (with members) the lander, then
#                             the root's PR (the landing PR) last; read again after each step
#         landing             the lander (machine/land.sh), as advance runs it: a crash after the member merges finished
#         merged              nothing to do: said, exit 0 (a re-run)
#         anything else       refused, nothing merged: a head no jsw/review success covers is named
#       A CI gate (JST_CI_REQUIRED, JST_CI_REQUIRED_FEATURES) pending on a head: stopped there, "merge again once it
#       passes"; a required workflow with no run yet is named as not started. What GitHub can't tell yet of a head
#       (contracts/gh.txt) waits the same way, and before the first merge of a set it holds every PR of the set back,
#       the workspace's head included. The workspace's checks named in JST_CI_AFTER_LAND hold no member back; they are
#       judged on the lander's commit, before the workspace's PR merges (JSW-178). A story's merge is its Land: --land,
#       never a plain merge.
#       --land (user.sh land <STORY>): the story's Land: R5 first when development moved under its open PRs (land_r5, in
#       every layout: a single repo's Land takes JST_STORY_QA_ON_REFRESH=hold's hold too, item 251), then its QA gate
#       (JST_QA: passed, the override, failed but reported, or off) and its approval, then as merge. A Land that has merged
#       the story ends the story's hold. R5 that refreshed ends the call there when QA is due again (hold, keep-if-clean
#       over a conflict): `state=qa`, exit 0.
#   relink <B> --drop <A> | --add <A> --role <role>
#       B depends on A (Jira's "Blocks" link: A blocks B), removed or added; B's state after (D12: the user takes a feature
#       out of a story, or re-points a dependency).
#
# Output: entry=<id> <user|policy> first through the app's entry (repos.sh's guard), key= (story= with --land), refreshed= and qa= with
# --land, merged=<repo> <slug>#<n> <merge commit, 12 hex> per PR merged by this call, printed as it merges (a call
# killed later has still said it), other=<repo> <slug>#<n> <the head that merged, 12 hex> <the account that merged it, or -> per PR
# that this call asked to merge and that GitHub's record shows merged by somebody else: on another commit, or by another
# account (JSW-179: `gh pr merge` ends well on a PR that has merged already, whatever the commit), landed=<the commit this call's
# lander made, 12 hex> or -, then, once the set has merged, advance's did= and notice= lines (ready for Done, a hold
# released and the next features cut at once, JSW-92), after=<what failed once the set had merged: it needs no new
# merge> when something did, state= after; error=<reason> with exit 1 refused (nothing more
# merged), 4 unknown (a read that wasn't complete: its reason says what this call had merged by then, or that this call merged
# nothing, never "nothing done": what an earlier call did, a read that failed can't tell; or a merge whose answer was lost). What merged before a refusal is listed. Once every PR of the set has merged, as GitHub says, a
# read that fails is no refusal: state=merged, exit 0, with after= if advance fails too. A CI gate that
# stopped it says ci=pending|red <slug>#<n> <head, 12 hex> before its error= (the app's CI wait reads the field, never
# the reason), and under it unstarted=<slug>#<n> <workflows> when they have no run at all on that head (JSW-178). A
# refusal after this call's lander committed says landed=<it> before its error= too (review run 575).
# No answer from GitHub is never a refusal (JSW-179): exit 4, and the call before the error= names what it asked for and
# can't tell of: unanswered=merge <slug>#<n> <head, 12 hex> (a merge that GitHub doesn't show, or can't show, right after,
# its call ended well or not: it may still go through; never once the PR's head has moved, since the merge is pinned), unanswered=land <slug> <commit, 12 hex> (the lander's commit, its push unanswered and not read
# back). The next call reads all of it anew before it merges anything. Exit 1 is always GitHub's, the rules' or a person's no.
#
# contract: repos-merge (contracts/repos-merge.txt): the app's landing runs it, read by jira-sdlc-web core/landing.py.
# Two entries (JSW-92, D16 holds: every merge traces to the user's decision), both checked by repos.sh's guard before
# this file runs: user.sh (JSW_USER_SH), or the app's confirmed entry (JSW_ENTRY: contracts/user-entry.txt, one rule for
# every user command), which the app's landing makes for each merge it runs. Inside an app run both are refused.

MG_MERGED="" MG_LANDED="-" MG_R5="" MG_ASKED=""   # MG_ASKED: the merge whose answer didn't come (unanswered=). MG_MERGED: the PRs this call merged, "<slug>#<n>, …" (each one's merged= printed)

# Every way out of a Land that took a hold at R5 keeps it only for a landing that really continues: a refresh that pushed
# (QA again on the new heads), or one waiting for its refresh feature. A hold whose refresh wrote nothing (its push refused,
# and the read after it no longer a refresh: the story branch moved, a review gone) is dropped on the way out, and said.
# mg_hold_orphan — this Land's hold, with nothing of its refresh written
mg_hold_orphan() { land_hold_orphan; }
# mg_out <state> [<exit>] — the merge's answer, then exit (refused and unknown print error= first, through mg_fail)
mg_out() {
  printf 'landed=%s\n' "$MG_LANDED"
  mlock_release
  [ -z "$MG_ADVANCE" ] || mg_advance
  [ -z "$MG_AFTER" ] || printf 'after=%s\n' "$MG_AFTER"
  printf 'state=%s\n' "$1"
  ! mg_hold_orphan || printf 'repos: %s\n' "$(mg_hold_drop)" >&2
  exit "${2:-0}"
}
# mg_advance — the set merged (by this call, or found merged by a re-run): advance at once (the Jira reconcile, ready for Done, the next features cut),
# so nothing waits for the next sync or a hand-run advance (JSW-92). Its did= and notice= lines; a failure is said on
# stderr and in after=, never a failed merge (the PRs have merged: advance again).
MG_ADVANCE="" MG_AFTER=""
mg_advance() {
  local out rc why st
  out=$(bash "$SC_DIR/repos.sh" advance "$OPT_KEY" --role "$OPT_ROLE" 2>"$ERRF"); rc=$?
  printf '%s\n' "$out" | grep -E '^(did|notice)=' || true
  if [ "$rc" -eq 0 ]; then
    [ -n "$MG_UNREAD" ] || return 0
    # advance's own read, complete, is the one that had failed: it decides (a PR opened meanwhile is no merged set)
    st=$(printf '%s\n' "$out" | sed -n 's/^state=//p' | tail -1)
    case "$st" in
      merged) ;;
      ''|unknown) MG_AFTER="the read after the merge failed ($MG_UNREAD), and advance couldn't read $OPT_KEY either: repos.sh next $OPT_KEY" ;;
      *) printf 'error=%s merged, but %s reads %s now: run it again\n' "$MG_MERGED" "$OPT_KEY" "$st"; exit 1 ;;
    esac
    return 0
  fi
  why=$(printf '%s\n' "$out" | sed -n 's/^error=//p' | head -1)
  MG_AFTER="advance $OPT_KEY answered exit $rc (${why:-$(mc_err)}): repos.sh advance $OPT_KEY"
  printf 'repos: merged, but %s\n' "$MG_AFTER" >&2
}
# mg_unread <why> — a read failed after this call merged. The set's last PR merged (MG_SET): the set has merged, whatever
# the read says, so the answer is merged and advance reads again. Else what merged is said with the failure, and a call that
# merged nothing speaks of itself alone: an earlier call may have merged a member, which this read couldn't see (JSW-179).
MG_SET="" MG_UNREAD=""
mg_unread() {
  if [ -n "$MG_SET" ]; then MG_UNREAD=$1; mg_merged; fi
  if [ -n "$MG_MERGED" ]; then mg_fail 4 "$1: $MG_MERGED merged, the rest of the set isn't known: run it again"; fi
  if [ "$MG_LANDED" != - ] || [ -n "$LAND_TRIED" ]; then mg_fail 4 "$1: nothing more done, run it again"; fi
  mg_fail 4 "$1: this call merged nothing, run it again"
}
# mg_merged — the set has merged: its hold ended, advanced, state=merged.
mg_merged() {
  # the held story has landed: its hold ends with it, whoever merged it (items 251, 254)
  if [ "$OPT_KEY" = "$MLOCK_HOLD_FOR" ]; then
    if [ -n "$MLOCK_HELD$MLOCK_MORE" ]; then MLOCK_HOLD_END=$OPT_KEY
    else mlock_hold_end "$OPT_KEY" 2>/dev/null && printf 'repos: released the landing hold for %s: it has landed\n' "$OPT_KEY" >&2; fi
  fi
  MG_ADVANCE=1   # a re-run that finds it merged advances too: what a stop after the last merge left is done
  mg_out merged
}

# mg_lock <name> — the lock, or the merge ends: refused (1) by who holds it, unknown (4) when that isn't known.
mg_lock() { mlock_take "$1"; case $? in 0) ;; 4) mg_unread "$MLOCK_ERR" ;; *) mg_fail 1 "$MLOCK_ERR" ;; esac; }
# mg_carried <rc of rf_carry, rf_carry_qa> — a carried record that wasn't posted ends the merge the same way.
mg_carried() { case "$1" in 0) ;; 4) mg_unread "$RF_REASON" ;; *) mg_fail 1 "$RF_REASON" ;; esac; }

mg_fail() {   # mg_fail <exit> <reason>
  local why="$2" t
  # a stop after this call's lander committed (the landing PR's CI pending on its new head) still names that commit: the
  # app's next check tells the lander's head from one pushed by someone else by it (review run 575)
  [ "$MG_LANDED" = - ] || printf 'landed=%s\n' "$MG_LANDED"
  [ -z "$MG_ASKED" ] || printf 'unanswered=%s\n' "$MG_ASKED"
  for t in $LAND_TRIED; do printf 'unanswered=land %s %s\n' "$(jq -r '.repos[] | select(.role == "root") | .slug' "$MC_DIR/facts.json")" "$(printf '%s' "$t" | cut -c1-12)"; done
  mlock_release
  ! mg_hold_orphan || why="$why; $(mg_hold_drop)"
  printf 'error=%s\n' "$why"; exit "$1"
}
# mg_hold_drop — the Land's R5 failed for good: a hold it took is dropped (land_hold_undo); prints what became of it.
MG_R5_TRIES=0
mg_hold_drop() {
  if [ -n "$L_HOLD_NEW" ] && ! land_hold_orphan; then
    printf 'the landing hold it took for %s is kept: an earlier attempt of its refresh pushed (QA again on those heads)' "$OPT_KEY"
  elif [ -n "$L_HOLD_NEW" ]; then
    if mlock_hold_end "$OPT_KEY" 2>/dev/null; then L_HOLD_NEW=""; L_HOLD=""; printf 'the landing hold it took for %s was dropped' "$OPT_KEY"
    else printf 'the landing hold it took for %s could not be dropped (%s): it expires after JST_QA_HOLD_TTL, or user.sh release-hold %s releases it' "$OPT_KEY" "$MLOCK_ERR" "$OPT_KEY"; fi
  elif [ -n "${L_HOLD:-}" ]; then printf 'the landing hold for %s, taken by an earlier Land, is kept' "$OPT_KEY"
  else printf 'no landing hold was taken'; fi
}

# mg_qa — the Land's QA gate as read (contracts/user-commands.txt qa=): off, override, passed, failed-reported, or -.
mg_qa() {
  jq -r -L "$SC_DIR/machine" 'include "facts";
    . as $F | [.repos[] | select(.ok and .story_tip != null) | . as $r | {s: qa_of($F; $r), d: (($r.story_qa // $r.story_qa_carry // {}).description // "")}] as $q
    | if .config.qa == "off" then "off"
      elif ($q | length) > 0 and ($q | all(.s == "success")) and ($q | any(.d | test("override by the user"))) then "override"
      elif ($q | length) > 0 and ($q | all(.s == "success")) then "passed"
      elif ($q | any(.s == "failure")) and .config.qa == "reported" then "failed-reported"
      else "-" end' "$MC_DIR/facts.json"
}

# mg_merge_one <repo> <slug> <n> <head> — merge one PR pinned to <head>. However the call ended, GitHub's own record then says
# what became of it: `gh pr merge` ends well on a PR that has merged already, on whatever commit, and never compares it.
# 0 merged on that head by this account (MG_OID: the merge commit; an earlier call's merge that came late too); 1 refused, by
# GitHub's own no (github_no) or by gh.sh before it asked; 4 unknown (MG_ASKED, MG_ERR): GitHub doesn't show it merged, which it
# may still do, or its record can't be read; 3 not this call's, read again: merged on another head or by another account
# (other= printed), or open on another head, on which the merge asked for can't go through. Nothing is asked twice here: the
# next call reads first.
MG_ERR="" MG_OID=""
mg_merge_one() {
  local pr rc at by me said no=""
  MG_OID=""
  github "$2" env JSW_LANDING="${MG_ENTRY:-user.sh}" bash "$GH_SH" pr merge "$3" -R "$2" --merge --match-head-commit "$4" >/dev/null 2>"$ERRF"; rc=$?
  said=$(cat "$ERRF")
  if [ "$rc" -eq 0 ]; then MG_ERR="$2#$3: the merge call ended well"
  else
    case "$said" in "jst-gh: "*) MG_ERR="$2#$3: the merge wasn't asked for ($(mc_err))"; return 1 ;; esac
    # "refused" is only GitHub's own no. Any other failure, in words nobody listed too, is an answer that is missing
    if github_no "$said"; then no=1; MG_ERR="$2#$3: GitHub refused the merge ($(mc_err))"
    elif github_merging "$said"; then MG_ERR="$2#$3: GitHub is merging it already ($(mc_err))"
    elif grep -q "^no answer from GitHub" "$ERRF"; then MG_ERR="$2#$3: $(mc_err)"
    else MG_ERR="$2#$3: no answer of GitHub's to the merge ($(mc_err))"; fi
  fi
  if ! pr=$(land_pr_read "$2" "$3"); then
    # after GitHub's own no nothing of this call's is on its way: only whether somebody else merged it isn't known
    if [ -n "$no" ]; then MG_ERR="$MG_ERR, and whether it has merged meanwhile can't be read ($(mc_err))"
    else MG_ASKED="merge $2#$3 ${4:0:12}"; MG_ERR="$MG_ERR, and whether it went through can't be read ($(mc_err))"; fi
    return 4
  fi
  at=$(printf '%s' "$pr" | cut -f5)
  if [ "$(printf '%s' "$pr" | cut -f3)" = true ]; then
    if [ -z "$at" ]; then MG_ASKED="merge $2#$3 ${4:0:12}"; MG_ERR="$MG_ERR, and GitHub doesn't say which commit it merged"; return 4; fi
    by=$(printf '%s' "$pr" | cut -f6); me=$(jq -r --arg r "$1" '[.repos[] | select(.repo == $r) | .viewer // ""] | first // ""' "$MC_DIR/facts.json")
    if [ "$at" != "$4" ] || { [ -n "$by" ] && [ -n "$me" ] && [ "$by" != "$me" ]; }; then
      printf 'other=%s %s#%s %s %s\n' "$1" "$2" "$3" "${at:0:12}" "${by:--}"
      printf 'repos: %s#%s was merged by %s on %s, not by this call, which had asked for %s\n' "$2" "$3" "${by:-somebody else}" "${at:0:12}" "${4:0:12}" >&2
      return 3
    fi
    MG_OID=$(printf '%s' "$pr" | cut -f4)
    return 0
  fi
  [ -z "$no" ] || return 1
  [ -z "$at" ] || [ "$at" = "$4" ] || return 3
  MG_ASKED="merge $2#$3 ${4:0:12}"; MG_ERR="$MG_ERR, and GitHub doesn't show it as merged: it may still go through"
  return 4
}

# mg_waits <slug> <n> <head, 12 hex> <the decision's row for it, JSON> — a head whose CI isn't finished stops the merge:
# ci=pending, the required workflows with no run on it yet (unstarted=), and why; exits
mg_waits() {
  local un no said names
  names='. // [] | if length < 2 then join("") else (.[:-1] | join(", ")) + " and " + .[-1] end'
  un=$(printf '%s' "$4" | jq -r '(.ci_not.unstarted // []) | join(" ")')
  no=$(printf '%s' "$4" | jq -r "(.ci_not.untold) | $names")
  said=$(printf '%s' "$4" | jq -r "(.ci_not.unstarted) | $names")
  printf 'ci=pending %s#%s %s\n' "$1" "$2" "$3"
  [ -z "$un" ] || printf 'unstarted=%s#%s %s\n' "$1" "$2" "$un"
  if [ -n "$no" ]; then mg_fail 1 "$OPT_KEY: GitHub can't tell yet what $1#$2's CI reads on $3 ($no): merge again once it can (user.sh merge $OPT_KEY)"; fi
  if [ -n "$un" ]; then mg_fail 1 "$OPT_KEY: $1#$2's CI hasn't started on $3 ($said): merge again once it passes; if it doesn't start within a few minutes, close the pull request on GitHub and open it again: the approval stays on the commit (user.sh merge $OPT_KEY)"; fi
  mg_fail 1 "$OPT_KEY: $1#$2's CI is still running on $3: merge again once it passes (user.sh merge $OPT_KEY)"
}

v_merge() {
  local key="$OPT_KEY" round u st ac who code kind reason rows r row repo slug n head rv ci done_any="" qa="-" lander rc why all
  [ -n "${JSW_USER_SH:-}" ] || [ -n "${JSW_ENTRY:-}" ] || die_usage "merge is the user's: user.sh merge $key"   # repos.sh's guard said it first
  mc_requires; mc_scratch
  if [ -n "$OPT_LANDFLAG" ]; then printf 'story=%s\n' "$key"; else printf 'key=%s\n' "$key"; fi
  MG_ENTRY=""; [ -n "${JSW_USER_SH:-}" ] || MG_ENTRY="entry $JSW_ENTRY"   # gh.sh's pr merge marker (its JSW_LANDING)
  for round in 1 2 3 4 5 6 7 8; do
    if [ -z "$MG_SET" ]; then mc_read "$key" next
    else mc_collect "$key" next; [ -z "$MC_REFUSE" ] || mg_unread "$MC_REFUSE"; fi
    u=$(land_unit "$key")
    st=$(printf '%s' "$u" | jq -r .state); reason=$(printf '%s' "$u" | jq -r .reason)
    if [ "$st" = unknown ] || ! jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0)' "$MC_DIR/facts.json" >/dev/null; then
      mg_unread "$reason"
    fi
    # a lander's commit whose push got no answer, on the branch by this read: this call's, named as any other
    ! land_found || MG_LANDED=${LAND_PUSHED:0:12}
    ac=$(printf '%s' "$u" | jq -r .action); who=$(printf '%s' "$u" | jq -r .who); code=$(printf '%s' "$u" | jq -r '.code // "-"')
    kind=$(jq -r .kind "$MC_DIR/facts.json")
    MLOCK_HOLD_FOR=$(jq -r '.story // .key' "$MC_DIR/facts.json")
    # A verdict or a story's QA record carried over a verified clean refresh, not posted on it yet (a re-post GitHub
    # refused): posted first, then read again, so what merges is covered by what is on GitHub (as the lander does).
    if jq -e '[.repos[] | select(.ok) | (.prs[] | select(.state == "OPEN" and .carry != null)), select(.story_qa_carry != null)] | length > 0' "$MC_DIR/facts.json" >/dev/null; then
      mg_lock "$(jq -r '.story // .key' "$MC_DIR/facts.json")"
      RF_OUT="" RF_REASON=""
      for r in $(jq -r '[.repos[] | select(.ok) | .prs[] | select(.state == "OPEN" and .carry != null) | .key] | unique | .[]' "$MC_DIR/facts.json"); do
        rf_carry "$r"; mg_carried $?
      done
      rf_carry_qa; mg_carried $?
      mlock_release
      continue
    fi
    if [ -n "$OPT_LANDFLAG" ]; then
      [ "$kind" = story ] || mg_fail 1 "$key isn't a story: user.sh merge $key merges an issue's (or a feature's) PRs"
      if [ -z "$MG_R5" ]; then   # once, before anything: R5 refreshes first, if development moved under its open PRs
        MG_R5=1
        if [ "$st $ac $who" = "refresh refresh user" ]; then
          land_r5; rc=$?
          case "$rc" in
            0)  printf 'refreshed=yes\n'; continue ;;
            # a refused push: read again and refresh again, as the lander does; refused every time, the hold this Land
            # took is dropped (its refresh didn't happen), and the error says both
            75) MG_R5_TRIES=$((MG_R5_TRIES + 1))
                if [ "$MG_R5_TRIES" -lt "$LAND_ROUNDS" ]; then MG_R5=""; continue; fi
                printf 'refreshed=no\n'
                [ -z "$RF_LOST" ] || mg_unread "the R5 refresh: $RF_REASON"
                mg_fail 1 "the R5 refresh's push was refused $LAND_ROUNDS times (${RF_REASON%: read again}): $(mg_hold_drop); run it again" ;;
            20) printf 'refreshed=no\n'; mg_fail 1 "$L_REASON" ;;
            4)  mg_fail 4 "$L_REASON" ;;
            *)  mg_fail 1 "$L_REASON" ;;
          esac
        fi
        printf 'refreshed=no\n'
      fi
      if [ -z "$done_any" ] && [ "$qa" = - ]; then
        qa=$(mg_qa); printf 'qa=%s\n' "$qa"
      fi
      # QA due again (a refresh the hold or a conflict asked QA again for): the Land stops here, the refresh done
      if [ "$st" = qa ] && [ -n "$L_REFRESHED" ]; then printf 'landed=-\nstate=qa\nreason=%s\n' "$L_PRE$reason"; mlock_release; exit 0; fi
    elif [ "$kind" = story ] && [ "$st" != merged ]; then
      mg_fail 1 "$key is a story: its merge is its Land (user.sh land $key)"
    fi
    case "$st" in
      merged)
        mg_merged ;;
      landing)
        mg_lock landing
        land_act "$key" "$u"; rc=$?
        # only a commit the lander made: pointers already there (no commit) leave the branch's own head unnamed
        [ -z "$LAND_PUSHED" ] || MG_LANDED=${LAND_PUSHED:0:12}
        case "$rc" in
          0|75|10) continue ;;
          4)  [ -n "$MG_MERGED" ] || mg_fail 4 "$L_REASON: nothing more done, run it again"
              mg_unread "$L_REASON" ;;
          *)  mg_fail 1 "$L_REASON" ;;
        esac ;;
      approved|merging)
        [ "$ac $who" = "merge user" ] || mg_fail 1 "$key is $st, its next step the $who's ($ac): $reason"
        # the PRs to merge now: every open member PR, in the project's member order; the root's once none is open
        rows=$(jq -r --arg k "$key" '[.repos[] | select(.ok) | . as $r | .prs[] | select(.key == $k and .state == "OPEN" and (.cross | not))
                 | {repo: $r.repo, role: $r.role, slug: $r.slug, n: .number, head: .head_oid}]
               | (map(select(.role == "member")) | if length > 0 then . else empty end) // map(select(.role == "root"))
               | .[] | [.repo, .slug, (.n | tostring), .head] | @tsv' "$MC_DIR/facts.json")
        [ -n "$rows" ] || mg_fail 1 "$key is $st, and no PR of it is open: $reason"
        # Before the first merge of a set, what GitHub can't tell yet on any open head of it holds them all back, the
        # workspace's too (a red one told after the members merged would leave the set half merged); a check judged after
        # the land (after-land) doesn't, whatever it reads now
        if [ "$st" = approved ]; then
          r=$(printf '%s' "$u" | jq -c '[.rows[] | select(.state == "OPEN" and .ci == "pending" and ((.ci_not.untold // []) | length) > 0)] | first // empty')
          [ -z "$r" ] || mg_waits "$(printf '%s' "$r" | jq -r .slug)" "$(printf '%s' "$r" | jq -r .pr)" "$(printf '%s' "$r" | jq -r .head)" "$r"
        fi
        mg_lock landing
        all=1   # the root's PR merges last, once no member's is open: after it, the set has merged
        while IFS=$'\t' read -r repo slug n head; do
          [ -n "$repo" ] || continue
          # the decision's own row for it: its review covers this head, its CI isn't pending
          row=$(printf '%s' "$u" | jq -c --arg r "$repo" '[.rows[] | select(.repo == $r)] | first // {}')
          rv=$(printf '%s' "$row" | jq -r '.review // "-"'); ci=$(printf '%s' "$row" | jq -r '.ci // "-"')
          [ "$rv" = success ] || mg_fail 1 "$key: no jsw/review success covers $slug#$n's head ${head:0:12}: review it first"
          case "$ci" in
            pending) mg_waits "$slug" "$n" "${head:0:12}" "$row" ;;
            red)     printf 'ci=red %s#%s %s\n' "$slug" "$n" "${head:0:12}"; mg_fail 1 "$key: $slug#$n's CI failed on ${head:0:12}: fix it first" ;;
            green) ;;
            # -: no gate is declared for it, or (never a pass) one is and this read has no answer of it
            -)       [ "$(printf '%s' "$row" | jq -r '.gate == true')" = false ] || mg_unread "$slug#$n's CI wasn't read" ;;
            # after-land is a reading of a PR that waits for others, never of one merging now; no other word is a pass
            *)       mg_fail 1 "$key: $slug#$n's CI reads '$ci' on ${head:0:12}, which merges nothing: run it again" ;;
          esac
          mg_merge_one "$repo" "$slug" "$n" "$head"; rc=$?
          case "$rc" in
            0) ;;
            3) all=""; break ;;
            4) mg_fail 4 "$MG_ERR${MG_MERGED:+; $MG_MERGED merged before it}, run it again" ;;
            *) mg_fail 1 "$MG_ERR" ;;
          esac
          printf 'merged=%s %s#%s %s\n' "$repo" "$slug" "$n" "${MG_OID:0:12}"
          MG_MERGED="$MG_MERGED${MG_MERGED:+, }$slug#$n"
          [ "$repo" = . ] || all=""
          done_any=1
        done <<EOF
$rows
EOF
        MG_SET=$all
        continue ;;
      in-review)
        why=$(printf '%s' "$u" | jq -r '[.rows[] | select(.state == "OPEN" and .review != "success")] | first // {} | "\(.slug)#\(.pr | ltrimstr("#")) \(.head)"')
        [ "$why" = "null#null null" ] || [ "$why" = "#null null" ] || [ -z "$why" ] || mg_fail 1 "$key: no jsw/review success covers ${why% *}'s head ${why##* }: review it first"
        mg_fail 1 "$key is in review: $reason" ;;
      failed|stopped)
        if [ -n "$OPT_LANDFLAG" ] && { [ "$st" = failed ] || [ "$code" = qa-rounds ] || [ "$code" = qa-incomplete ]; }; then
          mg_fail 1 "$key: JST_QA=required and jsw/qa reads $( [ "$code" = qa-incomplete ] && echo incomplete || echo failed) on $(jq -r '[.repos[] | select(.role == "root") | .story_tip // "-"] | first | .[0:12]' "$MC_DIR/facts.json"): user.sh override $key --reason … to land anyway"
        fi
        mg_fail 1 "$key is $st${code:+ ($code)}: $reason" ;;
      *)
        mg_fail 1 "$key is $st: $reason" ;;
    esac
  done
  [ -z "$LAND_TRIED" ] || mg_unread "$key kept moving under every read, and a push of the lander's got no answer"
  mg_fail 1 "$key kept moving under every read: run it again"
}

v_relink() {
  local b="$OPT_KEY" a rc out how
  [ -n "${JSW_USER_SH:-}" ] || [ -n "${JSW_ENTRY:-}" ] || die_usage "relink is the user's: user.sh relink $b"
  if [ -n "$OPT_DROP" ]; then a=$OPT_DROP; how=dropped; else a=$OPT_ADD; how=added; fi
  printf 'key=%s\n' "$b"
  if [ "$how" = dropped ]; then
    bash "$JIRA_SH" --role "$OPT_ROLE" issue link remove "$b" --blocked-by "$a" >/dev/null 2>"$ERRF"; rc=$?
    case "$rc" in 0|4) ;; *) printf 'error=Jira refused to remove the link (%s): nothing changed, run it again\n' "$(mc_err)"; exit 1 ;; esac
  else
    bash "$JIRA_SH" --role "$OPT_ROLE" issue link add "$b" --blocked-by "$a" >/dev/null 2>"$ERRF" \
      || { printf 'error=Jira refused the link (%s): nothing changed, run it again\n' "$(mc_err)"; exit 1; }
  fi
  printf 'link=%s %s\n' "$how" "$a"
  out=$(bash "$SC_DIR/repos.sh" next "$b" --role "$OPT_ROLE" 2>/dev/null)
  printf 'state=%s\n' "$(printf '%s\n' "$out" | sed -n 's/^state=//p' | grep . || echo unknown)"
  exit 0
}
