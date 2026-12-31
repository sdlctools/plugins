# machine/collect.sh — the story machine's reads (stories-spec.md §5, §6, §12): sourced by repos.sh for
# next, story and advance. It gathers the facts about one issue, or one story and its features, into one
# JSON document ($MC_DIR/facts.json) that machine/answer.jq turns into states and actions (facts.jq names its
# facts, rules/*.json decide, eval.jq evaluates). Nothing here decides; nothing here writes outside the scratch dir
# and git's remote-tracking refs.
#
# The reads, a constant number per repo whatever the number of features (§12, invariant 11):
#   Jira    one search, `key = K OR parent = K` (paged to isLast by jira.sh, exit 9 unless complete); a
#           sub-task's story the same way; the story's comments (jira.sh comment list, checked against
#           its total).
#   per repo  one `git fetch --prune origin` (the root's, first, also brings refs/jsw/posted/*, the ledger of the
#           statuses this machine posted: machine/lock.sh, refs/jsw/created/*, its record of the refresh and fixes
#           features it created, whose ids the Jira search reconciles: machine/refresh.sh, and refs/jsw/qa/*, its record
#           of each QA round's plans: machine/qa.sh), then one GraphQL query (gh.sh api graphql): the viewer, the
#           base and every known branch as refs (jsw/qa on each tip), the PRs by head for each known
#           branch, and by base on the story's branch (a merged feature whose branch is gone), with
#           jsw/review on each PR's head commit.
#   CI      next only: one Actions read per open PR head a declared CI gate rules on (JST_CI_REQUIRED,
#           JST_CI_REQUIRED_FEATURES), and a second one, the repo's newest runs, when the first leaves something open
#           (mc_ci, JSW-178).
# Each read is complete by its own sign or `unknown` (§3 principle 9): a Jira read that isn't, GraphQL
# `errors` (gh exits 1 with partial data: the answer is parsed here), `hasNextPage`, a `totalCount` above
# the nodes, a PR head that isn't its last commit, a ref the query and the fetch disagree on (it moved
# between the two), a merge-base answer of 128.
#
# Git's own facts are computed here too, since they are reads: a merged PR's merge commit reachable from
# its base's tip (merge-base --is-ancestor: yes, no, unknown, or gone when the base no longer exists), each
# branch against its base (repos.sh's classify: clean, behind, conflict, gitlink, error) and commits ahead,
# the first-parent commits on a story's branch that no rule covers (foreign), and each member pointer the
# root's bases record, with whether a merged member PR has landed there. Story QA's (JSW-90): the QA plans on the story's
# branch (docs/qa/<KEY>.md), and the jsw/qa record its head carries, read on the commit under a lander chain when the
# head is one (one more read), a record kept over a clean refresh verified again (rv_check), and, with
# JST_STORY_QA_ON_REFRESH=keep-if-clean, a record carried over a verified clean refresh not re-posted yet (one more read). Refresh's (JSW-89): each branch's merge is
# the dry run of its refresh (a member against the commit its parent's workspace records for it), an approval kept over
# a clean refresh is verified again (machine/refresh.sh rv_check), and the runs' worktree leases are read.
#
# Requires: git ≥ 2.38 (merge-tree --write-tree), jq. bash 3.2-safe (no declare -A, no mapfile).

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # github, fetch_again

MC_KEYRE='[A-Za-z][A-Za-z0-9]*-[0-9]+'
MC_FIELDS='summary,issuetype,status,parent,issuelinks'

# The compact form of a search's issues decide reads. blocked_by: the inward side of a "Blocks" link.
MC_ISSUES_JQ='[.issues[] | {key, summary: (.fields.summary // ""), type: (.fields.issuetype.name // ""),
  subtask: (.fields.issuetype.subtask == true), parent: (.fields.parent.key // null),
  parent_type: (.fields.parent.fields.issuetype.name // null), status: (.fields.status.name // ""),
  done: ((.fields.status.statusCategory.key // "") == "done"),
  blocked_by: ([.fields.issuelinks[]? | select(.type.name == "Blocks") | .inwardIssue.key // empty] | unique)}]'

# A comment's first line: the first paragraph's text (the record lines a script writes are one line each).
MC_COMMENTS_JQ='[.comments[] | {id: (.id | tostring), created: (.created // ""),
  first: ([.body.content[0].content[]?.text // empty] | join("") | sub("^[#*_ ]+"; ""))}]'

mc_err() { awk 'NF { print; exit }' "$ERRF"; }

# mc_reconcile <story> — the ids of the refresh features this machine created for <story>, from its own record
# (refs/jsw/created/<story>, machine/refresh.sh), comma-separated: the search passes them as reconcileIssues, so an
# issue the machine just created shows even while Jira's search lags (stories-spec §10).
mc_reconcile() {
  local msg
  msg=$(mc_record "refs/jsw/created/$1") || return 1
  printf '%s\n' "$msg" | sed -n 's/^created=[^ ]* [^ ]* \([0-9][0-9]*\)$/\1/p' | tail -n 50 | paste -sd, -
}

# mc_record <ref> — the message of the record at <ref> (refs/jsw/…: the machine's own ledgers), empty when there is
# none; 1 when git can't say (a failed read is never "no record": JSW-89, the JSW-104 rule).
mc_record() {
  local c
  c=$(git -C "$ROOT" rev-parse -q --verify "$1^{commit}" 2>/dev/null)
  case $? in 0) ;; 1) return 0 ;; *) return 1 ;; esac
  git -C "$ROOT" log -1 --format=%B "$c" 2>/dev/null
}

# mc_search <jql> [<story>] — jira.sh issue search (reconciled with <story>'s record); the compact issues on stdout,
# jira.sh's exit code.
mc_search() {
  local out rc rec=""
  # computed first and passed only when there is one: bash 3.2 drops an empty "$(…)" inside ${…:+…}, which left
  # --reconcile without its value
  if [ -n "${2:-}" ]; then rec=$(mc_reconcile "$2") || { echo "the record of the refresh features this machine created can't be read" > "$ERRF"; return 7; }; fi
  if [ -n "$rec" ]; then
    out=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue search --jql "$1" --fields "$MC_FIELDS" --reconcile "$rec" 2>"$ERRF"); rc=$?
  else
    out=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue search --jql "$1" --fields "$MC_FIELDS" 2>"$ERRF"); rc=$?
  fi
  [ "$rc" -eq 0 ] || return "$rc"
  printf '%s' "$out" | jq -c "$MC_ISSUES_JQ"
}

# mc_branch_key <branch> — the issue key of an issue branch (jira-api-reference §12), empty otherwise.
mc_branch_key() { printf '%s\n' "$1" | sed -nE "s#^(feature|hotfix)/($MC_KEYRE)(-.*)?\$#\\2#p"; }

# mc_jira <KEY> — the Jira half: sets MC_KIND, MC_STORY and MC_KEYS (the issue, or the story and its
# features), writes $MC_DIR/jira.json and comments.json. A refusal sets MC_REFUSE (exit 1); a read that
# isn't complete sets MC_JIRA_UNKNOWN (its reason).
MC_KIND="" MC_STORY="" MC_KEYS="" MC_REFUSE="" MC_JIRA_UNKNOWN=""
mc_jira() {
  local key="$1" first rc self sub parent ptype type story="" all cm
  printf '[]' > "$MC_DIR/jira.json"; printf '{"ok":true,"reason":"","items":[]}' > "$MC_DIR/comments.json"
  first=$(mc_search "key = $key OR parent = $key" "$key"); rc=$?
  case "$rc" in
    0) ;;
    5) MC_REFUSE="Jira has no issue $key"; return ;;   # JQL naming a key Jira doesn't know is a 400
    9) MC_JIRA_UNKNOWN="Jira: $(mc_err | sed 's/^jira: incomplete: //')"; MC_KIND=-; return ;;
    *) MC_JIRA_UNKNOWN="Jira can't read $key: $(mc_err)"; MC_KIND=-; return ;;
  esac
  self=$(printf '%s' "$first" | jq -c --arg k "$key" 'map(select(.key == $k)) | first // empty')
  [ -n "$self" ] || { MC_REFUSE="Jira has no issue $key"; return; }
  sub=$(printf '%s' "$self" | jq -r '.subtask'); type=$(printf '%s' "$self" | jq -r '.type')
  if [ "$sub" = true ]; then
    parent=$(printf '%s' "$self" | jq -r '.parent // ""'); ptype=$(printf '%s' "$self" | jq -r '.parent_type // ""')
    [ "$ptype" = Story ] || { MC_REFUSE="$key is a sub-task of ${parent:-no issue}, which isn't a Story"; return; }
    MC_KIND=feature; story=$parent
    all=$(mc_search "key = $story OR parent = $story" "$story"); rc=$?
    case "$rc" in
      0) ;;
      9) MC_JIRA_UNKNOWN="Jira: $(mc_err | sed 's/^jira: incomplete: //')"; printf '%s' "$first" > "$MC_DIR/jira.json"; MC_STORY=$story; MC_KEYS=$key; return ;;
      *) MC_JIRA_UNKNOWN="Jira can't read the story $story: $(mc_err)"; printf '%s' "$first" > "$MC_DIR/jira.json"; MC_STORY=$story; MC_KEYS=$key; return ;;
    esac
  elif [ "$type" = Story ]; then
    MC_KIND=story; story=$key; all=$first
  else
    MC_KIND=single; MC_KEYS=$key; printf '%s' "$first" | jq -c --arg k "$key" 'map(select(.key == $k))' > "$MC_DIR/jira.json"; return
  fi
  MC_STORY=$story
  # The story and its sub-tasks: `parent = S` can also return a non-sub-task whose parent field names S.
  printf '%s' "$all" | jq -c --arg s "$story" 'map(select(.key == $s or (.parent == $s and .subtask)))' > "$MC_DIR/jira.json"
  MC_KEYS=$(jq -r '.[].key' "$MC_DIR/jira.json" | paste -sd' ' -)
  if cm=$(bash "$JIRA_SH" --role "$OPT_ROLE" issue comment list "$story" 2>"$ERRF"); then
    printf '%s' "$cm" | jq -c "{ok: true, reason: \"\", items: $MC_COMMENTS_JQ}" > "$MC_DIR/comments.json"
  else
    jq -nc --arg r "Jira: $(mc_err | sed 's/^jira: incomplete: //')" '{ok: false, reason: $r, items: []}' > "$MC_DIR/comments.json"
  fi
}

# mc_branches <dir> — "<branch>\t<key>\t<tip>" for every origin branch (as fetched) whose key is one of
# MC_KEYS, then any local branch of one of those keys origin doesn't have ("" tip): a name the PR
# query can ask about, a branch deleted after its merge included.
mc_branches() {
  local keys=" $MC_KEYS " b k t seen=" " remote local_
  remote=$(git -C "$1" for-each-ref --format='%(refname:short) %(objectname)' refs/remotes/origin 2>/dev/null) || return 1
  local_=$(git -C "$1" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null) || return 1
  while IFS=' ' read -r b t; do
    [ -n "$b" ] || continue
    b=${b#origin/}; k=$(mc_branch_key "$b")
    case "$keys" in *" $k "*) [ -n "$k" ] || continue ;; *) continue ;; esac
    printf '%s\t%s\t%s\n' "$b" "$k" "$t"; seen="$seen$b "
  done <<EOF
$remote
EOF
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    k=$(mc_branch_key "$b")
    case "$keys" in *" $k "*) [ -n "$k" ] || continue ;; *) continue ;; esac
    case "$seen" in *" $b "*) continue ;; esac
    printf '%s\t%s\t\n' "$b" "$k"
  done <<EOF
$local_
EOF
}

# mc_tip <dir> <branch> — origin/<branch>'s commit: 0 (on stdout), 1 origin has no such branch (git's own answer to
# rev-parse -q --verify), 2 git couldn't say. A failed read is never "absent" (JSW-89, the JSW-104 rule).
mc_tip() {
  local o
  o=$(git -C "$1" rev-parse -q --verify "refs/remotes/origin/$2^{commit}" 2>/dev/null)
  case $? in 0) printf '%s\n' "$o" ;; 1) return 1 ;; *) return 2 ;; esac
}

# mc_query <owner> <name> <refs> <heads> <bases> — the GraphQL query; each list is newline-separated
# branch names, aliased r<i>, h<i>, s<i> in that order (the answer is mapped back by position).
mc_query() {
  local i=0 b q
  q="query { viewer { login } repository(owner: \"$1\", name: \"$2\") {"
  while IFS= read -r b; do [ -n "$b" ] || continue
    q="$q r$i: ref(qualifiedName: \"refs/heads/$b\") { target { oid ... on Commit { status { context(name: \"jsw/qa\") { state description createdAt creator { login } } } } } }"; i=$((i + 1))
  done <<EOF
$3
EOF
  i=0
  while IFS= read -r b; do [ -n "$b" ] || continue
    q="$q h$i: pullRequests(headRefName: \"$b\", first: 20) { ...C }"; i=$((i + 1))
  done <<EOF
$4
EOF
  i=0
  while IFS= read -r b; do [ -n "$b" ] || continue
    q="$q s$i: pullRequests(baseRefName: \"$b\", first: 100) { ...C }"; i=$((i + 1))
  done <<EOF
$5
EOF
  q="$q } }"
  [ -n "$(printf '%s%s' "$4" "$5" | tr -d '[:space:]')" ] || { printf '%s' "$q"; return; }   # GraphQL refuses an unused fragment
  q="$q fragment C on PullRequestConnection { totalCount pageInfo { hasNextPage } nodes { number state baseRefName headRefName headRefOid isCrossRepository mergeCommit { oid } commits(last: 1) { nodes { commit { oid status { context(name: \"jsw/review\") { state description createdAt creator { login } } } } } } } }"
  printf '%s' "$q"
}

# The GraphQL answer → {ok, reason, viewer, refs: {name: {oid, qa}}, prs: [...]}. $refs/$heads/$bases:
# the names, in alias order. PR states stay GitHub's (OPEN, MERGED, CLOSED); a PR whose head isn't its
# last commit carries unknown (GitHub is still updating it).
MC_GQL_JQ='
  def keyof: (capture("^(feature|hotfix)/(?<k>[A-Za-z][A-Za-z0-9]*-[0-9]+)(-|$)") | .k) // null;
  def st: if . == null then null else {state: (.state | ascii_downcase), description: (.description // ""),
    created: (.createdAt // ""), creator: (.creator.login // "")} end;
  def conns: [ (.data.repository // {}) | to_entries[] | select(.key | test("^[hs][0-9]+$")) | .value ];
  if (.errors // []) | length > 0 then {ok: false, reason: ("answered with errors (partial data): " + ((.errors[0].message // "") | .[0:120]))}
  elif .data.repository == null then {ok: false, reason: "answered no repository"}
  elif [conns[] | select(.pageInfo.hasNextPage or (.totalCount > (.nodes | length)))] | length > 0
  then {ok: false, reason: "answered with more PRs than one page holds"}
  else
    .data as $d
    | {ok: true, reason: "", viewer: ($d.viewer.login // ""),
       refs: ([$refs | to_entries[] | {key: .value,
                value: ($d.repository["r\(.key)"] | if . == null then null
                        else {oid: .target.oid, qa: (.target.status.context // null | st)} end)}] | from_entries),
       prs: ([conns[] | .nodes[]] | unique_by(.number) | map({
         number, state, base: .baseRefName, head: .headRefName, key: (.headRefName | keyof),
         cross: (.isCrossRepository == true), head_oid: .headRefOid,
         last_oid: (.commits.nodes[0].commit.oid // null), merge_oid: (.mergeCommit.oid // null),
         review: (.commits.nodes[0].commit.status.context // null | st)}))}
  end'

# mc_commit_status <slug> <sha> <context> — one commit's newest <context> status with its creator, and the viewer (the
# PAT's account: a record's creator must be it): {viewer, status: null | {state (lowercase), description, created,
# creator}}. Through GraphQL, as every record read: GitHub's combined status (REST commits/<sha>/status) carries no
# creator, so a genuine record read through it reads invalid (JSW-98). 1 on a read that failed, its reason in ERRF;
# a commit GitHub doesn't have is one.
mc_commit_status() {
  local out
  out=$(github "$1" bash "$GH_SH" api graphql -f query="query { viewer { login } repository(owner: \"${1%%/*}\", name: \"${1#*/}\") { object(oid: \"$2\") { ... on Commit { status { context(name: \"$3\") { state description createdAt creator { login } } } } } } }" 2>"$ERRF") \
    || return 1
  out=$(printf '%s' "$out" | jq -c --arg sha "$2" '
    if (.errors // []) | length > 0 then {why: ("answered with errors: " + ((.errors[0].message // "") | .[0:120]))}
    elif (.data.repository // null) == null then {why: "answered no repository"}
    elif .data.repository.object == null then {why: "has no commit \($sha)"}
    else {viewer: (.data.viewer.login // ""), status: (.data.repository.object.status.context // null
          | if . == null then null else {state: (.state | ascii_downcase), description: (.description // ""),
              created: (.createdAt // ""), creator: (.creator.login // "")} end)} end' 2>/dev/null) \
    || { echo "answered no JSON" > "$ERRF"; return 1; }
  if printf '%s' "$out" | jq -e 'has("why")' >/dev/null; then printf '%s' "$out" | jq -r .why > "$ERRF"; return 1; fi
  printf '%s\n' "$out"
}

# mc_ci <slug> <sha> <workflows> — the CI gate's reading of one head (stories-spec.md §10), as JSON: {ci, not}. ci: green,
# pending, red, or `unknown <reason>`; not: the workflows that aren't green, by why: red, running, unstarted (no run of it
# anywhere yet) and untold (GitHub can't tell yet: its count is above the runs it lists). The one way a head's checks are
# read, the app's too, is written in the contract, with the answers of 25 December as its cases (JSW-178):
# contract: gh (contracts/gh.txt)
# Each list goes to jq on stdin, never as an argument: 100 runs are over a megabyte.
mc_ci() {
  local out plain="" open asked=1
  out=$(github "$1" bash "$GH_SH" api "repos/$1/actions/runs?head_sha=$2&per_page=100" 2>"$ERRF") \
    || { mc_ci_unknown "the Actions read failed: $(mc_err)"; return; }
  # what the filtered list leaves open: full (more runs than its page), open (a count above its runs, a workflow without
  # a run), closed, or, its answer being no list of runs, anything else
  open=$(printf '%s' "$out" | jq -r --arg w "$3" --arg sha "$2" "$MC_CI_JQ"' ci_open' 2>/dev/null)
  case "$open" in
    closed) ;;
    open) asked=2
          plain=$(github "$1" bash "$GH_SH" api "repos/$1/actions/runs?per_page=100" 2>"$ERRF") \
            || { mc_ci_unknown "the Actions read of the newest runs failed: $(mc_err)"; return; } ;;
    full) mc_ci_unknown "$(printf '%s' "$out" | jq -r .total_count) runs, more than one page"; return ;;
    *) mc_ci_unknown "$1: the Actions read answered no list of runs"; return ;;
  esac
  printf '%s\n%s\n' "$out" "$plain" | jq -sc --arg w "$3" --arg sha "$2" --argjson asked "$asked" "$MC_CI_JQ"' ci_read($asked)' 2>/dev/null \
    || mc_ci_unknown "$1: the Actions read answered no list of runs"
}
mc_ci_unknown() { jq -nc --arg r "$1" '{ci: ("unknown " + $r), not: {red: [], running: [], unstarted: [], untold: []}}'; }
MC_CI_JQ='
  def runs: if (.workflow_runs | type) == "array" then .workflow_runs else error("no list of runs") end;
  def want: [$w | split(" ")[] | select(length > 0)];
  def named($n): .name == $n or ((.path // "") | split("/") | last) == $n;
  # the filtered list alone: does it leave something open?
  def ci_open:
    (.total_count // 0) as $count | runs as $runs
    | if $count > ($runs | length) and ($runs | length) >= 100 then "full"
      elif $count > ($runs | length) or ([want[] as $n | select([$runs[] | select(named($n))] | length == 0)] | length) > 0 then "open"
      else "closed" end;
  # one run in both lists counts once: its newest attempt, the one updated last, the completed one
  def once: group_by(if .id == null then tojson else (.id | tostring) end)
    | map(max_by(.run_attempt // 0, .updated_at // "", .status == "completed"));
  # both lists as one (the plain one only when it was asked): of the plain list only the runs of exactly this commit. A
  # list asked for that answered nothing at all is no list without runs: it is not known
  def ci_read($asked):
    if length != $asked then error("an answer is missing") else . end
    | (.[0].total_count // 0) as $count
    | ([.[0] | runs[] | select((.head_sha // $sha) == $sha)] + [.[1:][] | runs[] | select(.head_sha == $sha)] | once) as $runs
    | ($count > ($runs | length)) as $short
    | [want[] as $n
        | [$runs[] | select(named($n))]
        | (if length == 0 then (if $short then "untold" else "unstarted" end)
           else group_by(.event) | map(max_by(.run_number, .run_attempt, .created_at))
             | map(if .status != "completed" then "running"
                   elif (.conclusion == "success" or .conclusion == "skipped" or .conclusion == "neutral") then "green"
                   else "red" end)
             # a run nobody listed may be this workflow: it can change green and running, never a red already seen
             | if index("red") then "red" elif $short then "untold" elif index("running") then "running" else "green" end
           end) as $reads
        | {name: $n, reads: $reads}] as $all
    | {ci: (if any($all[]; .reads == "red") then "red" elif all($all[]; .reads == "green") then "green" else "pending" end),
       not: ({red: [], running: [], unstarted: [], untold: []}
             + ($all | map(select(.reads != "green")) | group_by(.reads) | map({(.[0].reads): map(.name)}) | add // {}))};
'

# mc_ci_for <repo> <kind> — the workflows a gate waits for in <repo> (D13): JST_CI_REQUIRED_FEATURES for a
# feature's PRs into its story's branch, JST_CI_REQUIRED for the rest; items `<repo>:<workflow>`, a bare
# workflow being the root's. Empty: no CI gate there.
mc_ci_for() {
  local list item r w out=""
  if [ "$2" = feature ]; then list=$(cfg JST_CI_REQUIRED_FEATURES || true); else list=$(cfg JST_CI_REQUIRED || true); fi
  for item in $list; do
    case "$item" in *:*) r=${item%%:*}; w=${item#*:} ;; *) r=.; w=$item ;; esac
    [ "$r" = "$1" ] && out="${out:+$out }$w"
  done
  printf '%s' "$out"
}
# mc_ci_after <dir> <base> — the workspace's own workflows that only the merge can turn green (JST_CI_AFTER_LAND, JSW-178),
# as a JSON array: bare items, or `.:<workflow>`, compared word for word with those the gate declares (mc_ci_for). Declared,
# never guessed, and never a word that says nothing: a member's item (`<repo>:<workflow>`) isn't one, nor a name no
# workflow on origin/<base> has (by its file or its name:), so either counts as any other check. 1 when git can't say.
mc_ci_after() {
  local items files names rc
  items=$(jq -nc --arg v "$(cfg JST_CI_AFTER_LAND || true)" \
    '[$v | splits("[ \t]+") | select(length > 0) | ltrimstr(".:") | select(contains(":") | not)] | unique') || return 1
  [ "$items" != "[]" ] || { printf '[]'; return 0; }
  files=$(git -C "$1" ls-tree --name-only "refs/remotes/origin/$2" -- .github/workflows/ 2>/dev/null) || return 1
  # no grep setting of the user's may change what is read
  names=$(git -C "$1" -c grep.lineNumber=false -c grep.column=false -c color.grep=false grep -hE '^name:' "refs/remotes/origin/$2" -- .github/workflows/ 2>/dev/null); rc=$?
  [ "$rc" -le 1 ] || return 1
  jq -nc --argjson items "$items" --arg f "$files" --arg n "$names" '
    ([$f | split("\n")[] | split("/") | last]
     + [$n | split("\n")[] | sub("^name:[ \t]*"; "") | sub("[ \t\r]+$"; "") | gsub("^[\"\u0027]|[\"\u0027]$"; "")]) as $have
    | [$items[] | select(. as $i | $have | index($i) != null)]'
}

# mc_parent_ref <dir> <role> <repo> <branch> — what a refresh merges in from <branch> (stories-spec §7, §13): the root's
# origin/<branch>; a member's, exactly the commit the root's <branch> records for it, never the member's own tip. Only
# a root that records no pointer for it at all (it doesn't have <branch>, or not the member) leaves the member's own
# origin/<branch>. A recorded commit the member doesn't have (after one fetch) can't be merged: 1, its sha on stdout,
# and the caller reads unknown. The root is read first: its pointers are in pointers.json.
mc_parent_ref() {
  local sha
  if [ "$2" = member ] && [ -s "$MC_DIR/pointers.json" ]; then
    sha=$(jq -r --arg b "$(mc_root_branch "$3" "$4")" --arg m "$3" '.[$b][$m] // ""' "$MC_DIR/pointers.json") || { printf 'pointers.json'; return 1; }
    if [ -n "$sha" ]; then
      git -C "$1" cat-file -e "$sha^{commit}" 2>/dev/null \
        || { github "$1" fetch_again git -C "$1" fetch -q origin 2>/dev/null; git -C "$1" cat-file -e "$sha^{commit}" 2>/dev/null; } \
        || { printf '%s' "$sha"; return 1; }
      printf '%s' "$sha"; return 0
    fi
  fi
  printf 'refs/remotes/origin/%s' "$4"
}
# mc_root_branch <member> <branch> — the root's branch that records <member>'s pointer for the member's <branch>: its
# production on a hotfix is the root's production, its base the root's base (JSW-149: each repo names its own, in its
# own stack.d/stack.conf, JSW-148); any other branch (a story's) has the same name in every repo.
mc_root_branch() {
  if [ -n "$MC_HOTFIX" ] && [ "$2" = "$(member_prod "$1")" ]; then printf '%s' "$PROD_BRANCH"
  elif [ "$2" = "$(member_base "$1")" ]; then printf '%s' "$BASE_BRANCH"
  else printf '%s' "$2"; fi
}
# mc_parent_error <repo> <branch> <sha> — classify's row for a recorded commit the member doesn't have: an error, read
# as unknown (never the member's own tip instead).
mc_parent_error() { printf 'error\t%s: the root'"'"'s %s records %s for it, which it doesn'"'"'t have: read again\t-\t-\n' "$1" "$2" "${3:0:12}"; }

# mc_fail <why> — mc_repo's answer for a repo it couldn't read (its repo, slug and role in scope).
mc_fail() { jq -nc --arg r "$repo" --arg s "$slug" --arg ro "$role" --arg why "$1" \
              '{repo: $r, slug: $s, role: $ro, ok: false, reason: $why, branches: [], prs: []}'; }

# mc_repo <repo> <slug> <role> <own-base> — one repo's facts, as JSON on stdout.
mc_repo() {
  local repo="$1" slug="$2" role="$3" obase="$4" dir br sb="" base refs heads bases q out rc owner name
  local b k t tip r reach lines n moid pb
  dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
  [ "$slug" != - ] || { mc_fail "origin isn't a github.com remote, so its PRs can't be read"; return; }
  if [ "$repo" != . ] && [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" != "$dir" ]; then
    mc_fail "not checked out here, so it can't be read"; return
  fi
  # member_base's `error` (its own stack.d/stack.conf names no base, JSW-148) is no branch name
  if [ "$obase" = error ]; then jst_branches "$dir"; mc_fail "its base can't be read: $JST_BR_ERR"; return; fi
  # The root's one fetch also brings the ledger of statuses the machine posted (machine/lock.sh): a glob refspec, so
  # no ledger yet is no error.
  if [ "$role" = root ]; then   # fetched already, before the Jira read (mc_collect)
    [ -z "$MC_ROOT_FETCH_ERR" ] || { mc_fail "fetch failed: $MC_ROOT_FETCH_ERR"; return; }
  else
    github "$dir" fetch_again git -C "$dir" fetch -q --prune origin 2>"$ERRF" || { mc_fail "fetch failed: $(mc_err)"; return; }
  fi
  br=$(mc_branches "$dir") || { mc_fail "its branches can't be listed: read again"; return; }
  if [ -n "$MC_STORY" ]; then
    sb=$(printf '%s\n' "$br" | awk -F'\t' -v k="$MC_STORY" '$2 == k && $3 != "" { print $1 }')
    [ "$(printf '%s' "$sb" | grep -c .)" -le 1 ] || { mc_fail "several branches of $MC_STORY on origin: keep one"; return; }
  fi
  # This repo's base for the issue: a feature's is its story's branch (the root's name, read first, when
  # this member lacks it: the feature then takes no part here); a single issue on hotfix/ (the root's branch, read
  # first: MC_HOTFIX), each repo's production (JSW-149: the root's and each member's own stack.d/stack.conf, JSW-148).
  base=$obase
  case "$MC_KIND" in
    feature) base=${sb:-${MC_STORY_BRANCH:-$obase}} ;;
    single)  if [ "$role" = root ]; then
               printf '%s\n' "$br" | awk -F'\t' '{ print $1 }' | grep -q '^hotfix/' && MC_HOTFIX=1
               [ -z "$MC_HOTFIX" ] || base=$PROD_BRANCH
             elif [ -n "$MC_HOTFIX" ]; then
               base=$(member_prod "$repo")
               if [ "$base" = error ]; then jst_branches "$dir"; mc_fail "its production branch (a hotfix's base) can't be read: $JST_BR_ERR"; return; fi
             fi ;;
  esac
  refs=$(printf '%s\n%s\n%s\n' "$base" "$obase" "$(printf '%s\n' "$br" | awk -F'\t' '$3 != "" { print $1 }')" | awk 'NF && !s[$0]++')
  heads=$(printf '%s\n' "$br" | awk -F'\t' 'NF { print $1 }')
  bases=""; [ -n "$sb" ] && bases=$sb
  owner=${slug%%/*}; name=${slug#*/}
  q=$(mc_query "$owner" "$name" "$refs" "$heads" "$bases")
  out=$(github "$slug" bash "$GH_SH" api graphql -f query="$q" 2>"$ERRF")
  if ! printf '%s' "$out" | jq -e 'type == "object"' >/dev/null 2>&1; then
    mc_fail "GitHub: $(mc_err)"; return
  fi
  # raw input: branch names, one to a line, each far under 4,095 bytes.
  out=$(printf '%s' "$out" | jq -c --argjson refs "$(printf '%s\n' "$refs" | jq -Rsc 'split("\n") | map(select(length > 0))')" "$MC_GQL_JQ")
  if [ "$(printf '%s' "$out" | jq -r .ok)" != true ]; then mc_fail "GitHub: $slug $(printf '%s' "$out" | jq -r .reason)"; return; fi
  # The query's refs against the fetch: a ref that moved between the two reads is unknown (read again).
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    tip=$(mc_tip "$dir" "$r"); [ "$?" -le 1 ] || { mc_fail "origin/$r can't be read: read again"; return; }
    t=$(printf '%s' "$out" | jq -r --arg r "$r" '.refs[$r].oid // ""')
    [ "$tip" = "$t" ] || { mc_fail "GitHub: $slug: origin/$r moved between the fetch and the query (${tip:0:12} vs ${t:0:12}): read again"; return; }
  done <<EOF
$refs
EOF
  # Each merged PR's merge commit against its base's tip, in the fetched git: 0 yes, 1 no, else unknown;
  # a base gone from origin: gone.
  reach="{}"
  while IFS=$'\t' read -r n moid pb; do
    [ -n "$n" ] || continue
    mc_tip "$dir" "$pb" >/dev/null; rc=$?
    if [ "$rc" -eq 1 ]; then r=gone
    elif [ "$rc" -ne 0 ]; then r=unknown
    else git -C "$dir" merge-base --is-ancestor "$moid" "refs/remotes/origin/$pb" 2>/dev/null; rc=$?
      case "$rc" in 0) r=yes ;; 1) r=no ;; *) r=unknown ;; esac
    fi
    reach=$(printf '%s' "$reach" | jq -c --arg n "$n" --arg r "$r" '. + {($n): $r}')
  done <<EOF
$(printf '%s' "$out" | jq -r '.prs[] | select(.state == "MERGED" and .merge_oid != null and (.cross | not)) | [(.number | tostring), .merge_oid, .base] | @tsv')
EOF
  # Each branch of ours: commits ahead of its base, and the dry-run merge of the base into it.
  lines="[]"
  while IFS=$'\t' read -r b k t; do
    [ -n "$b" ] || continue
    local bb="$base" ahead=null res="" vsdev="" pref hrc orc
    [ "$k" = "$MC_STORY" ] && bb=$obase                            # the story's own branch: into its base
    [ -n "$MC_STORY" ] && [ "$k" != "$MC_STORY" ] && [ -n "$sb" ] && bb=$sb   # a feature: into the story's
    hrc=1; [ -z "$t" ] || { mc_tip "$dir" "$bb" >/dev/null; hrc=$?; }
    [ "$hrc" -le 1 ] || { mc_fail "origin/$bb can't be read: read again"; return; }
    if [ "$hrc" -eq 0 ]; then
      ahead=$(git -C "$dir" rev-list --count "refs/remotes/origin/$bb..refs/remotes/origin/$b" 2>/dev/null) \
        || { mc_fail "the commits of $b that $bb lacks can't be counted: read again"; return; }
      # The dry run of a refresh (stories-spec §7): a member's branch against the commit its parent's workspace records
      # for it (from development, what development records, never the member's tip), the root's against its parent.
      if ! merge_tree_ok; then res="error	git $(git_version) has no merge-tree --write-tree (needs 2.38 or later)	-	-"
      elif pref=$(mc_parent_ref "$dir" "$role" "$repo" "$bb"); then res=$(classify "$dir" "refs/remotes/origin/$b" "$pref" base)
      else res=$(mc_parent_error "$repo" "$bb" "$pref"); fi
      # A refresh feature merges development into the story: its conflict is with development.
      orc=1; mc_tip "$dir" "$obase" >/dev/null; orc=$?
      [ "$orc" -le 1 ] || { mc_fail "origin/$obase can't be read: read again"; return; }
      # A git whose version can't be read (or is too old) is a read that failed here too, never no conflict (JSW-89 r4).
      if [ "$k" != "$MC_STORY" ] && [ -n "$MC_REFRESH_KEYS" ] && case " $MC_REFRESH_KEYS " in *" $k "*) true ;; *) false ;; esac \
         && [ "$orc" -eq 0 ]; then
        if ! merge_tree_ok; then vsdev="error	git $(git_version) has no merge-tree --write-tree (needs 2.38 or later)	-	-"
        elif pref=$(mc_parent_ref "$dir" "$role" "$repo" "$obase"); then vsdev=$(classify "$dir" "refs/remotes/origin/$b" "$pref" base)
        else vsdev=$(mc_parent_error "$repo" "$obase" "$pref"); fi
      fi
    fi
    lines=$(printf '%s' "$lines" | jq -c --arg b "$b" --arg k "$k" --arg t "$t" --arg bb "$bb" --argjson a "$ahead" \
      --arg res "$res" --arg vd "$vsdev" '
      def m: if . == "" then null else split("\t") | {result: .[0], files: .[1], sensitive: .[2], recipe: .[3]} end;
      . + [{name: $b, key: $k, tip: (if $t == "" then null else $t end), base: $bb, ahead: $a,
            merge: ($res | m), vs_dev: ($vd | m)}]')
  done <<EOF
$br
EOF
  # The story's branch: its first-parent commits development lacks that no rule covers (invariant 2): not a
  # PR's merge commit into it, and not a verified clean merge of development (its tree merge-tree's).
  local foreign="[]" c covered fl frc shape
  frc=1; [ -z "$sb" ] || { mc_tip "$dir" "$obase" >/dev/null; frc=$?; }
  [ "$frc" -le 1 ] || { mc_fail "origin/$obase can't be read: read again"; return; }
  if [ "$frc" -eq 0 ]; then
    covered=" $(printf '%s' "$out" | jq -r --arg s "$sb" '[.prs[] | select(.state == "MERGED" and .base == $s and (.cross | not)) | .merge_oid // empty] | join(" ")') "
    fl=$(git -C "$dir" rev-list --first-parent "refs/remotes/origin/$sb" "^refs/remotes/origin/$obase" 2>/dev/null) \
      || { mc_fail "the commits on $sb that $obase lacks can't be listed: read again"; return; }
    for c in $fl; do
      case "$covered" in *" $c "*) continue ;; esac
      # A verified refresh (machine/refresh.sh rv_check): development merged in, the tree git's merge of the two, a
      # member pointer only ever the commit that contains both sides (a pointer conflict merge-tree resolves to "ours"
      # is a rollback, not a refresh: JSW-88 review).
      rv_check "$dir" "$c" "refs/remotes/origin/$obase"
      case $? in 0) continue ;; 1) ;; *) mc_fail "can't tell whether ${c:0:12} on $sb is a refresh ($RV_WHY): read again"; return ;; esac
      # A lander commit on the story's branch is no foreign commit (invariant 2): the story's own landing (its pointers
      # moved to its member PRs' merge commits into development, the base merged in on a re-land), by the same rule
      # land --check applies (land_shape, development the base); decide checks its pointers against the members' PRs.
      shape=null
      if [ -n "$MC_MEMBERS" ]; then
        shape=$(land_shape_json "$c" "$obase")
        case $? in 0) ;; 1) shape=null ;; *) mc_fail "can't tell whether ${c:0:12} on $sb is a lander commit: read again"; return ;; esac
      fi
      foreign=$(printf '%s' "$foreign" | jq -c --arg c "$c" --argjson s "$shape" '. + [if $s == null then {sha: $c} else $s end]')
    done
  fi
  # A root PR whose head is a lander commit (machine/land.sh): the review that covers it is the first commit under
  # the lander commits (invariant 4), read with one more request; none needed when that commit is on the base already
  # (the root has no work of its own).
  local landers="{}" ln lh lb chain cov st
  if [ "$role" = root ] && [ -n "$MC_MEMBERS" ]; then
    while IFS=$'\t' read -r ln lh lb; do
      [ -n "$ln" ] || continue
      chain=$(land_chain_json "$lh" "$lb")
      case $? in 0) ;; 1) continue ;; *) mc_fail "can't tell whether #$ln's head is a lander commit: read again"; return ;; esac
      cov=$(printf '%s' "$chain" | jq -r .covers)
      mc_tip "$dir" "$lb" >/dev/null; rc=$?
      if [ "$rc" -eq 0 ]; then git -C "$dir" merge-base --is-ancestor "$cov" "refs/remotes/origin/$lb" 2>/dev/null; rc=$?; fi
      [ "$rc" -le 1 ] || { mc_fail "can't tell whether ${cov:0:12} (under #$ln's lander commit) is on $lb: read again"; return; }
      if [ "$rc" -eq 0 ]; then
        chain=$(printf '%s' "$chain" | jq -c '. + {base: true, review: null}')
      else
        st=$(mc_commit_status "$slug" "$cov" jsw/review) \
          || { mc_fail "GitHub: $slug: the status of $cov (under the lander commit on #$ln) can't be read: $(mc_err)"; return; }
        chain=$(printf '%s' "$chain" | jq -c --argjson s "$st" '. + {base: false, review: $s.status}')
      fi
      landers=$(printf '%s' "$landers" | jq -c --arg n "$ln" --argjson c "$chain" '. + {($n): $c}')
    done <<EOF
$(printf '%s' "$out" | jq -r '.prs[] | select(.state == "OPEN" and (.cross | not) and .key != null) | [(.number | tostring), .head_oid, .base] | @tsv')
EOF
  fi
  # An approval the script kept over a clean refresh (machine/refresh.sh) holds while that refresh verifies, read again
  # here every time: the reviewed commit's first parent is the one it names, and rv_check passes against its PR's base.
  local kept="{}" kn ksha kbase kdesc kof kv kp1 krc
  while IFS=$'\t' read -r kn ksha kbase kdesc; do
    [ -n "$kn" ] || continue
    kof=$(printf '%s' "$kdesc" | sed -n 's/.* · kept over a clean refresh of \([0-9a-f]\{12\}\)$/\1/p')
    [ -n "$kof" ] || continue
    kp1=$(git -C "$dir" rev-parse -q --verify "$ksha^1" 2>/dev/null); krc=$?
    if [ "$krc" -gt 1 ]; then
      kv=$(jq -nc --arg of "$kof" '{of: $of, ok: null, why: "its first parent can'"'"'t be read"}')
    elif [ "${kp1:0:12}" != "$kof" ]; then
      kv=$(jq -nc --arg of "$kof" '{of: $of, ok: false, why: "its first parent isn'"'"'t \($of)"}')
    else
      rv_check "$dir" "$ksha" "refs/remotes/origin/$kbase"
      case "$?" in
        0) kv=$(jq -nc --arg of "$kof" '{of: $of, ok: true, why: ""}') ;;
        1) kv=$(jq -nc --arg of "$kof" --arg w "$RV_WHY" '{of: $of, ok: false, why: $w}') ;;
        *) kv=$(jq -nc --arg of "$kof" --arg w "$RV_WHY" '{of: $of, ok: null, why: $w}') ;;
      esac
    fi
    kept=$(printf '%s' "$kept" | jq -c --arg n "$kn" --argjson v "$kv" '. + {($n): $v}')
  done <<EOF
$(printf '%s' "$out" | jq -r --argjson L "$landers" '.prs[] | select(.state == "OPEN" and (.cross | not)) | (.number | tostring) as $n
    | (if $L[$n] != null and .review == null then [$n, $L[$n].covers, .base, ($L[$n].review.description // "")]
       else [$n, (.last_oid // .head_oid // ""), .base, (.review.description // "")] end) | @tsv')
EOF
  # A verdict carried over a verified clean refresh, not posted on the refresh yet (GitHub refused the re-post, or the
  # run stopped between its push and the post): an open head with no jsw/review of its own, a two-parent commit
  # rv_check verifies against its PR's base, reads its first parent's verdict, and the next refresh posts it (finding 4
  # of run 493: a verdict is never lost to a refresh). One more read per such head; none for any other.
  local carry="{}" cn csha cbase cp2 cp1 cst
  while IFS=$'\t' read -r cn csha cbase; do
    [ -n "$cn" ] || continue
    cp2=$(git -C "$dir" rev-parse -q --verify "$csha^2" 2>/dev/null)
    case $? in 0) ;; 1) continue ;; *) mc_fail "#$cn's head can't be read: read again"; return ;; esac
    rv_check "$dir" "$csha" "refs/remotes/origin/$cbase"
    case $? in 0) ;; 1) continue ;; *) mc_fail "can't tell whether #$cn's head is a refresh ($RV_WHY): read again"; return ;; esac
    cp1=$(git -C "$dir" rev-parse -q --verify "$csha^1" 2>/dev/null) || { mc_fail "#$cn's head can't be read: read again"; return; }
    cst=$(mc_commit_status "$slug" "$cp1" jsw/review) \
      || { mc_fail "GitHub: $slug: the verdict on ${cp1:0:12}, under #$cn's refresh, can't be read: $(mc_err)"; return; }
    cst=$(printf '%s' "$cst" | jq -c --arg of "$cp1" 'if .status == null then null else .status + {of: $of} end')
    [ "$cst" = null ] || carry=$(printf '%s' "$carry" | jq -c --arg n "$cn" --argjson v "$cst" '. + {($n): $v}')
  done <<EOF
$(printf '%s' "$out" | jq -r --argjson L "$landers" '.prs[] | select(.state == "OPEN" and (.cross | not) and .review == null and $L[(.number | tostring)] == null)
    | [(.number | tostring), (.last_oid // .head_oid // ""), .base] | @tsv')
EOF
  # The root's member pointers, on each base a member PR of ours can target, and on each issue branch of ours (where
  # the lander puts them first: the landing PR's head).
  local pointers="{}" pb mp
  if [ "$role" = root ] && [ -n "$MC_MEMBERS" ]; then
    for pb in $(printf '%s\n%s\n%s\n%s\n' "$base" "$obase" "$sb" "$(printf '%s\n' "$br" | awk -F'\t' '$3 != "" { print $1 }')" | awk 'NF && !s[$0]++'); do
      mc_tip "$dir" "$pb" >/dev/null; rc=$?
      [ "$rc" -le 1 ] || { mc_fail "origin/$pb can't be read: read again"; return; }
      [ "$rc" -eq 0 ] || continue
      for mp in $MC_MEMBERS; do
        t=$(git -C "$dir" ls-tree "refs/remotes/origin/$pb" -- "$mp" 2>/dev/null) \
          || { mc_fail "origin/$pb's pointer for $mp can't be read: read again"; return; }
        t=$(printf '%s\n' "$t" | awk '$1 == "160000" { print $3 }')
        [ -n "$t" ] || continue
        pointers=$(printf '%s' "$pointers" | jq -c --arg b "$pb" --arg m "$mp" --arg t "$t" '.[$b][$m] = $t')
      done
    done
    printf '%s' "$pointers" > "$MC_DIR/pointers.json"
  fi
  # A member's merged PR has landed when the root's pointer on its base contains its merge commit, and is staged when
  # the root's branch of the same name (the landing PR's head) does.
  local landed="{}" staged="{}" ph s2
  if [ "$role" = member ] && [ -s "$MC_DIR/pointers.json" ]; then
    while IFS=$'\t' read -r n moid pb ph; do
      [ -n "$n" ] || continue
      mp=$(jq -r --arg b "$(mc_root_branch "$repo" "$pb")" --arg m "$repo" '.[$b][$m] // ""' "$MC_DIR/pointers.json")
      if [ -z "$mp" ]; then r=no
      else git -C "$dir" merge-base --is-ancestor "$moid" "$mp" 2>/dev/null; rc=$?
        case "$rc" in 0) r=yes ;; 1) r=no ;; *) r=unknown ;; esac
      fi
      mp=$(jq -r --arg b "$ph" --arg m "$repo" '.[$b][$m] // ""' "$MC_DIR/pointers.json")
      if [ -z "$mp" ]; then s2=no
      else git -C "$dir" merge-base --is-ancestor "$moid" "$mp" 2>/dev/null; rc=$?
        case "$rc" in 0) s2=yes ;; 1) s2=no ;; *) s2=unknown ;; esac
      fi
      landed=$(printf '%s' "$landed" | jq -c --arg n "$n" --arg r "$r" '. + {($n): $r}')
      staged=$(printf '%s' "$staged" | jq -c --arg n "$n" --arg r "$s2" '. + {($n): $r}')
    done <<EOF
$(printf '%s' "$out" | jq -r '.prs[] | select(.state == "MERGED" and .merge_oid != null and (.cross | not)) | [(.number | tostring), .merge_oid, .base, .head] | @tsv')
EOF
  fi
  # The story's QA (stories-spec §10, JSW-90), on its branch in this repo: the plans it carries, and the jsw/qa record on
  # its head: the tip's (the GraphQL answer), else, the head being a landing PR's lander commit, the commit its chain
  # covers (one more read). A record kept over a clean refresh holds only while that refresh verifies (as a kept
  # review's: its first parent is the commit it names, rv_check passes): ok true, false (QA is due again) or null
  # (can't tell: unknown). Under keep-if-clean, a head with no record that is a verified clean refresh carries its first
  # parent's (one more read: a re-post GitHub refused, or a run that stopped between its push and the post).
  local qplans="[]" qat="" qst="null" qkept="null" qcarry="null" sbt qf qcov qof qp1 qrc
  if [ -n "$sb" ]; then sbt=$(printf '%s' "$out" | jq -r --arg b "$sb" '.refs[$b].oid // ""'); else sbt=""; fi
  if [ -n "$sbt" ]; then
    qf=$(git -C "$dir" ls-tree --name-only "$sbt" -- docs/qa/ 2>/dev/null) || { mc_fail "the QA plans on $sb can't be listed: read again"; return; }
    # raw input: issue keys, one to a line.
    qplans=$(printf '%s\n' "$qf" | sed -n 's#^docs/qa/\([A-Za-z][A-Za-z0-9]*-[0-9][0-9]*\)\.md$#\1#p' | jq -Rsc 'split("\n") | map(select(length > 0))')
    qat=$sbt
    qst=$(printf '%s' "$out" | jq -c --arg b "$sb" '.refs[$b].qa // null')
    if [ "$qst" = null ]; then
      qcov=$(printf '%s' "$out" | jq -r --arg t "$sbt" --argjson L "$landers" \
               '[.prs[] | select(.state == "OPEN" and .head_oid == $t and $L[.number | tostring] != null) | $L[.number | tostring].covers] | first // ""')
      if [ -n "$qcov" ]; then
        qat=$qcov
        qst=$(mc_commit_status "$slug" "$qcov" jsw/qa) \
          || { mc_fail "GitHub: $slug: the jsw/qa on ${qcov:0:12}, under the lander commit on $sb, can't be read: $(mc_err)"; return; }
        qst=$(printf '%s' "$qst" | jq -c .status)
      fi
    fi
    qof=$(printf '%s' "$qst" | jq -r '(.description // "") | (capture(" · kept over a clean refresh of (?<o>[0-9a-f]{12})$") | .o) // ""')
    if [ -n "$qof" ]; then
      qp1=$(git -C "$dir" rev-parse -q --verify "$qat^1" 2>/dev/null); qrc=$?
      if [ "$qrc" -gt 1 ]; then qkept=$(jq -nc --arg of "$qof" '{of: $of, ok: null, why: "its first parent can'"'"'t be read"}')
      elif [ "${qp1:0:12}" != "$qof" ]; then qkept=$(jq -nc --arg of "$qof" '{of: $of, ok: false, why: "its first parent isn'"'"'t \($of)"}')
      else
        rv_check "$dir" "$qat" "refs/remotes/origin/$obase"
        case "$?" in
          0) qkept=$(jq -nc --arg of "$qof" '{of: $of, ok: true, why: ""}') ;;
          1) qkept=$(jq -nc --arg of "$qof" --arg w "$RV_WHY" '{of: $of, ok: false, why: $w}') ;;
          *) qkept=$(jq -nc --arg of "$qof" --arg w "$RV_WHY" '{of: $of, ok: null, why: $w}') ;;
        esac
      fi
    elif [ "$qst" = null ] && [ "$MC_QA_ON_REFRESH" = keep-if-clean ]; then
      git -C "$dir" rev-parse -q --verify "$qat^2" >/dev/null 2>&1; qrc=$?
      [ "$qrc" -le 1 ] || { mc_fail "${qat:0:12} on $sb can't be read: read again"; return; }
      if [ "$qrc" -eq 0 ]; then
        rv_check "$dir" "$qat" "refs/remotes/origin/$obase"; qrc=$?
        [ "$qrc" -le 1 ] || { mc_fail "can't tell whether ${qat:0:12} on $sb is a refresh ($RV_WHY): read again"; return; }
        if [ "$qrc" -eq 0 ]; then
          qp1=$(git -C "$dir" rev-parse -q --verify "$qat^1" 2>/dev/null) || { mc_fail "${qat:0:12} on $sb can't be read: read again"; return; }
        fi
        # the user's "QA again" (refresh --qa again) on the head it refreshed: nothing carries that head's record
        if [ "$qrc" -eq 0 ] && printf '%s\n' "$MC_QA_AGAIN" | grep -qxF "again=$repo=${qp1:0:12}"; then qrc=1; fi
        if [ "$qrc" -eq 0 ]; then
          qcarry=$(mc_commit_status "$slug" "$qp1" jsw/qa) \
            || { mc_fail "GitHub: $slug: the jsw/qa on ${qp1:0:12}, under the refresh on $sb, can't be read: $(mc_err)"; return; }
          qcarry=$(printf '%s' "$qcarry" | jq -c --arg of "$qp1" 'if .status == null then null else .status + {of: $of} end')
        fi
      fi
    fi
  fi
  # CI, for next only: each open PR head of the issue a declared gate rules on.
  local ci="{}" wf after="[]"
  if [ "$MC_VERB" = next ]; then
    wf=$(mc_ci_for "$repo" "$MC_KIND")
    if [ "$role" = root ] && [ -n "$wf" ]; then
      after=$(mc_ci_after "$dir" "$base") || { mc_fail "the workflows on origin/$base can't be read: read again"; return; }
    fi
    if [ -n "$wf" ]; then
      while IFS= read -r t; do
        [ -n "$t" ] || continue
        ci=$(printf '%s' "$ci" | jq -c --arg t "$t" --argjson v "$(mc_ci "$slug" "$t" "$wf")" '. + {($t): $v}')
      done <<EOF
$(printf '%s' "$out" | jq -r --arg k "$MC_KEY" '.prs[] | select(.state == "OPEN" and .key == $k and (.cross | not)) | .head_oid')
EOF
    fi
  fi
  # Its production branch (the root's, or the member's own document's: `error` when none): a landing into the root's
  # production (a hotfix's, JSW-149) pins only member commits merged into each member's own (facts.jq lander_moves_ok).
  local oprod=$PROD_BRANCH; [ "$role" = root ] || oprod=$(member_prod "$repo")
  printf '%s' "$out" | jq -c --arg r "$repo" --arg s "$slug" --arg ro "$role" --arg base "$base" --arg ob "$obase" --arg op "$oprod" \
    --arg sb "$sb" --argjson br "$lines" --argjson reach "$reach" --argjson landed "$landed" --argjson foreign "$foreign" \
    --argjson staged "$staged" --argjson landers "$landers" \
    --argjson pointers "$pointers" --argjson ci "$ci" --arg wf "${wf:-}" --argjson after "$after" --argjson kept "$kept" --argjson carry "$carry" \
    --argjson qplans "$qplans" --arg qat "$qat" --argjson qst "$qst" --argjson qkept "$qkept" --argjson qcarry "$qcarry" '
    {repo: $r, slug: $s, role: $ro, ok: true, reason: "", viewer, base: $base, own_base: $ob, own_prod: $op,
     base_tip: (.refs[$base].oid // null), own_base_tip: (.refs[$ob].oid // null),
     story_branch: (if $sb == "" then null else $sb end), story_tip: (if $sb == "" then null else .refs[$sb].oid end),
     story_qa: $qst, story_qa_at: (if $qat == "" then null else $qat end), story_qa_kept: $qkept, story_qa_carry: $qcarry,
     qa_plans: $qplans,
     branches: $br, foreign: $foreign, pointers: $pointers, ci_declared: ($wf != ""), ci_after: $after,
     prs: [.prs[] | . + {reach: $reach[.number | tostring], landed: $landed[.number | tostring],
                         staged: $staged[.number | tostring], kept: $kept[.number | tostring], carry: $carry[.number | tostring],
                         ci: (if .state == "OPEN" then $ci[.head_oid].ci else null end),
                         ci_not: (if .state == "OPEN" then $ci[.head_oid].not else null end)}
                  | (.number | tostring) as $n
                  | if $landers[$n] != null then . + {lander: $landers[$n], head_review: .review, review: $landers[$n].review}
                    else . end]}'
}

# mc_qa_config — the project's story QA settings (stories-spec §10, JSW-90): MC_QA (JST_QA: off, reported, required;
# default reported), MC_QA_ON_REFRESH (JST_STORY_QA_ON_REFRESH: keep-if-clean, hold, ask; default keep-if-clean) and
# MC_QA_ROUNDS (JST_STORY_QA_ROUNDS, default 3). A value that is none of these reads as the strictest (required, ask),
# never a laxer one: statuscheck's story_qa row warns about it.
MC_QA="" MC_QA_ON_REFRESH="" MC_QA_ROUNDS=""
mc_qa_config() {
  MC_QA=$(cfg JST_QA || true); MC_QA_ON_REFRESH=$(cfg JST_STORY_QA_ON_REFRESH || true); MC_QA_ROUNDS=$(cfg JST_STORY_QA_ROUNDS || true)
  case "$MC_QA" in off|reported|required) ;; '') MC_QA=reported ;; *) MC_QA=required ;; esac
  case "$MC_QA_ON_REFRESH" in keep-if-clean|hold|ask) ;; '') MC_QA_ON_REFRESH=keep-if-clean ;; *) MC_QA_ON_REFRESH=ask ;; esac
  case "$MC_QA_ROUNDS" in ''|*[!0-9]*|0) MC_QA_ROUNDS=3 ;; esac
}

# mc_collect <KEY> <verb> — every fact about KEY into $MC_DIR/facts.json (or MC_REFUSE).
MC_QA_AGAIN="" MC_MEMBERS="" MC_STORY_BRANCH="" MC_REFRESH_KEYS="" MC_KEY="" MC_VERB="" MC_AT="${MC_AT:--}" MC_ROOT_FETCH_ERR=""
mc_collect() {
  local list repo role init slug base rest wt out
  MC_KEY="$1"; MC_VERB="$2"
  MC_KIND="" MC_STORY="" MC_KEYS="" MC_REFUSE="" MC_JIRA_UNKNOWN="" MC_STORY_BRANCH="" MC_HOTFIX=""
  # The root's branches are its stack.d/stack.conf's (JSW-148): none readable, nothing to decide on.
  [ -z "$BASE_ERR" ] || { MC_REFUSE=$BASE_ERR; return 0; }
  # The root's one fetch, first: it also brings the ledger of the statuses this machine posted (machine/lock.sh) and
  # its record of the refresh features it created (machine/refresh.sh), which the Jira search reconciles with. Glob
  # refspecs, so none yet is no error.
  MC_ROOT_FETCH_ERR=""
  github "$ROOT" fetch_again git -C "$ROOT" fetch -q --prune origin "+refs/heads/*:refs/remotes/origin/*" "+refs/jsw/posted/*:refs/jsw/posted/*" \
      "+refs/jsw/created/*:refs/jsw/created/*" "+refs/jsw/qa/*:refs/jsw/qa/*" "+refs/jsw/lock/*:refs/jsw/locks/*" 2>"$ERRF" \
    || MC_ROOT_FETCH_ERR=$(mc_err)
  mc_jira "$1"
  [ -z "$MC_REFUSE" ] || return 0
  [ -n "$MC_KEYS" ] || MC_KEYS=$1
  MC_REFRESH_KEYS=$(jq -r '[.[] | select(.subtask and (.summary | startswith("Refresh: "))) | .key] | join(" ")' "$MC_DIR/jira.json")
  list=$(s_list) || { MC_REFUSE=$(printf '%s\n' "$list" | sed -n 's/^error=//p'); return 0; }
  MC_MEMBERS=$(printf '%s\n' "$list" | awk -F'\t' 'NR > 1 && $2 == "member" { print $1 }' | paste -sd' ' -)
  : > "$MC_DIR/repos.jsonl"; rm -f "$MC_DIR/pointers.json"
  mc_qa_config
  # The record of a story's QA rounds (machine/qa.sh), read before the repos: each plan's result on the heads it ran on,
  # each round's start, and the heads the user asked QA again on (refresh --qa again: `again=<repo>=<sha12>`), which no
  # carry over a refresh may undo (MC_QA_AGAIN). A failed read is incomplete (local.ok false: unknown).
  local lerr="" msg qmsg=""
  MC_QA_AGAIN=""
  [ -z "$MC_STORY" ] || qmsg=$(mc_record "refs/jsw/qa/$MC_STORY") || { lerr="the record of the story's QA rounds can't be read"; qmsg=""; }
  MC_QA_AGAIN=$(printf '%s\n' "$qmsg" | grep '^again='; true)
  # The story's branch is the root's (a member's has the same name): read it from the root first.
  while IFS=$'\t' read -r repo role init slug base rest; do
    [ -n "$repo" ] || continue
    out=$(mc_repo "$repo" "$slug" "$role" "$base"); printf '%s\n' "$out" >> "$MC_DIR/repos.jsonl"
    [ "$repo" = . ] && MC_STORY_BRANCH=$(printf '%s' "$out" | jq -r '.story_branch // empty')
    # A single issue whose root branch is hotfix/: every member's base is its production (mc_repo runs in a subshell)
    if [ "$repo" = . ] && [ "$MC_KIND" = single ] \
       && printf '%s' "$out" | jq -e '[.branches[]?.name | select(startswith("hotfix/"))] | length > 0' >/dev/null 2>&1; then
      MC_HOTFIX=1
    fi
  done <<EOF
$(printf '%s\n' "$list" | tail -n +2)
EOF
  # What this machine posted under the story's lock (or the issue's), as the ledger the root's fetch brought. Each local
  # read here is checked: one that fails makes the read incomplete (local.ok false: unknown), never "no ledger", "no
  # worktree" or "no lease" (JSW-89).
  msg=$(mc_record "refs/jsw/posted/${MC_STORY:-$1}") || { [ -n "$lerr" ] || lerr="the ledger of the statuses this machine posted can't be read"; msg=""; }
  # raw input: a commit's id, a check's name, an id and a time to a line.
  printf '%s\n' "$msg" | sed -n 's/^posted=//p' | jq -Rsc 'split("\n") | map(select(length > 0) | split(" ") | {sha: .[0], context: .[1], id: .[2], created: .[3]})' \
    > "$MC_DIR/posted.json"
  # The landing lock (machine/lock.sh) as the root's one fetch brought it (--prune: a released lock is gone here too): the
  # story it holds for (hold=), since when (held=, the hold's start while a landing of its own runs under it, else
  # since=), and whether that start is past JST_QA_HOLD_TTL. The story view's hold= line (JSW-92: the app's Release
  # button). A failed read is incomplete, never "no hold".
  local lmsg="" lhold="" lstart="" lexp=false
  lmsg=$(mc_record refs/jsw/locks/landing) || { [ -n "$lerr" ] || lerr="the landing lock can't be read"; lmsg=""; }
  lhold=$(printf '%s\n' "$lmsg" | sed -n 's/^hold=//p' | head -1)
  lstart=$(printf '%s\n' "$lmsg" | sed -n 's/^held=//p' | head -1)
  [ -n "$lstart" ] || lstart=$(printf '%s\n' "$lmsg" | sed -n 's/^since=//p' | head -1)
  case "$lstart" in ''|*[!0-9]*) lstart="" ;; esac
  if [ -n "$lhold" ] && [ -n "$lstart" ] && [ "$(( $(mlock_now) - lstart ))" -gt "$(qa_hold_ttl)" ]; then lexp=true; fi
  # The record of a story's QA rounds (machine/qa.sh): each plan's result on the heads it ran on, and each round's start.
  # raw input: commit ids, issue keys and numbers, a result or a round to a line.
  printf '%s\n' "$qmsg" | jq -Rsc 'split("\n") | map(select(length > 0) | split(" ")) as $l
    | {results: [$l[] | select(.[0] | startswith("result=")) | {heads: (.[0] | ltrimstr("result=")), plan: .[1], result: .[2], run: .[3]}],
       rounds: [$l[] | select(.[0] | startswith("round=")) | {heads: (.[0] | ltrimstr("round=")), round: (.[1] | tonumber? // 0),
                findings: (if (.[2] // "-") == "-" then [] else (.[2] | split(",")) end)}]}' > "$MC_DIR/qarecord.json"
  # Each worktree by its branch, and the commit it has checked out (wth: the story's QA worktree, behind its branch once
  # a feature merges, is brought to origin's tip before the next round, JSW-117), from the same one listing.
  local wtl wth
  if wtl=$(git -C "$ROOT" worktree list --porcelain 2>/dev/null); then
    # raw input: a branch and its worktree's path (its commit, below) to a line, under 4,095 bytes.
    wt=$(printf '%s\n' "$wtl" | awk '/^worktree / { w = substr($0, 10) } /^branch refs\/heads\// { b = substr($0, 19); print b "\t" w }' \
         | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: .[1]}) | from_entries')
    # raw input: as above.
    wth=$(printf '%s\n' "$wtl" | awk '/^worktree / { h = "" } /^HEAD / { h = $2 } /^branch refs\/heads\// { print substr($0, 19) "\t" h }' \
         | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: .[1]}) | from_entries')
  else lerr="${lerr:-the worktrees cannot be listed}"; wt="{}"; wth="{}"; fi
  # The runs' leases (machine/lock.sh): each worktree a run holds now (a stale lease holds nothing), by its path; and the
  # checkout this command runs in (a run's own refresh, R3, runs inside the worktree it holds).
  local leases="{}" lp lh
  while IFS= read -r lp; do
    [ -n "$lp" ] || continue
    lh=$(lease_held "$lp"); case $? in 0) ;; 1) continue ;; *) lerr="${lerr:-the lease of $lp cannot be read}"; continue ;; esac
    leases=$(printf '%s' "$leases" | jq -c --arg p "$lp" --arg h "$lh" '. + {($p): $h}')
  done <<EOF
$(printf '%s' "$wt" | jq -r '.[]' | sort -u)
EOF
  jq -nc --arg key "$1" --arg kind "$MC_KIND" --arg story "$MC_STORY" --arg base "$BASE_BRANCH" \
    --arg prod "$PROD_BRANCH" --arg qa "$MC_QA" --argjson rounds "$MC_QA_ROUNDS" --arg qor "$MC_QA_ON_REFRESH" \
    --arg ju "$MC_JIRA_UNKNOWN" --argjson worktrees "$wt" --argjson wheads "$wth" --argjson leases "$leases" --arg here "$(cd "$ROOT" && pwd -P)" \
    --arg at "${MC_AT:--}" --arg lerr "$lerr" --arg lhold "$lhold" --arg lstart "$lstart" --argjson lexp "$lexp" \
    --slurpfile issues "$MC_DIR/jira.json" --slurpfile comments "$MC_DIR/comments.json" \
    --slurpfile repos "$MC_DIR/repos.jsonl" --slurpfile posted "$MC_DIR/posted.json" --slurpfile qarec "$MC_DIR/qarecord.json" '
    {key: $key, kind: $kind, story: (if $story == "" then null else $story end),
     config: {base: $base, production: $prod, qa: $qa, rounds: $rounds, qa_on_refresh: $qor}, qa_record: $qarec[0],
     jira: {ok: ($ju == ""), reason: $ju, issues: $issues[0]}, comments: $comments[0],
     repos: $repos, posted: $posted[0], worktrees: $worktrees, worktree_heads: $wheads, leases: $leases, here: $here, at: $at,
     landing_hold: {story: (if $lhold == "" then null else $lhold end),
                    since: (if $lstart == "" then null else ($lstart | tonumber) end), expired: $lexp},
     local: {ok: ($lerr == ""), reason: $lerr}}' > "$MC_DIR/facts.json"
}
