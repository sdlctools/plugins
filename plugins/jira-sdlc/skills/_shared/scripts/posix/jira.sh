#!/usr/bin/env bash
# jira.sh — direct Jira Cloud REST v3 client.
#
# Design & rationale:  https://sdlctools.github.io/plugins/docs/rest-client-design
# Live-verified call shapes + status codes:  https://sdlctools.github.io/plugins/docs/acli-to-rest-api-migration
#
# Four layers (see the design doc):
#   L1 config    — env files, --role→credential, cloud-id (cached), ADF encode, email→accountId
#   L2 transport — _request(): the single curl choke point; HTTP status → semantic exit code
#   L3 ops       — issue_view / issue_create / transition_to / …  (extend HERE)
#   L4 dispatch  — arg parsing + subcommand routing (bottom of file)
#
# Auth is per-request Basic (no login, no stored credential, no global state):
# --role is REQUIRED and picks which <ROLE>_EMAIL/<ROLE>_TOKEN pair the call
# uses. There is no default account and no fallback — each of the three roles
# supplies its own email AND token, so an unset pair is an error rather than a
# silent borrow of someone else's identity. Every credential swap stays
# request-scoped instead of touching any persisted, global login state.
#
# Output contract:  read ops print raw JSON on stdout (caller jq's it); write ops
# print nothing on success (REST returns 204, empty). Errors → stderr.
# Exit codes:  0 ok · 1 transport · 2 usage · 3 auth(401) · 4 not-found/perm(404)
#              · 5 validation(400) · 6 forbidden(403) · 7 unexpected · 8 no such transition
#              · 9 incomplete: a paged read (issue search, comment list) that Jira didn't
#                answer to its end by its own sign (stories-spec.md §3 principle 9, §12):
#                never read as "that's all"
#
# PowerShell twin: ../win/jira.ps1 (contract pair — same args/output/exit codes;
# edit one, edit the other). Live smoke tests: jira.test.sh / ../win/jira.test.ps1.
#
# comment add refuses (exit 2) a body file an older run left under one of the skills' old names (_jst_body.sh).
#
# contract: jira-links (contracts/jira-links.txt): issue link add|remove|list: a story's "depends on" edges (JSW-72), read by jira-sdlc-web core/stories.py (parse_links).
# contract: jira (contracts/jira.txt): read by jira-sdlc-web core/jira_sync.py (run_jira, jira_get), core/issue_review.py (_jira, _read, _json, save_edits, approve).
# A change to a contract's output is a change to both members (this plugin and jira-sdlc-web), made in one issue, with its file.

set -u
. "$(dirname "${BASH_SOURCE[0]}")/_jst_root.sh"   # jst_root: the project root, even from inside a member submodule
. "$(dirname "${BASH_SOURCE[0]}")/_jst_config.sh" # jst_cfg / jst_cred: the one config + credentials reader
. "$(dirname "${BASH_SOURCE[0]}")/_jst_body.sh"   # jst_old_body: a body file an older run left
. "$(dirname "${BASH_SOURCE[0]}")/_jst_text.sh"   # jst_json_text: a person's text into JSON, undamaged

EX_OK=0; EX_ERR=1; EX_USAGE=2; EX_AUTH=3; EX_NOTFOUND=4
EX_VALIDATION=5; EX_FORBIDDEN=6; EX_UNEXPECTED=7; EX_NOTRANSITION=8; EX_INCOMPLETE=9

# Globals populated by _ready (L1).
_ROLE="${JIRA_ROLE:-}"; _CRED=""; _SITE=""; _CLOUD_ID=""; _BASE=""; RESP_FILE=""

die() { local code=$1; shift; printf 'jira: %s\n' "$*" >&2; exit "$code"; }

usage() {
  cat >&2 <<'EOF'
usage: jira.sh --role assigner|executor|reviewer <command>

  whoami                                         who this credential authenticates as
  project exists  <KEY>                          is the project visible to this account?
  issue view      <KEY> [--fields a,b,c]         get an issue (raw JSON on stdout)
  issue create    --project K --type T --summary S
                  [--parent K] [--assignee email|@me]
                  [--desc-file FILE | --adf-file FILE]   -> prints the new key
                  [--create-key K]               idempotent: the issue labelled jsw-key-K, when one
                                                 exists, is printed instead of making another
  issue edit      <KEY> [--summary S]
                  [--desc-file FILE | --adf-file FILE]   replace summary and/or description
                  [--parent K | --no-parent]             set or clear its parent (an Epic, for a
                                                         Story/Task/Bug: its epic)
  issue transition <KEY> --to "In Review"        transition by target status name
  issue assign     <KEY> (--to email|@me | --remove)
  issue comment add  <KEY> (--body-file FILE | --adf-file FILE)
  issue comment list <KEY>                       raw JSON on stdout; every page, checked against total
  issue comment delete <KEY> <ID>                a comment this role's own account wrote; another's is refused
  issue search    --jql JQL [--fields a,b,c] [--reconcile id,id]
                  every page to isLast: {"issues":[…],"isLast":true} on stdout, exit 9 unless complete
  issue attach    <KEY> <FILE>                       upload a file attachment
  issue delete     <KEY> [--with-subtasks]
  issue link add    <KEY> (--blocks K | --blocked-by K)   a "Blocks" link; nothing when it exists
  issue link remove <KEY> (--blocks K | --blocked-by K)   delete that link (exit 4 when none)
  issue link list   <KEY>                {"key","blocks":[…],"blocked_by":[…]} on stdout
  raw <METHOD> </PATH> [--data-file FILE]        escape hatch; PATH is under /rest/api/3 (e.g. /myself)

--desc-file/--body-file take PLAIN TEXT (one ADF paragraph per non-blank line).
--adf-file takes a bare ADF "doc" object (rich formatting you built yourself).
EOF
  exit "$EX_USAGE"
}

# ─── Layer 1: config resolution ─────────────────────────────────────────────

# Config and credentials come from _jst_config.sh, the one reader: plain keys
# local-over-team, the credential group from one source (the project's own
# .jst/, or a credential profile), never mixed per key.

_urlenc() { jq -rn --arg v "$1" '$v|@uri'; }

# Resolve the <role> credential pair. Role-scoped only: each role needs BOTH its
# own email and its own token, with no default account to fall back to.
_resolve_cred() {
  local prefix="" email="" token=""
  case "$_ROLE" in
    executor) prefix=JIRA_EXECUTOR ;;
    assigner) prefix=JIRA_ASSIGNER ;;
    reviewer) prefix=JIRA_REVIEWER ;;
    "")  die "$EX_USAGE" "--role is required — one of assigner|executor|reviewer" ;;
    *) die "$EX_USAGE" "role must be executor|assigner|reviewer (got '$_ROLE')" ;;
  esac
  jst_cred_resolve || die "$EX_ERR" "$JST_CRED_ERR — $JST_CRED_FIX."
  email=$(jst_cred "${prefix}_EMAIL" || true)
  token=$(jst_cred "${prefix}_TOKEN" || true)
  [ -n "$email" ] || die "$EX_ERR" "no email for role '$_ROLE' — set ${prefix}_EMAIL in $JST_CRED_WHERE."
  [ -n "$token" ] || die "$EX_ERR" "no token for role '$_ROLE' — set ${prefix}_TOKEN in $JST_CRED_WHERE (raw API token value, not a path)."
  _CRED="$email:$token"
}

# Cloud id never changes per site but _edge/tenant_info is a network hop, so cache it.
_resolve_cloud_id() {
  local dir file
  dir="${XDG_CACHE_HOME:-$HOME/.cache}/jira-sdlc"
  file="$dir/$_SITE.cloudid"
  if [ -s "$file" ]; then _CLOUD_ID=$(cat "$file"); return 0; fi
  _CLOUD_ID=$(curl -fsSL --max-time 30 "https://$_SITE/_edge/tenant_info" 2>/dev/null | jq -r '.cloudId // empty') \
    || die "$EX_ERR" "could not reach https://$_SITE/_edge/tenant_info to resolve the cloud id."
  [ -n "$_CLOUD_ID" ] || die "$EX_ERR" "cloud id not found for site '$_SITE'."
  mkdir -p "$dir" 2>/dev/null && printf '%s' "$_CLOUD_ID" > "$file" 2>/dev/null || true
}

_ready() {
  command -v curl >/dev/null 2>&1 || die "$EX_ERR" "curl is required but not installed."
  command -v jq   >/dev/null 2>&1 || die "$EX_ERR" "jq is required but not installed."
  jst_config_init
  _SITE=$(jst_cfg JIRA_ACCOUNT_URL || true); _SITE="${_SITE#*://}"
  [ -n "$_SITE" ] || die "$EX_ERR" "JIRA_ACCOUNT_URL is unset — set it in .jst/$JST_TEAM_ENV_NAME (the project's site; .jst/$JST_LOCAL_ENV_NAME may override it)."
  _resolve_cred
  _resolve_cloud_id
  _BASE="https://api.atlassian.com/ex/jira/$_CLOUD_ID/rest/api/3"
  RESP_FILE=$(mktemp "${TMPDIR:-/tmp}/jira-resp.XXXXXX"); trap 'rm -f "$RESP_FILE"' EXIT
}

# Plain-text FILE → a bare ADF "doc" object on stdout (one paragraph per non-blank line).
_text_to_adf_doc() {
  local text
  text=$(jst_json_text "$1") || return
  jq '{type:"doc",version:1,content:[splits("\n")|select(length>0)
       |{type:"paragraph",content:[{type:"text",text:.}]}]}' <<<"$text"
}

# email → accountId (stdout). '@me' short-circuits to the caller's own id.
_account_id_for() {
  if [ "$1" = "@me" ]; then
    _request GET "/myself" || return
    jq -r '.accountId' "$RESP_FILE"; return
  fi
  _request GET "/user/search?query=$(_urlenc "$1")" || return
  local id; id=$(jq -r '.[0].accountId // empty' "$RESP_FILE")
  [ -n "$id" ] || { printf 'jira: no Jira account found for "%s"\n' "$1" >&2; return "$EX_NOTFOUND"; }
  printf '%s' "$id"
}

# ─── Layer 2: transport core (the single curl choke point) ──────────────────

# _curl_auth <curl arguments…> — curl with the role's credential, which goes in
# on stdin as a curl config (-K -) and never on curl's command line: an argv is
# readable by every local process (/proc/<pid>/cmdline), the web app's Jira sync
# included (JSW-71). printf is a builtin, so the value is in no argv here either.
# Both transport calls (_request, op_issue_attach) go through it; no -u anywhere.
_curl_auth() {
  local c=${_CRED//\\/\\\\}; c=${c//\"/\\\"}
  printf 'user = "%s"\n' "$c" | curl -K - "$@"
}

# _request METHOD PATH [JSON_BODY]   body → $RESP_FILE; returns a semantic exit code.
_request() {
  local method=$1 path=$2 body=${3-} code
  local -a c=(_curl_auth -sS --max-time 60 -H "Accept: application/json"
              -X "$method" -o "$RESP_FILE" -w '%{http_code}')
  [ -n "$body" ] && c+=(-H "Content-Type: application/json" --data "$body")
  code=$("${c[@]}" "$_BASE$path") || { echo "jira: transport error (curl failed) on $method $path" >&2; return "$EX_ERR"; }
  case "$code" in
    2??) return "$EX_OK" ;;
    400) _fail "$EX_VALIDATION" "$code" "validation — bad body / unknown field or issue type" ;;
    401) _fail "$EX_AUTH"       "$code" "unauthorized — token stale/invalid for role '$_ROLE'" ;;
    403) _fail "$EX_FORBIDDEN"  "$code" "forbidden — permission" ;;
    404) _fail "$EX_NOTFOUND"   "$code" "not found (or no permission — Jira masks 403 as 404)" ;;
    *)   _fail "$EX_UNEXPECTED" "$code" "unexpected status" ;;
  esac
}
_fail() {
  printf 'jira: HTTP %s — %s: %s\n' "$2" "$3" \
    "$(jq -rc '.errors // .errorMessages // .message // empty' "$RESP_FILE" 2>/dev/null)" >&2
  return "$1"
}

# ─── Layer 3: typed operations ──────────────────────────────────────────────

op_whoami() { _request GET "/myself" && cat "$RESP_FILE"; }

op_project_exists() {
  local key="$1"
  _request GET "/project/search?query=$(_urlenc "$key")" || return
  jq -e --arg k "$key" 'any(.values[]; .key == $k)' "$RESP_FILE" >/dev/null 2>&1 \
    || { printf 'jira: project "%s" not visible to this account\n' "$key" >&2; return "$EX_NOTFOUND"; }
  printf '%s\n' "$key"
}

op_issue_view() {   # KEY [FIELDS]
  local key="$1" fields="${2-}" path="/issue/$1"
  [ -n "$fields" ] && path="$path?fields=$(_urlenc "$fields")"
  _request GET "$path" && cat "$RESP_FILE"
}

op_issue_create() { _request POST "/issue" "$1" && jq -r '.key' "$RESP_FILE"; }  # $1 = {"fields":…}
op_issue_edit()   { _request PUT "/issue/$1" "$2"; }   # $2 = {"fields":…}; 204, prints nothing

op_transition_to() {   # KEY STATUS_NAME
  _request GET "/issue/$1/transitions" || return
  local tid
  tid=$(jq -r --arg t "$2" 'first(.transitions[] | select(.to.name == $t) | .id) // empty' "$RESP_FILE")
  [ -n "$tid" ] || { printf 'jira: no transition to "%s" from %s'"'"'s current status\n' "$2" "$1" >&2; return "$EX_NOTRANSITION"; }
  _request POST "/issue/$1/transitions" "{\"transition\":{\"id\":\"$tid\"}}"
}

op_assign() {   # KEY <email|@me|--remove>
  local key="$1" who="$2" acct
  if [ "$who" = "--remove" ]; then
    acct=null
  else
    acct="\"$(_account_id_for "$who")\"" || return
  fi
  _request PUT "/issue/$key/assignee" "{\"accountId\":$acct}"
}

op_comment_add()  { _request POST "/issue/$1/comment" "$2"; }   # $2 = {"body":…ADF…}

# comment list — every comment, or exit 9. One page that holds `total` comments prints as Jira sent
# it; more pages are read (startAt) and their comments joined into the first page's object. A page
# that adds nothing, or no `total` at all, is incomplete: never "that's all" (stories-spec.md §12).
op_comment_list() {
  local all got total page=0
  _request GET "/issue/$1/comment" || return
  total=$(jq -r '.total // empty' "$RESP_FILE")
  case "$total" in ''|*[!0-9]*) printf 'jira: incomplete: the comment list of %s has no total\n' "$1" >&2; return "$EX_INCOMPLETE" ;; esac
  got=$(jq '.comments | length' "$RESP_FILE")
  [ "$got" -lt "$total" ] || { cat "$RESP_FILE"; return 0; }
  all=$(cat "$RESP_FILE")
  while [ "$got" -lt "$total" ]; do
    page=$((page + 1)); [ "$page" -le 50 ] || break
    _request GET "/issue/$1/comment?startAt=$got&maxResults=100" || return
    [ "$(jq '.comments | length' "$RESP_FILE")" -gt 0 ] || break
    all=$(jq -c --slurpfile p "$RESP_FILE" '.comments += $p[0].comments' <<<"$all")
    got=$(jq '.comments | length' <<<"$all")
  done
  [ "$got" -ge "$total" ] || { printf 'jira: incomplete: %s of %s comments on %s came back\n' "$got" "$total" "$1" >&2; return "$EX_INCOMPLETE"; }
  jq -c '.startAt = 0 | .maxResults = (.comments | length)' <<<"$all"
}

# comment delete — a comment this role's own account wrote (the wrong text posted), and nothing else: Jira lets an
# admin's token delete anybody's, so the author is read first. Jira answers a missing permission with a 400, a 403 or
# a 404, each worded for something else: said plainly here, exit 6.
op_comment_delete() {   # KEY ID
  local me out rc
  _request GET "/myself" || return
  me=$(jq -r '.accountId // empty' "$RESP_FILE")
  _request GET "/issue/$1/comment/$2" || return
  if [ -z "$me" ] || [ "$(jq -r '.author.accountId // empty' "$RESP_FILE")" != "$me" ]; then
    printf 'jira: comment %s on %s is %s'"'"'s, not the %s account'"'"'s: not deleted (a role deletes only its own comments)\n' \
      "$2" "$1" "$(jq -r '.author.displayName // "an unknown author"' "$RESP_FILE")" "$_ROLE" >&2
    return "$EX_FORBIDDEN"
  fi
  out=$(_request DELETE "/issue/$1/comment/$2" 2>&1); rc=$?
  case "$rc" in
    "$EX_OK") return 0 ;;
    "$EX_VALIDATION"|"$EX_FORBIDDEN"|"$EX_NOTFOUND")
      printf 'jira: Jira didn'"'"'t let the %s account delete its own comment %s on %s: the project must give it the "Delete own comments" permission. Until then a person deletes it by hand. (%s)\n' \
        "$_ROLE" "$2" "$1" "${out#jira: }" >&2
      return "$EX_FORBIDDEN" ;;
    *) printf '%s\n' "$out" >&2; return "$rc" ;;
  esac
}

# issue search — /search/jql, every page to isLast (stories-spec.md §12): the issues joined into
# {"issues":[…],"isLast":true}. Jira's own sign is the only end: a page without isLast, or one that
# says more follow but names no nextPageToken, is incomplete (exit 9), and a short page is not the
# end. --reconcile passes issue ids written just before, so the search reflects them (Jira's search
# is eventually consistent; reconcileIssues is its read-after-write).
op_issue_search() {   # JQL FIELDS RECONCILE
  local q all="[]" token="" last page=0 id
  q="jql=$(_urlenc "$1")&maxResults=100"
  [ -z "$2" ] || q="$q&fields=$(_urlenc "$2")"
  for id in $(printf '%s' "$3" | tr ',' ' '); do q="$q&reconcileIssues=$(_urlenc "$id")"; done
  while :; do
    page=$((page + 1))
    [ "$page" -le 50 ] || { printf 'jira: incomplete: the search ran past 50 pages\n' >&2; return "$EX_INCOMPLETE"; }
    _request GET "/search/jql?$q${token:+&nextPageToken=$(_urlenc "$token")}" || return
    all=$(jq -c --slurpfile p "$RESP_FILE" '. + ($p[0].issues // [])' <<<"$all")
    last=$(jq -r 'if .isLast == true then "yes" elif .isLast == false then "no" else "" end' "$RESP_FILE")
    token=$(jq -r '.nextPageToken // empty' "$RESP_FILE")
    case "$last" in
      yes) break ;;
      no)  [ -n "$token" ] || { printf 'jira: incomplete: a page says more follow, with no nextPageToken\n' >&2; return "$EX_INCOMPLETE"; } ;;
      *)   printf 'jira: incomplete: the search returned no final isLast page\n' >&2; return "$EX_INCOMPLETE" ;;
    esac
  done
  jq -c '{issues: ., isLast: true}' <<<"$all"
}

# _create_key_issue K — the key of the issue an earlier create with --create-key K made, empty when
# none: the label jsw-key-K, read with a complete search (an incomplete one fails the create).
_create_key_issue() {
  local out
  out=$(op_issue_search "labels = \"jsw-key-$1\" ORDER BY created ASC" key "") || return
  jq -r '.issues[0].key // empty' <<<"$out"
}

# issue attach — multipart file upload. This is a deliberate, narrow exception to
# the single _request choke point (rest-client-design.md §3): _request is JSON-only,
# and this one operation needs multipart/form-data. Keep _request untouched for
# every existing op, and use this transport call only for attachments.
op_issue_attach() {
  local key="$1" file="$2" code
  [ -f "$file" ] || die "$EX_ERR" "file not found: $file"
  code=$(_curl_auth -sS --max-time 120 -H "Accept: application/json" \
    -H "X-Atlassian-Token: no-check" -X POST \
    -o "$RESP_FILE" -w '%{http_code}' -F "file=@$file" \
    "$_BASE/issue/$key/attachments") || {
    echo "jira: transport error (curl failed) on POST /issue/$key/attachments" >&2
    return "$EX_ERR"
  }
  case "$code" in
    200) return "$EX_OK" ;;
    400) _fail "$EX_VALIDATION" "$code" "validation — bad body / unknown field or issue type" ;;
    401) _fail "$EX_AUTH"       "$code" "unauthorized — token stale/invalid for role '$_ROLE'" ;;
    403) _fail "$EX_FORBIDDEN"  "$code" "forbidden — permission" ;;
    404) _fail "$EX_NOTFOUND"   "$code" "not found (or no permission — Jira masks 403 as 404)" ;;
    *)   _fail "$EX_UNEXPECTED" "$code" "unexpected status" ;;
  esac
}

op_issue_delete() {   # KEY [with_subtasks]
  local path="/issue/$1"; [ "${2-}" = "1" ] && path="$path?deleteSubtasks=true"
  _request DELETE "$path"
}

# Links (JSW-72): a story's "depends on" edges are Jira's "Blocks" links between its
# features. Jira's /issueLink names the blocker inwardIssue and the blocked issue
# outwardIssue (it reads "<inward> blocks <outward>"); on an issue's issuelinks, an
# entry holding outwardIssue is one it blocks, inwardIssue one that blocks it. Only the
# link type named "Blocks" counts, the type every Jira site ships.
LINK_TYPE="Blocks"

# _blocks_link_id BLOCKER BLOCKED — the id of the "Blocks" link, empty when none.
_blocks_link_id() {
  _request GET "/issue/$2?fields=issuelinks" || return
  jq -r --arg t "$LINK_TYPE" --arg b "$1" \
    'first(.fields.issuelinks[]? | select(.type.name == $t and .inwardIssue.key == $b) | .id) // empty' "$RESP_FILE"
}

op_link_add() {   # BLOCKER BLOCKED
  local id; id=$(_blocks_link_id "$1" "$2") || return
  [ -n "$id" ] && return 0
  _request POST "/issueLink" "$(jq -nc --arg t "$LINK_TYPE" --arg b "$1" --arg d "$2" \
    '{type: {name: $t}, inwardIssue: {key: $b}, outwardIssue: {key: $d}}')"
}

op_link_remove() {   # BLOCKER BLOCKED
  local id; id=$(_blocks_link_id "$1" "$2") || return
  [ -n "$id" ] || { printf 'jira: no "%s" link: %s doesn'"'"'t block %s\n' "$LINK_TYPE" "$1" "$2" >&2; return "$EX_NOTFOUND"; }
  _request DELETE "/issueLink/$id"
}

op_link_list() {   # KEY — what it blocks and what blocks it, each sorted
  _request GET "/issue/$1?fields=issuelinks" || return
  jq -c --arg t "$LINK_TYPE" --arg k "$1" '[.fields.issuelinks[]? | select(.type.name == $t)] as $l
    | {key: $k, blocks: ([$l[] | .outwardIssue.key // empty] | sort), blocked_by: ([$l[] | .inwardIssue.key // empty] | sort)}' "$RESP_FILE"
}

op_raw() {   # METHOD PATH [BODY]
  _request "$1" "$2" "${3-}" || return
  [ -s "$RESP_FILE" ] && cat "$RESP_FILE" || true
}

# ─── Layer 4: dispatch ──────────────────────────────────────────────────────

# Pull the global --role out of the arg list wherever it appears.
_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --role)   _ROLE="${2-}"; shift 2 ;;
    --role=*) _ROLE="${1#--role=}"; shift ;;
    *)        _args+=("$1"); shift ;;
  esac
done
set -- ${_args[@]+"${_args[@]}"}

[ $# -ge 1 ] || usage
group="$1"; shift

case "$group" in
  help|-h|--help) usage ;;

  whoami) _ready; op_whoami ;;

  project)
    verb="${1-}"; shift || true
    case "$verb" in
      exists) [ $# -eq 1 ] || usage; _ready; op_project_exists "$1" ;;
      *) usage ;;
    esac ;;

  raw)
    # raw METHOD PATH [--data-file FILE]
    [ $# -ge 2 ] || usage
    method="$1"; path="$2"; shift 2
    case "$path" in /*) : ;; *) die "$EX_USAGE" "raw PATH must start with '/' (got '$path')";; esac
    body=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --data-file) body=$(cat "$2"); shift 2 ;;
        *) usage ;;
      esac
    done
    _ready; op_raw "$method" "$path" "$body" ;;

  issue)
    verb="${1-}"; shift || true
    case "$verb" in
      view)
        [ $# -ge 1 ] || usage; key="$1"; shift; fields=""
        while [ $# -gt 0 ]; do case "$1" in --fields) fields="$2"; shift 2 ;; *) usage ;; esac; done
        _ready; op_issue_view "$key" "$fields" ;;

      transition)
        [ $# -ge 1 ] || usage; key="$1"; shift; to=""
        while [ $# -gt 0 ]; do case "$1" in --to) to="$2"; shift 2 ;; *) usage ;; esac; done
        [ -n "$to" ] || usage
        _ready; op_transition_to "$key" "$to" ;;

      assign)
        [ $# -ge 1 ] || usage; key="$1"; shift; who=""
        while [ $# -gt 0 ]; do
          case "$1" in --to) who="$2"; shift 2 ;; --remove) who="--remove"; shift ;; *) usage ;; esac
        done
        [ -n "$who" ] || usage
        _ready; op_assign "$key" "$who" ;;

      delete)
        [ $# -ge 1 ] || usage; key="$1"; shift; subs=0
        while [ $# -gt 0 ]; do case "$1" in --with-subtasks) subs=1; shift ;; *) usage ;; esac; done
        _ready; op_issue_delete "$key" "$subs" ;;

      create)
        project=""; type=""; summary=""; parent=""; assignee=""; desc_file=""; adf_file=""; ckey=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --create-key) ckey="$2"; shift 2 ;;
            --project)  project="$2";  shift 2 ;;
            --type)     type="$2";     shift 2 ;;
            --summary)  summary="$2";  shift 2 ;;
            --parent)   parent="$2";   shift 2 ;;
            --assignee) assignee="$2"; shift 2 ;;
            --desc-file) desc_file="$2"; shift 2 ;;
            --adf-file)  adf_file="$2";  shift 2 ;;
            *) usage ;;
          esac
        done
        { [ -n "$project" ] && [ -n "$type" ] && [ -n "$summary" ]; } || usage
        [ -n "$desc_file" ] && [ -n "$adf_file" ] && die "$EX_USAGE" "give --desc-file OR --adf-file, not both."
        [ -z "$ckey" ] || printf '%s' "$ckey" | grep -Eqx '[A-Za-z0-9._-]{1,200}' \
          || die "$EX_USAGE" "--create-key takes letters, digits, '.', '_' and '-' (got '$ckey')."
        _ready
        # A key on every create (stories-spec.md §12): a re-run finds the issue the first run made.
        if [ -n "$ckey" ]; then
          found=$(_create_key_issue "$ckey") || exit $?
          [ -z "$found" ] || { printf '%s\n' "$found"; exit 0; }
        fi
        fields=$(jq -n --arg p "$project" --arg t "$type" --arg s "$summary" \
                   '{project:{key:$p},issuetype:{name:$t},summary:$s}')
        [ -z "$ckey" ] || fields=$(jq --arg l "jsw-key-$ckey" '. + {labels:[$l]}' <<<"$fields")
        [ -n "$parent" ] && fields=$(jq --arg k "$parent" '. + {parent:{key:$k}}' <<<"$fields")
        if [ -n "$assignee" ]; then
          acct=$(_account_id_for "$assignee") || exit $?
          fields=$(jq --arg a "$acct" '. + {assignee:{accountId:$a}}' <<<"$fields")
        fi
        if [ -n "$desc_file" ]; then
          doc=$(_text_to_adf_doc "$desc_file")
          fields=$(jq --argjson d "$doc" '. + {description:$d}' <<<"$fields")
        elif [ -n "$adf_file" ]; then
          fields=$(jq --slurpfile d "$adf_file" '. + {description:$d[0]}' <<<"$fields")
        fi
        op_issue_create "$(jq -n --argjson f "$fields" '{fields:$f}')" ;;

      edit)
        # Only the fields you pass are sent, so the rest of the issue is untouched.
        [ $# -ge 1 ] || usage; key="$1"; shift; summary=""; desc_file=""; adf_file=""; parent=""; no_parent=0
        while [ $# -gt 0 ]; do
          case "$1" in --no-parent) no_parent=1; shift; continue ;; esac
          [ $# -ge 2 ] || usage   # every other flag takes a value
          case "$1" in
            --summary)   summary="$2";   shift 2 ;;
            --desc-file) desc_file="$2"; shift 2 ;;
            --adf-file)  adf_file="$2";  shift 2 ;;
            --parent)    parent="$2";    shift 2 ;;
            *) usage ;;
          esac
        done
        { [ -n "$summary" ] || [ -n "$desc_file" ] || [ -n "$adf_file" ] || [ -n "$parent" ] || [ "$no_parent" = 1 ]; } || usage
        [ -n "$desc_file" ] && [ -n "$adf_file" ] && die "$EX_USAGE" "give --desc-file OR --adf-file, not both."
        [ -n "$parent" ] && [ "$no_parent" = 1 ] && die "$EX_USAGE" "give --parent OR --no-parent, not both."
        for f in "$desc_file" "$adf_file"; do [ -z "$f" ] || [ -f "$f" ] || die "$EX_ERR" "file not found: $f"; done
        # -s: an empty file is "no output", which plain `jq -e` passes as success.
        [ -z "$adf_file" ] || jq -se 'length == 1 and (.[0] | type == "object")' "$adf_file" >/dev/null 2>&1 \
          || die "$EX_USAGE" "--adf-file must hold one ADF doc object: $adf_file"
        _ready
        fields='{}'
        [ -n "$summary" ] && fields=$(jq --arg s "$summary" '. + {summary:$s}' <<<"$fields")
        # An issue's epic (JSW-75): Jira's parent field. null clears it (live-verified on Jira Cloud).
        [ -n "$parent" ] && fields=$(jq --arg k "$parent" '. + {parent:{key:$k}}' <<<"$fields")
        [ "$no_parent" = 1 ] && fields=$(jq '. + {parent:null}' <<<"$fields")
        if [ -n "$desc_file" ]; then
          doc=$(_text_to_adf_doc "$desc_file")
          fields=$(jq --argjson d "$doc" '. + {description:$d}' <<<"$fields")
        elif [ -n "$adf_file" ]; then
          fields=$(jq --slurpfile d "$adf_file" '. + {description:$d[0]}' <<<"$fields")
        fi
        op_issue_edit "$key" "$(jq -n --argjson f "$fields" '{fields:$f}')" ;;

      search)
        jql=""; fields=""; reconcile=""
        while [ $# -gt 0 ]; do
          [ $# -ge 2 ] || usage
          case "$1" in
            --jql) jql="$2"; shift 2 ;;
            --fields) fields="$2"; shift 2 ;;
            --reconcile) reconcile="$2"; shift 2 ;;
            *) usage ;;
          esac
        done
        [ -n "$jql" ] || usage
        _ready; op_issue_search "$jql" "$fields" "$reconcile" ;;

      comment)
        sub="${1-}"; shift || true
        case "$sub" in
          list) [ $# -eq 1 ] || usage; _ready; op_comment_list "$1" ;;
          delete)
            [ $# -eq 2 ] || usage
            case "$2" in ''|*[!0-9]*) die "$EX_USAGE" "comment delete takes a comment's id, a number (got '$2'): comment list shows them." ;; esac
            _ready; op_comment_delete "$1" "$2" ;;
          add)
            [ $# -ge 1 ] || usage; key="$1"; shift; body_file=""; adf_file=""
            while [ $# -gt 0 ]; do
              case "$1" in
                --body-file) body_file="$2"; shift 2 ;;
                --adf-file)  adf_file="$2";  shift 2 ;;
                *) usage ;;
              esac
            done
            { [ -n "$body_file" ] || [ -n "$adf_file" ]; } || usage
            [ -n "$body_file" ] && [ -n "$adf_file" ] && die "$EX_USAGE" "give --body-file OR --adf-file, not both."
            [ -e "$body_file$adf_file" ] || die "$EX_ERR" "file not found: $body_file$adf_file"
            jst_old_body "$body_file$adf_file" && die "$EX_USAGE" "$JST_OLD_BODY."
            _ready
            if [ -n "$body_file" ]; then doc=$(_text_to_adf_doc "$body_file"); else doc=$(cat "$adf_file"); fi
            op_comment_add "$key" "$(jq -n --argjson d "$doc" '{body:$d}')" ;;
          *) usage ;;
        esac ;;

      attach)
        [ $# -eq 2 ] || usage
        _ready; op_issue_attach "$1" "$2" ;;

      link)
        sub="${1-}"; shift || true
        case "$sub" in
          list) [ $# -eq 1 ] || usage; _ready; op_link_list "$1" ;;
          add|remove)
            [ $# -eq 3 ] || usage; key="$1"
            case "$2" in
              --blocks)     blocker="$key"; blocked="$3" ;;
              --blocked-by) blocker="$3"; blocked="$key" ;;
              *) usage ;;
            esac
            [ "$blocker" != "$blocked" ] || die "$EX_USAGE" "an issue can't block itself ($key)."
            _ready
            if [ "$sub" = add ]; then op_link_add "$blocker" "$blocked"; else op_link_remove "$blocker" "$blocked"; fi ;;
          *) usage ;;
        esac ;;

      *) usage ;;
    esac ;;

  *) usage ;;
esac
