# machine/qa.sh — story QA (stories-spec.md §9, §10; D5, D6, Q3, Q4, Q5; JSW-90): sourced by repos.sh.
#
#   record qa <passed|failed|incomplete> [<STORY>] [--plan <KEY>|findings]
#       A QA run's result as the `jsw/qa` commit status (contracts/record-qa.txt) on each head of the story's set: the
#       root's story branch, and each member's whose story branch has commits development lacks (facts.jq's qa_round),
#       each the HEAD checked out here (the story's worktree: QA tested what is pushed). A round is one run per plan:
#       each feature's docs/qa/<KEY>.md on the story's branch, plus `findings` when findings were open as the round
#       began. With --plan, the run's result for its plan goes into the machine's record of the round
#       (refs/jsw/qa/<STORY> on the root's origin: `round=<heads> <n> <the findings open as it began>` once, then
#       `result=<heads> <plan> <result> <run>` per plan, the heads being `<repo>=<sha12>,…`), and the status is posted
#       once every plan has a result (failure when one failed, else error when one was incomplete, else success);
#       until then nothing is posted and `waits=` names the plans left. Without --plan, the whole round at once.
#   record qa override [<STORY>] --reason <text>
#       The QA override, the user's ("Land without passing QA": user.sh override calls it): a jsw/qa success whose
#       description says `override by the user: <reason>` on the exact heads, and the reason on the story as a comment.
#   record finding [<KEY>] --text <text>
#       A problem a run noticed outside its own feature: a comment on the story whose first line is `Finding: <text>`
#       (contracts/story-findings.txt). It never fixes, reopens or creates anything. KEY a feature names its story.
#   dismiss <STORY> --finding <id> --reason <text>
#       The user's (user.sh dismiss): an open finding dismissed, `Finding dismissed: <id> · <reason>` on the story.
#   fixes <STORY> [--findings <ids>] [--leave-out <ids>] [--part <n>]
#       The user's confirm-fixes (user.sh confirm-fixes calls it, step 4): a failed round's fixes feature, a sub-task
#       "Fixes: round <n>" ("… (part <p>)" when the user splits the round), keyed on the story, the round and the part
#       (refs/jsw/created/<STORY> and Jira's create key, as a refresh feature's), and the findings it takes, on the
#       story: `Findings taken: <ids> · into <KEY> (Fixes: round <n>)`, which closes them. Its description records them
#       (`Findings: <ids>`, or none): a re-run takes those, never what is open now. From state failed (under reported, a
#       round that failed); a later part (--part <n>) also while the round's first part is open (the story collecting).
#   release-hold <STORY> --reason <text>
#       The user's (a stopped or abandoned story: user.sh calls it, nothing else may): the story's hold on the landing lock
#       (JST_STORY_QA_ON_REFRESH=hold, machine/lock.sh) released, the reason on the story as a comment before it
#       (`Releasing the landing hold (user): <reason>`), and `Landing hold released (user): <reason>` only once
#       mlock_hold_end did it (a refused release leaves none; a re-run posts it once the hold is gone), each once. A hold
#       ends on its own when its story lands, or after JST_QA_HOLD_TTL.
#
# Every verb reads the machine first (an unknown read writes nothing: exit 4), writes under the story's lock, and is
# idempotent: re-run, it finds what it made (`exists`) and finishes what a crash left, never a second status, finding,
# comment or feature. A write that fails is refused (exit 1), never answered as done. Nothing here runs on its own:
# a run records its own QA result or finding; dismiss, fixes and the override are the user's decisions.
#
# contract: record-qa (contracts/record-qa.txt): record qa posts it; read back by the machine (facts.jq qa_of) and by jira-sdlc-web core/machine.py (parse_record).
# contract: story-findings (contracts/story-findings.txt): record finding, dismiss and fixes write its lines; read by facts.jq (findings_of) and by jira-sdlc-web core/machine.py (parse_finding).

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # fetch_again

QD="" QS="" QK="" QC_ID=""

# qa_read <KEY> — collect and decide; QD the decision, QS the story's read, QK the story's key. An unknown read ends the
# run (exit 4, error=); a key that is no story's ends it refused.
qa_read() {
  mc_requires; mc_scratch
  mc_read "$1" record
  QD=$(jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json") || fail "decide failed (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)"
  QS=$(printf '%s' "$QD" | jq -c '.story_read // empty')
  if [ "$(printf '%s' "$QD" | jq -r .state)" = unknown ] || [ "$(printf '%s' "$QS" | jq -r '.state // ""')" = unknown ] \
     || ! jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0) and (.local.ok != false) and (.comments.ok != false)' "$MC_DIR/facts.json" >/dev/null; then
    printf 'error=%s: read again (an unknown read writes nothing)\n' "$(printf '%s' "$QD" | jq -r '(.story_read.reason // .reason) // "the read is incomplete"')"; exit 4
  fi
  [ -n "$QS" ] || fail "$1 is no story, nor a story's feature: QA, findings and fixes features are a story's"
  QK=$(printf '%s' "$QS" | jq -r .story)
}
qs() { printf '%s' "$QS" | jq -r "$1"; }

# qa_comment <story> <first line> <second line> — a comment on the story, then its id in QC_ID (the newest comment whose
# first line it is: jira.sh's add prints nothing). 0 posted; 1 refused (ERRF: nothing posted); 4 posted, but its id
# couldn't be read back (an unknown read: the caller ends with exit 4, and its re-run finds the comment).
qa_comment() {
  local out
  printf '%s\n%s\n' "$2" "$3" > "$MC_DIR/comment.txt"
  bash "$JIRA_SH" --role "$OPT_ROLE" issue comment add "$1" --body-file "$MC_DIR/comment.txt" >/dev/null 2>"$ERRF" || return 1
  out=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue comment list "$1" 2>"$ERRF") || return 4
  QC_ID=$(printf '%s' "$out" | jq -r --arg f "$2" "$MC_COMMENTS_JQ | map(select(.first == \$f)) | last | .id // empty" 2>/dev/null)
  [ -n "$QC_ID" ] || { echo "the comment list doesn't show it yet" > "$ERRF"; return 4; }
  return 0
}
# qa_said <rc> <what> — a qa_comment that didn't post (1: refused, exit 1) or whose id couldn't be read back (4: exit 4).
qa_said() {
  case "$1" in
    4) printf 'error=%s was posted on %s, but it can'"'"'t be read back (%s): run it again to see it\n' "$2" "$QK" "$(awk 'NF { print; exit }' "$ERRF")"; exit 4 ;;
    *) fail "Jira refused $2 on $QK: $(awk 'NF { print; exit }' "$ERRF")" ;;
  esac
}
# qa_comment_id <first line> — the id of the newest comment on the story (this read) whose first line it is, else empty.
qa_comment_id() { jq -r --arg f "$1" '[.comments.items[] | select(.first == $f)] | last | .id // empty' "$MC_DIR/facts.json"; }
# qa_line <text> <what> — QL, the text on one line, trimmed; refused (the run ends) when empty or several lines.
QL=""
qa_line() {
  case "$1" in *"
"*) fail "$2 is one line (got several)" ;; esac
  QL=$(printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ -n "$QL" ] || fail "$2 is empty"
}

# --- the round's record (refs/jsw/qa/<STORY>) -----------------------------------------------------------------------
QR_OLD="" QR_LINES=""
# qr_read <story> — the record as origin has it: QR_OLD its commit (empty: none yet), QR_LINES its lines. 4 a read failed.
qr_read() {
  local ref="refs/jsw/qa/$1" out
  out=$($TMOUT_CMD git -C "$ROOT" ls-remote origin "$ref" 2>"$ERRF") || return 4
  QR_OLD=$(printf '%s\n' "$out" | awk '{ print $1; exit }'); QR_LINES=""
  [ -n "$QR_OLD" ] || return 0
  fetch_again $TMOUT_CMD git -C "$ROOT" fetch -q origin "+$ref:$ref" 2>"$ERRF" || return 4
  QR_LINES=$(git -C "$ROOT" log -1 --format=%B "$QR_OLD" 2>"$ERRF") || return 4
  QR_LINES=$(printf '%s\n' "$QR_LINES" | grep -E '^(result|round|again)='; true)
}
# qr_write <story> <lines> — the record replaced, leased on the one read (the last 200 lines). 1 a write failed.
qr_write() {
  local ref="refs/jsw/qa/$1" t c
  t=$(git -C "$ROOT" mktree </dev/null 2>"$ERRF") || return 1
  c=$(printf 'jsw qa %s\n\n%s\n' "$1" "$(printf '%s\n' "$2" | tail -n 200)" | git -C "$ROOT" commit-tree "$t" 2>"$ERRF") || return 1
  $TMOUT_CMD git -C "$ROOT" push -q --force-with-lease="$ref:$QR_OLD" origin "$c:$ref" 2>"$ERRF" || return 1
  git -C "$ROOT" update-ref "$ref" "$c" 2>/dev/null \
    || printf 'repos: recorded the QA result, but the local %s could not be moved: the next fetch brings it\n' "$ref" >&2
  return 0
}

# qa_heads — "repo\tslug\tsha\tlabel" per head the story's QA covers (facts.jq's qa_round.heads).
qa_heads() { qs '.qa_round.heads[] | [.repo, .slug, .sha, .label] | @tsv'; }

# qa_checked_out <heads> — each head is the HEAD checked out here, in its repo: QA tested what is pushed. A HEAD git
# can't read is unknown (exit 4), never "another commit".
qa_checked_out() {
  local repo slug sha label dir here rc
  while IFS=$'\t' read -r repo slug sha label; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    here=$(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null); rc=$?
    [ "$rc" -le 1 ] || { printf 'error=%s: git can'"'"'t read the HEAD checked out here: read again\n' "$label"; exit 4; }
    [ "$here" = "$sha" ] || fail "$label's story head ${sha:0:12} isn't the HEAD checked out here (${here:-none}): QA what is pushed (pull it), then record"
  done <<EOF
$1
EOF
}

# qa_post <heads> <state> <description> <match> — the status on each head, unless the head's newest valid jsw/qa
# already says it (its description starts with <match>: the same result and round, or the same override): `exists`.
qa_post() {
  local repo slug sha label cur out created id
  while IFS=$'\t' read -r repo slug sha label; do
    [ -n "$repo" ] || continue
    cur=$(jq -r --arg r "$repo" --arg s "$2" --arg m "$4" '.repos[] | select(.repo == $r) | . as $x
            | select($x.story_qa != null and $x.story_qa_at == $x.story_tip and $x.story_qa.state == $s
                     and $x.story_qa.creator == $x.viewer and ($x.story_qa.description | startswith($m)))
            | $x.story_qa.created' "$MC_DIR/facts.json")
    if [ -n "$cur" ]; then printf 'recorded=%s %s %s exists\n' "$label" "${sha:0:12}" "$2"; continue; fi
    out=$($TMOUT_CMD bash "$GH_SH" api -X POST "repos/$slug/statuses/$sha" -f state="$2" -f context=jsw/qa -f description="$3" 2>"$ERRF") \
      || fail "$label: GitHub refused the jsw/qa status: $(awk 'NF { print; exit }' "$ERRF")"
    printf '%s' "$out" | jq -e --arg s "$2" --arg d "$3" '.state == $s and .context == "jsw/qa" and .description == $d' >/dev/null 2>&1 \
      || fail "$label: GitHub's answer to the post isn't the status sent: $(printf '%s' "$out" | head -c 200)"
    created=$(printf '%s' "$out" | jq -r '.created_at // ""'); id=$(printf '%s' "$out" | jq -r '.id // "-"')
    mlock_posted "$sha jsw/qa $id $created"
    printf 'recorded=%s %s %s %s\n' "$label" "${sha:0:12}" "$2" "$created"
  done <<EOF
$1
EOF
}

v_record() {
  case "$OPT_RECORD" in
    review)  v_record_review ;;
    qa)      v_record_qa ;;
    finding) v_record_finding ;;
  esac
}

v_record_qa() {
  local key result state desc round heads plans hk lines new left agg match reason first cid label p
  key=$OPT_KEY
  [ -n "$key" ] || key=$(mc_branch_key "$(git -C "$ROOT" branch --show-current 2>/dev/null)")
  [ -n "$key" ] || fail "no story key: the root isn't on the story's branch here, so name it (record qa $OPT_VERDICT <STORY>)"
  result=$OPT_VERDICT
  [ "$result" = override ] || rec_run || fail "$REC_ERR"
  qa_read "$key"
  [ "$(printf '%s' "$QD" | jq -r .kind)" != single ] || fail "$key is no story: QA records are a story's"
  [ "$(jq -r .config.qa "$MC_DIR/facts.json")" != off ] || fail "JST_QA is off: $QK has no story QA to record"
  [ "$(qs .qa_round.due)" = true ] \
    || fail "$QK is $(qs .state) ($(qs .reason)): QA records on a story whose features have all merged, current with $BASE_BRANCH"
  heads=$(qa_heads); [ -n "$heads" ] || fail "$QK has no head to record on"
  [ "$result" = override ] || qa_checked_out "$heads"
  round=$(qs .qa_round.next_round)
  mlock_take "$QK" || fail "$MLOCK_ERR"
  printf 'story=%s\nround=%s\n' "$QK" "$round"
  if [ -n "$OPT_PLAN" ]; then
    plans=$(qs '.qa_round.plans | join(" ")')
    case " $plans " in *" $OPT_PLAN "*) ;; *) fail "$OPT_PLAN is no plan of $QK's round $round (its plans: ${plans:-none})" ;; esac
    qr_read "$QK" || { printf 'error=the record of %s'"'"'s QA rounds can'"'"'t be read (%s): read again\n' "$QK" "$(awk 'NF { print; exit }' "$ERRF")"; exit 4; }
    hk=$(qs .qa_round.key)
    lines=$(printf '%s\n' "$QR_LINES" | grep -v "^result=$hk $OPT_PLAN "; true)
    new=$(printf '%s\nresult=%s %s %s %s\n' "$lines" "$hk" "$OPT_PLAN" "$result" "$REC_RUN" | awk 'NF')
    printf '%s\n' "$new" | grep -q "^round=$hk " \
      || new=$(printf '%s\nround=%s %s %s\n' "$new" "$hk" "$round" "$(qs '.qa_round.snapshot // .qa_round.open | if length == 0 then "-" else join(",") end')" | awk 'NF')
    # the same result for the plan on these heads (another run's or this one's) changes nothing
    if [ "$(printf '%s\n' "$QR_LINES" | grep "^result=$hk $OPT_PLAN " | cut -d' ' -f3)" != "$result" ]; then
      qr_write "$QK" "$new" || fail "$OPT_PLAN's result couldn't be recorded ($(awk 'NF { print; exit }' "$ERRF")): nothing posted"
    fi
    printf 'plan=%s %s\n' "$OPT_PLAN" "$result"
    left=""
    for p in $plans; do printf '%s\n' "$new" | grep -q "^result=$hk $p " || left="${left:+$left,}$p"; done
    if [ -n "$left" ]; then printf 'waits=%s\n' "$left"; mlock_release; exit 0; fi
    agg=$(printf '%s\n' "$new" | grep "^result=$hk " | cut -d' ' -f3 | sort -u | paste -sd' ' -)
    case " $agg " in *" failed "*) result=failed ;; *" incomplete "*) result=incomplete ;; *) result=passed ;; esac
  fi
  case "$result" in
    passed)     state=success; desc="v1 passed · round $round · run $REC_RUN"; match="v1 passed · round $round · " ;;
    failed)     state=failure; desc="v1 failed · round $round · run $REC_RUN"; match="v1 failed · round $round · " ;;
    incomplete) state=error;   desc="v1 incomplete · round $round · run $REC_RUN"; match="v1 incomplete · round $round · " ;;
    override)
      qa_line "$OPT_REASON" "--reason"; reason=$QL
      state=success; desc=$(jq -rn --arg d "v1 passed · round $round · override by the user: $reason" '$d | .[0:140]'); match=$desc ;;
  esac
  qa_post "$heads" "$state" "$desc" "$match"
  if [ "$result" = override ]; then
    first="QA override by the user: round $round · $reason"
    cid=$(qa_comment_id "$first")
    if [ -z "$cid" ]; then
      label=$(printf '%s\n' "$heads" | awk -F'\t' 'NF { printf "%s%s %s", (n++ ? ", " : ""), $4, substr($3, 1, 12) }')
      qa_comment "$QK" "$first" "Land without passing QA: a jsw/qa success naming this reason on $label (repos.sh record qa override); later commits are QA'd again." \
        || qa_said $? "the override's comment (the override is recorded on the heads: run it again)"
      cid=$QC_ID
    fi
    printf 'comment=%s\n' "$cid"
  fi
  mlock_release
  printf 'record=%s\n' "$desc"
  exit 0
}

v_record_finding() {
  local key text first cid
  key=$OPT_KEY
  [ -n "$key" ] || key=$(mc_branch_key "$(git -C "$ROOT" branch --show-current 2>/dev/null)")
  [ -n "$key" ] || fail "no key: the root isn't on an issue branch here, so name the story (record finding <STORY>)"
  rec_run || REC_RUN=""
  qa_line "$OPT_TEXT" "--text"; text=${QL#Finding: }
  [ "$(printf '%s' "$text" | jq -Rr 'length')" -le 240 ] || fail "--text is one line of at most 240 characters: the details go in the run's report"
  qa_read "$key"
  [ "$(qs .state)" != merged ] || fail "$QK has landed: a fix is a new issue now (stories-spec.md §9)"
  first="Finding: $text"
  printf 'story=%s\n' "$QK"
  cid=$(qa_comment_id "$first")
  if [ -n "$cid" ]; then printf 'finding=%s exists\n' "$cid"; exit 0; fi
  mlock_take "$QK" || fail "$MLOCK_ERR"
  qa_comment "$QK" "$first" "Recorded by ${REC_RUN:-hand} (repos.sh record finding): the run that found it never fixes it; the user takes it into a fixes feature, or dismisses it." \
    || qa_said $? "the finding"
  mlock_release
  printf 'finding=%s created\n' "$QC_ID"
  exit 0
}

v_dismiss() {
  local id=$OPT_FINDING reason cid
  qa_line "$OPT_REASON" "--reason"; reason=$QL
  qa_read "$OPT_KEY"
  [ "$QK" = "$OPT_KEY" ] || fail "$OPT_KEY is a feature: dismiss names its story ($QK)"
  printf 'story=%s\n' "$QK"
  cid=$(jq -r --arg i "$id" '[.comments.items[] | select(.first | test("^Finding dismissed: " + $i + "( |$)"))] | last | .id // empty' "$MC_DIR/facts.json")
  if [ -n "$cid" ]; then printf 'dismissed=%s\ncomment=%s\n' "$id" "$cid"; exit 0; fi
  printf '%s' "$QS" | jq -e --arg i "$id" 'any(.findings[]; .id == $i)' >/dev/null \
    || fail "$id is no open finding of $QK (repos.sh story $QK lists them)"
  mlock_take "$QK" || fail "$MLOCK_ERR"
  qa_comment "$QK" "Finding dismissed: $id · $reason" "Dismissed by the user (repos.sh dismiss, user.sh dismiss): never checked again." \
    || qa_said $? "the dismissal"
  mlock_release
  printf 'dismissed=%s\ncomment=%s\n' "$id" "$QC_ID"
  exit 0
}

# fx_takes <fixes feature> <" open ids "> — QT, the findings a fixes feature takes: its description's `Findings: <ids>` (or
# `none`), as its create recorded them, those still open (one dismissed meanwhile stays dismissed). Never what is open now:
# a finding recorded since, or one the user left out, stays open. A read that fails ends the run unknown (exit 4).
QT=""
fx_takes() {
  local desc t x
  desc=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue view "$1" --fields description 2>"$ERRF") \
    || { printf 'error=%s'"'"'s description, which lists what it takes, can'"'"'t be read (%s): read again\n' "$1" "$(awk 'NF { print; exit }' "$ERRF")"; exit 4; }
  t=$(printf '%s' "$desc" | jq -r '[.fields.description | .. | objects | select(.type? == "text") | .text | select(startswith("Findings: "))]
                                   | first // "" | ltrimstr("Findings: ")' 2>/dev/null) \
    || { printf 'error=%s'"'"'s description can'"'"'t be read as JSON: read again\n' "$1"; exit 4; }
  printf '%s' "$t" | grep -Eqx 'none|[0-9]+(,[0-9]+)*' \
    || fail "$1's description has no \`Findings: <ids>\` line (made by hand?): what it takes can't be told; take them on the story by hand"
  [ "$t" != none ] || t=""
  [ -z "$OPT_FINDINGS$OPT_LEAVE" ] || printf 'repos: %s exists already: it takes what it was confirmed with (%s); --findings and --leave-out change nothing now\n' "$1" "${t:-none}" >&2
  QT=$(for x in $(printf '%s' "$t" | tr ',' ' '); do case "$2" in *" $x "*) printf '%s\n' "$x" ;; esac; done | paste -sd, -)
}

v_fixes() {
  local round part summary ckey fx status open sel x first cid took state
  qa_read "$OPT_KEY"
  [ "$QK" = "$OPT_KEY" ] || fail "$OPT_KEY is a feature: fixes names its story ($QK)"
  part=${OPT_PART:-1}; round=$(qs .round)
  summary="Fixes: round $round"; ckey="fixes-$QK-r$round"
  [ "$part" = 1 ] || { summary="$summary (part $part)"; ckey="$ckey-p$part"; }
  fx=$(printf '%s' "$QS" | jq -r --arg s "$summary" '[.features[] | select(.kind == "fixes" and .summary == $s) | .key] | first // empty')
  state=$(qs .state)
  open=" $(qs '[.findings[].id] | join(" ")') "
  printf 'story=%s\nround=%s\n' "$QK" "$round"
  if [ -n "$fx" ]; then
    status=exists
    # what it took, when its comment is there (a re-run finishes a crash between the create and the comment)
    took=$(jq -r --arg fx "$fx" '[.comments.items[] | select(.first | test("^Findings taken: [0-9,]+ · into " + $fx + " "))] | last
             | if . == null then "" else "\(.id)\t\(.first | capture("^Findings taken: (?<i>[0-9,]+)").i)" end' "$MC_DIR/facts.json")
    if [ -n "$took" ]; then printf 'fixes=%s exists\nfindings=%s\ncomment=%s\n' "$fx" "${took#*	}" "${took%%	*}"; exit 0; fi
    # No comment yet: it takes what its create recorded on it, its description's `Findings: <ids>` (or `none`), never
    # what is open now (a finding recorded since, or one the user left out, stays open). Those still open, that is: one
    # dismissed meanwhile stays dismissed.
    fx_takes "$fx" "$open"; sel=$QT
  else
    # failed: under required; under reported a failed round doesn't hold the story, yet its fixes feature is the user's
    # to confirm all the same; a later part of a round whose first part is confirmed and open (the story collecting it)
    if [ "$state" != failed ] && ! { [ "$(jq -r .config.qa "$MC_DIR/facts.json")" = reported ] \
         && [ "$(qs '.qa_round.states | index("failure") != null')" = true ]; } \
       && ! { [ "$part" != 1 ] && [ "$state" = collecting ] \
              && [ "$(printf '%s' "$QS" | jq --arg r "Fixes: round $round" '[.features[] | select(.kind == "fixes" and .state != "merged" and (.summary == $r or (.summary | startswith($r + " (part "))))] | length > 0')" = true ]; }; then
      case "$(qs .code)" in
        qa-rounds) fail "$QK reached JST_STORY_QA_ROUNDS ($(qs .reason)): past the round limit nothing is automatic, the user decides" ;;
        *) fail "$QK is $state ($(qs .reason)): a fixes feature is confirmed for a failed QA round" ;;
      esac
    fi
    # the findings it takes: every open one, or those named, less those left out; each must be open
    if [ -n "$OPT_FINDINGS" ]; then sel=""; for x in $(printf '%s' "$OPT_FINDINGS" | tr ',' ' '); do
        case "$open" in *" $x "*) sel="$sel $x" ;; *) fail "$x is no open finding of $QK (repos.sh story $QK lists them)" ;; esac; done
    else sel=$open; fi
    for x in $(printf '%s' "$OPT_LEAVE" | tr ',' ' '); do
      case "$open" in *" $x "*) ;; *) fail "$x is no open finding of $QK (repos.sh story $QK lists them)" ;; esac
      sel=$(printf '%s\n' $sel | grep -vx "$x" | paste -sd' ' -)
    done
    sel=$(printf '%s\n' $sel | awk 'NF' | paste -sd, -)
  fi
  mlock_take "$QK" || fail "$MLOCK_ERR"
  if [ -z "$fx" ]; then
    # its description records what it takes (`Findings: <ids>`, or none): a re-run takes that, and nothing else
    { printf 'Fixes what QA round %s of the story %s found (stories-spec.md §9): an ordinary feature of the story, built, reviewed and merged like any, its QA plan (docs/qa/<KEY>.md) checking each item below.\n' "$round" "$QK"
      printf 'Findings: %s\n' "${sel:-none}"
      for x in $(printf '%s' "$sel" | tr ',' ' '); do jq -r --arg i "$x" '.comments.items[] | select(.id == $i) | "- \(.first) (comment \(.id))"' "$MC_DIR/facts.json"; done
      [ -n "$sel" ] || printf -- '- (no finding taken: see the QA report of round %s on the story)\n' "$round"
    } > "$MC_DIR/fixes.desc"
    mc_keyed_create "$QK" "$ckey" "$summary" "$MC_DIR/fixes.desc" "$ckey"
    case $? in
      0) fx=$MK_KEY; status=created ;;
      6) printf 'error=%s\n' "$MK_REASON"; exit 4 ;;
      4) printf 'error=%s: read again%s\n' "$MK_REASON" "$([ -n "$MK_KEY" ] || printf ' (nothing created)')"; exit 4 ;;
      *) fail "$MK_REASON" ;;
    esac
    # found, not created (an earlier run created it, then stopped): it takes what that run confirmed it with
    if [ -n "$MK_FOUND" ]; then status=exists; fx_takes "$fx" "$open"; sel=$QT; fi
  fi
  cid=-
  if [ -n "$sel" ]; then
    first="Findings taken: $sel · into $fx ($summary)"
    cid=$(qa_comment_id "$first")
    if [ -z "$cid" ]; then
      qa_comment "$QK" "$first" "Taken by the user's confirm-fixes (repos.sh fixes, user.sh confirm-fixes): $fx fixes them; they are no longer open." \
        || qa_said $? "the comment taking $fx's findings ($fx is $status: run it again)"
      cid=$QC_ID
    fi
  fi
  mlock_release
  printf 'fixes=%s %s\nfindings=%s\ncomment=%s\n' "$fx" "$status" "${sel:--}" "$cid"
  exit 0
}

v_release_hold() {
  local reason going gone gid cid rc
  qa_line "$OPT_REASON" "--reason"; reason=$QL
  qa_read "$OPT_KEY"
  [ "$QK" = "$OPT_KEY" ] || fail "$OPT_KEY is a feature: release-hold names its story ($QK)"
  printf 'story=%s\n' "$QK"
  # Said in an order that's never false when read (JSW-113): the reason as "releasing" first, then the release, then
  # "released" once mlock_hold_end did it. Each line once: a re-run finds them, and finishes what a stop left.
  going="Releasing the landing hold (user): $reason"; gone="Landing hold released (user): $reason"
  gid=$(qa_comment_id "$going"); cid=$(qa_comment_id "$gone")
  mlock_landing_read || { printf 'error=the landing lock can'"'"'t be read (%s): read again\n' "$(awk 'NF { print; exit }' "$ERRF")"; exit 4; }
  if [ -z "$ML_OLD" ] || [ -z "$(ml_field hold)" ]; then
    # no hold: released already. A release whose released line didn't post (it stopped after mlock_hold_end) gets it now.
    if [ -z "$gid" ] || [ -n "$cid" ]; then printf 'hold=none\n'; exit 0; fi
    mlock_take "$QK" || fail "$MLOCK_ERR"
  else
    [ "$(ml_field hold)" = "$QK" ] || fail "the landing lock is held for $(ml_field hold), not $QK: release-hold names the held story"
    mlock_take "$QK" || fail "$MLOCK_ERR"
    if [ -z "$gid" ]; then
      qa_comment "$QK" "$going" "The user's release-hold (repos.sh release-hold) is releasing the landing lock held for $QK's QA (JST_STORY_QA_ON_REFRESH=hold): a \"Landing hold released\" line follows once it is released, never before." \
        || { rc=$?; mlock_release; qa_said "$rc" "the release's reason (nothing released: run it again)"; }
    fi
    mlock_hold_end "$QK"
    case $? in
      0) ;;
      1) mlock_release; fail "$MLOCK_ERR" ;;
      *) mlock_release; printf 'error=%s\n' "$MLOCK_ERR"; exit 4 ;;
    esac
  fi
  if [ -z "$cid" ]; then
    qa_comment "$QK" "$gone" "The landing lock held for $QK's QA (JST_STORY_QA_ON_REFRESH=hold) is released: other landings go on; if $QK lands later, its QA is read on its heads as usual." \
      || { rc=$?; mlock_release; qa_said "$rc" "the released line (the hold is released: run it again to post it)"; }
    cid=$QC_ID
  fi
  mlock_release
  printf 'released=%s\ncomment=%s\n' "$QK" "$cid"
  exit 0
}
