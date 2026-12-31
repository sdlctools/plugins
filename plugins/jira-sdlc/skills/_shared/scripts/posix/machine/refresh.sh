# machine/refresh.sh — refresh (stories-spec.md §7, §8, §13; JSW-89): sourced by repos.sh.
#
#   refresh [<KEY>] --role <role> [--at R1|R2|R3|R4|R5|R6]
#       Merge a branch's parent into it: a feature's from its story's branch, a single issue's and a story's own from
#       the root's base (its stack.d/stack.conf's BASE_BRANCH). <KEY> defaults to the key of the branch the root is on here; --at names
#       the point that asks (R6, by hand, by default; the executor's first step passes R3). What it does is decided,
#       not written here: machine/rules/refresh.json over the facts collect read (the answer's refresh_do), then:
#         clean, pointer  merged in plumbing (git merge-tree, commit-tree: no worktree, no checkout), members first,
#                         each member's branch with exactly the commit its parent's workspace records for it (one it
#                         doesn't have reads unknown, never its own tip instead); a branch with nothing of its own
#                         moves to that commit, never an empty merge. Then the root's, each member pointer the member's
#                         refreshed head: refreshed now, or by an earlier run whose root push was refused (so a half
#                         pushed refresh is finished by the next one), or by the recipe the side containing the other.
#                         A root with nothing of its own (a feature's, its work in members) moves to its parent
#                         instead. Every push is leased on the tip it read. The `jsw/review` verdict on an old head
#                         (an approval, or changes requested: never lost) is re-posted on the new one, saying it was
#                         kept over a clean refresh of the old head (the read verifies it: rv_check below).
#         conflict        nothing pushed in any repo; the branch reads conflict (files=, sensitive=).
#         refresh-feature the story conflicts with development: its refresh feature, a sub-task "Refresh: development
#                         into the story", created once: keyed on the story and development's tip, and recorded by the
#                         machine itself before and after the create (refs/jsw/created/<STORY>, read by the next
#                         search as reconcileIssues), with the assigner's role. The caller's step ends there; the next
#                         advance cuts it from the story's branch.
#         current, waits, skipped, held, unknown   nothing written (held: a run's lease, exit 1; unknown: exit 4).
#       Under the story's lock (the issue's, with none), as every write. Prints result=, then refreshed=<repo> <old12>
#       <new12> per repo pushed (members first), kept=<repo>#<pr> <sha12> <success|failure> per verdict re-posted,
#       feature=<KEY>, files= and sensitive= on a conflict, reason=. Exit 0 (refreshed, or nothing to do), 1 held or
#       refused (error=; a verdict GitHub refused to re-post too: review it again), 4 unknown. result= is what it did,
#       never what it planned: a write that failed (a push, the create's intent record) is refused, a read unknown (JSW-107).
#
# advance (machine/act.sh) runs it at R1 (the story, before it cuts a ready feature), R2 (a feature behind its story's
# branch, once no run holds its worktree) and R4 (the story, before QA); land (machine/land.sh) at R5, never advance;
# the executor's step 2 at R3.

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # github, fetch_again

RV_WHY=""
# rv_check <dir> <commit> <base-ref> — is <commit> a verified clean refresh? 0 yes: two parents, the second on
# <base-ref>, its tree git's merge of the two, except member pointers each set to the commit that contains both sides
# (one of them, or the member's own verified refresh of the branch's commit with the parent's). 1 no (RV_WHY), 2 can't
# tell (RV_WHY: git failed). Read in <dir>; a pointer is judged in the root's checkout of that member.
rv_check() {
  local d="$1" c="$2" base="$3" p1 p2 out rc mt ct path ptr a b m2 mt2 diff lt top tt
  RV_WHY=""
  p2=$(git -C "$d" rev-parse -q --verify "$c^2" 2>/dev/null)
  case $? in 0) ;; 1) RV_WHY="it isn't a merge"; return 1 ;; *) RV_WHY="its second parent can't be read"; return 2 ;; esac
  p1=$(git -C "$d" rev-parse -q --verify "$c^1" 2>/dev/null) || { RV_WHY="its first parent can't be read"; return 2; }
  git -C "$d" rev-parse -q --verify "$c^3" >/dev/null 2>&1
  case $? in 0) RV_WHY="it merges more than two parents"; return 1 ;; 1) ;; *) RV_WHY="its parents can't be read"; return 2 ;; esac
  rv_anc "$d" "$p2" "$base"
  case $? in 0) ;; 1) RV_WHY="its second parent ${p2:0:12} isn't on ${base#refs/remotes/}"; return 1 ;;
             *) RV_WHY="whether its second parent is on ${base#refs/remotes/} can't be read"; return 2 ;; esac
  out=$(git -C "$d" merge-tree --write-tree --name-only --no-messages "$p1" "$p2" 2>/dev/null); rc=$?
  [ "$rc" -le 1 ] || { RV_WHY="git merge-tree failed on its parents"; return 2; }
  mt=$(printf '%s\n' "$out" | head -1)
  ct=$(git -C "$d" rev-parse -q --verify "$c^{tree}" 2>/dev/null) || { RV_WHY="its tree can't be read"; return 2; }
  [ -n "$mt" ] || { RV_WHY="git merge-tree wrote no tree"; return 2; }
  # merge-tree writes "ours" for a conflicted path, so only a clean merge may stop here
  [ "$rc" -eq 0 ] && [ "$mt" = "$ct" ] && return 0
  # Every path where it isn't git's merge, and every conflicted one, must be a member pointer the recipe set. The
  # comparison is read first and its exit checked: a diff that failed lists nothing, and nothing would read verified.
  # --ignore-submodules=none: diff-tree honours submodule.<name>.ignore (the config or .gitmodules), and with `all`
  # drops a pointer's move, which would pass a pointer nobody checked as verified (JSW-104's rule, JSW-89 revision 4).
  diff=$(git -C "$d" diff-tree -r --name-only --no-renames --ignore-submodules=none "$mt" "$ct" 2>/dev/null) \
    || { RV_WHY="git diff-tree failed comparing its tree with git's merge"; return 2; }
  for path in $( { printf '%s\n' "$diff"; [ "$rc" -eq 1 ] && printf '%s\n' "$out" | tail -n +2; } | awk 'NF && !s[$0]++'); do
    lt=$(git -C "$d" ls-tree "$c" -- "$path" 2>/dev/null) || { RV_WHY="its $path entry can't be read"; return 2; }
    ptr=$(printf '%s\n' "$lt" | awk '$1 == "160000" { print $3 }')
    [ -n "$ptr" ] || { RV_WHY="its tree isn't the merge of its two parents ($path)"; return 1; }
    top=$(git -C "$d/$path" rev-parse --show-toplevel 2>/dev/null) && [ "$top" = "$d/$path" ] \
      || { RV_WHY="$path isn't checked out here, so its pointer can't be checked"; return 2; }
    a=$(git -C "$d" ls-tree "$p1" -- "$path" 2>/dev/null) && b=$(git -C "$d" ls-tree "$p2" -- "$path" 2>/dev/null) \
      || { RV_WHY="its parents' $path entries can't be read"; return 2; }
    a=$(printf '%s\n' "$a" | awk '$1 == "160000" { print $3 }'); b=$(printf '%s\n' "$b" | awk '$1 == "160000" { print $3 }')
    [ -n "$a" ] && [ -n "$b" ] || { RV_WHY="$path isn't a member pointer on both sides"; return 1; }
    # ptr is one side, containing the other
    if [ "$ptr" = "$a" ] || [ "$ptr" = "$b" ]; then
      if [ "$ptr" = "$a" ]; then rv_contains "$d/$path" "$b" "$a"; else rv_contains "$d/$path" "$a" "$b"; fi
      case $? in 0) continue ;; 1) ;; *) RV_WHY="whether its $path pointer contains the other side can't be read"; return 2 ;; esac
    fi
    # or the member's own refresh: a merge of <b> (what the parent records) into a commit that contains <a>, its tree
    # git's merge of its two parents
    m2=$(git -C "$d/$path" rev-parse -q --verify "$ptr^2" 2>/dev/null)
    case $? in 0) ;; 1) m2="" ;; *) RV_WHY="its $path pointer's parents can't be read"; return 2 ;; esac
    if [ "$m2" = "$b" ]; then
      rv_contains "$d/$path" "$a" "$ptr"
      case $? in
        0) mt2=$(git -C "$d/$path" merge-tree --write-tree --no-messages "$ptr^1" "$ptr^2" 2>/dev/null); rc=$?
           [ "$rc" -le 1 ] || { RV_WHY="git merge-tree failed on its $path pointer's parents"; return 2; }
           tt=$(git -C "$d/$path" rev-parse -q --verify "$ptr^{tree}" 2>/dev/null) || { RV_WHY="its $path pointer's tree can't be read"; return 2; }
           [ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$mt2" | head -1)" = "$tt" ] && continue ;;
        1) ;;
        *) RV_WHY="whether its $path pointer contains ours can't be read"; return 2 ;;
      esac
    fi
    RV_WHY="its $path pointer ${ptr:0:12} isn't the commit that contains both sides"; return 1
  done
  return 0
}

# rv_anc <dir> <a> <b> — <b> contains <a>: 0 yes, 1 no (git's own answer), 2 git couldn't say.
rv_anc() {
  git -C "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null
  case $? in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
}

# rv_contains <member-dir> <a> <b> — <b> contains <a>: 0 yes; 1 no (git's answer, or a commit its origin hasn't after a
# fetch that worked: never shown to contain); 2 can't tell (a read or the fetch failed). Never a failed read as "no".
rv_contains() {
  local miss
  [ "$2" = "$3" ] && return 0
  miss=$(missing_of "$1" "$2" "$3") || return 2
  if [ "$miss" != 0 ]; then
    github "$1" fetch_again git -C "$1" fetch -q origin 2>/dev/null || return 2
    miss=$(missing_of "$1" "$2" "$3") || return 2
    [ "$miss" = 0 ] || return 1
  fi
  rv_anc "$1" "$2" "$3"
}

# --- the act -------------------------------------------------------------------------------------------------------
# Every read here is checked: one that fails is `unknown` (return 4), never "absent", "no" or a verdict, and unknown
# never writes (JSW-89, the JSW-104 rule).

RF_RESULT="" RF_OUT="" RF_REASON="" RF_DID=""
rf_say() { RF_OUT="${RF_OUT}$*
"; }

# rf_plan <KEY> — decide's answer for KEY's refresh, from the facts collect read: the issue's own, the story's own
# (asked through a feature's read), or a feature's row in the story's read.
rf_plan() {
  jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json" | jq -c --arg k "$1" '
    if .key == $k then . elif (.story_read.story // "") == $k then .story_read.own_refresh + {key: $k, rows: .story_read.rows}
    else ([.story_read.features[]? | select(.key == $k)] | first // {key: $k, refresh_do: "unknown", refresh_why: "\($k) isn'"'"'t in this read"}) end'
}

# rf_merge <dir> <ours> <theirs> <subject> — a merge commit of <theirs> into <ours> in plumbing, on stdout; 1 when
# git's merge isn't clean, 2 when git failed.
rf_merge() {
  local t rc c
  t=$(git -C "$1" merge-tree --write-tree --no-messages "$2" "$3" 2>/dev/null); rc=$?
  case "$rc" in 0) ;; 1) return 1 ;; *) return 2 ;; esac
  c=$(git -C "$1" commit-tree "$(printf '%s\n' "$t" | head -1)" -p "$2" -p "$3" -m "$4" 2>/dev/null) || return 2
  printf '%s\n' "$c"
}

# rf_ptr <commit> <path> — the member pointer <commit> records at <path> (empty when none); 1 when git can't say.
rf_ptr() {
  local o
  o=$(git -C "$ROOT" ls-tree "$1" -- "$2" 2>/dev/null) || return 1
  printf '%s\n' "$o" | awk '$1 == "160000" { print $3 }'
}

# rf_push <dir> <branch> <old> <new> — push <new> onto origin's <branch>, leased on <old>. 75 refused, or no answer (RF_LOST:
# it may be there all the same, and the next read says). The local remote-tracking ref is a cache: one that can't be moved
# is said, and the push stands.
RF_LOST=""
rf_push() {
  local rc
  RF_LOST=""
  github "$1" git -C "$1" -c push.recurseSubmodules=no push -q --force-with-lease="refs/heads/$2:$3" origin "$4:refs/heads/$2" 2>"$ERRF"; rc=$?
  if [ "$rc" -eq 124 ]; then RF_LOST=1; RF_REASON="the push to $2: $(mc_err): read again"; return 75; fi
  [ "$rc" -eq 0 ] || { RF_REASON="the push to $2 was refused ($(mc_err)): read again"; return 75; }
  git -C "$1" update-ref "refs/remotes/origin/$2" "$4" 2>/dev/null \
    || printf 'repos: pushed %s, but the local origin/%s could not be moved: the next fetch brings it\n' "$2" "$2" >&2
  return 0
}

# rf_keep <slug> <label> <pr> <state> <old> <new> <description> — re-post a verdict on the new head (§7, §10): an
# approval, or changes requested (a verdict is never lost to a refresh). 0 posted, 1 GitHub refused it, 4 it didn't answer
# (RF_KEEP_ERR): collect then reads the verdict through the refresh (`carry`), and the next refresh posts it.
RF_KEEP_ERR=""
rf_keep() {
  local desc out rc
  desc="$(printf '%s' "$7" | sed 's/ · kept over a clean refresh of [0-9a-f]\{12\}$//') · kept over a clean refresh of ${5:0:12}"
  out=$(github "$1" bash "$GH_SH" api -X POST "repos/$1/statuses/$6" -f state="$4" -f context=jsw/review -f description="$desc" 2>"$ERRF"); rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e --arg s "$4" --arg d "$desc" '.state == $s and .description == $d' >/dev/null 2>&1; then
    mlock_posted "$6 jsw/review $(printf '%s' "$out" | jq -r '.id // "-"') $(printf '%s' "$out" | jq -r '.created_at // ""')"
    rf_say "kept=$2#$3 ${6:0:12} $4"
    return 0
  fi
  if [ "$rc" -eq 124 ]; then RF_KEEP_ERR="$2#$3: the kept jsw/review: $(mc_err)"; return 4; fi
  RF_KEEP_ERR="$2#$3: GitHub refused the kept jsw/review ($(mc_err))"
  return 1
}

# rf_carry <KEY> — every verdict collect found carried over a verified clean refresh and not posted yet (a re-post GitHub
# refused, a crash between the push and the post): posted now. 0 all posted (or none due), 1 one refused, 4 one got no
# answer (RF_REASON).
rf_carry() {
  local repo slug n head of st desc label bad=0 rc
  while IFS=$'\t' read -r repo slug n head of st desc; do
    [ -n "$repo" ] || continue
    label=$(if [ "$repo" = . ]; then printf '%s' "${slug##*/}"; else printf '%s' "$repo"; fi)
    rf_keep "$slug" "$label" "$n" "$st" "$of" "$head" "$desc" 
    rc=$?; [ "$rc" -eq 0 ] || { [ "$bad" = 1 ] || { RF_REASON="$RF_KEEP_ERR: read again"; bad=$rc; }; }
  done <<EOF
$(jq -r --arg k "$1" '.repos[] | select(.ok) | . as $r | .prs[] | select(.key == $k and .state == "OPEN" and .carry != null)
    | [$r.repo, $r.slug, (.number | tostring), .last_oid, .carry.of, .carry.state, .carry.description] | @tsv' "$MC_DIR/facts.json")
EOF
  return "$bad"
}

# rf_keep_qa <repo> <slug> <label> <old> <new> — the story's jsw/qa record on <old> (its tip, or the commit a lander chain
# under it covers), re-posted on <new> over a clean refresh (JSW-90, contracts/record-qa.txt): ` · kept over a clean
# refresh of <old12>` added (an older such suffix replaced; an override's reason cut so the whole stays within GitHub's
# 140 characters). Only a valid record of this machine's is kept. 0 posted (or nothing to keep), 1 GitHub refused it
# (RF_KEEP_ERR).
rf_keep_qa() {
  local d st desc out
  d=$(jq -c -L "$SC_DIR/machine" --arg r "$1" --arg o "$4" 'include "facts"; .repos[] | select(.repo == $r and .story_tip == $o) | . as $x
        | select($x.story_qa != null and qa_valid($x; $x.story_qa)) | $x.story_qa' "$MC_DIR/facts.json") || { RF_KEEP_ERR="$3: its jsw/qa can't be read (a bug)"; return 1; }
  [ -n "$d" ] || return 0
  st=$(printf '%s' "$d" | jq -r .state)
  desc=$(printf '%s' "$d" | jq -r --arg x " · kept over a clean refresh of ${4:0:12}" \
           '.description | sub(" · kept over a clean refresh of [0-9a-f]{12}$"; "") | .[0:(140 - ($x | length))] + $x')
  rf_post_qa "$2" "$5" "$st" "$desc" || { RF_KEEP_ERR="$3: GitHub refused the kept jsw/qa ($(mc_err))"; return 1; }
  rf_say "kept=$3 ${5:0:12} $st jsw/qa"
}
# rf_post_qa <slug> <sha> <state> <description> — one jsw/qa status, its answer checked, kept in the ledger. 1 refused, 4 no
# answer.
rf_post_qa() {
  local out rc
  out=$(github "$1" bash "$GH_SH" api -X POST "repos/$1/statuses/$2" -f state="$3" -f context=jsw/qa -f description="$4" 2>"$ERRF"); rc=$?
  case "$rc" in 0) ;; 124) return 4 ;; *) return 1 ;; esac
  printf '%s' "$out" | jq -e --arg s "$3" --arg d "$4" '.state == $s and .description == $d' >/dev/null 2>&1 \
    || { echo "GitHub's answer isn't the status sent" > "$ERRF"; return 1; }
  mlock_posted "$2 jsw/qa $(printf '%s' "$out" | jq -r '.id // "-"') $(printf '%s' "$out" | jq -r '.created_at // ""')"
}
# rf_carry_qa — every story QA record collect found carried over a verified clean refresh and not posted yet (a keep
# GitHub refused, a crash between the push and the post: under keep-if-clean only): posted now, on the head it carries
# to. 0 all posted (or none due), 1 one refused, 4 one got no answer (RF_REASON).
rf_carry_qa() {
  local repo slug at st desc label bad=0 rc
  while IFS=$'\t' read -r repo slug at st desc; do
    [ -n "$repo" ] || continue
    label=$(if [ "$repo" = . ]; then printf '%s' "${slug##*/}"; else printf '%s' "$repo"; fi)
    rf_post_qa "$slug" "$at" "$st" "$desc"; rc=$?
    case "$rc" in
      0) rf_say "kept=$label ${at:0:12} $st jsw/qa" ;;
      4) [ "$bad" = 1 ] || { RF_REASON="$label: the carried jsw/qa: $(mc_err): read again"; bad=4; } ;;
      *) RF_REASON="$label: GitHub refused the carried jsw/qa ($(mc_err)): read again"; bad=1 ;;
    esac
  done <<EOF
$(jq -r '.repos[] | select(.ok and .story_qa_carry != null) | . as $r
    | (" · kept over a clean refresh of " + ($r.story_qa_carry.of | .[0:12])) as $x
    | ($r.story_qa_carry.description | sub(" · kept over a clean refresh of [0-9a-f]{12}$"; "")) as $d
    | [$r.repo, $r.slug, $r.story_qa_at, $r.story_qa_carry.state, ($d | .[0:(140 - ($x | length))]) + $x] | @tsv' "$MC_DIR/facts.json")
EOF
  return "$bad"
}

# The machine's own record of the refresh features it creates (stories-spec §10, §12: a key per create, and reads
# after writes): refs/jsw/created/<STORY> on the root's origin, a commit (the empty tree) whose message holds one
# `creating=<create-key> <epoch>` line before each create and one `created=<create-key> <KEY> <id> <epoch>` line after
# it, pushed at once, under the story's lock. collect brings it with the root's fetch, and passes the created issues'
# ids to Jira's search (reconcileIssues), so a search that lags still shows them; a create whose intent is recorded
# with no result, or whose issue isn't in the search yet, holds every later create until JST_CREATE_SETTLE seconds
# (default 600) have passed with its label still unfound.
# rc_lines <story> — the record's lines (none when there is no record); 1 when git can't read it.
rc_lines() {
  local msg
  msg=$(mc_record "refs/jsw/created/$1") || return 1
  printf '%s\n' "$msg" | grep -E '^(creating|created)='
  return 0
}
# rc_add <story> <line> — append one line to the record, pushed leased on the one read. 0 recorded; 1 a write failed
# (mktree, commit-tree, the push): not recorded; 4 the record couldn't be read (ls-remote, fetch, log): not recorded,
# and unknown, never a refusal (JSW-107).
rc_add() {
  local ref="refs/jsw/created/$1" old lines c
  old=$(github "$ROOT" git -C "$ROOT" ls-remote origin "$ref" 2>"$ERRF") || return 4
  old=$(printf '%s\n' "$old" | awk '{ print $1; exit }')
  lines=""
  if [ -n "$old" ]; then
    github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin "+$ref:$ref" 2>"$ERRF" || return 4
    lines=$(git -C "$ROOT" log -1 --format=%B "$old" 2>"$ERRF") || return 4
    lines=$(printf '%s\n' "$lines" | grep -E '^(creating|created)=')
  fi
  # one line per create key and kind: a new attempt's intent replaces the older one (its time is the one that settles)
  lines=$(printf '%s\n' "$lines" | grep -vF "$(printf '%s' "$2" | cut -d' ' -f1) ")
  c=$(git -C "$ROOT" mktree </dev/null 2>"$ERRF") || return 1
  c=$(printf 'jsw created %s\n\n%s\n%s\n' "$1" "$lines" "$2" | git -C "$ROOT" commit-tree "$c" 2>"$ERRF") || return 1
  github "$ROOT" git -C "$ROOT" push -q --force-with-lease="$ref:$old" origin "$c:$ref" 2>"$ERRF" || return 1
  git -C "$ROOT" update-ref "$ref" "$c" 2>/dev/null \
    || printf 'repos: recorded %s, but the local %s could not be moved: the next fetch brings it\n' "$2" "$ref" >&2
  return 0
}
rc_settle() { local t; t=$(cfg JST_CREATE_SETTLE || true); case "$t" in ''|*[!0-9]*) t=600 ;; esac; printf '%s' "$t"; }

# mc_keyed_create <story> <create-key> <summary> <desc file> <family> — a sub-task of <story>, created at most once (above):
# its intent recorded before the create, its result after, and Jira's create key on it. A recorded create of the same
# <family> (a key prefix: a story's refresh features, `refresh-<STORY>-`, are one family; a fixes feature's key is its
# own) that Jira shows is this one. 0 created or found (MK_KEY; MK_FOUND set when found), 1 refused (MK_REASON), 4 can't
# tell (a read failed), 6 pending: a create recorded whose issue Jira's search doesn't show yet holds every create of
# the story while it may still settle (the caller carries on with what doesn't depend on it).
# Every create is assigned to the executor's account (get_assignee_email.sh, as the assigner's are, JSW-117): its run
# starts at check_assignee, which stops on an unassigned issue. The account resolved first, or nothing is recorded or
# created; a create found already made (an earlier run's, or one made before this rule) that is unassigned is assigned
# then (mk_assigned).
MK_KEY="" MK_REASON="" MK_FOUND=""
mc_keyed_create() {
  local sk="$1" ckey="$2" summary="$3" desc="$4" fam="$5" lines found="" id k key age seen ref since email
  MK_KEY="" MK_REASON="" MK_FOUND=""
  email=$(bash "$SC_DIR/get_assignee_email.sh" 2>"$ERRF") && [ -n "$email" ] \
    || { MK_REASON="the executor's account to assign $summary to can't be resolved ($(mc_err)): nothing created"; return 1; }
  ref="refs/jsw/created/$sk"
  github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin "+$ref:$ref" 2>"$ERRF" \
    || { git -C "$ROOT" ls-remote --exit-code origin "$ref" >/dev/null 2>&1; [ $? -eq 2 ] || { MK_REASON="the record of its creates can't be read: $(mc_err)"; return 4; }; }
  lines=$(rc_lines "$sk") || { MK_REASON="the record of its creates can't be read"; return 4; }
  seen=$(jq -r '[.jira.issues[].key] | join(" ")' "$MC_DIR/facts.json") || { MK_REASON="no facts to read (a bug)"; return 1; }
  # A create recorded whose issue this read doesn't show (Jira's search lagging, the id never read, or the issue gone):
  # it holds while it may still settle.
  while read -r k key id since; do
    [ -n "$k" ] || continue
    case " $seen " in *" $key "*) [ "$k" = "$ckey" ] && { MK_KEY=$key; MK_FOUND=1; mk_assigned "$key" "$email"; return; }; continue ;; esac
    case "$since" in ''|*[!0-9]*) since=0 ;; esac
    age=$(( $(mlock_now) - since ))
    if [ "$age" -lt "$(rc_settle)" ]; then
      MK_REASON="$key ($k) was created ${age}s ago and Jira's search doesn't show it yet: read again"; return 6
    fi
  done <<EOF
$(printf '%s\n' "$lines" | sed -n 's/^created=//p')
EOF
  # Every create recorded with no result: it may have happened. Its label is looked up; found and of this family → that
  # is this create's issue; found and of another, Jira's search not showing it yet → wait; not found while it may still
  # settle → wait; settled and unfound → it never happened.
  while read -r k since; do
    [ -n "$k" ] || continue
    printf '%s\n' "$lines" | grep -q "^created=$k " && continue
    found=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue search --jql "labels = \"jsw-key-$k\" ORDER BY created ASC" --fields key 2>"$ERRF") \
      || { MK_REASON="Jira can't say whether $k was created: $(mc_err)"; return 4; }
    found=$(printf '%s' "$found" | jq -r '.issues[0].key // empty' 2>/dev/null) \
      || { MK_REASON="Jira's answer on whether $k was created can't be read"; return 4; }
    if [ -n "$found" ]; then
      case "$k" in "$fam"*) ckey=$k; MK_FOUND=1; break ;; esac
      case " $seen " in *" $found "*) found=""; continue ;; esac
      MK_REASON="$found ($k) was created and Jira's search doesn't show it yet: read again"; return 6
    fi
    case "$since" in ''|*[!0-9]*) since=0 ;; esac
    age=$(( $(mlock_now) - since ))
    if [ "$age" -lt "$(rc_settle)" ]; then
      MK_REASON="$k was being created ${age}s ago and Jira's search doesn't show it yet: read again"; return 6
    fi
  done <<EOF
$(printf '%s\n' "$lines" | sed -n 's/^creating=\([^ ]*\) \([0-9]*\)$/\1 \2/p')
EOF
  if [ -z "$found" ]; then
    # Its intent first: a write that failed refuses, a read that failed is unknown; either way nothing is created.
    rc_add "$sk" "creating=$ckey $(mlock_now)"
    case $? in
      0) ;;
      4) MK_REASON="the record of its creates can't be read ($(mc_err)), so the intent to create $ckey isn't recorded: nothing created"; return 4 ;;
      *) MK_REASON="the intent to create $ckey couldn't be recorded ($(mc_err)): nothing created"; return 1 ;;
    esac
    found=$(bash "$JIRA_SH" --role assigner issue create --project "$(cfg PROJECT_KEY)" --type Subtask --parent "$sk" \
              --summary "$summary" --desc-file "$desc" --create-key "$ckey" --assignee "$email" 2>"$ERRF") \
      || { MK_REASON="$summary couldn't be created: $(mc_err)"; return 1; }
    # a create that answered no key: whether it created one is unknown (its intent recorded: the next read looks it up)
    [ -n "$found" ] || { MK_REASON="Jira's create answered no key for $ckey"; return 4; }
  fi
  id=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue view "$found" --fields summary 2>/dev/null | jq -r '.id // empty')
  rc_add "$sk" "created=$ckey $found ${id:--} $(mlock_now)" \
    || printf 'repos: created %s, but the record of it could not be kept (%s): the next read waits for Jira'"'"'s search\n' "$found" "$(mc_err)" >&2
  MK_KEY=$found
  # jira.sh's keyed create prints the issue an earlier create made, as it is: assigned only when that one was
  mk_assigned "$found" "$email"
}

# mk_assigned <KEY> <email> — KEY assigned to someone: left as it is when it is, else assigned to <email>. 0 assigned,
# 4 Jira couldn't say or the assign failed (MK_REASON; MK_KEY stays set: the issue exists, the next read assigns it).
mk_assigned() {
  local a
  a=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue view "$1" --fields assignee 2>"$ERRF") \
    || { MK_REASON="$1 exists, and Jira can't say whether it is assigned: $(mc_err)"; return 4; }
  a=$(printf '%s' "$a" | jq -er '.fields.assignee.accountId // ""' 2>/dev/null) \
    || { MK_REASON="$1 exists, and Jira's answer on its assignee can't be read"; return 4; }
  [ -z "$a" ] || return 0
  bash "$JIRA_SH" --role assigner issue assign "$1" --to "$2" >/dev/null 2>"$ERRF" \
    || { MK_REASON="$1 exists unassigned, and assigning it to the executor failed: $(mc_err)"; return 4; }
  printf 'repos: %s was unassigned: assigned to the executor\n' "$1" >&2
  return 0
}

# rf_create_feature <story> <files> — its refresh feature (stories-spec §8), keyed on the story and development's tip; a
# recorded refresh feature of the story (any tip) Jira shows is it. 0 created or found (RF_FK), 1 refused (RF_REASON),
# 4 can't tell, 6 pending (mc_keyed_create).
RF_FK=""
rf_create_feature() {
  local sk="$1" tip rc
  RF_FK=""
  tip=$(mc_tip "$ROOT" "$BASE_BRANCH") || { RF_REASON="origin/$BASE_BRANCH can't be read"; return 4; }
  printf 'Brings %s into the story %s: refreshing the story from it conflicts in %s.\nResolved in the executor'"'"'s resolve mode (skills/_shared/resolve-conflicts.md), reviewed and merged like any feature (stories-spec.md §8).\n' \
    "$BASE_BRANCH" "$sk" "$2" > "$MC_DIR/refresh.desc"
  mc_keyed_create "$sk" "refresh-$sk-${tip:0:12}" "Refresh: development into the story" "$MC_DIR/refresh.desc" "refresh-$sk-"; rc=$?
  RF_FK=$MK_KEY
  [ "$rc" -eq 0 ] || RF_REASON="its refresh feature: $MK_REASON"
  return "$rc"
}

# refresh_act <KEY> — one refresh of KEY, from the facts in $MC_DIR (collect's). 0 something written (RF_DID), 10
# nothing to do, 1 held or refused (RF_REASON), 4 unknown, 75 a push refused (read again). RF_RESULT and RF_OUT.
# RF_CREATED is set when it created (or found) a refresh feature: the caller ends its step there. RF_PENDING when a
# create is pending: nothing written, and the caller carries on with what doesn't depend on it.
RF_CREATED="" RF_PENDING=""
refresh_act() {
  local key="$1" u state repo role slug b tip par new label n st rdesc old p1 p2 out rc idx tree m ptr t
  local changed="" names cands pr pa pb carried="" t2 p1tree dir
  RF_RESULT="" RF_OUT="" RF_REASON="" RF_DID="" RF_CREATED="" RF_PENDING=""
  u=$(rf_plan "$key") || { RF_REASON="decide failed (a bug)"; return 1; }
  state=$(printf '%s' "$u" | jq -r '.refresh_do // empty')
  [ -n "$state" ] || { RF_REASON="no refresh plan for $key (a bug)"; return 1; }
  RF_RESULT=$state; RF_REASON=$(printf '%s' "$u" | jq -r '.refresh_why // ""')
  [ "$state" != unknown ] || return 4
  # First, a verdict carried over a verified clean refresh and not posted yet (resumable: finding 4 of run 493), and a
  # story's QA record the same way (JSW-90).
  if [ "$state" != held ]; then
    rf_carry "$key" || { rc=$?; RF_RESULT=refused; return "$rc"; }
    rf_carry_qa || { rc=$?; RF_RESULT=refused; return "$rc"; }
    [ -z "$RF_OUT" ] || carried=1
  fi
  case "$state" in
    held)    return 1 ;;
    current|waits|skipped) [ -n "$carried" ] && { RF_DID="kept"; return 0; }; return 10 ;;
    conflict)
      rf_say "files=$(printf '%s' "$u" | jq -r '.refresh_files | join("; ")')"
      [ -z "$(printf '%s' "$u" | jq -r '.refresh_sensitive // ""')" ] || rf_say "sensitive=$(printf '%s' "$u" | jq -r .refresh_sensitive)"
      return 10 ;;
    refresh-feature)
      rf_create_feature "$key" "$(printf '%s' "$u" | jq -r '.refresh_files | join("; ")')"; rc=$?
      # What it did, never the plan: refresh-feature only with the feature created or found (JSW-107).
      case "$rc" in
        0) rf_say "feature=$RF_FK"; RF_DID="refresh-feature $RF_FK"; RF_CREATED=$RF_FK; return 0 ;;
        6) RF_PENDING=1; RF_RESULT=pending; return 4 ;;
        4) RF_RESULT=unknown; return 4 ;;
        *) RF_RESULT=refused; return 1 ;;
      esac ;;
    clean|pointer) ;;
    *) RF_REASON="refresh: no act for $state (a bug)"; return 1 ;;
  esac
  # The dry run again, members first, before anything is pushed: a conflict found now pushes nothing anywhere. Each
  # member gets exactly the commit its parent's workspace records for it: a branch with nothing of its own moves to it
  # (no empty merge commit), one with work of its own merges it.
  : > "$MC_DIR/refresh.plan"
  while IFS=$'\t' read -r repo role slug b tip par; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    [ "$role" = member ] || continue
    pr=$(mc_parent_ref "$dir" member "$repo" "$par") \
      || { RF_RESULT=unknown; RF_REASON="the root's $par records ${pr:0:12} for $repo, which it doesn't have: read again"; return 4; }
    rv_anc "$dir" "$pr" "$tip"
    case $? in 0) continue ;; 1) ;; *) RF_RESULT=unknown; RF_REASON="$repo: whether $b has ${pr:0:12} can't be read: read again"; return 4 ;; esac
    rv_anc "$dir" "$tip" "$pr"; rc=$?
    case "$rc" in
      0) new=$(git -C "$dir" rev-parse -q --verify "$pr^{commit}" 2>/dev/null) \
           || { RF_RESULT=unknown; RF_REASON="$repo: ${pr:0:12} can't be read: read again"; return 4; } ;;
      1) new=$(rf_merge "$dir" "$tip" "$pr" "$key: refresh from $(printf '%s' "$u" | jq -r '.base // "its parent"')"); rc=$?
         case "$rc" in
           0) ;;
           1) RF_RESULT=conflict; RF_REASON="refreshing $repo conflicts (it merged clean when read): nothing pushed; read again"; return 1 ;;
           *) RF_RESULT=unknown; RF_REASON="$repo: git couldn't merge ${pr:0:12} into $b: read again"; return 4 ;;
         esac ;;
      *) RF_RESULT=unknown; RF_REASON="$repo: whether ${pr:0:12} has $b can't be read: read again"; return 4 ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$repo" "$slug" "$b" "$tip" "$new" >> "$MC_DIR/refresh.plan"
  done <<EOF
$(rf_targets "$key")
EOF
  # The root: its parent merged in, each member pointer the member's refreshed head: refreshed now (the plan), or
  # already by an earlier run whose root push was refused (its branch's tip, a refresh of the two pointers), or by the
  # recipe the side that contains the other.
  while IFS=$'\t' read -r repo role slug b tip par; do
    [ "$repo" = . ] || continue
    p1=$tip
    p2=$(mc_tip "$ROOT" "$par"); rc=$?
    case "$rc" in 0) ;; 1) RF_REASON="origin has no $par"; return 1 ;; *) RF_RESULT=unknown; RF_REASON="origin/$par can't be read: read again"; return 4 ;; esac
    # Nothing of the root's own (a feature's root, its work all in members): it moves to its parent, no commit of its
    # own (which would read as commits with no PR); its pointers are the lander's to move.
    rv_anc "$ROOT" "$p1" "$p2"
    case $? in
      0) [ "$p1" = "$p2" ] || printf '.\t%s\t%s\t%s\t%s\n' "$slug" "$b" "$p1" "$p2" >> "$MC_DIR/refresh.plan"; continue ;;
      1) ;;
      *) RF_RESULT=unknown; RF_REASON="whether $b has anything of its own can't be read: read again"; return 4 ;;
    esac
    out=$(git -C "$ROOT" merge-tree --write-tree --name-only --no-messages "$p1" "$p2" 2>/dev/null); rc=$?
    [ "$rc" -le 1 ] || { RF_RESULT=unknown; RF_REASON="git merge-tree failed on the root: read again"; return 4; }
    idx="$MC_DIR/refresh.index"; rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$ROOT" read-tree "$(printf '%s\n' "$out" | head -1)" 2>/dev/null \
      || { RF_RESULT=unknown; RF_REASON="git read-tree failed: read again"; return 4; }
    names=$(printf '%s\n' "$out" | tail -n +2 | awk 'NF')
    [ "$rc" -eq 1 ] || names=""
    # every member the merge must judge: its conflicted pointers, the members refreshed now, and the members with this
    # key's branch (one refreshed by an earlier run)
    cands=$( { printf '%s\n' "$names"; cut -f1 "$MC_DIR/refresh.plan"; rf_targets "$key" | awk -F'\t' '$2 == "member" { print $1 }'; } | awk 'NF && !s[$0]++')
    for m in $cands; do
      case " $MC_MEMBERS " in *" $m "*) ;; *) RF_RESULT=conflict; RF_REASON="refreshing the root conflicts in $m, which isn't a member pointer: nothing pushed; read again"; return 1 ;; esac
      pa=$(rf_ptr "$p1" "$m") && pb=$(rf_ptr "$p2" "$m") \
        || { RF_RESULT=unknown; RF_REASON="the root's $m pointers can't be read: read again"; return 4; }
      ptr=$(awk -F'\t' -v r="$m" '$1 == r { print $5 }' "$MC_DIR/refresh.plan")
      if [ -z "$ptr" ] && [ -n "$pa" ] && [ -n "$pb" ]; then
        t=$(rf_targets "$key" | awk -F'\t' -v r="$m" '$1 == r { print $5 }')
        # its branch, refreshed already: what the parent records, or a refresh of it (a merge of it, containing ours)
        if [ -n "$t" ]; then
          t2=""
          if [ "$t" != "$pb" ]; then
            t2=$(git -C "$ROOT/$m" rev-parse -q --verify "$t^2" 2>/dev/null)
            case $? in 0|1) ;; *) RF_RESULT=unknown; RF_REASON="$m: ${t:0:12}'s parents can't be read: read again"; return 4 ;; esac
          fi
          if [ "$t" = "$pb" ] || [ "$t2" = "$pb" ]; then
            rv_contains "$ROOT/$m" "$pa" "$t"; rc=$?
            [ "$rc" -ne 0 ] || { rv_contains "$ROOT/$m" "$pb" "$t"; rc=$?; }
            case "$rc" in 0) ptr=$t ;; 1) ;; *) RF_RESULT=unknown; RF_REASON="$m: whether ${t:0:12} contains both pointers can't be read: read again"; return 4 ;; esac
          fi
        fi
      fi
      if [ -z "$ptr" ]; then
        case "
$names
" in *"
$m
"*) ;; *) continue ;; esac   # no conflict there, nothing refreshed: git's merge stands
        [ -n "$pa" ] && [ -n "$pb" ] || { RF_RESULT=conflict; RF_REASON="refreshing the root conflicts in $m: nothing pushed; read again"; return 1; }
        rv_contains "$ROOT/$m" "$pb" "$pa"; rc=$?
        if [ "$rc" -eq 0 ]; then ptr=$pa
        elif [ "$rc" -eq 1 ]; then
          rv_contains "$ROOT/$m" "$pa" "$pb"; rc=$?
          case "$rc" in 0) ptr=$pb ;; 1) RF_RESULT=conflict; RF_REASON="the root's $m pointers ${pa:0:12} and ${pb:0:12} contain neither the other: nothing pushed"; return 1 ;; esac
        fi
        [ -n "$ptr" ] || { RF_RESULT=unknown; RF_REASON="$m: which pointer contains the other can't be read: read again"; return 4; }
      fi
      GIT_INDEX_FILE="$idx" git -C "$ROOT" update-index --cacheinfo "160000,$ptr,$m" 2>/dev/null \
        || { RF_RESULT=unknown; RF_REASON="git update-index failed on $m: nothing pushed; read again"; return 4; }
      changed="$changed $m"
    done
    tree=$(GIT_INDEX_FILE="$idx" git -C "$ROOT" write-tree 2>/dev/null) || { RF_RESULT=unknown; RF_REASON="git write-tree failed: read again"; return 4; }
    rm -f "$idx"
    # the root has its parent and every pointer is already what it would set: nothing to commit (never an empty merge)
    rv_anc "$ROOT" "$p2" "$p1"; rc=$?
    [ "$rc" -le 1 ] || { RF_RESULT=unknown; RF_REASON="whether $b has $par can't be read: read again"; return 4; }
    if [ "$rc" -eq 0 ]; then
      p1tree=$(git -C "$ROOT" rev-parse -q --verify "$p1^{tree}" 2>/dev/null) || { RF_RESULT=unknown; RF_REASON="$b's tree can't be read: read again"; return 4; }
      [ "$tree" != "$p1tree" ] || continue
    fi
    new=$(git -C "$ROOT" commit-tree "$tree" -p "$p1" -p "$p2" -m "$key: refresh from $par" 2>/dev/null) \
      || { RF_RESULT=unknown; RF_REASON="git commit-tree failed: read again"; return 4; }
    printf '.\t%s\t%s\t%s\t%s\n' "$slug" "$b" "$p1" "$new" >> "$MC_DIR/refresh.plan"
  done <<EOF
$(rf_targets "$key")
EOF
  if [ ! -s "$MC_DIR/refresh.plan" ]; then [ -n "$carried" ] && { RF_RESULT=current; RF_DID="kept"; return 0; }; RF_RESULT=current; return 10; fi
  # Push, members first (the root names their new heads), each leased on the tip it read. A refused push stops here:
  # the repos pushed so far are refreshed, and the next run finishes the rest (the root takes their tips).
  while IFS=$'\t' read -r repo slug b old new; do
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    # A refused push answers refused, never the plan (clean, pointer): the run that reads again says what it finds.
    rf_push "$dir" "$b" "$old" "$new" || { rc=$?; RF_RESULT=refused; return "$rc"; }
    label=$(if [ "$repo" = . ]; then printf '%s' "${slug##*/}"; else printf '%s' "$repo"; fi)
    rf_say "refreshed=$label ${old:0:12} ${new:0:12}"; RF_DID="${RF_DID:+$RF_DID }$label:${old:0:12}->${new:0:12}"
    # The verdict on the old head, kept on the new one (the script says why; the read verifies it): an approval and
    # changes requested alike. One GitHub refuses is said, and the refresh reads refused (exit 1): the next read finds
    # it carried over the refresh, and the next refresh posts it.
    while IFS=$'\t' read -r n st rdesc; do
      [ -n "$n" ] || continue
      case "$st" in success|failure) rf_keep "$slug" "$label" "$n" "$st" "$old" "$new" "$rdesc" || RF_REASON="$RF_KEEP_ERR: the next refresh posts it" ;; esac
    done <<EOF2
$(jq -r --arg r "$repo" --arg k "$key" --arg o "$old" --argjson rows "$(printf '%s' "$u" | jq -c '.rows // []')" '
    .repos[] | select(.repo == $r) | .prs[] | select(.key == $k and .state == "OPEN" and (.last_oid == $o or .head_oid == $o))
    | (.number | tostring) as $n
    | [$n, ([$rows[] | select(.repo == $r and .pr == $n) | .review] | first // "-"),
       ((.head_review // .review // {}).description // "")] | @tsv' "$MC_DIR/facts.json")
EOF2
    # The story's QA record on the old head, kept on the new one when asked (JST_STORY_QA_ON_REFRESH=keep-if-clean, or
    # the user's --qa keep: RF_QA_KEEP); else QA is due again on it.
    if [ -n "${RF_QA_KEEP:-}" ]; then
      rf_keep_qa "$repo" "$slug" "$label" "$old" "$new" \
        || RF_REASON="$RF_KEEP_ERR: $(if [ "$MC_QA_ON_REFRESH" = keep-if-clean ]; then echo "the next refresh posts it"; else echo "QA it again"; fi)"
    fi
  done < "$MC_DIR/refresh.plan"
  RF_RESULT=refreshed; RF_DID="refreshed $RF_DID"
  case "$RF_REASON" in *": the next refresh posts it"|*": QA it again") return 1 ;; esac
  return 0
}

# rf_targets <KEY> — "repo\trole\tslug\tbranch\ttip\tparent" per repo where KEY's branch is on origin and its PR hasn't
# merged, members first: what a refresh merges, from collect's facts. The parent: a feature's story branch, else the
# repo's base for the key.
rf_targets() {
  jq -r --arg k "$1" '
    ([.repos[] | select(.role == "root") | .story_branch] | first) as $sb
    | [.repos[] | select(.ok) | . as $r | .branches[] | select(.key == $k and .tip != null)
       | select([$r.prs[] | select(.key == $k and .state == "MERGED" and (.cross | not))] | length == 0)
       | [$r.repo, $r.role, $r.slug, .name, .tip, .base]]
    | sort_by(if .[1] == "member" then 0 else 1 end) | .[] | @tsv' "$MC_DIR/facts.json"
}

# v_refresh — repos.sh refresh [<KEY>] --role <role> [--at R1…R6]
# rf_qa_again <STORY> — the user's "QA again" (refresh --qa again, JSW-90) recorded before the refresh writes: each head of
# the story (and the commit its record is read on) as `again=<repo>=<sha12>` in the record of its QA rounds
# (refs/jsw/qa/<STORY>, machine/qa.sh), so no carry over the refresh of that head brings its old record back (collect's
# MC_QA_AGAIN). Written under the story's lock, once per head. 0 recorded (or already), 1 the write failed, 4 a read
# failed or the facts are incomplete (RF_REASON); nothing refreshed on either.
rf_qa_again() {
  local want new
  jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0) and (.local.ok != false)' "$MC_DIR/facts.json" >/dev/null \
    || { RF_REASON="the read is incomplete, so QA again can't be recorded"; return 4; }
  want=$(jq -r '.repos[] | select(.ok and .story_tip != null) | .repo as $r | (.story_tip, .story_qa_at) | select(. != null) | "again=\($r)=\(.[0:12])"' \
           "$MC_DIR/facts.json" | sort -u)
  [ -n "$want" ] || return 0
  qr_read "$1" || { RF_REASON="the record of $1's QA rounds can't be read ($(mc_err))"; return 4; }
  new=$(printf '%s\n%s\n' "$QR_LINES" "$want" | awk 'NF && !seen[$0]++')
  [ "$new" != "$(printf '%s\n' "$QR_LINES" | awk 'NF && !seen[$0]++')" ] || return 0
  qr_write "$1" "$new" || { RF_REASON="QA again couldn't be recorded on $1 ($(mc_err)): nothing refreshed"; return 1; }
  return 0
}

v_refresh() {
  local key lock rc round
  mc_requires
  key=$OPT_KEY
  [ -n "$key" ] || key=$(mc_branch_key "$(git -C "$ROOT" branch --show-current 2>/dev/null)")
  [ -n "$key" ] || fail "no issue key: the root isn't on an issue branch here, so name the key (refresh <KEY>)"
  MC_AT=${OPT_AT:-R6}
  mc_scratch
  for round in 1 2 3; do
    mc_read "$key" refresh
    # the story's QA record over a clean refresh (JSW-90): kept with --qa keep, or by default under keep-if-clean
    case "${OPT_QA:-}" in keep) RF_QA_KEEP=1 ;; again) RF_QA_KEEP="" ;; *) RF_QA_KEEP=""; [ "$MC_QA_ON_REFRESH" != keep-if-clean ] || RF_QA_KEEP=1 ;; esac
    lock=$(jq -r '.story // .key' "$MC_DIR/facts.json")
    mlock_take "$lock"
    case $? in 0) ;; 4) printf 'result=unknown\nreason=%s: read again (nothing refreshed)\n' "$MLOCK_ERR"; exit 4 ;; *) fail "$MLOCK_ERR" ;; esac
    if [ "${OPT_QA:-}" = again ] && [ "$lock" = "$key" ]; then
      rf_qa_again "$key"; rc=$?
      [ "$rc" -eq 0 ] || { mlock_release; case "$rc" in 4) printf 'result=unknown\nreason=%s: read again (nothing refreshed)\n' "$RF_REASON"; exit 4 ;; esac
                           printf 'result=refused\nerror=%s\n' "$RF_REASON"; exit 1; }
    fi
    refresh_act "$key"; rc=$?
    mlock_release
    [ "$rc" -eq 75 ] && [ "$round" -lt 3 ] && continue
    break
  done
  # the last push got no answer: unknown, never refused
  if [ "$rc" -eq 75 ] && [ -n "$RF_LOST" ]; then printf 'result=unknown\n%sreason=%s\n' "$RF_OUT" "$RF_REASON"; exit 4; fi
  case "$rc" in
    0)  printf 'result=%s\n%s' "$RF_RESULT" "$RF_OUT"; printf 'reason=%s\n' "$RF_REASON"; exit 0 ;;
    10) printf 'result=%s\n%s' "$RF_RESULT" "$RF_OUT"; printf 'reason=%s\n' "$RF_REASON"; exit 0 ;;
    4)  if [ -n "$RF_PENDING" ]; then printf 'result=pending\nreason=%s\n' "$RF_REASON"
        else printf 'result=unknown\nreason=%s: read again (an unknown read changes nothing)\n' "$RF_REASON"; fi; exit 4 ;;
    *)  printf 'result=%s\n%s' "${RF_RESULT:-refused}" "$RF_OUT"; printf 'error=%s\n' "$RF_REASON"; exit 1 ;;
  esac
}
