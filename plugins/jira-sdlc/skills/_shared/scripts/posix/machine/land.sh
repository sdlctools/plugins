# machine/land.sh — the lander (stories-spec.md §10, §13, invariants 2 and 4; JSW-88): sourced by repos.sh.
#
#   land <KEY> --role <role>
#       With member repos, once every member PR of KEY's set has merged (`next`: state=landing), move the
#       workspace's pointers to those PRs' merge commits, in plumbing: a scratch index over the root branch's tip,
#       `git commit-tree`, no worktree and no checkout. The commit goes onto the root's issue branch, the head of the
#       workspace's landing PR (opened when there is none), pushed with a lease on the tip it read, and `jsw/land`
#       is posted on it. That PR then merges last, by the same merge decision as the member PRs (the app's landing
#       queue, or the user): a lander commit needs no review of its own (invariant 4), `land --check` proves it.
#         - The root branch behind its base, with a pointer both sides moved (GitHub would call the PR a conflict,
#           though git fast-forwards it): the commit merges the base in, each pointer the commit that contains both.
#         - The root's PR merged already (before its members): refused, never onto the base (no PR, no checks).
#         - The push refused (the branch moved meanwhile): everything is read again and landed again, up to three
#           times (two landings moving one pointer: the second re-lands).
#       Landings run one at a time per project (refs/jsw/lock/landing, machine/lock.sh). A single repo has nothing
#       to land: its PR's merge is the landing.
#       Prints result= (landed, nothing, refused, unknown), key=, branch=, commit=, members=, pr=, record= (landed), reason=;
#       exit 0 landed or nothing to do, 1 refused, 4 an unknown read (nothing written), or a write of the lander's that got
#       no answer (JSW-179: run it again, it reads first): contracts/repos-land.txt.
#
#   land --check --commit <sha>
#       Is <sha> (in the root) a lander commit, by the rule? Its subject is `<KEY>: land <members>`; it has one parent,
#       and changes nothing but member pointers, or two (the root branch, then its base) and differs from their
#       merge (git merge-tree) only in member pointers; each pointer it moves (against its first parent) moves
#       forward, to the merge commit of a merged PR of KEY in that member (the PR the commit names, read by number:
#       JSW-102), or (two parents) to the base's own pointer. A chain of them is followed down its first parents to the
#       first commit that isn't one: `covers=`, the commit a review must cover (`base` when that commit is already on
#       the root's base: nothing of the root's own to review). Exit 0 a lander commit, 1 not one (check=not-lander:
#       why, only on a complete read), 4 unknown (a read that failed or came back partial, a fetch that failed, or one
#       GitHub hasn't filled yet: read again).

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # github, fetch_again

LAND_ROUNDS=3
# A lander's push with no answer (JSW-179): the commit may be on the branch all the same. LAND_TRIED: those of this call not
# found there yet, `<commit>:<branch>` each; LAND_PUSHED: the last one known to be there, which is this call's by name;
# LAND_LOST: how many of the lander's writes got no answer (LAND_ROUNDS of them end the call as unknown, never refused).
LAND_TRIED="" LAND_PUSHED="" LAND_LOST=0
# land_found — one of LAND_TRIED is on its branch after all, as the read just made has it: 0, in LAND_PUSHED, recorded.
land_found() {
  local t
  for t in $LAND_TRIED; do
    git -C "$ROOT" merge-base --is-ancestor "${t%%:*}" "refs/remotes/origin/${t#*:}" 2>/dev/null || continue
    LAND_PUSHED=${t%%:*}; LAND_TRIED=""; land_post "$LAND_PUSHED"; return 0
  done
  return 1
}
# land_post <commit> — jsw/land on the lander's commit (L_RECORD, kept in the ledger). Not posted: said, and never a
# refusal: the rule proves the commit (land --check), the record is its readable trace.
land_post() {
  local out slug
  slug=$(jq -r '.repos[] | select(.role == "root") | .slug' "$MC_DIR/facts.json")
  L_RECORD="v1 landed · $L_KEY · $L_MEMBERS"
  if out=$(github "$slug" bash "$GH_SH" api -X POST "repos/$slug/statuses/$1" -f state=success -f context=jsw/land \
             -f description="$L_RECORD" 2>"$ERRF"); then
    mlock_posted "$1 jsw/land $(printf '%s' "$out" | jq -r '.id // "-"') $(printf '%s' "$out" | jq -r '.created_at // ""')"
  else
    printf 'repos: landed %s, but its jsw/land status was not posted: %s (the commit is still a lander commit by the rule: land --check)\n' "${1:0:12}" "$(mc_err)" >&2
    L_RECORD=""
  fi
}

# --- the rule's local half: a commit's shape --------------------------------------------------------------------

# land_ptr <commit> <path> — the member pointer <commit> records at <path> (empty when none); 1 when git can't read it.
land_ptr() { local out; out=$(git -C "$ROOT" ls-tree "$1" -- "$2" 2>"$ERRF") || return 1; printf '%s\n' "$out" | awk '$1 == "160000" { print $3 }'; }

# land_missing <member> <a> <b> — how many of the two commits the member's checkout lacks (0, 1 or 2); 1 when git fails.
land_missing() {
  local out
  out=$(printf '%s\n%s\n' "$2" "$3" | git -C "$ROOT/$1" cat-file --batch-check='%(objecttype)' 2>"$ERRF") || return 1
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ] || { echo "git cat-file answered for $(printf '%s\n' "$out" | wc -l | tr -d ' ') of 2 commits" > "$ERRF"; return 1; }
  printf '%s\n' "$out" | awk '$1 != "commit" { n++ } END { print n + 0 }'
}

# land_shape_contains <member> <a> <b> — does <b> contain <a>, in the member's checkout? 0 yes, proven (git says <a> is
# an ancestor); 1 no: git says it isn't (exit 1, both commits here: a complete answer), or a commit is still missing
# after a fetch that worked (its origin hasn't it: never shown to contain, JSW-102 review 474); 2 unknown (LS_ERR): the
# fetch that would bring a missing commit failed, or a git read failed (JSW-104). Only a proof is "yes", and only
# git's own "no" (or a commit its origin hasn't) is "no".
land_shape_contains() {
  local rc miss
  miss=$(land_missing "$1" "$2" "$3") || { LS_ERR="$1: git can't tell whether ${2:0:12} and ${3:0:12} are here: $(mc_err)"; return 2; }
  if [ "$miss" != 0 ]; then
    github "$ROOT/$1" fetch_again git -C "$ROOT/$1" fetch -q origin 2>/dev/null \
      || { LS_ERR="$1: a commit isn't here and its fetch failed, so whether ${3:0:12} contains ${2:0:12} can't be read"; return 2; }
    miss=$(land_missing "$1" "$2" "$3") || { LS_ERR="$1: git can't tell whether ${2:0:12} and ${3:0:12} are here: $(mc_err)"; return 2; }
    [ "$miss" = 0 ] || return 1
  fi
  git -C "$ROOT/$1" merge-base --is-ancestor "$2" "$3" 2>"$ERRF"; rc=$?
  case "$rc" in 0) return 0 ;; 1) return 1 ;; esac
  LS_ERR="$1: git merge-base can't tell whether ${3:0:12} contains ${2:0:12}: $(mc_err)"; return 2
}

# land_repos — "repo\trole\tslug\tbase\tproduction" for the root, then each member (production `-` when its document
# names none: only a hotfix's landing reads it): what land --check reads of the project's repos,
# every read checked (JSW-104), never s_list's rows, whose columns land --check doesn't need and whose reads are best
# effort. 1 with LS_ERR when one fails, or when a member isn't checked out here (its commits can't be read).
land_repos() {
  local url slug p name base prod top sm
  url=$(git -C "$ROOT" config --get remote.origin.url 2>"$ERRF") || { LS_ERR="the root's origin URL can't be read: $(mc_err)"; return 1; }
  slug=$(gh_slug "$url" 2>/dev/null) || { LS_ERR="the root's origin ($url) names no GitHub repo"; return 1; }
  [ -n "$BASE_BRANCH" ] || { LS_ERR="the root's base can't be read: $BASE_ERR"; return 1; }
  printf '.\troot\t%s\t%s\t%s\n' "$slug" "$BASE_BRANCH" "${PROD_BRANCH:--}"
  [ -n "$MEMBERS_CFG" ] || return 0
  sm=$(git config -f "$ROOT/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>"$ERRF") \
    || { LS_ERR=".gitmodules can't be read: $(mc_err)"; return 1; }
  members_check; [ -z "$ERR" ] || { LS_ERR="the project's members can't be read: $ERR"; return 1; }
  for p in $MEMBERS; do
    name=$(printf '%s\n' "$sm" | sed -E 's/^submodule\.(.*)\.path (.*)$/\1\t\2/' | awk -F'\t' -v p="$p" '$2 == p { print $1; exit }')
    top=$(git -C "$ROOT/$p" rev-parse --show-toplevel 2>"$ERRF") || { LS_ERR="$p: git can't read its checkout: $(mc_err)"; return 1; }
    [ "$top" = "$ROOT/$p" ] || { LS_ERR="$p isn't checked out here, so its commits can't be read"; return 1; }
    url=$(git -C "$ROOT/$p" config --get remote.origin.url 2>"$ERRF") || { LS_ERR="$p's origin URL can't be read: $(mc_err)"; return 1; }
    slug=$(gh_slug "$url" 2>/dev/null) || { LS_ERR="$p's origin ($url) names no GitHub repo"; return 1; }
    base=$(member_base "$p"); [ "$base" != error ] || { jst_branches "$ROOT/$p"; LS_ERR="$p's base can't be read: $JST_BR_ERR"; return 1; }
    prod=$(member_prod "$p"); [ "$prod" != error ] || prod=-
    printf '%s\tmember\t%s\t%s\t%s\n' "$p" "$slug" "$base" "$prod"
  done
}

# land_shape <commit> <base> — is <commit> shaped like a lander commit? 0 yes: LS_KEY, LS_PARENTS, and LS_MOVES
# ("<member>\t<sha>\t<via>" per pointer moved against its first parent; via is `base` when it takes the second
# parent's pointer, else `pr`). 1 no: LS_ERR says why. 2 unknown (LS_ERR): a member commit it needs isn't here and
# the fetch failed, or a git read failed. Every read's exit status is checked: a git that fails (a broken
# diff.orderFile, a bogus diff.algorithm…) prints nothing, which must never read as "nothing moved" (JSW-104).
# Local git only (the members' objects included, fetched when missing).
# A second parent is only ever the root's base merged in (the re-land): it must be on origin/<base>, so all it brings
# is code that already landed, and merging it may conflict on member pointers only (JSW-88 review, finding 1).
# <base> `-`: one parent only (a lander commit straight on a story's branch).
# The members: LS_MEMBERS (" <member> … ", land --check's land_repos), else s_list's, its exit checked: a list a failed
# read emptied would run the pointer checks over no member (JSW-104). LS_P1: its first parent.
LS_KEY="" LS_PARENTS=0 LS_MOVES="" LS_ERR="" LS_P1="" LS_MEMBERS=""
land_shape() {
  local c="$1" base="${2:--}" subj ref p1 p2 line meta path a b via members out rc diff
  LS_KEY="" LS_PARENTS=0 LS_MOVES="" LS_ERR="" LS_P1=""
  if [ -n "$LS_MEMBERS" ]; then members=$LS_MEMBERS
  else
    out=$(s_list 2>"$ERRF") || { LS_ERR="the project's repos can't be read: $(printf '%s\n' "$out" | sed -n 's/^error=//p' | head -1)"; return 2; }
    members=" $(printf '%s\n' "$out" | awk -F'\t' 'NR > 1 && $2 == "member" { printf "%s ", $1 }')"
  fi
  subj=$(git -C "$ROOT" log -1 --format=%s "$c" 2>"$ERRF") || { LS_ERR="git log can't read ${c:0:12}: $(mc_err)"; return 2; }
  LS_KEY=$(printf '%s\n' "$subj" | sed -nE 's/^([A-Za-z][A-Za-z0-9]*-[0-9]+): land( .*)?$/\1/p')
  [ -n "$LS_KEY" ] || { LS_ERR="its subject isn't '<KEY>: land <members>'"; return 1; }
  out=$(git -C "$ROOT" rev-list --parents -n 1 "$c" 2>"$ERRF") || { LS_ERR="git rev-list can't read its parents: $(mc_err)"; return 2; }
  LS_PARENTS=$(( $(printf '%s\n' "$out" | wc -w) - 1 ))
  p1=$(printf '%s\n' "$out" | awk '{ print $2 }'); p2=$(printf '%s\n' "$out" | awk '{ print $3 }'); LS_P1=$p1
  case "$LS_PARENTS" in
    1) ref=$p1 ;;
    2) [ "$base" != - ] || { LS_ERR="it has two parents, and a lander commit here has one"; return 1; }
       git -C "$ROOT" merge-base --is-ancestor "$p2" "refs/remotes/origin/$base" 2>"$ERRF"; rc=$?
       case "$rc" in
         0) ;;
         1) LS_ERR="its second parent ${p2:0:12} isn't on origin/$base: only the base is ever merged in"; return 1 ;;
         *) LS_ERR="git merge-base can't tell whether its second parent is on origin/$base: $(mc_err)"; return 2 ;;
       esac
       out=$(git -C "$ROOT" merge-tree --write-tree --name-only --no-messages "$p1" "$p2" 2>"$ERRF"); rc=$?
       if [ "$rc" -gt 1 ]; then   # a failure, unless its parents share no history (then git can't merge them: a no)
         LS_ERR="git merge-tree failed on its two parents: $(mc_err)"
         git -C "$ROOT" merge-base "$p1" "$p2" >/dev/null 2>&1; [ $? -eq 1 ] || return 2
         LS_ERR="its two parents share no history: git merge-tree can't merge them"; return 1
       fi
       ref=$(printf '%s\n' "$out" | head -1)
       [ -n "$ref" ] || { LS_ERR="git merge-tree gave no tree for its two parents"; return 2; }
       for path in $(printf '%s\n' "$out" | tail -n +2); do
         case "$members" in *" $path "*) ;; *) LS_ERR="merging its parents conflicts in $path, which isn't a member pointer"; return 1 ;; esac
       done ;;
    *) LS_ERR="it has $LS_PARENTS parents"; return 1 ;;
  esac
  # Nothing but member pointers differs from what it is built on (its parent, or its parents' merge).
  # Both diffs pass --ignore-submodules=none: git diff honours submodule.<name>.ignore and diff.ignoreSubmodules, and
  # with `all` drops a pointer's move from its output, which would pass an unchecked move as a lander's (JSW-104).
  diff=$(git -C "$ROOT" diff --raw --no-abbrev --no-renames --ignore-submodules=none "$ref" "$c" 2>"$ERRF") \
    || { LS_ERR="git diff can't compare it with what it is built on: $(mc_err)"; return 2; }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    meta=${line%%	*}; path=${line#*	}
    case "$meta" in
      ":160000 160000 "*) case "$members" in *" $path "*) continue ;; esac ;;
    esac
    LS_ERR="it changes $path, which isn't a member pointer"; return 1
  done <<EOF
$diff
EOF
  # The pointers it moves against its first parent: each forward (the new commit contains the old one).
  diff=$(git -C "$ROOT" diff --raw --no-abbrev --no-renames --ignore-submodules=none "$p1" "$c" 2>"$ERRF") \
    || { LS_ERR="git diff can't compare it with its first parent: $(mc_err)"; return 2; }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    meta=${line%%	*}; path=${line#*	}
    case "$members" in *" $path "*) ;; *) continue ;; esac
    a=$(printf '%s' "$meta" | awk '{ print $3 }'); b=$(printf '%s' "$meta" | awk '{ print $4 }')
    case "$meta" in ":160000 160000 "*) ;; *) LS_ERR="it adds or removes the member $path"; return 1 ;; esac
    land_shape_contains "$path" "$a" "$b"
    case $? in
      0) ;;
      2) return 2 ;;
      *) LS_ERR="it moves $path from ${a:0:12} to ${b:0:12}, which doesn't contain it"; return 1 ;;
    esac
    via=pr
    if [ "$LS_PARENTS" = 2 ]; then
      a=$(land_ptr "$p2" "$path") || { LS_ERR="git ls-tree can't read its second parent's $path: $(mc_err)"; return 2; }
      [ "$b" = "$a" ] && via=base
    fi
    LS_MOVES="${LS_MOVES}$path	$b	$via
"
  done <<EOF
$diff
EOF
  [ -n "$LS_MOVES" ] || [ "$LS_PARENTS" = 2 ] || { LS_ERR="it moves no member pointer"; return 1; }
  # Merging the base in, the lander keeps, per pointer, the commit that contains both sides: no pointer may stay
  # behind the base's (a hand merge keeping the branch's old pointer would roll another landing back: JSW-88 review).
  if [ "$LS_PARENTS" = 2 ]; then
    for path in $members; do
      { a=$(land_ptr "$p2" "$path") && b=$(land_ptr "$c" "$path"); } \
        || { LS_ERR="git ls-tree can't read $path's pointer: $(mc_err)"; return 2; }
      [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] || continue
      land_shape_contains "$path" "$a" "$b"
      case $? in
        0) ;;
        2) return 2 ;;
        *) LS_ERR="it leaves $path at ${b:0:12}, behind its second parent's ${a:0:12}: a lander commit never moves a pointer back"; return 1 ;;
      esac
    done
  fi
  return 0
}

# land_shape_json <commit> <base> — land_shape as JSON (collect's facts): {sha, key, moves: {member: sha}, base:
# [members], want: <base>} (want: what a moved pointer's PR must have merged into, decide's lander_moves_ok: the story's
# branch when <base> is one, else each member's own base), or nothing when it isn't one.
land_shape_json() {   # 0 a lander commit (its JSON), 1 not one, 2 can't tell (land_shape's unknown: JSW-89)
  local rc
  land_shape "$1" "$2"; rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  # raw input: a member's folder, a commit id and a word to a line.
  printf '%s' "$LS_MOVES" | jq -Rsc --arg c "$1" --arg k "$LS_KEY" --arg w "${2:--}" '
    split("\n") | map(select(length > 0) | split("\t"))
    | {sha: $c, key: $k, moves: (map({(.[0]): .[1]}) | add), base: [.[] | select(.[2] == "base") | .[0]], want: $w}'
}

# land_chain_json <commit> <base> — the lander commits from <commit> down its first parents, then the first one that
# isn't: {chain: [land_shape_json…], covers: <sha>}; nothing when <commit> itself isn't one.
land_chain_json() {   # 0 a chain (its JSON), 1 none, 2 can't tell: a failed read is never "no chain" (JSW-89)
  local c="$1" one chain="[]" n=0 rc
  while [ "$n" -lt 20 ]; do
    one=$(land_shape_json "$c" "$2"); rc=$?
    [ "$rc" -le 1 ] || return 2
    [ "$rc" -eq 0 ] || break
    chain=$(printf '%s' "$chain" | jq -c --argjson o "$one" '. + [$o]')
    n=$((n + 1))
    c=$(git -C "$ROOT" rev-parse -q --verify "$c^1" 2>/dev/null)
    case $? in 0) ;; 1) break ;; *) return 2 ;; esac
  done
  [ "$n" -gt 0 ] || return 1
  jq -nc --argjson ch "$chain" --arg cv "$c" '{chain: $ch, covers: $cv}'
}

# --- land --check: the rule, with GitHub's word on each merge commit ---------------------------------------------

# Which PR a pointer came from, and GitHub's word on it (JSW-102). The lander names each pointer's PR in its commit's
# body (`- <member>: <old> → <new> (<member>#<n>, merged)`; before JSW-88's review `- <member> → <new> (<slug>#<n>,
# merged)`), and that PR is read by number, which GitHub answers consistently the moment it merges. GitHub's
# commit-to-PR index (commits/<sha>/pulls) is filled asynchronously, [] for a minute or more after a merge (JSW-101's
# landing): it only finds the number of a commit that names none, and its empty answer is unknown, never "no PR".

# land_named_pr <commit> <member> <slug> <sha> — the number of the PR <commit>'s body names for <member> at <sha>.
# 1 when git can't read the body (ERRF): never "it names none" (JSW-104).
land_named_pr() {
  local body
  body=$(git -C "$ROOT" log -1 --format=%b "$1" 2>"$ERRF") || return 1
  printf '%s\n' "$body" | awk -v m="$2" -v s="$3" -v h="$(printf '%s' "$4" | cut -c1-12)" '
    index($0, "- " m ": ") != 1 && index($0, "- " m " → ") != 1 { next }
    { p = $0; if (!sub(".* → " h " [(]", "", p) || p !~ /^[^ ]+#[0-9]+, merged[)]$/) next
      ref = p; sub(/#.*/, "", ref); n = p; sub(/^[^#]*#/, "", n); sub(/,.*/, "", n)
      if (ref == m || ref == s) { print n; exit } }'
}

# land_pr_indexed <slug> <sha> — the number of a merged PR whose merge commit is <sha>, as GitHub's commit-to-PR index
# has it: empty when it has none (yet); 1 on a read that failed (ERRF).
land_pr_indexed() {
  local out
  out=$(github "$1" bash "$GH_SH" api "repos/$1/commits/$2/pulls" 2>"$ERRF") || return 1
  printf '%s' "$out" | jq -r --arg s "$2" '[.[] | select(.merge_commit_sha == $s and .merged_at != null)] | first // empty
    | .number | tostring' 2>/dev/null
}

# land_pr_read <slug> <n> — "head\tbase\tmerged\tmerge_commit_sha\thead_sha\tmerged_by" of PR <n> (merged: true or false; a
# merged PR's head stays the commit that merged; merged_by: the account, empty when GitHub names none); 1 on a read that
# failed or is incomplete (ERRF): no head or base, no merged_at at all, or merged with no merge commit (JSW-102 review
# 472: jq would default each missing field, and a partial answer read as a verdict).
land_pr_read() {
  local out
  out=$(github "$1" bash "$GH_SH" api "repos/$1/pulls/$2" 2>"$ERRF") || return 1
  out=$(printf '%s' "$out" | jq -r 'select((.head.ref // "") != "" and (.base.ref // "") != "" and has("merged_at")
      and (.merged_at == null or (.merge_commit_sha // "") != ""))
    | [.head.ref, .base.ref, (.merged_at != null | tostring), .merge_commit_sha // "", .head.sha // "", .merged_by.login // ""] | @tsv' 2>/dev/null)
  [ -n "$out" ] || { echo "answered no PR, or only part of one" > "$ERRF"; return 1; }
  printf '%s\n' "$out"
}

# land_record <slug> <sha> — the jsw/land status on <sha> as the validity rules read it (stories-spec.md §10,
# contracts/record-land.txt): landed (its version and shape known, success, the bot's), invalid (a look-alike), none;
# 1 on a read that failed. The rule proves the commit; the record is the readable trace of the lander's run.
land_record() {
  local st
  st=$(mc_commit_status "$1" "$2" jsw/land) || return 1   # with its creator: never the combined status (JSW-98)
  printf '%s' "$st" | jq -r '   # contract: record-land (contracts/record-land.txt): its shape, read here
    .viewer as $v | .status
    | if . == null then "none"
      elif .state == "success" and .creator == $v and $v != ""
           and ((.description // "") | test("^v1 landed · [A-Z][A-Z0-9]*-[0-9]+ · [^ ·]+( [^ ·]+)*$")) then "landed"
      else "invalid" end'
}

v_land_check() {
  local c cur key covers rc=0 line m sha via mslug pr n head base mbase mprod why="" checked=0 rec slug merged moid unk="" shape=0 anc repos
  [ -n "$OPT_COMMIT" ] || die_usage "land --check needs --commit <sha>: the commit to check"
  command -v jq >/dev/null 2>&1 || die_usage "jq is required: install it"
  # origin/<base> decides a second parent and covers=: as last fetched, it may predate what landed (JSW-102).
  github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin 2>"$ERRF" \
    || { printf 'check=unknown: the root'"'"'s fetch failed: %s\n' "$(mc_err)"; exit 4; }
  c=$(git -C "$ROOT" rev-parse -q --verify "$OPT_COMMIT^{commit}" 2>/dev/null) \
    || { printf 'check=unknown: %s is no commit here (fetched from origin)\n' "$OPT_COMMIT"; exit 4; }
  printf 'commit=%s\n' "$c"
  # The project's repos, read once, every read checked: the members the pointer checks run over, slugs and bases.
  # In this shell, not $(…): its reason (LS_ERR) is the unknown's why (contracts/repos-land.txt).
  land_repos > "$ERRF.repos" || { rm -f "$ERRF.repos"; printf 'check=unknown: %s: read again\n' "$LS_ERR"; exit 4; }
  repos=$(cat "$ERRF.repos"); rm -f "$ERRF.repos"
  LS_MEMBERS=" $(printf '%s\n' "$repos" | awk -F'\t' '$2 == "member" { printf "%s ", $1 }')"
  slug=$(printf '%s\n' "$repos" | awk -F'\t' '$2 == "root" { print $3 }')
  rec=$(land_record "$slug" "$c") || { printf 'check=unknown: %s: %s\n' "$slug" "$(awk 'NF { print; exit }' "$ERRF")"; exit 4; }
  printf 'record=%s\n' "$rec"
  cur=$c
  printf 'repo\tgitlink\tpr\tresult\n' > "$ERRF.rows"
  while :; do
    land_shape "$cur" "$ROOT_BASE"; shape=$?
    [ "$shape" -eq 0 ] || break
    key=$LS_KEY; checked=$((checked + 1))
    while IFS=$'\t' read -r m sha via; do
      [ -n "$m" ] || continue
      if [ "$via" = base ]; then printf '%s\t%s\t-\tok: the base'"'"'s pointer\n' "$m" "${sha:0:12}" >> "$ERRF.rows"; continue; fi
      mslug=$(printf '%s\n' "$repos" | awk -F'\t' -v r="$m" '$1 == r { print $3 }')
      mbase=$(printf '%s\n' "$repos" | awk -F'\t' -v r="$m" '$1 == r { print $4 }')
      mprod=$(printf '%s\n' "$repos" | awk -F'\t' -v r="$m" '$1 == r { print $5 }')
      # The PR: the one the commit names, else the one GitHub's index has (yet); then read by number. A read that
      # failed, or an index with nothing yet, is unknown (read again): only the PR's own record says no.
      if ! n=$(land_named_pr "$cur" "$m" "$mslug" "$sha"); then
        printf '%s\t%s\t-\tunknown: git log failed\n' "$m" "${sha:0:12}" >> "$ERRF.rows"
        unk=${unk:-"git log can't read ${cur:0:12}'s body ($(mc_err)): read again"}; continue
      fi
      if [ -z "$n" ] && ! n=$(land_pr_indexed "$mslug" "$sha"); then
        printf '%s\t%s\t-\tunknown: %s\n' "$m" "${sha:0:12}" "$(mc_err)" >> "$ERRF.rows"; unk=${unk:-"$mslug: $(mc_err)"}; continue
      fi
      if [ -z "$n" ]; then
        printf '%s\t%s\t-\tunknown: the commit names no PR, and GitHub'"'"'s commit-to-PR index has none yet\n' "$m" "${sha:0:12}" >> "$ERRF.rows"
        unk=${unk:-"$m ${sha:0:12}: the commit names no PR for it, and GitHub's commit-to-PR index has none yet (it fills after a merge): read again"}
        continue
      fi
      if ! pr=$(land_pr_read "$mslug" "$n"); then
        printf '%s\t%s\t%s#%s\tunknown: %s\n' "$m" "${sha:0:12}" "$m" "$n" "$(mc_err)" >> "$ERRF.rows"; unk=${unk:-"$mslug#$n: $(mc_err)"}; continue
      fi
      head=$(printf '%s' "$pr" | cut -f1); base=$(printf '%s' "$pr" | cut -f2)
      merged=$(printf '%s' "$pr" | cut -f3); moid=$(printf '%s' "$pr" | cut -f4)
      if [ "$merged" != true ]; then
        printf '%s\t%s\t%s#%s\tnot merged\n' "$m" "${sha:0:12}" "$m" "$n" >> "$ERRF.rows"; why=${why:-"$m#$n isn't merged"}; rc=1
      elif [ "$moid" != "$sha" ]; then
        printf '%s\t%s\t%s#%s\tmerged as %s, not this commit\n' "$m" "${sha:0:12}" "$m" "$n" "${moid:0:12}" >> "$ERRF.rows"
        why=${why:-"$m ${sha:0:12} is no PR's merge commit: $m#$n merged as ${moid:0:12}"}; rc=1
      elif [ "$(mc_branch_key "$head")" != "$key" ]; then
        printf '%s\t%s\t%s#%s\tmerged from %s, not a branch of %s\n' "$m" "${sha:0:12}" "$m" "$n" "$head" "$key" >> "$ERRF.rows"; why=${why:-"$m#$n isn't $key's"}; rc=1
      # Invariant 3: a pointer names a commit on its member's base: the PR merged into it (the member's own base, or
      # the set's when that is a story's branch), and its merge commit is still there.
      # A story's feature lands into the story's branch: its member PRs merged there, never into the member's own base.
      elif is_issue_branch "$ROOT_BASE" && [ "$base" != "$ROOT_BASE" ]; then
        printf '%s\t%s\t%s#%s\tmerged into %s, not the story'"'"'s branch %s\n' "$m" "${sha:0:12}" "$m" "$n" "$base" "$ROOT_BASE" >> "$ERRF.rows"
        why=${why:-"$m#$n merged into $base, not the story's branch $ROOT_BASE"}; rc=1
      # A hotfix's landing (--base the root's production, JSW-149): its member PRs merged into each member's production.
      elif [ -n "$PROD_BRANCH" ] && [ "$ROOT_BASE" = "$PROD_BRANCH" ] && [ "$base" != "$mprod" ]; then
        printf '%s\t%s\t%s#%s\tmerged into %s, not %s'"'"'s production (%s)\n' "$m" "${sha:0:12}" "$m" "$n" "$base" "$m" "$mprod" >> "$ERRF.rows"
        why=${why:-"$m#$n merged into $base, not $m's production $mprod (a landing into $PROD_BRANCH)"}; rc=1
      elif ! is_issue_branch "$ROOT_BASE" && [ "$ROOT_BASE" != "$PROD_BRANCH" ] && [ "$base" != "$mbase" ] && [ "$base" != "$ROOT_BASE" ]; then
        printf '%s\t%s\t%s#%s\tmerged into %s, not %s'"'"'s base (%s)\n' "$m" "${sha:0:12}" "$m" "$n" "$base" "$m" "$mbase" >> "$ERRF.rows"
        why=${why:-"$m#$n merged into $base, not $m's base"}; rc=1
      elif ! github "$ROOT/$m" fetch_again git -C "$ROOT/$m" fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF"; then
        # Its origin/<base> as last fetched may predate the merge: whether the pointer is on it can't be read.
        printf '%s\t%s\t%s#%s\tunknown: the fetch of %s failed\n' "$m" "${sha:0:12}" "$m" "$n" "$base" >> "$ERRF.rows"
        unk=${unk:-"$m: the fetch of origin/$base failed ($(mc_err)): read again"}
      else
        git -C "$ROOT/$m" merge-base --is-ancestor "$sha" "refs/remotes/origin/$base" 2>"$ERRF"; anc=$?
        if [ "$anc" -eq 1 ]; then
          printf '%s\t%s\t%s#%s\tnot on %s'"'"'s origin/%s\n' "$m" "${sha:0:12}" "$m" "$n" "$m" "$base" >> "$ERRF.rows"
          why=${why:-"$m ${sha:0:12} isn't on its origin/$base"}; rc=1
        elif [ "$anc" -ne 0 ]; then   # git failed: whether it is there can't be read (JSW-104)
          printf '%s\t%s\t%s#%s\tunknown: git merge-base failed\n' "$m" "${sha:0:12}" "$m" "$n" >> "$ERRF.rows"
          unk=${unk:-"$m: git merge-base can't tell whether ${sha:0:12} is on its origin/$base ($(mc_err)): read again"}
        else
          printf '%s\t%s\t%s#%s\tok: %s merged into %s\n' "$m" "${sha:0:12}" "$m" "$n" "$head" "$base" >> "$ERRF.rows"
        fi
      fi
    done <<EOF
$LS_MOVES
EOF
    [ "$rc" -eq 0 ] && [ -z "$unk" ] || break
    cur=$LS_P1   # a lander commit has one (land_shape read its parents)
  done
  # A shape that couldn't be read (a fetch failed), the commit itself or the one a chain would cover: unknown.
  if [ "$shape" -eq 2 ] && [ "$rc" -eq 0 ]; then
    printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
    printf 'check=unknown: %s: read again\n' "$LS_ERR"; exit 4
  fi
  if [ "$checked" -eq 0 ]; then
    printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
    printf 'check=not-lander: %s\n' "$LS_ERR"; exit 1
  fi
  # A complete read that says no wins over another pointer's unknown: the commit is no lander commit either way.
  if [ "$rc" -ne 0 ]; then
    printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
    printf 'check=not-lander: %s\n' "$why"; exit 1
  fi
  if [ -n "$unk" ]; then
    printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
    printf 'check=unknown: %s\n' "$unk"; exit 4
  fi
  covers=$cur
  # origin/<base> absent (git's 1): covers=<sha>. Any other failure is unknown, never "absent" (JSW-104).
  anc=1; [ -z "$ROOT_BASE" ] || { git -C "$ROOT" rev-parse -q --verify "refs/remotes/origin/$ROOT_BASE" >/dev/null 2>"$ERRF"; anc=$?; }
  if [ "$anc" -gt 1 ]; then
    printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
    printf 'check=unknown: git rev-parse can'"'"'t tell whether origin/%s is there (%s): read again\n' "$ROOT_BASE" "$(mc_err)"; exit 4
  fi
  if [ "$anc" = 0 ]; then
    git -C "$ROOT" merge-base --is-ancestor "$cur" "refs/remotes/origin/$ROOT_BASE" 2>"$ERRF"; anc=$?
    case "$anc" in
      0) covers=base ;;
      1) ;;
      *) printf 'covers=-\n'; cat "$ERRF.rows"; rm -f "$ERRF.rows"
         printf 'check=unknown: git merge-base can'"'"'t tell whether %s is on origin/%s (%s): read again\n' "${cur:0:12}" "$ROOT_BASE" "$(mc_err)"; exit 4 ;;
    esac
  fi
  printf 'covers=%s\n' "$covers"; cat "$ERRF.rows"; rm -f "$ERRF.rows"
  printf 'check=lander: %s lander commit(s) of %s\n' "$checked" "$key"
  exit 0
}

# --- the lander ------------------------------------------------------------------------------------------------

L_KEY="" L_BRANCH="-" L_COMMIT="-" L_MEMBERS="-" L_PR="-" L_RECORD="" L_REASON="" L_LAST="" L_PRE="" L_HOLD="" RF_QA_KEEP=""

# land_contains <member> <a> <b> — 0 when <b> contains <a>; 1 when it doesn't (git's own no, or a commit still missing
# after a fetch that worked); 2 when git can't tell (LS_ERR): a read or the fetch failed, never "no" (JSW-105). The
# lander's proof, land_shape_contains, equal commits aside.
land_contains() { [ "$2" = "$3" ] && return 0; land_shape_contains "$1" "$2" "$3"; }

# land_build <key> <parent> <base-tip> <moves: "member\tsha\tpr" lines> — the lander commit in LAND_C (empty when
# nothing moves). One parent; or, when <parent> lacks <base-tip> and merging the base in would be a pointer conflict
# on GitHub, two (<parent>, <base-tip>), each pointer the commit containing both sides. Nothing is pushed here: the
# scratch index and the objects are all it writes. Every git call's exit status is checked (JSW-105): a failed write
# (read-tree, update-index, write-tree, commit-tree, merge-tree) is 1 with L_REASON (refused); a failed read (ls-tree,
# merge-base, the containment proof) 4 with L_REASON (unknown: read again); a decision (no pointer, neither contains
# the other, a conflict beyond the pointers) 1. Either way no lander commit, no push, no jsw/land.
LAND_C="" LAND_TWO=""
land_build() {
  local key="$1" parent="$2" bt="$3" moves="$4" idx tree m sha pr cur names="" body="" res a b keep two="" c1 rc p0
  LAND_C="" LAND_TWO=""
  idx="$MC_DIR/land.index"; rm -f "$idx"
  GIT_INDEX_FILE="$idx" git -C "$ROOT" read-tree "$parent" 2>"$ERRF" || { L_REASON="git read-tree failed: $(mc_err)"; return 1; }
  while IFS=$'\t' read -r m sha pr; do
    [ -n "$m" ] || continue
    cur=$(land_ptr "$parent" "$m") || { L_REASON="git ls-tree can't read $m's pointer on ${parent:0:12}: $(mc_err)"; return 4; }
    [ -n "$cur" ] || { L_REASON="$m: $parent records no pointer for it"; return 1; }
    land_contains "$m" "$sha" "$cur"; rc=$?
    case "$rc" in 0) continue ;; 1) ;; *) L_REASON=$LS_ERR; return 4 ;; esac   # already there (or past it)
    land_contains "$m" "$cur" "$sha"; rc=$?
    case "$rc" in
      0) ;;
      1) L_REASON="$m: neither ${cur:0:12} nor ${sha:0:12} contains the other: land it by hand"; return 1 ;;
      *) L_REASON=$LS_ERR; return 4 ;;
    esac
    GIT_INDEX_FILE="$idx" git -C "$ROOT" update-index --cacheinfo "160000,$sha,$m" 2>"$ERRF" \
      || { L_REASON="git update-index failed on $m: $(mc_err)"; return 1; }
    names="$names $m"; body="$body
- $m: ${cur:0:12} → ${sha:0:12} ($pr, merged)"
  done <<EOF
$moves
EOF
  tree=$(GIT_INDEX_FILE="$idx" git -C "$ROOT" write-tree 2>"$ERRF") && [ -n "$tree" ] \
    || { L_REASON="git write-tree failed: $(mc_err)"; return 1; }
  # Behind its base? Merging the base in must then stay clean on GitHub: a pointer both sides moved (another
  # landing moved it too, P16) is merged here, each pointer the commit that contains both. This is also the re-land
  # of a landing PR whose pointers another landing moved past: nothing of ours to move, the base's to take.
  rc=0; [ "$parent" = "$bt" ] || { git -C "$ROOT" merge-base --is-ancestor "$bt" "$parent" 2>"$ERRF"; rc=$?; }
  case "$rc" in
    0) ;;
    1)
      c1=$(git -C "$ROOT" commit-tree "$tree" -p "$parent" -m "$key: land" 2>"$ERRF") && [ -n "$c1" ] \
        || { L_REASON="git commit-tree failed: $(mc_err)"; return 1; }
      res=$(classify "$ROOT" "$c1" "$bt" base)
      case "${res%%	*}" in
        gitlink)
          tree=$(git -C "$ROOT" merge-tree --write-tree --no-messages "$c1" "$bt" 2>"$ERRF"); rc=$?   # 1: the pointers conflict
          [ "$rc" -le 1 ] || { L_REASON="merging the base in: git merge-tree failed: $(mc_err)"; return 1; }
          tree=$(printf '%s\n' "$tree" | head -1)
          [ -n "$tree" ] || { L_REASON="merging the base in: git merge-tree gave no tree"; return 1; }
          rm -f "$idx"
          GIT_INDEX_FILE="$idx" git -C "$ROOT" read-tree "$tree" 2>"$ERRF" \
            || { L_REASON="git read-tree failed on the merged tree: $(mc_err)"; return 1; }
          for m in $(printf '%s' "$res" | cut -f2); do
            { a=$(land_ptr "$c1" "$m") && b=$(land_ptr "$bt" "$m") && p0=$(land_ptr "$parent" "$m"); } \
              || { L_REASON="git ls-tree can't read $m's pointer: $(mc_err)"; return 4; }
            land_contains "$m" "$b" "$a"; rc=$?
            case "$rc" in
              0) keep=$a ;;
              1) land_contains "$m" "$a" "$b"; rc=$?
                 case "$rc" in
                   0) keep=$b ;;
                   1) L_REASON="$m: neither pointer contains the other after all: merge the base in by hand"; return 1 ;;
                   *) L_REASON=$LS_ERR; return 4 ;;
                 esac ;;
              *) L_REASON=$LS_ERR; return 4 ;;
            esac
            GIT_INDEX_FILE="$idx" git -C "$ROOT" update-index --cacheinfo "160000,$keep,$m" 2>"$ERRF" \
              || { L_REASON="git update-index failed on $m: $(mc_err)"; return 1; }
            if [ "$keep" = "$b" ] && [ "$b" != "$p0" ]; then
              case " $names " in *" $m "*) ;; *) names="$names $m" ;; esac
              body="$body
- $m: ${a:0:12} → ${b:0:12} (the base's, which contains it)"
            fi
          done
          tree=$(GIT_INDEX_FILE="$idx" git -C "$ROOT" write-tree 2>"$ERRF") && [ -n "$tree" ] \
            || { L_REASON="git write-tree failed: $(mc_err)"; return 1; }
          two=1 ;;
        conflict) L_REASON="the root's branch conflicts with its base beyond the member pointers ($(printf '%s' "$res" | cut -f2)): resolve it first"; return 1 ;;
        error)    L_REASON="can't tell whether the root's branch merges with its base: $(printf '%s' "$res" | cut -f2)"; return 4 ;;
      esac ;;
    *) L_REASON="git merge-base can't tell whether ${parent:0:12} contains the base's ${bt:0:12}: $(mc_err)"; return 4 ;;
  esac
  [ -n "$names" ] || [ -n "$two" ] || { rm -f "$idx"; return 0; }
  body="Lands $key: each member pointer moves to the commit its PR merged as.$body

A lander commit (repos.sh land): \`repos.sh land --check --commit <sha>\` proves it; it needs no review of its own."
  if [ -n "$two" ]; then
    LAND_C=$(git -C "$ROOT" commit-tree "$tree" -p "$parent" -p "$bt" -m "$key: land$names" -m "$body

The base is merged in: each pointer both sides moved keeps the commit that contains both." 2>"$ERRF") && [ -n "$LAND_C" ] \
      || { LAND_C=""; L_REASON="git commit-tree failed: $(mc_err)"; return 1; }
  else
    LAND_C=$(git -C "$ROOT" commit-tree "$tree" -p "$parent" -m "$key: land$names" -m "$body" 2>"$ERRF") && [ -n "$LAND_C" ] \
      || { LAND_C=""; L_REASON="git commit-tree failed: $(mc_err)"; return 1; }
  fi
  rm -f "$idx"
  L_MEMBERS=${names# }; [ -n "$L_MEMBERS" ] || L_MEMBERS="-"; LAND_TWO=$two
}

# land_act <KEY> <unit> — land <unit> (decide's answer for KEY: its state, moves, land_base). 0 landed (L_*), 10
# nothing to do (L_REASON), 75 the push was refused, or a write of its got no answer (read again), 1 refused (L_REASON), 4 a
# git read that failed (L_REASON: unknown, nothing written, JSW-105) or a write unanswered LAND_ROUNDS times (JSW-179).
land_act() {
  local key="$1" u="$2" state moves bb bt target tt rootpr rootopen rootmerged slug title jurl url body out rc now
  L_KEY=$key L_BRANCH="-" L_COMMIT="-" L_MEMBERS="-" L_PR="-" L_RECORD="" L_REASON=""
  state=$(printf '%s' "$u" | jq -r .state)
  if [ "$state" != landing ]; then
    L_REASON="$key is $state, not landing: $(printf '%s' "$u" | jq -r .reason)"; return 10
  fi
  bb=$(printf '%s' "$u" | jq -r '.land_base // ""')
  moves=$(printf '%s' "$u" | jq -r '.moves[] | [.repo, .sha, .pr] | @tsv')
  [ -n "$bb" ] || { L_REASON="$key: landing, but no merged member PR to land"; return 1; }
  slug=$(jq -r '.repos[] | select(.role == "root") | .slug' "$MC_DIR/facts.json")
  # The root's PR of the set: open (the commit goes onto its branch), merged (refused), or none (the branch,
  # its PR opened after the push).
  rootopen=$(jq -r --arg k "$key" '[.repos[] | select(.role == "root") | .prs[] | select(.key == $k and .state == "OPEN" and (.cross | not))] | first // empty | [(.number | tostring), .head] | @tsv' "$MC_DIR/facts.json")
  rootmerged=$(jq -r --arg k "$key" '[.repos[] | select(.role == "root") | .prs[] | select(.key == $k and .state == "MERGED" and (.cross | not))] | length' "$MC_DIR/facts.json")
  if [ -n "$rootopen" ]; then target=${rootopen#*	}
  elif [ "$rootmerged" != 0 ]; then   # never straight onto the base: only a landing PR's checks let pointers in
    L_REASON="$key: its root PR merged before the pointers landed, and nothing reaches $bb without a landing PR"; return 1
  else target=$(jq -r --arg k "$key" '[.repos[] | select(.role == "member") | .prs[] | select(.key == $k and .state == "MERGED") | .head] | first // ""' "$MC_DIR/facts.json")
  fi
  [ -n "$target" ] || { L_REASON="$key: no branch to land on"; return 1; }
  L_BRANCH=$target
  # mc_tip: 1 origin hasn't the branch; 2 git failed, never "absent" (JSW-105: the base's tip would stand for the target's)
  bt=$(mc_tip "$ROOT" "$bb"); rc=$?
  case "$rc" in 0) ;; 1) L_REASON="origin has no $bb"; return 1 ;; *) L_REASON="git rev-parse can't read origin/$bb"; return 4 ;; esac
  tt=$(mc_tip "$ROOT" "$target"); rc=$?
  case "$rc" in 0|1) ;; *) L_REASON="git rev-parse can't read origin/$target"; return 4 ;; esac
  land_build "$key" "${tt:-$bt}" "$bt" "$moves" || return $?
  if [ -n "$LAND_C" ]; then
    # Every pointer it records is on its member's origin (decide checked each merge commit's reach), so the
    # submodule check has nothing to add; the lease makes the push refuse a branch that moved since the read.
    github "$ROOT" git -C "$ROOT" -c push.recurseSubmodules=no push -q --force-with-lease="refs/heads/$target:${tt}" \
           origin "$LAND_C:refs/heads/$target" 2>"$ERRF"; rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then L_REASON="the push to $target was refused ($(mc_err)): read again"; return 75; fi
    if [ "$rc" -eq 124 ]; then   # the answer is what was lost, maybe not the push: origin's own branch says
      L_REASON="the lander's push to $target: $(mc_err)"
      now=$(github "$ROOT" git -C "$ROOT" ls-remote origin "refs/heads/$target" 2>/dev/null | awk '{ print $1; exit }')
      if [ "$now" != "$LAND_C" ]; then
        LAND_TRIED="${LAND_TRIED:+$LAND_TRIED }$LAND_C:$target"; LAND_LOST=$((LAND_LOST + 1))
        [ "$LAND_LOST" -lt "$LAND_ROUNDS" ] || return 4
        return 75
      fi
    fi
    LAND_PUSHED=$LAND_C LAND_TRIED=""
    # The push landed it: a tracking ref left behind is only a stale read, which the next fetch corrects (said, never a refusal)
    git -C "$ROOT" update-ref "refs/remotes/origin/$target" "$LAND_C" 2>"$ERRF" \
      || printf 'repos: landed %s, but git update-ref of origin/%s failed: %s (the next fetch reads it)\n' "${LAND_C:0:12}" "$target" "$(mc_err)" >&2
    L_COMMIT=$LAND_C
    land_post "$LAND_C"
  else
    L_MEMBERS=$(printf '%s' "$u" | jq -r '[.moves[].repo] | join(" ")')
    L_COMMIT=${tt:-$bt}
  fi
  # The landing PR: the root's own, reused; opened when there is none (never onto the base itself).
  if [ -n "$rootopen" ]; then
    L_PR="https://github.com/$slug/pull/${rootopen%%	*}"
  elif [ "$target" != "$bb" ]; then
    title="$key: $(jq -r --arg k "$key" '.jira.issues[] | select(.key == $k) | .summary' "$MC_DIR/facts.json")"
    jurl=$(cfg JIRA_ACCOUNT_URL || true); jurl=${jurl#*://}
    body="The workspace's landing PR for $key: its member PRs have merged, and the lander (\`repos.sh land\`) moved the
member pointers here. It merges last, by the same merge decision as the member PRs.${jurl:+

Jira: https://$jurl/browse/$key}"
    printf '%s\n' "$body" > "$MC_DIR/land.body"
    out=$(github "$slug" bash "$GH_SH" pr create -R "$slug" --base "$bb" --head "$target" --title "$title" --body-file "$MC_DIR/land.body" 2>"$ERRF"); rc=$?
    url=$(printf '%s\n' "$out" | tail -1)
    if [ -z "$url" ] && [ "$rc" -eq 124 ]; then   # opened or not, the next read says
      L_REASON="landed on $target; opening its PR: $(mc_err)"; LAND_LOST=$((LAND_LOST + 1))
      [ "$LAND_LOST" -lt "$LAND_ROUNDS" ] || return 4
      return 75
    fi
    [ -n "$url" ] || { L_REASON="landed on $target, but opening its PR failed: $(mc_err): land again"; return 1; }
    L_PR=$url
  fi
  [ -n "$LAND_C" ] || { L_REASON="the pointers were already on $target: its landing PR opened"; return 0; }
  L_REASON="moved $L_MEMBERS on $target$( [ -n "$LAND_TWO" ] && echo " ($bb merged in: another landing had moved a pointer too)")"
  return 0
}

# land_say <result> <exit> — the lander's answer (contracts/repos-land.txt), then exit. Every way out but a landing keeps
# a hold this Land took at R5 only for a landing that really continues (its refresh pushed, or waits for its refresh
# feature): one whose refresh wrote nothing is dropped, and the reason says so, or says it is still held and how to
# clear it (JSW-115, as user.sh land's: a leftover hold refuses every other landing until JST_QA_HOLD_TTL).
land_say() {
  if [ "$1" != landed ] && land_hold_orphan; then
    L_HOLD_NEW=""; L_HOLD=""
    if mlock_hold_end "$OPT_KEY"; then L_REASON="$L_REASON; the landing hold it took for $OPT_KEY was dropped"
    else L_REASON="$L_REASON; the landing hold it took for $OPT_KEY could not be dropped ($MLOCK_ERR): it is still held, until JST_QA_HOLD_TTL, or user.sh release-hold $OPT_KEY releases it"; fi
  fi
  printf 'result=%s\nkey=%s\nbranch=%s\ncommit=%s\nmembers=%s\npr=%s\n' "$1" "$L_KEY" "$L_BRANCH" "$L_COMMIT" "${L_MEMBERS:--}" "$L_PR"
  [ -z "$L_RECORD" ] || printf 'record=%s\n' "$L_RECORD"
  printf 'reason=%s%s\n' "${L_PRE:-}" "$L_REASON"
  exit "$2"
}

# land_unit <KEY> — decide's answer for KEY from the facts: the issue's own, or (KEY a story's feature) its row.
land_unit() {
  jq -c -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json" | jq -c --arg k "$1" '
    if .key == $k then . else ([.story_read.features[]? | select(.key == $k)] | first // .) end'
}

# land_hold_undo — a hold this Land made at R5 (L_HOLD_NEW), dropped again: its refresh didn't happen.
L_HOLD_NEW=""
# land_hold_orphan — this Land's R5 hold, with nothing of its refresh written by any attempt: refresh_act resets RF_DID
# each time, so L_HOLD_PUSHED keeps that an earlier attempt pushed (a member, its root push refused), whose new heads
# still need the hold (QA again): a later attempt that writes nothing never drops it (JSW-115).
L_HOLD_PUSHED=""
land_hold_orphan() { [ -n "$L_HOLD_NEW" ] && [ -z "$L_HOLD_PUSHED" ] && [ -z "${RF_DID:-}" ] && [ -z "${RF_CREATED:-}" ] && [ -z "${RF_PENDING:-}" ]; }
land_hold_undo() {
  [ -n "$L_HOLD_NEW" ] || return 0
  L_HOLD_NEW=""; L_HOLD=""
  mlock_hold_end "$OPT_KEY" || printf 'repos: the hold for %s taken at R5 could not be dropped (%s): it expires after JST_QA_HOLD_TTL, or user.sh release-hold %s releases it\n' "$OPT_KEY" "$MLOCK_ERR" "$OPT_KEY" >&2
}
# land_hold_done — the story of the key read (MLOCK_HOLD_FOR) has landed or is closed: a hold for it ends (stories-spec §10).
# Every layout: a story whose own landing ran ends it there; one with no lander (root-only) ends it here once it reads
# merged; one Done in Jira with nothing merged (closed without landing) too. Said on stderr; a failure is said, never fatal.
land_hold_done() {
  local st
  st=$(jq -r -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json" | jq -r '(.story_read // .) | "\(.state) \(.code // "-")"')
  case "$st" in "merged "*|"stopped done-not-merged") ;; *) return 0 ;; esac
  mlock_hold_end "$MLOCK_HOLD_FOR"
  case $? in
    0) printf 'repos: released the landing hold for %s (%s)\n' "$MLOCK_HOLD_FOR" "${st%% *}" >&2 ;;
    2) printf 'repos: the landing hold for %s (%s) could not be released: %s\n' "$MLOCK_HOLD_FOR" "${st%% *}" "$MLOCK_ERR" >&2 ;;
  esac
  return 0
}

# land_r5 — R5 (stories-spec §7), the Land's refresh of OPT_KEY, a story whose base moved under its open PRs: the lander's
# (repos.sh land) and user.sh land's (JSW-91: in every layout, so a single repo's Land takes the hold too). What it does with
# the story's QA when its heads carry a record is JST_STORY_QA_ON_REFRESH's (stories-spec §10, JSW-90): keep-if-clean keeps
# it over a clean refresh; hold refreshes, QA again, and holds the landing lock for the story until it lands; ask stops and
# names the user's two choices, nothing written. 0 refreshed (L_PRE: read again), 75 a push refused (read again), 20 nothing
# done and the Land stops there (L_REASON: ask, a refresh feature, its wait), 1 refused (L_REASON), 4 unknown (L_REASON).
L_REFRESHED=""
land_r5() {
  local hold="" rc
  RF_QA_KEEP=""
  if [ "$MC_QA" != off ] && [ "$(jq -r -L "$SC_DIR/machine" 'include "facts"; [.repos[] | select(.ok and .story_tip != null and .story_qa != null and qa_valid(.; .story_qa))] | length' "$MC_DIR/facts.json")" != 0 ]; then
    case "$MC_QA_ON_REFRESH" in
      keep-if-clean) RF_QA_KEEP=1 ;;
      ask) L_REASON="$BASE_BRANCH moved since $OPT_KEY's QA (JST_STORY_QA_ON_REFRESH=ask): the user decides: refresh keeping QA if the refresh is clean (repos.sh refresh $OPT_KEY --qa keep), or refresh and QA again (repos.sh refresh $OPT_KEY --qa again), then land"
           return 20 ;;
      hold) mlock_hold "$OPT_KEY" || { rc=$?; L_REASON=$MLOCK_ERR; return "$rc"; }; hold=1; [ -z "$MLOCK_HOLD_NEW" ] || L_HOLD_NEW=1 ;;
    esac
  fi
  mlock_take "$(jq -r '.story // .key' "$MC_DIR/facts.json")" || { rc=$?; L_REASON=$MLOCK_ERR; ! land_hold_orphan || land_hold_undo; return "$rc"; }
  refresh_act "$OPT_KEY"; rc=$?
  [ -z "$RF_DID" ] || L_HOLD_PUSHED=1
  mlock_release
  # a hold this Land made is kept under a refresh that pushed anything (QA again on the new heads; a re-post GitHub
  # refused after the push included: the story is no longer behind, so no later R5 would take it again) or one waiting
  # for its refresh feature (the story's own work, which the hold lets land); one that wrote nothing drops it again
  case "$rc" in 0|75) ;; *) ! land_hold_orphan || land_hold_undo ;; esac
  [ -z "$hold" ] || L_HOLD="the landing lock is held for $OPT_KEY until it lands (JST_STORY_QA_ON_REFRESH=hold): QA it again on the refreshed heads; "
  L_LAST=$rc
  if [ -n "$RF_CREATED" ]; then
    L_REASON="$OPT_KEY conflicts with $BASE_BRANCH: its refresh feature $RF_CREATED resolves it first (R5), then it lands"; return 20
  fi
  case "$rc" in
    0)  L_REFRESHED=1; L_PRE="refreshed from $BASE_BRANCH first (R5: ${RF_DID#refreshed }); ${L_HOLD:-}"; return 0 ;;
    75) return 75 ;;
    4)  if [ -n "$RF_PENDING" ]; then L_REASON="$OPT_KEY waits for its refresh feature before it lands: $RF_REASON"; return 20; fi
        L_REASON="$RF_REASON: read again"; return 4 ;;
    10) L_REASON="$OPT_KEY must be refreshed from $BASE_BRANCH before it lands, and refresh says $RF_RESULT: $RF_REASON"; return 20 ;;
    *)  L_REASON="$OPT_KEY must be refreshed from $BASE_BRANCH before it lands, and refresh was refused ($RF_RESULT): $RF_REASON"; return 1 ;;
  esac
}

# land_lock <name> — the lock, or the lander ends: refused by who holds it, unknown when that isn't known.
land_lock() { mlock_take "$1"; case $? in 0) ;; 4) L_REASON="$MLOCK_ERR: read again"; land_say unknown 4 ;; *) L_REASON=$MLOCK_ERR; land_say refused 1 ;; esac; }
# land_carried <rc of rf_carry, rf_carry_qa> — a carried record not posted ends the lander: refused, or unknown.
land_carried() {
  [ "$1" != 0 ] || return 0
  mlock_release; L_REASON=$RF_REASON
  [ "$1" != 4 ] || land_say unknown 4
  land_say refused 1
}
# land_named <KEY> — the lander's answer (L_*) for LAND_PUSHED, a commit of this call's that a later read found on its branch.
land_named() {
  local pr
  L_COMMIT=$LAND_PUSHED L_REASON="landed; a write of the lander's got no answer from GitHub, and it is there"
  pr=$(jq -r --arg k "$1" '.repos[] | select(.role == "root") | . as $r | [.prs[] | select(.key == $k and (.cross | not) and .state != "CLOSED")] | first // empty
    | "https://github.com/\($r.slug)/pull/\(.number)\t\(.head)"' "$MC_DIR/facts.json")
  [ -z "$pr" ] || { L_PR=${pr%%	*}; L_BRANCH=${pr#*	}; }
  L_MEMBERS=$(git -C "$ROOT" log -1 --format=%s "$LAND_PUSHED" 2>/dev/null | sed 's/^[^:]*: land //'); L_RECORD="v1 landed · $1 · $L_MEMBERS"
}

v_land() {
  local round rc u k list hold lk
  [ -n "$OPT_CHECK" ] && v_land_check
  mc_requires; mc_scratch
  L_KEY=$OPT_KEY
  # A single repo: its PR's merge is the landing, so nothing here (a single-repo story's R5 refresh is the user's
  # Land, user.sh land: stories-spec §11, step 4). A list a failed read emptied is unknown, never "a single repo"
  # (JSW-104's s_list: error=).
  list=$(s_list 2>"$ERRF") || {
    L_REASON="the project's repos can't be read ($(printf '%s\n' "$list" | sed -n 's/^error=//p' | head -1)): read again"; land_say unknown 4; }
  if [ -z "$(printf '%s\n' "$list" | awk -F'\t' 'NR > 1 && $2 == "member"')" ]; then
    L_REASON="a single repo: its PR's merge is the landing"; land_say nothing 0
  fi
  for round in 1 2 3; do
    mc_read "$OPT_KEY" land
    if ! jq -e '.jira.ok and ([.repos[] | select(.ok | not)] | length == 0)' "$MC_DIR/facts.json" >/dev/null; then
      L_REASON="$(jq -r -f "$MACHINE_JQ" --arg view decision "$MC_DIR/facts.json" | jq -r .reason): read again (an unknown read changes nothing)"
      land_say unknown 4
    fi
    # A hold on the landing lock (JST_STORY_QA_ON_REFRESH=hold) never refuses its story's own work: this key's story's.
    MLOCK_HOLD_FOR=$(jq -r '.story // .key' "$MC_DIR/facts.json")
    u=$(land_unit "$OPT_KEY")
    [ "$(printf '%s' "$u" | jq -r .state)" = unknown ] && { L_REASON="$(printf '%s' "$u" | jq -r .reason): read again"; land_say unknown 4; }
    land_hold_done
    # A verdict carried over a verified clean refresh, not posted on it yet (a re-post GitHub refused): posted first, then
    # read again, so the landing PR's head is covered by what is on GitHub (JSW-89).
    if jq -e '[.repos[] | select(.ok) | (.prs[] | select(.state == "OPEN" and .carry != null)), select(.story_qa_carry != null)] | length > 0' "$MC_DIR/facts.json" >/dev/null; then
      lk=$(jq -r '.story // .key' "$MC_DIR/facts.json"); land_lock "$lk"
      RF_OUT="" RF_REASON=""
      for k in $(jq -r '[.repos[] | select(.ok) | .prs[] | select(.state == "OPEN" and .carry != null) | .key] | unique | .[]' "$MC_DIR/facts.json"); do
        rf_carry "$k"; land_carried $?
      done
      rf_carry_qa; land_carried $?   # the story's QA record (JSW-90)
      mlock_release
      continue
    fi
    # R5 (stories-spec §7): a story whose base moved under its open PRs is refreshed before it lands (the rules give it to
    # the Land: refresh by user), then read again (land_r5). Every way out says its result.
    if [ "$(printf '%s' "$u" | jq -r '"\(.state) \(.action) \(.who)"')" = "refresh refresh user" ]; then
      land_r5; rc=$?
      case "$rc" in 0|75) continue ;; 20) land_say nothing 0 ;; 4) land_say unknown 4 ;; *) land_say refused 1 ;; esac
    fi
    if [ "$(printf '%s' "$u" | jq -r .state)" = landing ]; then
      land_lock landing
    fi
    land_found || true   # named below, when nothing is left to land
    land_act "$OPT_KEY" "$u"; rc=$?
    case "$rc" in
      0)  [ "$OPT_KEY" != "$MLOCK_HOLD_FOR" ] || MLOCK_HOLD_END=$OPT_KEY   # the held story has landed: its hold ends
          mlock_release; land_say landed 0 ;;
      10) mlock_release
          [ -n "$LAND_PUSHED" ] || land_say nothing 0
          land_named "$OPT_KEY"; land_say landed 0 ;;   # this call's lander landed it, and a write after it (or its own push) got no answer
      4)  mlock_release; L_REASON="$L_REASON: read again"; [ "$LAND_LOST" != 0 ] || L_REASON="$L_REASON (an unknown read changes nothing)"
          land_say unknown 4 ;;
      75) mlock_release; [ "$round" -lt "$LAND_ROUNDS" ] && continue
          [ "$LAND_LOST" = 0 ] || { L_REASON="$L_REASON: read again"; land_say unknown 4; }
          land_say refused 1 ;;
      *)  mlock_release; land_say refused 1 ;;
    esac
  done
  # three rounds and still not landed: every round's refresh (R5) push was refused, or the story kept moving (a hold
  # whose refresh wrote nothing is dropped by land_say, and said)
  if [ "${L_LAST:-}" = 75 ] && [ -n "$RF_LOST" ]; then L_REASON="the R5 refresh: $RF_REASON"; land_say unknown 4; fi
  if [ "${L_LAST:-}" = 75 ]; then L_REASON="the R5 refresh's push was refused $LAND_ROUNDS times (${RF_REASON:-the branch moved}): read again"
  else L_REASON="${L_REASON:-it moved under every one of $LAND_ROUNDS reads}: read again"; fi
  land_say refused 1
}
