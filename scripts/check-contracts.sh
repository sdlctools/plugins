#!/usr/bin/env bash
# check-contracts.sh — the plugin's contracts with the jira-sdlc web app (JSW-60): each
# interface the app parses has a file in plugins/jira-sdlc/skills/_shared/contracts/
# (its README.md is the format), and this fails when the plugin stops matching one.
#
#   1. Every contract file is well formed: its header names an existing source that
#      carries its `contract: <name>` line, a parser, and (a script's) the check that
#      produces it; its cases are unique, and a script case ends with exit=<code>. Every
#      `contract:` line in the plugin names an existing file.
#   2. Markers: each `literal:` is in a source verbatim; each case that reads something
#      matches a `shape:`, and a `reads=-` case (a near-miss, no marker) matches none.
#   3. Scripts: every case is the script's real output, through the real script, on
#      scratch fixtures (no credentials, no network): the stack plugin's stack-resources.sh,
#      jira.sh (a fake curl), gh.sh (a fake gh), jsw.sh's versions and the credential
#      profile here; repos.sh's verbs in check-repos.sh, the story machine's (next, story) in
#      check-machine.sh, statuscheck's credentials row and gh.sh's merge refusal in
#      check-credentials.sh, which this runs.
#   4. Coverage: every script case was produced, and matched, at least once.
#
# A planned contract (`# planned:`, JSW-85: the README's "Planned contracts") is designed, not built:
# it is checked for what holds without a source (1, and 2's shapes, a record's lines), never run
# (3, 4), and no source may carry its `contract:` line yet.
#
# A change on purpose: edit the contract file in the same PR (the web app's tests read it
# at the commit they pin), or rerun with CONTRACT_DUMP=<dir> to get the outputs as printed.
#
# Usage:  bash scripts/check-contracts.sh [--no-delegate | --machine-logs <dir>]
#           --no-delegate   skip check-repos.sh, check-credentials.sh and check-machine.sh (and their
#                           cases' coverage): sections 1-3 only, in a few seconds
#           --machine-logs <dir>   run check-repos.sh and check-credentials.sh, not check-machine.sh: its cases come
#                           from its parts' logs, <dir>/contract-<part>.log, one per part check-machine.sh declares
#                           (MACHINE_PARTS; CI's machine-part jobs write them, JSW-91 round 3), and a part with no log
#                           fails the run, naming it; their coverage is checked as one run's
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout.

set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
PLUGIN="$ROOT/plugins/jira-sdlc"
P="$PLUGIN/skills/_shared/scripts/posix"
DELEGATE=1; MACHINE_LOGS=""
case "${1:-}" in
  --no-delegate) DELEGATE="" ;;
  --machine-logs) [ -d "${2:-}" ] || { echo "check-contracts: --machine-logs needs a directory" >&2; exit 2; }; MACHINE_LOGS=$(cd "$2" && pwd) ;;
esac

LAB=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$LAB"' EXIT
export HOME="$LAB/home"; mkdir -p "$HOME"
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$LAB/cache"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$LAB/gitconfig"
git config --file "$GIT_CONFIG_GLOBAL" user.email t@t
git config --file "$GIT_CONFIG_GLOBAL" user.name t
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch development

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
. "$ROOT/scripts/lib/contracts.sh"
export CONTRACT_LOG="$LAB/contract.log"; : > "$CONTRACT_LOG"

hdr() { sed -n "s/^# $2: //p" "$CONTRACTS_DIR/$1.txt"; }   # hdr <contract> <key> — every value of a header key
cases() { sed -n 's/^=== \([^ ]*\).*/\1/p' "$CONTRACTS_DIR/$1.txt"; }
attr() { sed -n "s/^=== $2 .*$3=\([^ ]*\).*/\1/p" "$CONTRACTS_DIR/$1.txt"; }   # attr <contract> <case> <key>
src() { printf '%s\n' "${1%% (*}"; }   # a source's path without its "(verbs)"
# spath <source> — where a source is: one under plugins/ is the repo's (the stack plugin's skills, JSW-132), any other
# jira-sdlc's
spath() { case "$1" in plugins/*) printf '%s/%s\n' "$ROOT" "$1" ;; *) printf '%s/%s\n' "$PLUGIN" "$1" ;; esac; }

# --- 1. well formed ----------------------------------------------------------------
echo "1. the contract files are well formed"
NAMES=(); PLANNED=()
planned() { [ -n "$(hdr "$1" planned)" ]; }
for f in "$CONTRACTS_DIR"/*.txt; do
  n=$(basename "$f" .txt); NAMES+=("$n")
  [ "$(hdr "$n" contract)" = "$n" ] && ok "$n: names itself" || no "$n: its '# contract:' isn't '$n'"
  kind=$(hdr "$n" kind)
  case "$kind" in script|marker|file|record) ok "$n: kind $kind" ;; *) no "$n: kind '$kind' (script, marker, file or record)" ;; esac
  planned "$n" && PLANNED+=("$n")
  [ -n "$(hdr "$n" parser)" ] && ok "$n: names its parser" || no "$n: no '# parser:'"
  [ -n "$(hdr "$n" source)" ] || no "$n: no '# source:'"
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    s=$(src "$s")
    if planned "$n"; then   # its source comes with the step that builds it, and only then carries the line
      if [ -f "$(spath "$s")" ] && grep -qF "contract: $n (contracts/$n.txt)" "$(spath "$s")"; then
        no "$n: planned, but $s carries its contract: line (drop '# planned:': its cases are checked from now on)"
      else ok "$n: planned, source $s to come"; fi
    elif [ ! -f "$(spath "$s")" ]; then no "$n: source $s doesn't exist"
    elif grep -qF "contract: $n (contracts/$n.txt)" "$(spath "$s")"; then ok "$n: $s carries its contract: line"
    else no "$n: $s has no 'contract: $n (contracts/$n.txt)' line"; fi
  done <<< "$(hdr "$n" source)"
  if [ "$kind" != marker ]; then
    c=$(hdr "$n" checked-by); c=${c%% *}
    if planned "$n"; then [ -n "$c" ] && ok "$n: planned, checked by $c to come" || no "$n: no '# checked-by:'"
    else [ -n "$c" ] && [ -f "$ROOT/$c" ] && ok "$n: checked by $c" || no "$n: '# checked-by:' ($c) isn't a script here"; fi
  fi
  dups=$(cases "$n" | sort | uniq -d)
  [ -z "$(cases "$n")" ] && no "$n: no cases"
  [ -z "$dups" ] || no "$n: cases named twice: $dups"
  if [ "$kind" = script ]; then
    for c in $(cases "$n"); do
      last=$(contract_body "$n" "$c" | sed '/^$/d' | tail -1)
      case "$last" in exit=[0-9]*) ;; *) no "$n/$c: a script case ends with exit=<code> (got '$last')" ;; esac
    done
  fi
  if [ "$kind" = record ]; then   # a commit status: context=, state=, description= (GitHub's 140), creator=
    ctx=""
    for c in $(cases "$n"); do
      body=$(contract_body "$n" "$c" | sed '/^$/d')
      keys=$(printf '%s\n' "$body" | sed 's/=.*//' | tr '\n' ' ')
      [ "$keys" = "context state description creator " ] || { no "$n/$c: a record case is context=, state=, description=, creator= (got: $keys)"; continue; }
      v() { printf '%s\n' "$body" | sed -n "s/^$1=//p"; }
      [ -z "$ctx" ] && ctx=$(v context)
      [ "$(v context)" = "$ctx" ] || no "$n/$c: context $(v context), not $ctx like its other cases"
      case "$(v state)" in success|failure|error|pending) ;; *) no "$n/$c: state '$(v state)' isn't GitHub's" ;; esac
      case "$(v creator)" in bot|other) ;; *) no "$n/$c: creator '$(v creator)' (bot or other)" ;; esac
      [ "$(v description | wc -m)" -le 141 ] || no "$n/$c: the description is over GitHub's 140 characters"
    done
    case "$ctx" in jsw/*) ok "$n: records under $ctx" ;; *) no "$n: context '$ctx' isn't jsw/…" ;; esac
  fi
done
# The other way round: a `contract:` line names a file that exists.
while IFS=: read -r file _ name; do
  [ -f "$CONTRACTS_DIR/$name.txt" ] || no "${file#"$ROOT"/}: 'contract: $name' names no contract file"
done < <(grep -rnoE 'contract: [a-z0-9-]+ \(contracts/' "$PLUGIN" "$ROOT/plugins/stack" --exclude-dir=contracts | sed -E 's/^([^:]*):[0-9]+:contract: ([a-z0-9-]+) .*/\1::\2/')

# --- 2. markers ------------------------------------------------------------------------
echo "2. markers: literals in their sources, cases against their shapes"
bare() { sed -E 's/^[[:space:]]*([-*+>][[:space:]]+|[0-9]+[.)][[:space:]]+)?//; s/^[*_`#[:space:]]+//; s/[*_`[:space:]]+$//'; }
for n in "${NAMES[@]}"; do
  kind=$(hdr "$n" kind)
  [ "$kind" = marker ] || [ "$kind" = record ] || continue
  srcs=(); while IFS= read -r s; do [ -n "$s" ] && srcs+=("$(spath "$(src "$s")")"); done <<< "$(hdr "$n" source)"
  while IFS= read -r lit; do
    [ -n "$lit" ] || continue
    planned "$n" && { ok "$n: planned, literal '$lit' to come"; continue; }
    if grep -qF -- "$lit" "${srcs[@]}" 2>/dev/null; then ok "$n: literal '$lit'"; else no "$n: literal '$lit' is in no source"; fi
  done <<< "$(hdr "$n" literal)"
  if [ "$n" = lead-start ]; then
    # Backlog 992: the headings are what the handover skill writes and the lead skill looks up, so each names both; and
    # the brief reaches the model once per placeholder in lead/SKILL.md (its comment), so there is one.
    for s in "${srcs[@]}"; do
      for lit in '## Open threads' '## Last message to the user'; do
        if grep -qF -- "\`$lit\`" "$s"; then ok "$n: $(basename "$(dirname "$s")") names '$lit'"
        else no "$n: $(basename "$(dirname "$s")") doesn't name '$lit': the two skills agree on the brief's sections by it"; fi
      done
    done
    k=$(grep -oF '$ARGUMENTS' "${srcs[0]}" | wc -l | tr -d ' ')
    if [ "$k" = 1 ]; then ok "$n: lead names its arguments once"
    else no "$n: lead names its arguments $k times: the whole brief is read once more for each"; fi
  fi
  shapes=$(hdr "$n" shape)
  for c in $(cases "$n"); do
    reads=$(attr "$n" "$c" reads)
    [ -n "$reads" ] || { no "$n/$c: a marker case says what it reads (reads=…)"; continue; }
    hit=""
    if [ "$kind" = record ]; then   # a record's shapes are its description's
      [ "$reads" = invalid ] && { ok "$n/$c: invalid, by the validity rules"; continue; }
      d=$(contract_body "$n" "$c" | sed -n 's/^description=//p')
      while IFS= read -r re; do [ -n "$re" ] && printf '%s\n' "$d" | grep -qE -- "$re" && hit=1; done <<< "$shapes"
      [ -n "$hit" ] && ok "$n/$c: a description of its shape (reads=$reads)" || no "$n/$c: reads=$reads, but its description matches no shape"
      continue
    fi
    while IFS= read -r line; do
      line=$(printf '%s\n' "$line" | bare)
      while IFS= read -r re; do
        [ -n "$re" ] && printf '%s\n' "$line" | grep -qE -- "$re" && hit=1
      done <<< "$shapes"
    done < <(contract_body "$n" "$c")
    if [ "$reads" = - ]; then [ -z "$hit" ] && ok "$n/$c: no marker, as it says" || no "$n/$c: says no marker (reads=-), but matches a shape"
    else [ -n "$hit" ] && ok "$n/$c: a marker (reads=$reads)" || no "$n/$c: reads=$reads, but matches no shape"; fi
  done
done

# --- 3. scripts, on scratch fixtures ----------------------------------------------------
echo "3. scripts: their real output, case by case"

PREFIX=jstcontract   # the stack-resources confs' prefixes; no container or listener uses them

# the stack plugin's stack-resources.sh check (JSW-133: jira-sdlc's copy went) — a block nothing else uses, then one
# that overlaps another project's.
res() { printf 'NAME_PREFIX=%s\nISSUE_RANGE=2-3\nPLAYGROUND_RANGE=4-7\nJOB_RANGE=8-9\nTRIAL_RANGE=10-10\nPORT_BASE=%s\nPORT_COUNT=100\nPORTS_PER_INSTANCE=8\n' "$1" "$2" > "$3"; }
res "${PREFIX}a" 29100 "$LAB/a.conf"; res "${PREFIX}b" 29150 "$LAB/b.conf"; res "${PREFIX}c" 29300 "$LAB/c.conf"   # below the ephemeral range
printf 'NAME_PREFIX=bad prefix\n' > "$LAB/bad.conf"
printf 'NAME_PREFIX=%sd\nPORT_BASE=abc\nPORT_COUNT=100\n' "$PREFIX" > "$LAB/d.conf"   # item 504: a block nobody can read
sres() { (cd "$LAB" && STACK_CONFS="$2" bash "$ROOT/plugins/stack/skills/_shared/scripts/stack-resources.sh" check "$1"); }
contract_run stack-resources ok sres "$LAB/c.conf" "$LAB/a.conf"
contract_run stack-resources clash sres "$LAB/a.conf" "$LAB/b.conf"
contract_run stack-resources bad-conf sres "$LAB/bad.conf" ""
contract_run stack-resources bad-other sres "$LAB/c.conf" "$LAB/d.conf"

# jira.sh — a project with dummy credentials, the site's cloud id cached, and a fake curl
# that answers as Jira does: the status code on stdout (-w), the body in the -o file. The
# credential reaches it only as a curl config on stdin (-K -), never in its argv (JSW-71):
# it refuses a -u/--user, or the credential anywhere in its arguments, and answers 401 to a
# config without it. The assigner's token is quoted in the file: the reader takes them off.
J="$LAB/jproj"; mkdir -p "$J/.jst"; git -C "$J" init -q
printf 'PROJECT_KEY=XX\nJIRA_ACCOUNT_URL=example.invalid\n' > "$J/.jst/jira-sdlc-tools.env"
printf 'jira-sdlc-tools.local.env\n' > "$J/.jst/.gitignore"
( umask 077; for k in ASSIGNER EXECUTOR REVIEWER; do printf 'JIRA_%s_EMAIL = %s@example.invalid\nJIRA_%s_TOKEN = "dummy"\n' "$k" "$k" "$k"; done
  printf 'GITHUB_PAT_TOKEN = dummy\n' ) > "$J/.jst/jira-sdlc-tools.local.env"
mkdir -p "$XDG_CACHE_HOME/jira-sdlc"; printf 'cloud-1' > "$XDG_CACHE_HOME/jira-sdlc/example.invalid.cloudid"
mkdir -p "$LAB/jbin"
cat > "$LAB/jbin/curl" <<'CURL'
#!/usr/bin/env bash
out=/dev/null method=GET url="" cfg=""
for a in "$@"; do
  case "$a" in -u|--user|--user=*|-u?*|*ASSIGNER@example.invalid:*|*dummy*) echo "fake curl: a credential in argv ($a)" >&2; exit 2 ;; esac
done
while [ $# -gt 0 ]; do
  case "$1" in -o) out=$2; shift 2 ;; -X) method=$2; shift 2 ;; -K) [ "$2" = - ] && cfg=$(cat); shift 2 ;;
    --data) body=$2; shift 2 ;; -H|-w|--max-time|-F) shift 2 ;; -*) shift ;; *) url=$1; shift ;; esac
done
printf '%s\n' "$method ${url#*/rest/api/3}" >> "${FAKE_CURL_LOG:-/dev/null}"
[ -z "${body:-}" ] || printf '%s %s\n' "$method ${url#*/rest/api/3}" "$(printf '%s' "$body" | jq -c .)" >> "${FAKE_CURL_BODIES:-/dev/null}"
path=${url#*/rest/api/3}; path=${path%%\?*}
say() { printf '%s' "$2" > "$out"; printf '%s' "$1"; }
[ "$cfg" = 'user = "ASSIGNER@example.invalid:dummy"' ] || { say 401 '{"message":"fake curl: no credential on stdin"}'; exit 0; }
case "$method $path" in
  "POST /issue/XX-1/attachments") say 200 '[{"id":"20"}]' ;;
  "GET /issue/XX-1")         say 200 '{"key":"XX-1","fields":{"summary":"A title","status":{"name":"In Review"}}}' ;;
  "GET /issue/XX-1/comment") say 200 '{"comments":[{"id":"10","body":{"type":"doc","version":1,"content":[]}}],"total":1}' ;;
  "PUT /issue/XX-1")         say 204 '' ;;
  "POST /issue/XX-1/comment") say 201 '{"id":"11"}' ;;
  "GET /search/jql")         say 200 '{"issues":[],"isLast":true}' ;;
  "GET /issue/XX-2")         say 200 '{"key":"XX-2","fields":{"issuelinks":[{"id":"10","type":{"name":"Blocks"},"inwardIssue":{"key":"XX-1"}},{"id":"11","type":{"name":"Blocks"},"outwardIssue":{"key":"XX-3"}},{"id":"12","type":{"name":"Relates"},"outwardIssue":{"key":"XX-7"}}]}}' ;;
  "GET /issue/XX-3")         say 200 '{"key":"XX-3","fields":{"issuelinks":[{"id":"11","type":{"name":"Blocks"},"inwardIssue":{"key":"XX-2"}}]}}' ;;
  "GET /issue/XX-9")         say 200 '{"key":"XX-9","fields":{"issuelinks":[]}}' ;;
  "POST /issueLink")         say 201 '' ;;
  "POST /issue")             say 201 '{"id":"10071","key":"XX-71","self":"https://example.invalid/rest/api/3/issue/10071"}' ;;
  "DELETE /issueLink/11")    say 204 '' ;;
  *"/XX-401"*)               say 401 '{"message":"Client must be authenticated to access this resource."}' ;;
  *"/XX-403"*)               say 403 '{"errorMessages":["You do not have permission to edit this issue."]}' ;;
  "PUT /issue/XX-400")       say 400 '{"errors":{"summary":"Field summary cannot be empty."}}' ;;
  *)                         say 404 '{"errorMessages":["Issue does not exist or you do not have permission to see it."]}' ;;
esac
CURL
chmod +x "$LAB/jbin/curl"
export FAKE_CURL_LOG="$LAB/curl.log"; : > "$FAKE_CURL_LOG"
jira() { (cd "$J" && PATH="$LAB/jbin:$PATH" bash "$P/jira.sh" --role assigner "$@"); }
printf 'A line.\n' > "$LAB/comment.txt"
printf '{"type":"doc","version":1,"content":[]}\n' > "$LAB/doc.json"
contract_run jira raw-get jira raw GET "/search/jql?jql=project%3DXX&fields=summary"
contract_run jira issue-view jira issue view XX-1 --fields summary,status
contract_run jira comment-list jira issue comment list XX-1
contract_run jira issue-edit jira issue edit XX-1 --summary "A new title" --adf-file "$LAB/doc.json"
contract_run jira comment-add jira issue comment add XX-1 --body-file "$LAB/comment.txt"
contract_run jira auth jira issue view XX-401
contract_run jira not-found jira issue view XX-404
contract_run jira validation jira issue edit XX-400 --summary " "
contract_run jira forbidden jira issue edit XX-403 --summary "x"
# An issue's epic (JSW-75): the parent field set, or cleared with null; nothing else in the body.
export FAKE_CURL_BODIES="$LAB/curl-bodies.log"; : > "$FAKE_CURL_BODIES"
contract_run jira epic-set jira issue edit XX-1 --parent XX-70
contract_run jira epic-clear jira issue edit XX-1 --no-parent
contract_run jira epic-both jira issue edit XX-1 --parent XX-70 --no-parent
[ "$(cat "$FAKE_CURL_BODIES")" = "$(printf '%s\n' 'PUT /issue/XX-1 {"fields":{"parent":{"key":"XX-70"}}}' 'PUT /issue/XX-1 {"fields":{"parent":null}}')" ] \
  && ok "jira.sh epic: --parent sets the parent field, --no-parent sends null, and nothing else" \
  || no "jira.sh epic: the fake curl got: $(tr '\n' ' ' < "$FAKE_CURL_BODIES")"
# JSW-76: a new Epic, as the app makes it (stdout: the key alone, which core/epics.py reads).
contract_run jira issue-create jira issue create --project XX --type Epic --summary "Teams" --adf-file "$LAB/doc.json"
contract_run jira-links list jira issue link list XX-2
contract_run jira-links add jira issue link add XX-9 --blocked-by XX-2
contract_run jira-links remove jira issue link remove XX-2 --blocks XX-3
contract_run jira-links remove-none jira issue link remove XX-2 --blocks XX-9
contract_run jira-links self jira issue link add XX-2 --blocked-by XX-2
contract_run jira-links not-found jira issue link list XX-404
# The link verbs (JSW-72) write through the same credential path (JSW-71): their writes reached the fake curl.
grep -q '^POST /issueLink$' "$FAKE_CURL_LOG" && grep -q '^DELETE /issueLink/11$' "$FAKE_CURL_LOG" \
  && ok "jira.sh link: add and remove reached the fake curl, the credential on stdin" \
  || no "jira.sh link: the fake curl saw: $(tr '\n' ' ' < "$FAKE_CURL_LOG")"
# The attachment upload, jira.sh's other curl call (no contract case: the app doesn't attach), the same way.
out=$(jira issue attach XX-1 "$LAB/comment.txt" 2>&1; echo "rc=$?")
[ "$out" = "rc=0" ] && ok "jira.sh attach: the credential on stdin, none in curl's argv" || no "jira.sh attach: $out"
grep -q '^POST /issue/XX-1/attachments$' "$FAKE_CURL_LOG" && [ "$(grep -c '' "$FAKE_CURL_LOG")" -ge 10 ] \
  && ok "jira.sh: every request reached the fake curl" || no "jira.sh: the fake curl saw: $(tr '\n' ' ' < "$FAKE_CURL_LOG")"
if grep -nE -- '(^|[[:space:]])(-u|--user)[[:space:]=]+["$'"'"']' "$P/jira.sh" | grep -v '^[0-9]*:[[:space:]]*#' | grep -q .; then
  no "jira.sh: a -u/--user is left (the credential goes to curl on stdin)"
else ok "jira.sh: no -u/--user anywhere"; fi

# gh.sh — what the app asks it, before a merge: gh's answer passes through as gh gave it.
# The app's read of a head's jsw/review (core/records.py read_status builds the same query).
REVIEW_Q='query { viewer { login } repository(owner: "acme", name: "app") { object(oid: "0123456789abcdef0123456789abcdef01234567") { ... on Commit { status { context(name: "jsw/review") { state description createdAt creator { login } } } } } } }'
# who merged a PR, on which commit, and the app's own account: core/landing.py merged_pr asks the same
MERGED_Q='query { viewer { login } repository(owner: "acme", name: "app") { pullRequest(number: 7) { mergedAt headRefOid mergedBy { login } } } }'
MERGED_JQ='[.data.repository.pullRequest.mergedAt, .data.repository.pullRequest.headRefOid, .data.repository.pullRequest.mergedBy.login, .data.viewer.login] | @tsv'
G="$LAB/gproj"; mkdir -p "$G/.jst"; git -C "$G" init -q; git -C "$G" remote add origin git@github.com:acme/app.git
cp "$J/.jst/jira-sdlc-tools.env" "$J/.jst/.gitignore" "$G/.jst/"; cp "$J/.jst/jira-sdlc-tools.local.env" "$G/.jst/"
mkdir -p "$LAB/gbin"
{ printf '#!/usr/bin/env bash\n[ "${GH_TOKEN:-}" = dummy ] || { echo "fake gh: no project PAT" >&2; exit 4; }\ncase "$*" in\n'
  for c in actions-runs actions-jobs pr-view base-tip pr-merged review-status; do
    case $c in
      review-status) a="api graphql -f query=$REVIEW_Q" ;;
      actions-runs) a='api repos/acme/app/actions/runs?head_sha=0123456789abcdef0123456789abcdef01234567&per_page=100' ;;
      actions-jobs) a='api repos/acme/app/actions/runs/501/jobs?per_page=100' ;;
      pr-view) a='pr view 7 -R acme/app --json files,additions,deletions,changedFiles,mergeable,mergeStateStatus,headRefOid' ;;
      base-tip) a='api repos/acme/app/branches/development --jq .commit.sha' ;;
      pr-merged) a="api graphql -f query=$MERGED_Q --jq $MERGED_JQ" ;;
    esac
    printf '  "%s") cat <<'"'"'BODY'"'"'\n%s\nBODY\n  ;;\n' "$(printf '%s' "$a" | sed 's/[\\"$`]/\\&/g')" "$(contract_body gh "$c" | sed '/^exit=/d')"
  done
  printf '  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;\nesac\n'; } > "$LAB/gbin/gh"
chmod +x "$LAB/gbin/gh"
ghx() { (cd "$G" && PATH="$LAB/gbin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" bash "$P/gh.sh" "$@"); }
contract_run gh actions-runs ghx api "repos/acme/app/actions/runs?head_sha=0123456789abcdef0123456789abcdef01234567&per_page=100"
contract_run gh actions-jobs ghx api "repos/acme/app/actions/runs/501/jobs?per_page=100"
contract_run gh pr-view ghx pr view 7 -R acme/app --json files,additions,deletions,changedFiles,mergeable,mergeStateStatus,headRefOid
contract_run gh base-tip ghx api repos/acme/app/branches/development --jq .commit.sha
contract_run gh pr-merged ghx api graphql -f "query=$MERGED_Q" --jq "$MERGED_JQ"
contract_run gh review-status ghx api graphql -f "query=$REVIEW_Q"
contract_run gh api-error ghx api repos/acme/app/actions/runs/999/jobs
# What a head's checks read (JSW-178): each `ci-*` case's answers, the filtered list's then the plain one's, handed on by
# gh.sh, and the machine's reading of them (machine/collect.sh mc_ci), which must be the case's `reads=`. The app's
# reader reads the same cases (core/tests/test_contracts.py): one way, two readers.
CI_SHA=0123456789abcdef0123456789abcdef01234567
CI_FILTERED="repos/acme/app/actions/runs?head_sha=$CI_SHA&per_page=100" CI_PLAIN="repos/acme/app/actions/runs?per_page=100"
mkdir -p "$LAB/cibin" "$LAB/cians"
cat > "$LAB/cibin/gh" <<'GH'
#!/usr/bin/env bash
# answers the case in cians: `filtered`, `plain` (a file says what it prints), each call logged; none: it fails, as asked
d="$(dirname "$0")/../cians"
case "$*" in
  "api repos/acme/app/actions/runs?head_sha=0123456789abcdef0123456789abcdef01234567&per_page=100") w=filtered ;;
  "api repos/acme/app/actions/runs?per_page=100") w=plain ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 3 ;;
esac
echo "$w" >> "$d/asked"
if [ -f "$d/$w" ]; then cat "$d/$w"; else sed 's/^stderr: //' "$d/fails" >&2; exit 1; fi
GH
chmod +x "$LAB/cibin/gh"
ci_case() {   # ci_case <case> — its answers in place; prints nothing
  rm -f "$LAB"/cians/*; : > "$LAB/cians/asked"
  contract_body gh "$1" | sed -n '/^exit=/d; 1p' > "$LAB/cians/filtered"
  contract_body gh "$1" | sed -n '/^exit=/d; /^stderr: /d; 2p' > "$LAB/cians/plain"; [ -s "$LAB/cians/plain" ] || rm -f "$LAB/cians/plain"
  [ -z "$(attr gh "$1" plain)" ] || : > "$LAB/cians/plain"   # asked for, and answered with nothing
  contract_body gh "$1" | grep '^stderr: ' > "$LAB/cians/fails"
}
ci_calls() {  # the two lists, as gh.sh hands them on: the plain one only when the case has an answer for it
  ghci api "$CI_FILTERED" || return $?
  if [ -f "$LAB/cians/plain" ] || [ -s "$LAB/cians/fails" ]; then ghci api "$CI_PLAIN"; fi
}
ghci() { (cd "$G" && PATH="$LAB/cibin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" bash "$P/gh.sh" "$@"); }
ci_reads() {  # ci_reads <workflows> — mc_ci's reading, as a case's words: reads=<head> then the workflows not green
  (cd "$G" && export PATH="$LAB/cibin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" && GH_SH="$P/gh.sh" TMOUT_CMD="" ERRF="$LAB/cians/err" \
     && . "$P/machine/collect.sh" && mc_ci acme/app "$CI_SHA" "$1") \
    | jq -r '"reads=\(.ci | split(" ")[0])" + ([.not | to_entries[] | select((.value | length) > 0) | " \(.key)=\(.value | join(","))"] | join(""))' 2>&1
}
for c in $(sed -n 's/^=== \(ci-[a-z-]*\) .*/\1/p' "$CONTRACTS_DIR/gh.txt"); do
  ci_case "$c"; contract_run gh "$c" ci_calls
  words=$(sed -n "s/^=== $c //p" "$CONTRACTS_DIR/gh.txt"); words=${words% plain=empty}; want=${words%% *}; want=${want#want=}
  : > "$LAB/cians/asked"; got=$(ci_reads "$(printf '%s' "$want" | tr ',' ' ')")
  [ "$got" = "${words#* }" ] && ok "gh/$c: the machine reads it so (${words#* })" || no "gh/$c: want ${words#* }, mc_ci reads: $got"
  asked=filtered; if [ -f "$LAB/cians/plain" ] || [ -s "$LAB/cians/fails" ]; then asked="filtered plain"; fi
  [ "$(paste -sd' ' "$LAB/cians/asked")" = "$asked" ] && ok "  …asking $asked, once each" || no "  …asked: $(paste -sd' ' "$LAB/cians/asked") (want $asked)"
done

# jsw.sh — the versions its handshake requires, which the app's GET status/version/ answers.
versions() { printf '{"api": %s, "events": %s}\n' "$(sed -n 's/^JSW_API=\([0-9]*\).*/\1/p' "$P/jsw.sh")" \
  "$(sed -n 's/^JSW_EVENTS=\([0-9]*\).*/\1/p' "$P/jsw.sh")"; }
contract_run jsw-api handshake versions
# JSW-111: what wait --mine calls and reads, as jsw.sh has it (a line only when its literal is there).
mine_reads() {
  local f="$P/jsw.sh"
  grep -qF '"/api/v1/agent/runs/?live=1&after=$1"' "$f" && echo 'GET /api/v1/agent/runs/?live=1&after=<N>'
  grep -qF "'.session.id // null'" "$f" && grep -qF "'[.runs[].id]'" "$f" && grep -qF "'.pending // [] | length'" "$f" \
    && echo 'reads .session.id .runs[].id .pending'
  grep -qF '.payload.by_agent_session' "$f" && echo 'event run.queued .payload.by_agent_session'
  # JSW-116: its landings, and the landing.queued that tells one it asked for (no wake) from the user's (a wake).
  grep -qF "'[(.landings // [])[].id]'" "$f" && echo 'reads .landings[].id'
  grep -qF '"^((setup_)?run|landing)\\.queued$"' "$f" && echo 'event landing.queued .payload.by_agent_session'
}
contract_run jsw-api mine mine_reads
# JSW-116: what wait --landing reads (a landing by its id; an issue's newest landing) and merge's answer's id.
landing_reads() {
  local f="$P/jsw.sh"
  grep -qF '"/api/v1/landings/$id/"' "$f" && echo 'GET /api/v1/landings/<id>/'
  grep -qF "jq -r .status \"\$RESP_FILE\")" "$f" && grep -qF 'landing: ., after' "$f" && echo 'reads .id .status .error'
  grep -qF '"/api/v1/issues/$(_enc "$landing")/work/"' "$f" && echo 'GET /api/v1/issues/<KEY>/work/'
  grep -qF "'.landings[0].id // empty'" "$f" && grep -qF '.landings[0] | ' "$f" && grep -qF '(.created //' "$f" && echo 'reads .landings[0].id .landings[0].created'
  grep -qF '_request POST "/api/v1/issues/$(_enc "$1")/merge/"' "$f" && echo 'POST /api/v1/issues/<KEY>/merge/'
  grep -qF "its id is wait --landing's" "$f" && echo 'reads .id'
  grep -qF 'events/?types=landing.queued&after=$cursor' "$f" && grep -qF 'select(.payload.key == $k) | .subject_id' "$f" \
    && echo 'event landing.queued .subject_id .payload.key'
}
contract_run jsw-api landing landing_reads
# JSW-92: what entry check calls and sends (jsw.sh), and what repos.sh's guard reads of the answer (user_entry).
entry_reads() {
  local f="$P/jsw.sh" r="$P/repos.sh"
  grep -qF '"/api/v1/entries/$2/confirm/?key=$(_enc "$4")&command=$(_enc "$6")"' "$f" && echo 'GET /api/v1/entries/<id>/confirm/?key=<KEY>&command=<command>'
  grep -qF "'X-Jsw-Entry-Secret: %s" "$f" && ! grep -q "entry check.*Authorization" "$f" && echo 'sends X-Jsw-Entry-Secret'
  grep -qF "'select(.confirmed == true and .key == \$k and .command == \$c) | .started // empty'" "$r" && echo 'reads .confirmed .key .command .started'
}
contract_run jsw-api entry-confirm entry_reads
# JSW-124: what playground say posts and prints, what playground chat and list read (a line only when its literal is there).
playground_reads() {
  local f="$P/jsw.sh"
  grep -qF '_call POST "/api/v1/playgrounds/$id/chat/"' "$f" && echo 'POST /api/v1/playgrounds/<id>/chat/'
  grep -qF "'{message: \$m}'" "$f" && grep -qF "'. + {fresh: true}'" "$f" && grep -qF "'. + {anyway: true}'" "$f" \
    && echo 'sends .message .fresh .anyway'
  grep -qF "_CHAT_TURN_JQ='{id, status," "$f" && echo 'reads .id .status'
  grep -qF '_call GET "/api/v1/playgrounds/$id/chat/"' "$f" && echo 'GET /api/v1/playgrounds/<id>/chat/'
  grep -qF '{playground, session_id, resume, live, refusal, count, turns: [.turns[] | $_CHAT_TURN_JQ]}' "$f" \
    && grep -qF 'message, reply, error, unfinished_subagents,' "$f" \
    && echo 'reads .turns[].id .turns[].status .turns[].message .turns[].reply .turns[].unfinished_subagents .refusal .live .resume'
  grep -qF '[(.playgrounds // [])[] | select($p == "" or .project.slug == $p)' "$f" && echo 'GET /api/v1/active/'
  grep -qF '| {id, name, branch, project: .project.slug,' "$f" && echo 'reads .playgrounds[].id .playgrounds[].name .playgrounds[].project.slug'
}
contract_run jsw-api playground playground_reads
# A lead's subagent linked to a playground: what playground agent posts and prints (a line only when its literal is there).
playground_agent_reads() {
  local f="$P/jsw.sh"
  grep -qF '_call POST "/api/v1/playgrounds/$id/agents/"' "$f" && echo 'POST /api/v1/playgrounds/<id>/agents/'
  grep -qF "'{agent: \$a} + (if \$s == \"\" then {} else {session: \$s} end)'" "$f" && echo 'sends .agent .session'
  grep -qF "'{linked, playground, agent: (.agent | {id, session, description, state, model, cost_usd})}'" "$f" \
    && echo 'reads .linked .playground .agent.id .agent.session .agent.description .agent.state .agent.model .agent.cost_usd'
}
contract_run jsw-api playground-agent playground_agent_reads
# JSW-127: the lead's writes on a backlog item, each route, what it sends, and the item it prints as the app answers it
# (a line only when its literal is there).
backlog_reads() {
  local f="$P/jsw.sh" patch=0
  grep -qF '_call PATCH "$base/items/$id/" "$body"; _out' "$f" && patch=1
  [ "$patch" = 1 ] && echo 'PATCH /api/v1/projects/<slug>/backlog/items/<id>/'
  grep -qF -- '--title|--what|--why|--urgency|--impact) body=$(_put "$body" "${1#--}" "$2")' "$f" \
    && grep -qF "body=\$(jq -c '. + {refs: []}' <<<\"\$body\")" "$f" && grep -qF "'. + {add_refs: \$r}'" "$f" \
    && echo 'sends .title .what .why .urgency .impact .refs .add_refs'
  [ "$patch" = 1 ] && echo 'reads .id .title .refs .history'
  grep -qF '_call POST "$base/items/$1/merge/" "$(jq -nc --arg i "$3" '"'"'{into: ($i | tonumber)}'"'"')"; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/projects/<slug>/backlog/items/<id>/merge/' 'sends .into' 'reads .status .merged_into'
  grep -qF '_call POST "$base/items/$1/reject/" "$(jq -nc --arg r "$3" '"'"'{reason: $r}'"'"')"; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/projects/<slug>/backlog/items/<id>/reject/' 'sends .reason' 'reads .status .reject_reason'
  grep -qF '_call POST "$base/items/$1/reopen/" '"'{}'"'; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/projects/<slug>/backlog/items/<id>/reopen/' 'reads .status'
  grep -qF '_call POST "$base/items/$1/done/" "$(jq -nc --arg k "$3" '"'"'{issue: $k}'"'"')"; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/projects/<slug>/backlog/items/<id>/done/' 'sends .issue' 'reads .status .issue_keys .issues'
}
contract_run jsw-api backlog backlog_reads
# Backlog 1020: an item's tags and the project's list of them (a line only when its literal is there).
backlog_tags_reads() {
  local f="$P/jsw.sh" at='/api/v1/projects/<slug>/backlog'
  grep -qF -- '--status|--urgency|--impact|--source|--tag|--q) k="${1#--}"; q="$q&$k=$(_enc "${2-}")"' "$f" \
    && printf '%s\n' "GET $at/items/?tag=<tag>" 'reads .items[].tags'
  grep -qF "'. + {tags: \$t}' <<<\"\$body\"" "$f" && printf '%s\n' "POST $at/items/" 'sends .title .tags' 'reads .id .tags'
  grep -qF "'. + {add_tags: \$t}'" "$f" && grep -qF "'. + {remove_tags: \$t}'" "$f" \
    && printf '%s\n' "PATCH $at/items/<id>/" 'sends .add_tags .remove_tags' 'reads .tags'
  grep -qF '_backlog_tags "$base/tags" "$@"' "$f" || return 0
  grep -qF '"") _call GET "$base/"; _out ;;' "$f" \
    && printf '%s\n' "GET $at/tags/" 'reads .tags[].name .tags[].open .tags[].total'
  grep -qF '_call POST "$base/" "$(jq -nc --arg n "$name" '"'"'{name: $n}'"'"')"' "$f" \
    && printf '%s\n' "POST $at/tags/" 'sends .name' 'reads .tags[].name'
  grep -qF '_call PATCH "$base/$(_enc "$1")/" "$(jq -nc --arg n "$2" '"'"'{name: $n}'"'"')"; _out' "$f" \
    && printf '%s\n' "PATCH $at/tags/<tag>/" 'sends .name' 'reads .tags[].name'
  grep -qF '_call POST "$base/$(_enc "$1")/merge/" "$(jq -nc --arg i "$3" '"'"'{into: $i}'"'"')"; _out' "$f" \
    && printf '%s\n' "POST $at/tags/<tag>/merge/" 'sends .into' 'reads .tags[].name'
  grep -qF '_call DELETE "$base/$(_enc "$1")/"; _out' "$f" \
    && printf '%s\n' "DELETE $at/tags/<tag>/" 'reads .tags[].name'
}
contract_run jsw-api backlog-tags backlog_tags_reads
# run show: the run's detail, printed whole (jsw names the subagents in its help).
run_show_reads() {
  local f="$P/jsw.sh"
  grep -qF 'show) [ $# -eq 1 ] || usage; _int RUN "$1"; _call GET "/api/v1/runs/$1/"; _out; return ;;' "$f" && echo 'GET /api/v1/runs/<id>/'
  grep -qF 'subagents it went on without (unfinished_subagents)' "$f" && grep -qF 'it goes on (go_on: {from, how, refused}' "$f" \
    && echo 'reads .id .status .outcome .report .unfinished_subagents .go_on'
}
contract_run jsw-api run-show run_show_reads
# JSW-177: run cancel and run resume, each through its run's project; and what run executor|reviewer reads of go_on.
run_cancel_reads() {
  local f="$P/jsw.sh"
  grep -qF 'cancel) cmd_run_cancel "$@"; return ;;' "$f" && echo 'GET /api/v1/runs/<id>/'
  grep -qF "slug=\$(jq -r '.project // empty' \"\$RESP_FILE\")" "$f" && echo 'reads .project'
  grep -qF "_call POST \"/api/v1/projects/\$(_enc \"\$slug\")/runs/\$id/cancel/\" '{}'" "$f" && echo 'POST /api/v1/projects/<slug>/runs/<id>/cancel/'
  grep -qF "cancelled, \`finished\` null while" "$f" && echo 'reads .id .status .error .finished'
}
contract_run jsw-api run-cancel run_cancel_reads
run_resume_reads() {
  local f="$P/jsw.sh"
  grep -qF "how=\$(jq -r '.go_on.how // empty' <<<\"\$prev\"); refused=\$(jq -r '.go_on.refused // empty' <<<\"\$prev\")" "$f" \
    && printf '%s\n' 'GET /api/v1/issues/<KEY>/work/' 'reads .runs.executor[0].go_on.how .runs.executor[0].go_on.refused'
  grep -qF 'resume) cmd_run_resume "$@"; return ;;' "$f" && grep -qF "old=\$(jq -c '.ended_long_ago // empty' \"\$RESP_FILE\")" "$f" \
    && printf '%s\n' 'GET /api/v1/runs/<id>/' 'reads .project .ended_long_ago'
  grep -qF '_call POST "/api/v1/projects/$(_enc "$slug")/runs/$id/resume/" "$(printf' "$f" && echo 'POST /api/v1/projects/<slug>/runs/<id>/resume/'
  grep -qF '{now: $n} + (if . == "" then {} else {note: .} end) + (if $a then {anyway: true} else {} end)' "$f" \
    && printf '%s\n' 'sends .now .note .anyway' 'reads .id .status .revises'
}
contract_run jsw-api run-resume run_resume_reads
# JSW-128: run relink, its run's project from the run's detail, then the relink route, printed as the app answers it.
relink_reads() {
  local f="$P/jsw.sh"
  grep -qF 'relink) cmd_run_relink "$@"; return ;;' "$f" && echo 'GET /api/v1/runs/<id>/'
  grep -qF "slug=\$(jq -r '.project // empty' \"\$RESP_FILE\")" "$f" && echo 'reads .project'
  grep -qF "_call POST \"/api/v1/projects/\$(_enc \"\$slug\")/runs/\$id/relink/\" '{}'" "$f" && echo 'POST /api/v1/projects/<slug>/runs/<id>/relink/'
  grep -qF "with \`relinked\`: what it read" "$f" && echo 'reads .id .issue_keys .prs .pr_url .relinked'
}
contract_run jsw-api relink relink_reads
# Backlog 49: login --request, what it sends and keeps; login --wait, the state and the token (a line only when its
# literal is there).
login_request_reads() {
  local f="$P/jsw.sh"
  grep -qF '_call POST /api/v1/agent/requests/ "$body"' "$f" && echo 'POST /api/v1/agent/requests/'
  grep -qF '.session | {again: true, label: .label, scopes, lane, hours:' "$f" && grep -qF "'. + {replaces: \$was[0].secret}'" "$f" \
    && echo 'sends .again .label .scopes .lane .hours .replaces'
  grep -qF "\$(jq -r '.request.web' \"\$RESP_FILE\")" "$f" && grep -qF "'.secret as \$s | .request" "$f" \
    && grep -qF '{link: ($w + .path), check, label: .label, scopes, lane, hours, left_out, minutes, expires_at, conversation: $c, request: .id,' "$f" \
    && echo 'reads .secret .request.id .request.check .request.label .request.scopes .request.lane .request.hours .request.left_out .request.minutes .request.expires_at .request.path .request.web'
  grep -qF '_request POST /api/v1/agent/requests/state/ "$ask"' "$f" && echo 'POST /api/v1/agent/requests/state/'
  grep -qF "ask=\$(jq -c '{secret, wait: 25}' \"\$f\")" "$f" && echo 'sends .secret .wait'
  grep -qF "state=\$(jq -r '.state // empty' \"\$RESP_FILE\"" "$f" && echo 'reads .state'
  grep -qF '_request POST /api/v1/agent/requests/collect/ "$take"' "$f" && echo 'POST /api/v1/agent/requests/collect/'
  grep -qF "take=\$(jq -c '{secret}' \"\$f\")" "$f" && echo 'sends .secret'
  grep -qF "conversation: \$c, token: .token, session: .session}'" "$f" && echo 'reads .token .session'
  grep -qF '[Xx]-[Jj][Ss][Ww]-[Ee][Nn][Dd][Ss]-[Ii][Nn]:' "$f" && echo 'header X-Jsw-Ends-In'
}
contract_run jsw-api login-request login_request_reads
# Backlog 992: the lead's open threads, each route, what it sends and what the help and the lead skill say it answers (a
# line only when its literal is there).
lead_threads_reads() {
  local f="$P/jsw.sh" s="$P/../../../lead/SKILL.md" three=0
  grep -qF '_call GET "$base/${status:+?status=$(_enc "$status")}"; _out' "$f" && grep -qF 'local base=/api/v1/agent/lead/threads ' "$f" \
    && echo 'GET /api/v1/agent/lead/threads/?status=<status>'
  grep -qF '{changed, threads, counts}' "$f" && grep -qF '`number`, `id`, `change`' "$s" \
    && grep -qF '`text`, `waits_on`' "$s" && grep -qF '`may_be_finished`' "$s" \
    && echo 'reads .changed[].number .changed[].id .changed[].change .threads[].id .threads[].text .threads[].waits_on .threads[].link .threads[].may_be_finished .counts'
  grep -qF '_call POST "$base/read/" "$(jq -nc '"'"'{changes: ($ARGS.positional | map(tonumber))}'"'"' --args "$@")"; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/agent/lead/threads/read/' 'sends .changes' 'reads .read .unread'
  grep -qF -- '--text|--ref) body=$(_put "$body" "${1#--}" "$2")' "$f" && grep -qF -- '--waits-on)   body=$(_put "$body" waits_on "$2")' "$f" && three=1
  grep -qF '_call POST "$base/" "$body"' "$f" && [ "$three" = 1 ] \
    && printf '%s\n' 'POST /api/v1/agent/lead/threads/' 'sends .text .waits_on .ref' 'reads .id .status'
  grep -qF '_call PATCH "$base/$id/" "$body"' "$f" && [ "$three" = 1 ] \
    && printf '%s\n' 'PATCH /api/v1/agent/lead/threads/<id>/' 'sends .text .waits_on .ref' 'reads .id .status'
  grep -qF '_call POST "$base/$id/close/" "$body"; _out' "$f" && grep -qF -- '--ending)      body=$(_put "$body" ending "$2")' "$f" \
    && printf '%s\n' 'POST /api/v1/agent/lead/threads/<id>/close/' 'sends .ending' 'reads .id .status .ending'
  grep -qF '_call POST "$base/$1/reopen/" '"'{}'"'; _out' "$f" \
    && printf '%s\n' 'POST /api/v1/agent/lead/threads/<id>/reopen/' 'reads .id .status'
  grep -qF '[Xx]-[Jj][Ss][Ww]-[Tt][Hh][Rr][Ee][Aa][Dd][Ss]-[Cc][Hh][Aa][Nn][Gg][Ee][Dd]:' "$f" && echo 'header X-Jsw-Threads-Changed'
}
contract_run jsw-api lead-threads lead_threads_reads
# Jobs version 2: each machine verb's route, what it sends and what it reads (a line only when its literal is there; a
# job the app answers is printed whole, so its keys are the ones machine wait reads and the help names).
machine_reads() {
  local f="$P/jsw.sh" start=0 answer=0
  grep -qF '_call GET "/api/v1/machines/"; _out ;;' "$f" && echo 'GET /api/v1/machines/'
  grep -qF "first(.machines[] | select(.name == \$n)) | .starts_as // {}" "$f" && echo 'reads .machines[].name .machines[].starts_as .machines[].error'
  grep -qF '_call POST "/api/v1/projects/$slug/machine-jobs/" "$body"; _out ;;' "$f" && start=1
  [ "$start" = 1 ] && echo 'POST /api/v1/projects/<slug>/machine-jobs/'
  grep -qF "'{machine: \$n, input: (" "$f" && echo 'sends .machine .input'
  [ "$start" = 1 ] && echo 'reads .id .status .at .card'
  grep -qF '_call GET "/api/v1/projects/$slug/machine-jobs/"; _out' "$f" \
    && printf '%s\n' 'GET /api/v1/projects/<slug>/machine-jobs/' 'reads .jobs[].id .jobs[].project'
  grep -qF '_call GET "/api/v1/machine-jobs/?waiting=1"' "$f" && echo 'GET /api/v1/machine-jobs/?waiting=1'
  grep -qF '.jobs |= map(select(.project == $p))' "$f" && echo 'reads .jobs[].id .jobs[].project .jobs[].card.id .jobs[].card.answers'
  grep -qF '_call POST "/api/v1/machine-jobs/cards/$card/answer/" "$(jq -nc' "$f" && answer=1
  [ "$answer" = 1 ] && echo 'POST /api/v1/machine-jobs/cards/<card>/answer/'
  grep -qF "'{answer: \$a} + (if \$n" "$f" && grep -qF '{note: $n}' "$f" && grep -qF '{data: $d}' "$f" \
    && grep -qF '{relayed: true}' "$f" && echo 'sends .answer .note .data .relayed'
  [ "$answer" = 1 ] && echo 'reads .id .status .at .card'
  grep -qF '_call GET "/api/v1/machine-jobs/$1/"; _out' "$f" && echo 'GET /api/v1/machine-jobs/<id>/'
  grep -qF 'elif $u == "card" and .card != null then "card"' "$f" && echo 'reads .id .status .at .card .blocks .steps .output'
  grep -qF '/api/v1/events/?subject=MachineJob:$id&after=$after' "$f" && echo 'event machine_job.moved .payload.to'
  grep -qF '_call POST "/api/v1/machine-jobs/$1/$verb/" '"'{}'"'; _out ;;' "$f" && grep -qE '^    cancel\|retry\)$' "$f" \
    && printf '%s\n' 'POST /api/v1/machine-jobs/<id>/cancel/' 'reads .id .status' 'POST /api/v1/machine-jobs/<id>/retry/'
}
contract_run jsw-api machine machine_reads

# The credential profile, as the app writes it: the plugin's reader reads every key from it.
PROFILES="$XDG_CONFIG_HOME/jira-sdlc/profiles"; mkdir -p "$PROFILES"; chmod 700 "$XDG_CONFIG_HOME/jira-sdlc" "$PROFILES"
C="$LAB/cproj"; mkdir -p "$C/.jst"; git -C "$C" init -q; git -C "$C" remote add origin git@github.com:acme/app.git
cp "$J/.jst/jira-sdlc-tools.env" "$J/.jst/.gitignore" "$C/.jst/"
for c in $(cases credential-profile); do
  name="contract-$c"; ( umask 077; contract_body credential-profile "$c" > "$PROFILES/$name.env" )
  printf 'JST_CREDENTIALS = %s\n' "$name" > "$C/.jst/jira-sdlc-tools.local.env"
  got=$( cd "$C" && . "$P/_jst_root.sh" && . "$P/_jst_config.sh" && jst_config_init && jst_cred_resolve && echo "source=$JST_CRED_SOURCE" \
    && for k in $JST_CRED_KEYS; do printf '%s = %s\n' "$k" "$(jst_cred "$k")"; done )
  got=$(printf '%s\n' "$got" | sed 's/ = /=/' | sort)
  want=$( (printf 'source=profile\n'; contract_body credential-profile "$c" | grep -E '^(JIRA_|GITHUB_PAT_TOKEN)' | sed 's/[[:space:]]*=[[:space:]]*/=/') | sort)
  if [ "$got" = "$want" ]; then ok "contract credential-profile/$c: read as written"
  else no "contract credential-profile/$c: the reader doesn't read it as written"; diff <(echo "$want") <(echo "$got") | sed 's/^/        /'; fi
  printf 'credential-profile\t%s\t%s\n' "$c" "$([ "$got" = "$want" ] && echo ok || echo FAIL)" >> "$CONTRACT_LOG"
done

# The local env template onboarding copies: every key the app reads is in it, as a placeholder: `set` on a KEY= line,
# `commented` only on a `# KEY=` line, no line setting it (JSW-71: a project made from it runs on its profile).
TPL="$PLUGIN/skills/_shared/templates/jira-sdlc-tools.local.env.example"
for c in $(cases env-template); do
  case "$c" in set) want='^%s=' ;; commented) want='^# %s=' ;; *) no "contract env-template/$c: no such kind of key"; continue ;; esac
  bad=$(contract_body env-template "$c" | while read -r k; do
    [ -n "$k" ] || continue
    # shellcheck disable=SC2059  # the format is the case's pattern
    grep -qE "$(printf "$want" "$k")" "$TPL" || echo "$k"
    [ "$c" = commented ] && grep -qE "^[[:space:]]*$k[[:space:]]*=" "$TPL" && echo "$k(set)"
  done)
  [ -z "$bad" ] && ok "contract env-template/$c: every key in the template, as the case says" || no "contract env-template/$c: not so in the template: $bad"
  printf 'env-template\t%s\t%s\n' "$c" "$([ -z "$bad" ] && echo ok || echo FAIL)" >> "$CONTRACT_LOG"
done
cmp -s "$TPL" "$ROOT/.jst/jira-sdlc-tools.local.env.example" && ok "env-template: the repo-root copy is identical" \
  || no "env-template: .jst/jira-sdlc-tools.local.env.example differs from the plugin's template (AGENTS.md: they stay identical)"

# The stack's values (JSW-148, JSW-151): the stack plugin's stack-conf cases (its contracts/stack-conf.txt, stack
# contract 4) through jira-sdlc's readers: _jst_config.sh's stackconf_read block, byte-identical to the stack plugin's
# _stack.sh's (and so read by jst_branches and jst_members alike), and _jst_config.ps1's Read-JstStackConf (pwsh, when
# installed: GitHub's runners have it). The web app's core/stack_conf.py reads the same cases (test_contracts.py).
SCC="$ROOT/scripts/lib/stack-conf-cases.sh"
while IFS= read -r line; do
  case $line in "ok "*) ok "_jst_config.sh: ${line#ok }" ;; *) no "_jst_config.sh: ${line#FAIL }" ;; esac
done < <(bash "$SCC" "$P/_jst_config.sh"; bash "$SCC" --same "$ROOT/plugins/stack/skills/_shared/scripts/_stack.sh" "$P/_jst_config.sh")
SB="$LAB/sconf"; mkdir -p "$SB/stack.d"
cp "$ROOT/plugins/stack/skills/_shared/examples/vite-spa/stack.d/stack.conf" "$SB/stack.d/stack.conf"
got=$( cd "$SB" && . "$P/_jst_root.sh" && . "$P/_jst_config.sh" && jst_config_init "$SB" && jst_branches && jst_members \
  && printf '%s %s [%s]' "$JST_BASE" "$JST_PROD" "$JST_MEMBER_LIST" )
[ "$got" = "development main []" ] && ok "jst_branches and jst_members read stack.d/stack.conf" \
  || no "jst_branches and jst_members read stack.d/stack.conf as '$got', not 'development main []'"
rm "$SB/stack.d/stack.conf"; printf 'Members: none\nBranches: . base=development production=main\n' > "$SB/stack.d/STACK.md"
got=$( cd "$SB" && . "$P/_jst_root.sh" && . "$P/_jst_config.sh" && jst_config_init "$SB" && { jst_branches || printf '%s|' "$JST_BR_ERR"; jst_members || printf '%s' "$JST_MEMBERS_ERR"; } )
case "$got" in *"/stack:survey"*"|"*"/stack:survey"*) ok "jst_branches and jst_members: no stack.d/stack.conf is refused, naming /stack:survey (STACK.md's old lines never read)" ;;
  *) no "jst_branches and jst_members: no stack.d/stack.conf read as '$got'" ;; esac
if command -v pwsh >/dev/null 2>&1; then
  SP="$LAB/sconf-ps"; mkdir -p "$SP"
  for c in $(bash "$SCC" --cases); do bash "$SCC" --body "$c" > "$SP/$c.conf"; done
  pwsh -NoProfile -File "$ROOT/scripts/lib/stack-conf-cases.ps1" "$SP" "$PLUGIN/skills/_shared/scripts/win" > "$SP/got" 2>&1
  for c in $(bash "$SCC" --cases); do
    want=$(bash "$SCC" --want "$c"); got=$(sed -n "s/^$c //p" "$SP/got")
    [ "$got" = "$want" ] && ok "_jst_config.ps1: stack-conf/$c: $want" || no "_jst_config.ps1: stack-conf/$c: read as '$got', not '$want'"
  done
  case "$(sed -n 's/^nofile //p' "$SP/got")" in *"/stack:survey"*) ok "_jst_config.ps1: no stack.d/stack.conf is refused, naming /stack:survey" ;;
    *) no "_jst_config.ps1: no stack.d/stack.conf read as '$(sed -n 's/^nofile //p' "$SP/got")'" ;; esac
else
  echo "  skip  _jst_config.ps1's stack-conf cases: no pwsh here (CI's runners have it)"
fi

# The story machine's declarations (JSW-103), as a reader outside the plugin would read them: `format` lists the keys each part of a declaration
# may have (every key the declarations use is one); `layerN-facts` every fact layerN.json's conditions read, no more.
RULES="$P/machine/rules"
for c in $(cases machine-rules); do
  case "$c" in
    format)
      bad=$(jq -rn --rawfile want <(contract_body machine-rules format) '
        ($want | split("\n") | map(select(test(": ")) | split(": ") | {(.[0]): (.[1] | split(" "))}) | add) as $w
        | def conds: if type == "object" then ., ((.all // .any // [.not // empty])[] | conds) else empty end;
          def extra($part; $o): ($o | keys - ($w[$part] // [])) | select(length > 0) | "\($part): \(join(" "))";
        [inputs] | .[] | extra("declaration"; .), (.states[] | extra("state"; .)), (.actions[] | extra("action"; .)),
          (.lists[] | extra("list"; .), (.rules[] | extra("rule"; .), (.when | conds | extra("condition"; .)))),
          (.annotations[] | extra("annotation"; .), (.when | conds | extra("condition"; .)))' "$RULES"/*.json | sort -u | paste -sd';' -) ;;
    *-facts)
      f="$RULES/${c%-facts}.json"
      [ -f "$f" ] || { no "contract machine-rules/$c: no $f"; continue; }
      read_=$(jq -r 'def facts: if type == "string" then . elif type == "object" then ((.all // .any // [.not // empty])[] | facts) else empty end;
                     [.lists[].rules[].when, .annotations[].when | facts] | unique | .[]' "$f")
      bad=$(diff <(contract_body machine-rules "$c" | sed '/^$/d' | cut -f1 | sort -u) <(printf '%s\n' "$read_") | grep '^[<>]' | paste -sd' ' -)
      [ -z "$bad" ] || bad="$bad (< the contract only, > the rules only)" ;;
    *) no "contract machine-rules/$c: no such case"; continue ;;
  esac
  [ -z "$bad" ] && ok "contract machine-rules/$c: as the declarations have it" || no "contract machine-rules/$c: not so in the declarations: $bad"
  printf 'machine-rules\t%s\t%s\n' "$c" "$([ -z "$bad" ] && echo ok || echo FAIL)" >> "$CONTRACT_LOG"
done

# --- the checks that build repos.sh's and statuscheck's fixtures ---------------------------
# The three run at once (JSW-89: the contracts job's time is the slowest of them, check-machine's, not their sum): each in
# its own scratch lab, each case's line appended to CONTRACT_LOG in one short write.
if [ -n "$DELEGATE" ]; then
  RUNS="check-repos check-credentials check-machine"; [ -z "$MACHINE_LOGS" ] || RUNS="check-repos check-credentials"
  for s in $RUNS; do
    ( bash "$ROOT/scripts/$s.sh" > "$LAB/$s.out" 2>&1; echo "$?" > "$LAB/$s.rc" ) &
  done
  wait
  if [ -n "$MACHINE_LOGS" ]; then   # check-machine.sh's parts ran in their own jobs: their logs, every declared part's
    echo "3. (via scripts/check-machine.sh's parts: their logs in $MACHINE_LOGS)"
    parts=$(sed -n "/^read -r -d '' MACHINE_PARTS/,/^PARTS\$/p" "$ROOT/scripts/check-machine.sh" | sed -n 's/^\([a-z-]*\): .*/\1/p')
    [ -n "$parts" ] || no "check-machine.sh declares no part (MACHINE_PARTS)"
    for p in $parts; do
      if [ -f "$MACHINE_LOGS/contract-$p.log" ]; then cat "$MACHINE_LOGS/contract-$p.log" >> "$CONTRACT_LOG"; ok "check-machine.sh part $p: its log"
      else no "check-machine.sh part $p: no log ($MACHINE_LOGS/contract-$p.log): its job didn't run, or wrote none"; fi
    done
  fi
  for s in $RUNS; do
    echo "3. (via scripts/$s.sh)"
    if [ "$(cat "$LAB/$s.rc" 2>/dev/null)" = 0 ]; then ok "scripts/$s.sh passes"
    else no "scripts/$s.sh fails:"; grep -E '^  FAIL|^[^ ]' "$LAB/$s.out" | tail -40 | sed 's/^/      /'; fi
  done
fi

# --- 4. coverage -------------------------------------------------------------------------------
echo "4. every case was produced and matched"
for n in "${NAMES[@]}"; do
  kind=$(hdr "$n" kind); [ "$kind" = marker ] && continue
  planned "$n" && continue   # nothing produces a planned contract's cases yet
  by=$(hdr "$n" checked-by); by=${by%% *}
  if [ -z "$DELEGATE" ] && [ "$by" != scripts/check-contracts.sh ]; then continue; fi
  for c in $(cases "$n"); do
    st=$(awk -F'\t' -v n="$n" -v c="$c" '$1 == n && $2 == c { print $3 }' "$CONTRACT_LOG" | sort -u | tr '\n' ' ')
    case "$st" in "ok ") ok "$n/$c" ;; "") no "$n/$c: no check produced this case ($by)" ;; *) no "$n/$c: $st" ;; esac
  done
done

echo
[ ${#PLANNED[@]} -eq 0 ] || echo "planned, not built yet (checked as files only): ${PLANNED[*]}"
echo "check-contracts: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
