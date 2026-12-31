# jira-api-reference.md (Jira Cloud REST v3 — the `jira.sh` client + the raw API)

<!-- skill-allow-check: reference (its blocks show jira.sh's surface and the raw REST under it; a skill runs the literal calls its own SKILL.md writes) -->

The single operational reference for Claude Code driving Jira. The three
skills (`jira-task-assigner`, `jira-task-executor`, `jira-task-reviewer`)
and `_shared/scripts` drive Jira through **`jira.sh`** (POSIX) / **`jira.ps1`**
(Windows) — a small REST v3 client that wraps the raw calls documented here.
This file is both halves of that:

- **§9–§13 — the operational surface the skills invoke**: the `jira.sh`
  command surface + `--role` auth (§9), issue field lists (§10), comment
  mechanics & markers (§11), the git branch convention (§12), and the
  PR-base resolver (§13). Start here for anything a skill does.
- **§0–§8 — the raw REST substrate**: the exact `curl` shapes `jira.sh`
  implements, and the direct-REST path for callers that can't use it — a
  GitHub Actions runner, or a **scoped** API token. Every `curl` below is a
  *verified working call*, run against a live Jira Cloud instance and the
  exact shapes the example `jira_issue_transition_*.yml` workflows
  ([example-workflows](https://github.com/sdlctools/plugins/tree/main/docs/github-automations/example-workflows))
  use.

Project-specific values are `<TOKEN>`s resolved from the two config files in
the project root's **`.jst/` folder** — the only location read
(see [`project-config.md`](project-config.md)):

- `<JIRA_ACCOUNT_URL>` — e.g. `your-site.atlassian.net` (a scheme is tolerated; it gets stripped): the project's site, in `.jst/jira-sdlc-tools.env` (`.jst/jira-sdlc-tools.local.env` may override it)

**The credentials — `.jst/jira-sdlc-tools.local.env` (machine-specific, gitignored), or the credential profile the project names** (`project-config.md` § *Credentials*: one source for the whole group, never mixed per key)

- three **required** role pairs `JIRA_{ASSIGNER,EXECUTOR,REVIEWER}_{EMAIL,TOKEN}` — an account + its API token (classic **or** scoped; see §5) per role, selected by `jira.sh --role` (§9). Each role needs BOTH its own email and its own token; there is no default account and no fallback

`<CLOUD_ID>` is *not* configured — resolve it at runtime (see §1).

**Sections:** [0. The one rule that matters](#0-the-one-rule-that-matters-host--auth) ·
[1. Resolve the cloud id](#1-resolve-the-cloud-id) ·
[2. A reusable auth helper](#2-a-reusable-auth-helper) ·
[3. Read an issue's status](#3-read-an-issues-status) ·
[4. Transition an issue by status name](#4-transition-an-issue-by-status-name) ·
[5. Token types & scopes](#5-token-types--scopes) ·
[6. People fields — assignee and reporter](#6-people-fields--assignee-and-reporter) ·
[7. Bulk field updates across a project](#7-bulk-field-updates-across-a-project) ·
[8. Gotchas](#8-gotchas) ·
[9. The `jira.sh` client — command surface & `--role` auth](#9-the-jirash-client--command-surface--role-auth) ·
[10. Issue field lists](#10-issue-field-lists) ·
[11. Comments & markers](#11-comments--markers) ·
[12. Git branch convention](#12-git-branch-convention) ·
[13. PR-base resolver](#13-pr-base-resolver) ·
[14. The `jsw.sh` command — the web app's API](#14-the-jswsh-command--the-web-apps-api)

______________________________________________________________________

## 0. The one rule that matters: host + auth

Jira Cloud is reachable two ways, and **which host you use decides whether a
scoped token works**:

| Host | Auth | Classic token | Scoped token |
| -- | -- | -- | -- |
| `https://<JIRA_ACCOUNT_URL>` (site domain) | Basic (`-u email:token`) | ✅ | ❌ `401 AUTHENTICATED_FAILED` |
| `https://api.atlassian.com/ex/jira/<CLOUD_ID>` (gateway) | Basic (`-u email:token`) | ✅ | ✅ |

Bearer auth (`Authorization: Bearer <token>`) does **not** work with either
kind of API token here (that's for real OAuth 3LO access tokens) — use
Basic.

**Therefore: always go through the `api.atlassian.com/ex/jira/<CLOUD_ID>`
gateway.** It works for both token types, so it's the portable choice —
`jira.sh` (§9) hits the gateway for exactly this reason, which is what lets a
scoped token work through it.

## 1. Resolve the cloud id

The gateway is addressed by cloud id, not host name. The site's
`_edge/tenant_info` endpoint returns it and needs **no auth**:

```bash
SITE="${JIRA_ACCOUNT_URL#*://}"                 # strip any scheme
CLOUD_ID=$(curl -fsSL "https://$SITE/_edge/tenant_info" | jq -r '.cloudId')
BASE="https://api.atlassian.com/ex/jira/$CLOUD_ID/rest/api/3"
```

```json
// GET https://<JIRA_ACCOUNT_URL>/_edge/tenant_info   →  200
{ "cloudId": "00000000-0000-0000-0000-000000000000" }
```

## 2. A reusable auth helper

Every authenticated call is Basic auth against `$BASE`. Define once:

```bash
api() { curl -sSfL -u "$JIRA_EXECUTOR_EMAIL:$JIRA_EXECUTOR_TOKEN" -H "Accept: application/json" "$@"; }
```

(Any of the three role pairs works — pick the one whose identity the call
should carry. `jira.sh` does exactly this per request, §9.)

`-sSfL` = silent, but show errors, **fail the process on any HTTP ≥ 400**
(so `set -euo pipefail` catches auth/scope problems), and follow redirects.

Confirm the token authenticates at all:

```bash
api "$BASE/myself" | jq -r '.displayName'        # → "Ada Lovelace"   (200)
```

## 3. Read an issue's status

```bash
api "$BASE/issue/<KEY>?fields=status" | jq -r '.fields.status.name'
```

```json
// GET $BASE/issue/<KEY>?fields=status   →  200
{
  "key": "<KEY>",
  "fields": { "status": { "name": "<STATUS_TODO>" } }
}
```

## 4. Transition an issue by status name

The REST API transitions by **transition id**, not by target status name.
So it's two calls: list the available transitions, pick the one whose
**destination status** matches the name you want, then POST its id.

**4a. List available transitions** (depends on the issue's *current* status):

```bash
api "$BASE/issue/<KEY>/transitions"
```

```json
// GET $BASE/issue/<KEY>/transitions   →  200
{
  "transitions": [
    { "id": "11", "name": "To Do",       "to": { "name": "<STATUS_TODO>" } },
    { "id": "21", "name": "In Progress", "to": { "name": "<STATUS_IN_PROGRESS>" } },
    { "id": "31", "name": "In Review",   "to": { "name": "<STATUS_IN_REVIEW>" } },
    { "id": "41", "name": "Done",        "to": { "name": "<STATUS_DONE>" } }
  ]
}
```

**4b. Resolve the target status name → transition id** (`.to.name`, not
`.name`):

```bash
TID=$(api "$BASE/issue/<KEY>/transitions" \
  | jq -r --arg t "<STATUS_IN_PROGRESS>" 'first(.transitions[] | select(.to.name == $t) | .id) // empty')
# empty TID ⇒ no transition to that status is available from the current one
```

**4c. Perform the transition** (returns `204 No Content` on success):

```bash
api -X POST -H "Content-Type: application/json" \
  -d "{\"transition\":{\"id\":\"$TID\"}}" \
  "$BASE/issue/<KEY>/transitions"
```

Full round-trip that was verified (`<STATUS_TODO>` → `<STATUS_IN_PROGRESS>`
→ back), all `204`:

```
status before   : <STATUS_TODO>
POST transition (id 21)  →  204   →  status: <STATUS_IN_PROGRESS>
POST transition (id 11)  →  204   →  status: <STATUS_TODO>
```

## 5. Token types & scopes

Create tokens at `id.atlassian.com` → Security → API tokens. Two kinds come out
of that page, and they don't behave the same here:

- **Classic, unscoped** ("Create API token") — works on both hosts (§0); carries
  the account's full Jira permissions. Simplest; restrict via the account's
  project permissions.
- **Scoped** ("Create API token with scopes") — least privilege, **gateway
  only**. Its scopes come in two flavours: **coarse** (three scopes, works) and
  **granular** per-resource (a documented trap — see below the table).

Each skill authenticates as its own role (§9), so a token only ever needs to
cover that role's own calls:

- **assigner** — `whoami`, `project exists`, `issue create` (which resolves
  `--assignee` through a user search), `issue edit`, `comment add` / `comment list` /
  `comment delete`, `issue delete`
- **executor** — `whoami`, `project exists`, `issue view`, `issue transition`,
  `comment add` / `comment list` / `comment delete`
- **reviewer** — `whoami`, `project exists`, `issue view`, `comment add` /
  `comment list` / `comment delete`, `issue transition`

What each token kind grants that role:

| Role | Non-scoped | Scoped classic (coarse) | Scoped granular |
| -- | -- | -- | -- |
| **assigner** | N/A | `read:jira-user`, `read:jira-work`, `write:jira-work` | `read:user:jira`, `read:project:jira`, `read:field:jira`, `read:issue-type:jira`, `write:issue:jira`, `write:comment:jira`, `delete:comment:jira`, `delete:issue:jira` — **plus** whatever else `POST /issue` demands (same bundle problem) |
| **executor** | N/A | `read:jira-user`, `read:jira-work`, `write:jira-work` | `read:user:jira`, `read:project:jira`, `read:issue:jira`, `read:issue.transition:jira`, `read:comment:jira`, `write:issue:jira`, `write:comment:jira`, `delete:comment:jira` — **plus** the whole `GET /issue` read bundle |
| **reviewer** | N/A | `read:jira-user`, `read:jira-work`, `write:jira-work` | `read:user:jira`, `read:project:jira`, `read:issue:jira`, `read:issue.transition:jira`, `read:comment:jira`, `write:issue:jira`, `write:comment:jira`, `delete:comment:jira` — **plus** the whole `GET /issue` read bundle |

**Why Non-scoped is N/A in every row**: an unscoped classic token carries the
account's full Jira permissions, so there is no per-role scope list to give —
you narrow it by narrowing the *account's* project permissions instead, not by
picking scopes.

**The three coarse scopes**, which are identical for all three roles because
every role reads issues and writes something back:

| Scope | Grants |
| -- | -- |
| `read:jira-user` | `GET /myself` (identity), `GET /user/search` (email → accountId) |
| `read:jira-work` | `GET /issue`, `GET /issue/{key}/transitions`, `GET /issue/{key}/comment`, `GET /project/search` |
| `write:jira-work` | `POST /issue`, `PUT /issue/{key}`, `POST /issue/{key}/transitions`, `POST /issue/{key}/comment`, `PUT /issue/{key}/assignee`, `DELETE /issue/{key}` |

⚠️ **The granular column documents a trap — it is not a recommendation.** The
per-resource scopes are listed above because they're what you'd reach for, not
because that configuration is known to work: `GET /issue` requires a whole
bundle of granular read scopes *simultaneously* (`read:issue-meta:jira`,
`read:issue-security-level:jira`, `read:issue.vote:jira`,
`read:issue.changelog:jira`, `read:avatar:jira`, `read:status:jira`,
`read:attachment:jira`, `read:issue-link:jira`, `read:priority:jira`, … — the
list is long and undocumented per-endpoint), and **any missing member returns
`401 {"message":"Unauthorized; scope does not match"}`** rather than naming what
it wanted. Each row's granular list is therefore a starting point that will be
incomplete. **Use the three coarse scopes** — they cover every call in the
per-role lists above and avoid the bundle problem entirely.

## 6. People fields — `assignee` and `reporter`

`jira.sh` can set an **assignee** (`issue assign`, or `issue create --assignee`)
but exposes **no reporter operation** — reporter is REST-only, which is the main
reason a skill would reach past `jira.sh` to the raw calls below.

The two fields differ in a way worth knowing before you plan a change:

| field | mutable? | notes |
| -- | -- | -- |
| `assignee` | yes | who *works* it. `jira.sh issue assign` does this — prefer it. |
| `reporter` | yes, **with permission** | who *filed* it. Needs the project's **Modify Reporter** permission (admin-level by default). |
| `creator` | **never** | set by Jira from the authenticated caller at create time. No API can change it, ever. |

**`creator` and `reporter` are set from whoever authenticates on create** — so
the ordinary way to get them right is simply to *be the right account*, which
under per-request auth means creating with `jira.sh --role assigner` (§9); no
field-setting needed. Reach for the REST writes below only to **retrofit
existing issues**.

### Check it's writable before you try

`editmeta` reports exactly which fields this account may set on this issue.
Do this first — it turns a permission problem into an answer instead of a
failed write:

```bash
api "$BASE/issue/<KEY>/editmeta" | jq '.fields | keys'          # what I may edit
api "$BASE/issue/<KEY>/editmeta" | jq '.fields.reporter.operations'
```

```json
// → ["set"]   ⇒ Modify Reporter is granted; the PUT below will work.
// reporter absent from .fields entirely ⇒ not permitted. Stop; ask an admin.
```

### Set them (both in one PUT)

People fields take an **`accountId`**, not an email. Resolve it first:

```bash
# email → accountId
api --get --data-urlencode "query=<EMAIL>" "$BASE/user/search" | jq -r '.[0].accountId'
# → "<ACCOUNT_ID>"   (an opaque string — treat it as such; do not parse it)
```

```bash
curl -sS -o /dev/null -w '%{http_code}\n' -X PUT \
  -u "$JIRA_EXECUTOR_EMAIL:$JIRA_EXECUTOR_TOKEN" -H 'Content-Type: application/json' \
  --data '{"fields":{
             "assignee": {"accountId":"<EXECUTOR_ACCOUNT_ID>"},
             "reporter": {"accountId":"<ASSIGNER_ACCOUNT_ID>"}
          }}' \
  "$BASE/issue/<KEY>"
# → 204, empty body. Success is the status code; there is nothing to parse.
```

## 7. Bulk field updates across a project

Retrofitting a whole project (e.g. making every existing issue look as if the
per-role identities had always been in place) is a loop of the §6 PUT. The
shape below is the one that matters — **collect keys → write → verify from the
server**.

### Collect the keys — paginate over REST search

`jira.sh` deliberately exposes no bulk-search subcommand (this whole section is
a rare human-run retrofit, not skill surface) — drive it with the raw call, or
`jira.sh raw GET /search/jql`. REST search pages with `nextPageToken` (*not*
`startAt` — that's the old `/search` endpoint):

```bash
next=""; : > keys.txt
while :; do
  resp=$(api --get \
    --data-urlencode 'jql=project = <PROJECT-KEY> ORDER BY key ASC' \
    --data-urlencode 'maxResults=100' --data-urlencode 'fields=key' \
    ${next:+--data-urlencode "nextPageToken=$next"} \
    "$BASE/search/jql")
  jq -r '.issues[].key' <<<"$resp" >> keys.txt
  next=$(jq -r '.nextPageToken // empty' <<<"$resp")
  [ -z "$next" ] && break
done
wc -l < keys.txt      # sanity-check the count BEFORE writing anything
```

### Write, counting failures rather than aborting

```bash
ok=0; fail=0
while read -r K; do
  code=$(curl -sS -o /tmp/err -w '%{http_code}' -X PUT \
    -u "$JIRA_EXECUTOR_EMAIL:$JIRA_EXECUTOR_TOKEN" -H 'Content-Type: application/json' \
    --data "{\"fields\":{\"assignee\":{\"accountId\":\"$EXE_ID\"},
                         \"reporter\":{\"accountId\":\"$ASG_ID\"}}}" \
    "$BASE/issue/$K")
  if [ "$code" = 204 ]; then ok=$((ok+1))
  else fail=$((fail+1)); echo "$K HTTP$code $(cat /tmp/err)" >&2; fi
done < keys.txt
echo "updated: $ok   failed: $fail"
```

A partial failure is normal (one issue in a screen you can't edit) and
shouldn't abort the other 78 — so count and report rather than `set -e`.

### Verify from the server, not from the exit codes

A `204` means the request was accepted, not that the project now looks how you
think. Re-read the whole project and assert:

```bash
# re-run the paginated search with fields=assignee,reporter, then:
awk -F'\t' '$2!="<EXPECTED_ASSIGNEE>" || $3!="<EXPECTED_REPORTER>"' verify.txt
# nothing printed ⇒ every issue conforms. This is the only real proof.
```

⚠️ **Dry-run first on one issue.** Prove the exact PUT body on a single key
and re-read it, *then* loop. And these writes are **not undoable in bulk** —
Jira keeps a per-issue changelog, but there is no "revert the last 79 edits"
button. Capture the before-state (the same paginated read) if you might need
to reconstruct it.

## 8. Gotchas

- **`401 Unauthorized; scope does not match`** — the token authenticated but
  lacks a scope the endpoint requires. Not a credential problem; see §5.
- **`401` from `/oauth/token/accessible-resources`** — that endpoint is for
  **OAuth 3LO access tokens** and rejects API tokens, whichever kind. It is
  *not* evidence that the gateway is broken or that your token is bad — it's
  the wrong endpoint. Resolve the cloud id from `_edge/tenant_info` (§1),
  which needs no auth at all.
- **People fields need `accountId`, not email** — `{"assignee":{"accountId":…}}`.
  An email in that field is rejected. Resolve via `$BASE/user/search` (§6).
- **`creator` cannot be changed** — by any API, ever (§6). If it's wrong, the
  only fix is to have created the issue as the right account. `reporter` is
  the mutable one.
- **`401 AUTHENTICATED_FAILED`** (`x-seraph-loginreason` header) — a scoped
  token used against the **site domain**. Switch to the gateway (§0/§1).
- **`404 "Issue does not exist or you do not have permission to see it."`** —
  Jira masks missing *permission* as `404` (not `403`). If the key is
  correct, suspect scope/permission, not a typo.
- **`POST …/transitions` returns `204` with an empty body** — success has no
  JSON; don't try to parse it. Re-`GET` the issue to confirm the new status.
- **Transitions are current-status-dependent** — the id for a target status
  can differ (or be absent) depending on where the issue is now. Always
  resolve the id from a fresh `GET …/transitions`; never hard-code it.

______________________________________________________________________

## 9. The `jira.sh` client — command surface & `--role` auth

The skills don't call `curl` — they call `jira.sh` (POSIX) / `jira.ps1`
(Windows), a small client over the §0–§8 REST calls. It authenticates
**per-request** (Basic, §0): every invocation resolves its own credential and
sends it on that one call. There is no login step, no stored credential, and no
machine-global "active account" — which is what removes the single-account
race that a login-based CLI forced on parallel runs (the whole reason the
executor, assigner, and reviewer can run at once as different identities).

**`--role assigner|executor|reviewer`** (global; may appear anywhere in the
args) is **required** and picks which credential the call uses: it reads
`JIRA_<ROLE>_EMAIL` / `JIRA_<ROLE>_TOKEN` from the credentials' one source (the
project's `jira-sdlc-tools.local.env`, or its profile).
Both are required for the role you name — there is no default account, so an
unset pair is an error rather than a silent borrow of another identity, and a
call with no `--role` is a usage error (exit 2). Every caller therefore names
its role: each skill passes its own, `check_assignee` passes the role whose
ownership it's checking, and `statuscheck --role <caller>` probes that one
role's credential in its `jira_auth` row.

### Command surface

```
jira --role assigner|executor|reviewer <command>

  whoami                                    who this credential authenticates as (GET /myself)
  project exists  <KEY>                     is the project visible to this account?
  issue view      <KEY> [--fields a,b,c]    get an issue — raw JSON on stdout (§10)
  issue create    --project K --type T --summary S
                  [--parent K] [--assignee email|@me]
                  [--desc-file FILE | --adf-file FILE]   -> prints the new key on stdout
                  [--create-key K]          idempotent: the issue labelled jsw-key-K, when one exists, is
                                            printed instead of a second one being made (below)
  issue edit      <KEY> [--summary S]
                  [--desc-file FILE | --adf-file FILE]   replace summary and/or description (below)
                  [--parent K | --no-parent]             set or clear its epic (§10, below)
  issue transition <KEY> --to "In Review"   transition by target status NAME (resolves the id, §4)
  issue assign     <KEY> (--to email|@me | --remove)
  issue comment add  <KEY> (--body-file FILE | --adf-file FILE)   (§11)
  issue comment list <KEY>                  raw JSON on stdout; every page, checked against total
  issue comment delete <KEY> <ID>           a comment this role's own account wrote, no other (§11)
  issue search    --jql JQL [--fields a,b] [--reconcile id,id]
                                            every page to isLast: {"issues":[…],"isLast":true} (below)
  issue attach    <KEY> <FILE>                  upload a file attachment
  issue delete     <KEY> [--with-subtasks]
  issue link add    <KEY> (--blocks K | --blocked-by K)   a "Blocks" link (below); nothing when it exists
  issue link remove <KEY> (--blocks K | --blocked-by K)   delete that link (exit 4 when there is none)
  issue link list   <KEY>                   {"key","blocks":[…],"blocked_by":[…]} on stdout
  raw <METHOD> </PATH> [--data-file FILE]   escape hatch; PATH is under /rest/api/3 (e.g. /myself)
```

**Links — a story's "depends on" edges** (JSW-72, `stories-spec.md` §19): "B depends on
A" is Jira's `Blocks` link, A blocks B, written
`jira.sh --role assigner issue link add <B> --blocked-by <A>` (or
`issue link add <A> --blocks <B>`). Jira's `POST /issueLink` names the blocker
`inwardIssue` and the blocked issue `outwardIssue` — the verb hides that, so
never hand-write the link with `raw`. `list` prints one JSON line, the issues
`<KEY>` blocks and the issues blocking it, each sorted (other link types are
left out); its shape is the `jira-links` contract with the web app.

**Reads that are complete or nothing** (JSW-86, the story machine's rule: `stories-spec.md` §12). `issue search`
reads `/search/jql` page after page (`nextPageToken`) until a page says `isLast: true`: a page with no `isLast`, or
one saying more follow with no token, is incomplete, and a short page is never the end. `comment list` checks
Jira's `total` and reads more pages (`startAt`) when one page didn't hold them all; one page that did prints exactly
as Jira sent it. Either one incomplete exits **9**, never a partial answer. `--reconcile` passes ids the caller just
wrote, as `reconcileIssues`, so the search reflects them (Jira's search is eventually consistent).

**A key on a create** (`--create-key K`): a script that may run again (a crash, a re-run) passes a key of its own
(a plan's hash and ordinal, a story's QA round); `create` first searches for the label `jsw-key-K` and prints that
issue's key when it exists, else creates the issue with that label. The search must be complete (exit 9 otherwise).

Note the shape shifts from the old CLI: the key is **positional everywhere**
(no `--key`); reads are **always JSON** (no `--json` flag); `transition` takes
the **target status name** via `--to` (not `--status … --yes`); there is **no
inline comment body** — comments always come from a file (§11); and `create`
**prints the new key** on stdout, nothing to parse out of a browse URL.

### Output & exit contract

- **Reads** (`whoami`, `issue view`, `comment list`) print **raw JSON** on
  stdout — pipe it to `jq`. **Writes** (`edit`, `transition`, `assign`,
  `comment add`, `comment delete`, `delete`) print **nothing** on success (REST returns `204`).
  **`create`** prints just the new key. Errors go to **stderr**.
- Exit codes: `0` ok · `1` transport · `2` usage · `3` auth (401) · `4`
  not-found/permission (404) · `5` validation (400) · `6` forbidden (403) ·
  `7` unexpected · `8` no such transition · `9` incomplete (a paged read Jira didn't answer to its end). A non-zero exit from a skill's
  `jira` call is a stop condition — relay the stderr line, don't retry blindly.

### Editing an issue's summary / description

`issue edit` is `PUT /issue/<KEY>` carrying only the fields you pass, so each
one alone leaves the other untouched — and a description is *replaced*, not
appended to. Pass at least one of `--summary`, `--desc-file`, `--adf-file`,
`--parent`, `--no-parent` (none, both description flags, or both parent flags,
is exit `2`); the description flags take the same inputs as `create`'s (§11).
`--parent <EPIC-KEY>` files the issue under an epic and `--no-parent` takes it
out (Jira's `parent` field, `null` to clear; §10 on what a parent means). Read
back to confirm — `204` means accepted, not "looks how you meant":

```bash
jira.sh --role assigner issue edit <KEY> --summary "New summary" --desc-file desc.txt
jira.sh --role assigner issue view <KEY> --fields summary,description
```

For any other field, the raw shape is the same PUT (the §6 people-field PUT is
this call too):

```bash
cat > edit.json <<'EOF'
{"fields":{
  "summary": "New summary",
  "description": {"type":"doc","version":1,"content":[
    {"type":"paragraph","content":[{"type":"text","text":"New description."}]}]}
}}
EOF
jira.sh --role assigner raw PUT /issue/<KEY> --data-file edit.json   # → 204, prints nothing
```

- **`description` must be an ADF doc** on REST v3 — a plain string is `400`
  (exit `5`). The body needs the `{"fields": …}` wrapper.
- **A missing *Edit Issues* permission is `404`** (exit `4`), not `403` — the
  §8 masking again. `editmeta` (§6) shows which fields this account may set.
- **An emptied description reads back as an empty doc**
  (`{"type":"doc","version":1,"content":[]}`), never `null` again — not even
  after a PUT of `null`.

### Dispatch & config

Ships as a contract pair: `bash …/scripts/posix/jira.sh` on Linux/macOS,
`pwsh`/`powershell …/scripts/win/jira.ps1` on Windows (identical args, output,
exit codes). It resolves `.jst/jira-sdlc-tools.env` / `.jst/….local.env` (and
a credential profile, through `_jst_config`) from the **project root**, so **run it from inside the repo/worktree**; from an unrelated
directory it can't find config and stops with `JIRA_ACCOUNT_URL is unset`.

## 10. Issue field lists

`jira.sh issue view <KEY>` returns the issue as JSON (it's `GET /issue/<KEY>`,
which returns *all* fields by default). Pass **`--fields a,b,c`** to narrow the
payload to just what you parse — smaller, and explicit about what the caller
depends on. This toolkit uses two canonical field lists — the **single source
of truth**; the skills cite them by name rather than re-listing them:

| canonical list | `--fields` value | used by |
| -- | -- | -- |
| **fetch-with-comments** | `summary,description,issuetype,status,parent,subtasks,comment` | `jira-task-executor` step 1 — it scans `fields.comment.comments` for the assigner's assignment report + `Task memory` notes (step 4) |
| **review-fetch** | `summary,description,issuetype,status,parent,subtasks` | `jira-task-reviewer` — it doesn't read comments, and `comment` dominates the payload on comment-heavy issues, so omitting it keeps the fetch small (an issue's state and its verdicts are the story machine's to read: `repos.sh next`, `story`) |

`subtasks` comes back as an array of `{"key": …, "fields": {"summary": …}}`,
so both `fields.subtasks[].key` and the nested `.fields.summary` are available.
`parent` and `comment` appear only when the issue actually has them (a
non-parent's `subtasks` is `[]`), so naming them is safe on any issue.

**What a parent means (JSW-75) — the one rule.** An issue's `fields.parent` is
its **story** only when the issue is a sub-task:
`fields.issuetype.subtask` is `true` (hierarchy level -1). A Story, Task or Bug
with a parent has it as its **epic** (an Epic, level 1): the issue is top-level
work for every step of the flow, never a feature, and the epic is never its PR
base. A Story under an Epic is still a story when it has sub-tasks. Every reader
follows this: the executor's `PARENT_KEY` (step 1b), the reviewer's routing,
the story machine (`repos.sh next`, `story`, `cut`; `STORY_OF_JQ`) and `pr_base.sh`, which checks it again
before it searches for a parent's branch. Both canonical lists below carry
`issuetype` for it.

```bash
# executor fetch (with comments):
jira.sh issue view <KEY> --fields 'summary,description,issuetype,status,parent,subtasks,comment'
# reviewer fetch (no comments):
jira.sh issue view <KEY> --fields 'summary,description,issuetype,status,parent,subtasks'
```

### ⚠️ Comparing an assignee? Use `accountId`, never `emailAddress`

Jira returns `assignee.emailAddress` **only for your own account**. When the
issue is assigned to *anyone else*, the field is **absent from the object
entirely** — you get `accountId` and `displayName` and nothing more (a
user-privacy setting, on by default, not a permissions error):

```jsonc
// assigned to ME — email present
"assignee": { "accountId": "<MY_ACCOUNT_ID>", "displayName": "Task Executor",
              "emailAddress": "executor@example.com" }
// assigned to SOMEONE ELSE — no emailAddress key at all
"assignee": { "accountId": "<OTHER_ACCOUNT_ID>", "displayName": "Task Reviewer" }
// unassigned
"assignee": null
```

So an **email comparison can confirm a match but never detect a mismatch**:
"assigned to someone else" and "unassigned" both collapse to an empty string,
and code testing `email == mine` reports the wrong reason for the failure. This
was a live bug — an issue assigned to the reviewer reported to the executor as
*unassigned*. **Compare `accountId`**, which is always present on both sides:
`jira.sh --role <role> whoami` returns the caller's own (`.accountId`), and
every assignee object carries it. Use `displayName` for the human-readable
message, never for the comparison.
`skills/_shared/scripts/posix/check_assignee.sh` is the invoked implementation.

## 11. Comments & markers

### Add a comment

```bash
jira.sh issue comment add <KEY> --body-file <RUN_DIR>/comment.txt   # plain text
jira.sh issue comment add <KEY> --adf-file  <RUN_DIR>/comment.adf   # a bare ADF "doc" object
```

There is **no inline `--body`** — a comment body always comes from a file. With
`--body-file`, `jira.sh` turns the plain text into ADF, **one paragraph per
non-blank line**, so markdown syntax (`##`, `-`, `1.`) is stored *literally* as
text, not rendered. For real structure — headings, lists, code blocks — build
an ADF `doc` object yourself and pass it with `--adf-file`. Because the body is
read from a file, backticks and other shell-active characters in it are never
at risk of command substitution.

**The file is the conversation's own** (`<RUN_DIR>` in the skills): `/tmp/jira-sdlc-<conversation id>/<name>`, written
with the Write tool, which makes the folder. A skill's text gets the id filled in when it loads (`${CLAUDE_SESSION_ID}`);
in a shell it is `CLAUDE_CODE_SESSION_ID`. A resumed run keeps its conversation, so it finds its own files again, and no
other run can have left one there. A client that fills in no id takes `/tmp/jira-sdlc-<KEY>-<UTC time>`, chosen once for
the run.

- **Post a file only once its Write succeeded.** Write refuses a file that exists and wasn't read in this conversation:
  posting it anyway sends whatever it held. `comment add` refuses a file that isn't there (exit `1`).
- **The script refuses an older run's file.** In a Claude Code conversation, `jira.sh issue comment add` (exit `2`) and
  `gh.sh pr …` (exit `5`; `repos.sh open-prs` posts through it) refuse a `<KEY>-report.md`, `<KEY>-pr-body.md` or
  `<KEY>-fix-summary.md` straight in the temp folder, the names every run shared before, when it was last written before
  the conversation began. The reason names the file and its age. Any other file is posted as given, whatever its age:
  the script can't tell a stale one from one the user handed over.

### Delete a comment of your own

```bash
jira.sh --role <role> issue comment list <KEY>          # the ids: .comments[] with .id, .author.displayName, .created
jira.sh --role <role> issue comment delete <KEY> <ID>
```

For a comment this role posted by mistake (an older run's text): delete it, post the right one, and say both in the
report, since its watchers were notified. It deletes only what the role's own account wrote: another author's comment is
refused (exit `6`) and stays the user's to remove. Never delete one that was right when it was posted: the comments are
the issue's record. A project that doesn't grant the account Jira's "Delete own comments" answers exit `6`, saying so.

### Machine-recoverable comment markers

Some comments carry a fixed leading marker so a later session (or a human) can
grep them back out. `jira.sh` stores a plain-text line as a single ADF text
node verbatim, so the marker survives round-trip and a `grep` over
`issue comment list <KEY>` JSON still finds it. Mirror the exact prefix when
posting, match on it when reading:

- `PR target branch: <branch>.` — the PR base for the issue's branch, posted by
  `jira-task-assigner` (or the no-assigner provisioning, §12) and consumed by the
  §13 PR-base resolver.
- `Task memory (jira-task-executor)` — a durable per-task memory note the
  executor leaves for future sessions (findings, gotchas, design decisions +
  rationale, recovery context). Deliberately distinct from the executor's
  single end-of-run report and from the `PR target branch:` line, so grepping
  the marker returns only memory notes.
- `Assignment report` — the assigner's end-of-run report (step 7): issue keys
  and links, the scope decision, the base path taken, and the branch/worktree
  layout. Posted on the **top-level** issue (a story), so a feature's own comments won't
  carry it — the executor reads it for the planning context behind the issue
  it's picking up.

### List a work item's comments

```bash
jira.sh issue comment list <KEY>        # raw JSON on stdout
```

## 12. Git branch convention

Every change goes on its own branch, `feature/<KEY>-<slug>` or
`hotfix/<KEY>-<slug>` — no "small enough to commit straight to the working
branch" shortcut. **The prefix follows the base branch, not the issue type**
(SDLC.md §2): `feature/` = branched from `<PROJECT_BASE>`
(`development`), covering all planned work — features *and* bug fixes alike;
`hotfix/` = an emergency fix branched from `<PROD_BRANCH>`.
`jira-task-assigner` pre-creates the branch and worktree for every leaf issue
and takes its prefix from the base it was told to use (its step 5C):
`feature/` by default, `hotfix/` only when the user explicitly asks for the
emergency production flow, in which case it cuts a single leaf from
`origin/<PROD_BRANCH>`. So a `hotfix/` branch comes from either that
path or the no-assigner provisioning below.

GitHub-for-Jira links a branch to an issue purely by finding the issue key
inside the branch name — no API call required.

```
git checkout -b feature/<ISSUE-KEY>-<slugified-summary>
git push -u origin feature/<ISSUE-KEY>-<slugified-summary>
```

Slugify the title: lowercase, spaces → hyphens, strip punctuation.
`"Fix null pointer on login!"` → `fix-null-pointer-on-login`.

**A story's branches** (`stories-spec.md` §4, §19): the story's is
`feature/<STORY-KEY>-<slug>`, a long-lived integration branch from
`<PROJECT_BASE>`; each feature's is `feature/<FEATURE-KEY>-<slug>`, cut
**from the story's branch** (never from another feature's) when the story
machine reads it `ready` (`repos.sh next`; `repos.sh advance` cuts it), and its
PRs target the story's branch. With member repos each has the same name in the workspace
and in every member it touches. `repos.sh cut <KEY>` makes them, slugging the
summary by this rule, and sets `parentbranch` as the assigner does.

### No-assigner provisioning (issue with no branch/worktree yet)

> **Two unrelated senses of "bootstrap" live in this plugin — don't conflate
> them.** This section is *git-level* setup: creating a branch and worktree for
> an issue the assigner never touched, done **before** the executor runs.
> `.jst/bootstrap.sh` / `.jst/bootstrap.ps1` is a different thing entirely — an
> optional project-owned hook that provisions the *app's runtime* (database,
> ports, deps) **inside** an already-existing worktree, run by the executor's
> step 1 (`project-config.md` § *the optional worktree hook*). This section
> creates the worktree; that hook makes one runnable.

`jira-task-executor` never creates the issue branch — it derives the issue key
*from* the branch it's standing on, so there is no state where it runs and the
branch is missing. When an issue was created without `jira-task-assigner` (e.g.
an ad-hoc `Bug`), provision it manually **before** invoking the executor:

1. Pick the prefix from the **base branch you're branching from**:
   `<PROD_BRANCH>` (an emergency production fix) → `hotfix/`; any other
   base, such as `<PROJECT_BASE>` (`development`) → `feature/`.
2. From the intended base branch — checked out and up to date with origin;
   this is what the PR will target:
   ```bash
   BASE=$(git branch --show-current)
   git worktree add <WORKTREES_DIR>/worktree-<KEY> -b <prefix>/<KEY>-<slug> "$BASE"
   git config branch."<prefix>/<KEY>-<slug>".parentbranch "$BASE"
   ```
3. Post the durable PR-base fallback the assigner normally posts. `jira.sh`
   has no inline body, so write the one line to a file first (§11):
   ```bash
   F=$(mktemp)
   printf 'PR target branch: %s.\n' "$BASE" > "$F"
   jira.sh issue comment add <KEY> --body-file "$F"
   ```
4. `cd` into the new worktree and run the executor.

## 13. PR-base resolver

Every leaf issue's PR needs a base branch. The assigner records it in two
places — one local (`git config branch.<branch>.parentbranch`), one durable (a
`PR target branch: …` Jira comment that survives a fresh clone). The resolver
checks both, then — for a sub-task (a story's feature), whose real base is its
parent's branch and never the project's default — recovers by searching for that
parent branch.

**It is a script, not a snippet to copy.** `_shared/scripts/posix/pr_base.sh`
and its `win/pr_base.ps1` twin are the implementation; this section documents
them. Hand-copying the logic into a skill is what let the copies drift apart
and left Windows with no runnable resolution at all.

```bash
bash pr_base.sh --role <role> [--branch <BRANCH>] [--parent-key <PARENT-KEY>] [ISSUE-KEY]
```

`--parent-key` is not an env var: it's a sub-task's `fields.parent.key` from
the issue fetch (§10), and omitting it for a sub-task is what would wrongly let
the project's default through. An Epic parent isn't one: when `--parent-key` is set,
source 3 first reads the issue's type, and for an issue that isn't a sub-task
it drops the key with a stderr line and resolves it as top-level (JSW-75). `--branch` resolves the base for a branch other than the
checked-out one; branch config lives in the shared `.git/config`, so this
works from any worktree.
`ISSUE-KEY` defaults to the key
derived from `--branch`, or from the current branch when that is absent. It
prints exactly two lines and exits non-zero when unresolved:

```
base=<branch>     # empty when unresolved
source=git-config|jira-comment|branch-search|stack-default|unresolved
```

Exit 1 with `source=unresolved` means a sub-task whose parent-branch search
matched zero or several branches: **STOP, ask the user, do not open the PR.**
Exit 2 is a usage or environment error. What to do with each *resolved* source
is the calling skill's judgment, not the script's — see below.

The `PR target branch:` marker sits verbatim in an ADF text node (§11), so the
script's `grep` over `jira.sh issue comment list` JSON matches it exactly as it
did the old CLI's output. Sources, in the order tried:

1. `source=git-config` — `git config branch.<current>.parentbranch`, set by the
   assigner when the branch was created; local to this clone.
2. `source=jira-comment` — the issue's `PR target branch: …` comment, the
   durable fallback the assigner posts (or the no-assigner provisioning does,
   §12); survives a fresh clone or a different machine.
3. `source=branch-search` — sub-tasks only, i.e. when `--parent-key` is
   non-empty. Searches for a `feature/<PARENT-KEY>-*` / `hotfix/<PARENT-KEY>-*`
   branch, deduping the local and `remotes/origin/` copies (§12) so a pushed
   branch counts once.
   - Exactly one match → use it, and say in the report the base was **recovered
     by branch search**, not read from the primary sources.
   - Zero or multiple matches → `base=` empty, `source=unresolved`, exit 1.
     **Stop before `gh pr create` and ask the user** — do not fall back to
     `<PROJECT_BASE>`, which is never a sub-task's base.
4. `source=stack-default` — `<PROJECT_BASE>`, the project's base from its
   `stack.d/STACK.md` (`project-config.md` → *The branches*), reachable **only for a top-level issue** (no
   `--parent-key`) and correct for a planned-work one. Still call it out in the
   report, and check it against the prefix first (below).

### Sanity check: the prefix and the base have to agree

§12 ties the prefix to the base branch, so for a **top-level** issue (empty
`PARENT_KEY` — the only case that can reach source 4) the two are a matched
pair, and a disagreement means one of them is wrong:

- branch `hotfix/…` with a base that isn't `<PROD_BRANCH>`
- branch `feature/…` with a base that *is* `<PROD_BRANCH>`

**Stop and ask which is right** rather than opening the PR. The first case is
the one that actually happens: a hotfix whose `PR target branch:` comment was
never posted has nothing to stop it falling through to source 4, and a
production fix quietly retargeted at staging neither reaches production nor
gets versioned (`hotfix/*` is what CI patch-bumps — SDLC.md §5). Sub-tasks are
exempt: a sub-task's base is its parent's branch, which carries the parent's
prefix rather than a long-lived branch name.

## 14. The `jsw.sh` command — the web app's API

Where a project is managed by the jira-sdlc web app, a coding assistant's session
drives it with `jsw.sh` (`scripts/posix/`, POSIX only, like `repos.sh`): run the
executor and the reviewer, wait on their asks and ends, read their reports and
costs, answer their question cards, work the backlog, pick a request's team,
follow the app's events, drive a project's jobs (JSW-62), and talk to a playground's
live session (JSW-124).
It is in the house style of `jira.sh`: JSON on stdout, a reason on stderr, stable
exit codes. It calls the app's REST API only (never its database, a run's stream
file or Dagster). Two skills call it: `lead`, which starts the lead conversation
(`/jira-sdlc:lead <code>`), and `handover`, which writes its brief before the next
one (JSW-56); the lifecycle's skills never do.

- **The app**: `JSW_URL` (default `http://127.0.0.1:8590`), or `--url` before the
  command. Every call first reads `GET status/version/` and stops (exit `7`) when
  the app's API or events version isn't the one this `jsw` speaks.

- **Signing in by a link** (backlog 49), the usual way for any session but the lead:
  nothing is copied. Two commands, because a session can't show a command's output
  while it still runs:

  1. `jsw login --request [--label L] [--scopes S,…] [--lane KEY,…] [--hours H]` prints
     `{link, check, scopes, hours, …}` and ends at once. **Show the user the link and the
     check code in the chat.** With no options it asks for `read`, `run` and `answer`,
     for 12 hours.
  2. `jsw login --wait`, in the background (`run_in_background`), ends when the user
     answers: `0` signed in, the token kept as a start code's is; `8` they denied it;
     `9` nobody answered in ten minutes. It waits out a lost connection and a restart
     of the app.

  In a terminal, `jsw login --request --wait` does both (the link on stderr). The user
  allows it in the app, signed in, on the link's page, with the same rights or fewer;
  they compare the check code there with the one you showed, so never leave it out.

  - **What it can't give**: the lead's role, `plan`, `merge` or a station's. The
    lead has its own start line.
  - **Before the end**: `whoami` has `session.ends_in_s` and `ends_soon`, and in a
    session's last half hour (its last quarter, when it was made for under two hours)
    every command says so on stderr. `jsw login --request --again` asks for the same
    label, rights, lane and hours, before the end or after a `3`; the new session keeps
    the runs of the one before it, which ends when the new one signs in (in a plain
    terminal, with no conversation, the old one goes on to its own end). Rights a
    request can't give are left out, and named in `left_out`.
  - **The link's address** is the app's own. When the user's browser reaches the app
    elsewhere (the far end of an SSH tunnel), name that address once, `--web http://localhost:18790` or `JSW_WEB_URL`: it is remembered per app URL
    (`--web app` forgets it).
  - Only this computer can ask. A command through an SSH tunnel to it counts as this
    computer: the app can't tell them apart, and its page says so.

- **Identity**: `jsw login --code <start code>` trades a start code (the app's
  Settings → Agents; the lead's from Settings → Lead) instead. Either way the agent
  session's bearer token is kept `0600` in
  `${XDG_CONFIG_HOME:-~/.config}/jira-sdlc/jsw/<the URL>.<conversation id>.json` (a
  `0700` folder); `JSW_TOKEN` overrides the file. The token is never printed. What
  the session may do is its scopes', and the app refuses the rest with its reason.
  JSW-100: a station holds `read` only; `backlog` (adding items) is granted on purpose
  (the lead's, a manager's when its start code ticks it, never a station's); a job's
  start, cancel, retry and resume are `plan` (the lead's); and an issue-less `run` is
  refused to a session with a lane.

- **One conversation, one identity** (JSW-55). The conversation id is
  `CLAUDE_CODE_SESSION_ID`, which Claude Code sets in its shell. `jsw` sends it on
  every call (the `X-Jsw-Conversation` header, the login included), the app binds
  the session to it at the login, and from then on refuses the token (`3`, a 401
  that names the bound conversation) from another conversation or from none. So
  another conversation on the machine, a headless run or a plain terminal has no
  token of its own until it logs in, and never acts as this one. `logout` forgets
  this conversation's token only. The file of the layout before JSW-55
  (`<the URL>.json`, one per URL) is never read.

  - **Outside a conversation** (no `CLAUDE_CODE_SESSION_ID`: a plain terminal,
    another assistant) the file is `<the URL>.no-conversation.json` and the session
    is bound to none: a manager's or a station's code works there, a lead's is
    refused (`5`), since a lead is one conversation.
  - **`claude --resume <id>` and `--continue` keep the conversation id** (checked on
    Claude Code 2.1.332: the CLI's `session_id` and the shell's
    `CLAUDE_CODE_SESSION_ID` are the same before and after), so a resumed
    conversation is still logged in and still the lead: nothing to do.
    `--fork-session` starts a new id, so the fork has no token and isn't the lead:
    it needs a start code of its own, and for the lead that is a handover (a new
    lead conversation from Settings → Lead).

- **The lead conversation** is made in the app's Lead view and started with the line
  it shows (JSW-56, JSW-59: `claude --plugin-dir … --append-system-prompt '<the standing instructions>' '/jira-sdlc:lead <code>` + newline + `<the previous lead's handover brief>'`;
  the `lead` skill runs the login, then reads the brief again with `lead brief` when it moved). One is
  live at a time: binding a new one ends the previous, whose token then gets a 401
  that names the handover. It has no expiry, shares the seat with the user (its
  `plan` writes need nothing taken) and is recorded under its own name
  (`lead-3 for admin`).

- **Away mode** is what the user lets the lead do in their place: `whoami`'s
  `session.away` is the grant as it stands now, `{on, until, ended, boxes, in_force}`; `in_force` lists the boxes usable this moment (`merge`, `done`,
  `wipe`, `approve`, `answer`, `permission`, `land-story`: a story's landing into its base, JSW-73). Read it there before an action a box
  gates, never from memory: the user changes it in the app, and it ends by itself
  at `until`. The app enforces it and its refusal names the box.

```
jsw [--url URL] <command>

  login --request [--label L] [--scopes S,…] [--lane KEY,…] [--hours H] [--again] [--web URL|app] [--wait]
                                             POST agent/requests/: a link and a check code for the user
  login --wait                               POST agent/requests/state/ until it is answered, then
                                             POST agent/requests/collect/ (the token, once)
  login --code CODE · logout · whoami · version
  status [--project SLUG]                    GET active/
  issue KEY                                  GET issues/KEY/work/
  run executor|reviewer KEY [--note FILE] [--revise [--anyway]|--fresh] [--profile NAME]
                                             POST projects/<slug>/instances/<id>/runs/, or …/runs/<run>/revise/
  run show RUN · runs cost RUN…              GET runs/RUN/ (and prices/ for the window's K)
  run cancel RUN                             GET runs/RUN/ (its project), then
                                             POST projects/<slug>/runs/RUN/cancel/ (JSW-177)
  run resume RUN [--note FILE] [--now] [--anyway]
                                             GET runs/RUN/ (its project), then
                                             POST projects/<slug>/runs/RUN/resume/ {now, note?, anyway?}
  run relink RUN                             GET runs/RUN/ (its project), then
                                             POST projects/<slug>/runs/RUN/relink/ (JSW-128)
  wait RUN… [--until ask|end|change] [--timeout D] [--after N]
                                             the long-poll, GET events/?wait=
  wait --mine [--until ask|end|change] [--timeout D] [--after N]
                                             every run of this session's own (a lead's: the seat's, JSW-115):
                                             GET agent/runs/?live=1&after=N
                                             (JSW-111), read again each round, then the same long-poll;
                                             its landings too (JSW-116)
  wait --landing KEY|ID [--until end|change] [--timeout D] [--after N] [--queued-after N]
                                             one landing (JSW-116): GET landings/ID/ (a KEY: GET issues/KEY/work/'s
                                             newest; with --queued-after, one whose landing.queued event is past N,
                                             waited for), then the long-poll on its landing.* events
  ask answer ASK (--option LABEL… | --recommended) [--relayed]
                                             POST projects/<slug>/runs/<run>/asks/ASK/answer/ {answers, relayed?}
  ask answer ASK (--allow | --deny) [--note TEXT]
                                             the same, {allow, note?}: a permission card
  approve KEY                                POST projects/<slug>/issues/KEY/review/approve/
  teams                                      GET teams/: this station's teams, each role's profile
  backlog list|add|show|edit|triage|merge|reject|reopen|done, backlog request list|show|make|edit|discard|plan|team   --project SLUG (or JSW_PROJECT)
  backlog edit ID [--title T] [--what W | --what-file F] [--why W | --why-file F] [--urgency U] [--impact I] [--ref R]… [--no-refs] [--tag T]… [--no-tag T]…
                                             PATCH …/items/ID/ {…, refs?, add_refs?}: --ref adds (add_refs), --no-refs
                                             clears first (refs: []), so --no-refs --ref X leaves exactly [X] (JSW-127)
  backlog list|add --tag T…, edit ID --tag T… --no-tag T…
                                             GET …/items/?tag=T&tag=…; {tags} on add, {add_tags, remove_tags} on edit
  backlog tags [add NAME… | rename NAME NEW | merge NAME --into NAME | remove NAME]
                                             …/backlog/tags/ (GET, POST {name}), …/tags/NAME/ (PATCH {name}, DELETE),
                                             …/tags/NAME/merge/ {into}: the project's list (backlog 1020)
  backlog merge ID --into ID · reject ID --reason R · reopen ID
                                             POST …/items/ID/merge/ {into}, …/reject/ {reason}, …/reopen/ (plan scope)
  backlog done ID --issue KEY                POST …/items/ID/done/ {issue}: planned with KEY (plan scope, JSW-127)
  backlog request plan ID [--team NAME] [--profile NAME]
                                             POST …/requests/ID/plan/ {team?, profile?}
  backlog request team ID NAME               POST …/requests/ID/team/ {team}
  backlog idea list|add|show|edit|status|promote                                  projects/<slug>/ideas/ (…/status/, …/promote/)
  backlog idea question add|answer|withdraw                                       …/ideas/ID/questions/ (…/N/answer/, …/N/withdraw/)
  backlog idea question list [--status S]    GET ideas/questions/ (every project's; --project keeps one's)
  events [--after N] [--types T] [--project SLUG] [--issue KEY] [--subject Type:id] [--include sync] [--limit N]
         [--follow [--timeout D] [--first | --until-type T]]
  merge KEY                                  POST issues/KEY/merge/ (merge by policy; a story's landing into its base,
                                             the land-story scope: JSW-73)
  entry check ID --key KEY --command C       GET entries/ID/confirm/?key=KEY&command=C with X-Jsw-Entry-Secret, no token:
                                             repos.sh's guard for a user command run through the app's confirmed
                                             entry (JSW-92, contracts/user-entry.txt); 200 confirmed (the entry is
                                             used), 409 refused, 404 none
  story KEY                                  GET stories/KEY/: the plan as last read, features, edges, steps
  story KEY read                             POST stories/KEY/read/ (sync): read the plan again
  story KEY depends FEATURE ON [--remove]    POST stories/KEY/edges/ {feature, depends_on, op: add|remove} (plan: the
                                             lead's, written to Jira by the app; the user's click is a relink, JSW-92)
  story KEY start FEATURE                    POST stories/KEY/features/FEATURE/start/ (run): cut it, its executor run
  epic list                                  GET projects/<slug>/epics/: every Epic, with done and left (JSW-76)
  epic show KEY                              GET epics/KEY/: each kind with its state, done and left per kind and in all
  epic add --summary S [--description-file F]
                                             POST projects/<slug>/epics/ {summary, description?} (plan): a new Epic in
                                             Jira, made by the app as the assigner
  epic link|unlink KEY KIND TARGET           POST epics/KEY/links/ {kind, target, op: add|remove} (plan); KIND idea,
                                             item, request, job (TARGET its id) or ref (a doc path or a URL)
  recap [--since T] [--until T] [--session L|ID] [--conversation ID] [--issue KEY] [--project SLUG] [--markdown]
                                             GET recap/ (as=markdown with --markdown: the text itself)
  lead instructions [--text]                 GET agent/lead/instructions/
  lead handover (--body-file F | --text T)   PUT agent/lead/handover/ {text}: the live lead's only; refused only when a
                                             start line can't carry it (100,000 bytes, whole)
  lead thread list [--status open|closed|all]
                                             GET agent/lead/threads/ (read); it marks nothing read
  lead thread read N...                      POST agent/lead/threads/read/ {changes: [N, ...]} (plan, the live lead): the user's
                                             changes it has read, by their numbers in the list's changed
  lead thread add (--text T | --text-file F) --waits-on user|lead|WHAT [--ref R]
                                             POST agent/lead/threads/ {text, waits_on, ref} (plan, the live lead)
  lead thread edit ID [--text T | --text-file F] [--waits-on W] [--ref R | --no-ref]
                                             PATCH agent/lead/threads/<id>/, only what is given
  lead thread close ID (--ending T | --ending-file F)
                                             POST agent/lead/threads/<id>/close/ {ending}
  lead thread reopen ID                      POST agent/lead/threads/<id>/reopen/
  lead brief [--of ID] [--version N] [--text]
                                             GET agent/lead/<id>/brief/ (?version=N): a lead's brief alone, never the recap
  job kinds                                  GET jobs/kinds/ {kinds, seats, agent_roles, drives, environments, tools, contract}
  job start (--kind NAME | --prompt-file F) [--args T] [--title T] [--drive fresh|continue|terminal] [--team NAME]
            [--environment main|worktree|instance] [--tools shell,web,write]
                                             POST projects/<slug>/jobs/ {kind | prompt, args?, title?, drive?, team?, cwd?,
                                             environment?, tools?}
  job list · job show [JOB]                  GET projects/<slug>/jobs/ · GET jobs/JOB/
  job plan [JOB] --propose FILE|-            POST jobs/JOB/plan/ {nodes}
  job plan [JOB] --run [--edits FILE]        POST jobs/JOB/plan/run/ {edits}
  job plan [JOB] --revise --note TEXT        POST jobs/JOB/plan/revise/ {note}
  job agent start [JOB] --node ID [--brief-file F|-]
                                             POST jobs/JOB/agents/ {node, brief?}
  job report [JOB] FILE|-                    POST jobs/JOB/report/ {text, path?} ('-': the text from stdin, no path)
  job wait [JOB] [--until plan|agents|end|change] [--timeout D] [--after N]
                                             the long-poll on the job's own events, GET events/?subject=Job:JOB&wait=
  job cancel [JOB] · job retry [JOB]         POST jobs/JOB/cancel/ · POST jobs/JOB/retry/
  job resume [JOB]                           POST jobs/JOB/resume/ {now: true}
  job wipe [JOB]                             POST jobs/JOB/environment/wipe/ (JSW-101: an ended job's environment; the
                                             user's, or the lead's under its away Wipe box or a wipe grant)
  machine list                               GET machines/ {machines: [{name, title, input, starts_as, roles, error}]}
  machine start NAME [--set PATH=VALUE]… [--input-file F|-]
                                             POST projects/<slug>/machine-jobs/ {machine, input} (plan)
  machine jobs [--project SLUG] [--waiting]  GET machine-jobs/ (?waiting=1) · GET projects/<slug>/machine-jobs/
  machine show JOB                           GET machine-jobs/JOB/
  machine answer CARD ANSWER [--note T] [--data-file F|-] [--relayed]
                                             POST machine-jobs/cards/CARD/answer/ {answer, note?, data?, relayed?}
  machine wait JOB [--until card|end|change] [--timeout D] [--after N]
                                             the long-poll on the job's own events, GET events/?subject=MachineJob:JOB&wait=
  machine cancel JOB · machine retry JOB     POST machine-jobs/JOB/cancel/ · POST machine-jobs/JOB/retry/ (plan)
  playground list [--project SLUG]           GET active/'s playgrounds (JSW-122)
  playground chat ID [--full]                GET playgrounds/ID/chat/: its turns (each {id, status, message, reply, …,
                                             unfinished_subagents}),
                                             resume (the session the next message resumes: {session_id, turns,
                                             context, window}; null when it starts one), live, refusal ("" when a
                                             message can be sent now)
  playground say ID (--note-file F | --text T) [--fresh] [--anyway]
                                             POST playgrounds/ID/chat/ {message, fresh?, anyway?} (run; a session with a
                                             lane is refused): the next turn, queued in its worktree, resuming the
                                             session, or with --fresh starting a new one; 409 while one is under way, or
                                             while a linked subagent works there (--anyway goes on beside it)
  playground agent ID AGENT [--session SID]  POST playgrounds/ID/agents/ {agent, session?} (run): a lead's subagent
                                             linked to the playground it works in: {linked, playground, agent}
```

- **`playground`** (JSW-124): a playground (JSW-122) is a worktree with no issue, and its chat one Claude session in
  it: each message is a turn, an app run of kind `playground` whose prompt is the message, the first starting the
  session and every later one resuming it, unless it is sent `--fresh` (backlog 688): that turn starts a new session,
  which the turns after it resume (`chat`'s `resume` says which session the next message would resume, how many turns
  it has had and its last context, to choose by). A turn holds the worktree as an executor run does (one at a time; a
  Discard waits for it), commits every change on `playground/<name>` and never pushes; its asks and permissions are
  cards like any run's (`ask answer`). `say` prints the turn: `wait <its id> --until end` (again after a `notice`), then `chat` reads its
  reply. The API's body also takes `chat` (which of the playground's chats), `profile` (the worker profile it runs on
  from this message on) and `subagents` (what its subagents run on from then: a profile's id, fixed whatever the chat
  asks for, or `"same"` as the chat); `playground say` has no option for them yet (backlog 945).
  A chat with little room left before its context limit refuses a message, saying how much, unless `--anyway`; one at its
  limit takes none: `--fresh` starts a new chat (the read's `resume`: `limit`, `state`).
  After Convert to issue (JSW-123) the chat is kept, read only, on the issue view, and `say` is refused.
  **A lead's own subagents**: a lead that has a subagent (the Agent tool) work in a playground's worktree runs
  `playground agent <playground> <agent id>` as soon as the tool answers with the id: the lead works from its own
  folder, so the app can't tell where its subagents work. The playground's Subagents tab then shows it (under the
  message that led to it, with its cost, added to the playground's), and while it works a message, a Convert to issue
  and a Discard wait for it. Only the calling lead's own, unless `--session` names the lead conversation that started it
  (an older one, while its transcript exists). A chat's subagents need no link: they are found by themselves.

- **`epic`** (JSW-76): the epic is Jira's Epic; its issues and stories are its children in Jira (an
  issue is filed under it with `jira.sh issue edit --parent`, or by the assigner when the request names
  `Epic: <KEY>`). The app links what Jira can't hold: ideas (their open questions count as decisions
  left), backlog items, requests, jobs and refs, one epic per thing (linking it elsewhere moves it). A
  request on an epic sends its assigner `Epic: <KEY>`; the items an epic's idea is promoted into, and
  a request made of an epic's items, are on that epic. Writes are the `plan` scope's, as the backlog's.

- **`recap`** (JSW-56) is what happened in a window, gathered by the app from its
  records, with no model: the events with their authors (`mine` marks the session's
  own), the runs (outcome, report, PRs, a live one's pending cards), the commits on
  each repo's base branch, the PRs listed and merged, the Jira status moves, the
  conversation's last turns and its last compaction summary. `--session` is a
  session's window (its login to its end); for a lead it adds `handover`, its brief
  or why it is missing, and with a brief marks what came after it. With no filter,
  the last 24 hours. A source it couldn't read is in `gaps`, never shown as none.
  It is read on demand only (JSW-59): no lead's start line carries a recap.

- **`lead instructions`** reads the user's standing instructions (`version`, `text`);
  `whoami`'s `session.lead.instructions.moved` says when the lead's start line's
  version is no longer the current one. Saving them is the user's (Settings → Lead).

- **`lead handover`** stores the live lead's handover brief, a new version each time;
  any other session is refused (`5`), a token handed over gets `3`. It is as
  long as it needs to be: only one the next lead's start line can't carry is refused (`5`,
  the size and by how much in the reason). That line's last argument, whole (command, code,
  header, brief), may be **100,000 bytes**; Linux takes 131,072 in one argument.

- **`lead thread`** (backlog 992) works the **open threads**: what was agreed with or promised
  to the user, isn't finished, and no other record says (what an issue, a backlog item or an
  idea says stays there). One list, the lead's seat's: the next lead has it, with nothing handed
  over. `waits_on` is `user`, `lead`, or what else, in words (80 letters); `text` 1,000,
  `ending` 300. `ref`, what it hangs on, is one of an issue's key, `idea:N`, `item:N`, `run:N`, a
  pull request's address, or a page's (`https://…`, or the app's own `/projects/…`); one the app
  can't read is refused (`5`). The list answers it as `link`, with its status, and
  `may_be_finished` when that is done: said, never closed by the app. Writing is the live lead's and
  the user's (Settings → Lead, "Open threads"); any session that reads, reads them.
  **What the user changed is told**: every answer to the live lead carries
  `X-Jsw-Threads-Changed: <how many>` until it has confirmed them, and `jsw` says so on stderr after
  the command, whatever it was. The list's `changed`, its first key, says what (`added`, `edited`,
  `closed`, `reopened`; closed ones too), each with its `number`. **Listing marks nothing read**: an
  answer may be cut (`jq`, `head`) before the lead sees it. The lead reads them, goes by them, then
  confirms them, `lead thread read N...`: all of them or none, `5` when a number isn't an unread
  change (read already, or changed again since: list again). **Until then its own edit, close and
  reopen of that thread are refused** (`5`), and the reason shows the user's change; the user's
  writes are never refused for the lead's. An app without the list answers `4`.

- **`lead brief`** (JSW-59) reads a lead's brief alone (`lead`, `version`, `text`, `how`,
  `by`, `at`, `chars`, `versions`), the latest or `--version N`; read scope.
  Without `--of`, the lead this session started after: `whoami`'s
  `session.lead.brief` is `{of, started, current, moved, without}` (`of` that lead,
  `started` the version its line carried, `current` the latest, `moved` true when it was
  written or rewritten since the line was built, `without` true when the user chose to
  start without one). No brief (or no such version): `4`.

- **A run that stopped goes on** (JSW-177): cancelled, failed, lost, or on the usage limit. How a run goes on is
  the app's to say, in its `go_on` (`run show`): `{from, how, refused}`, `how` `resume` (it stopped on the usage
  limit), `continue` (it stopped short), `changes` (it finished: `--revise`) or `start` (no conversation to go on
  with), `from` the run whose conversation goes on (an earlier one, when this run never started), `refused` why it
  can't now. `run resume RUN` goes on with the first two, in the same session, worktree and branch: it is told how it
  stopped, who cancelled it, which subagents were cut off with it, and your `--note`, if any. Of a conversation that ended
  more than a day ago it says so on stderr (`ended_long_ago`: when, that its issue is Done, that its backlog request had
  failed) and goes on; the page asks a person once there. `run cancel RUN` stops a
  queued or running run under your name and keeps its session. Its process ends within seconds (`finished` is null
  until then, and nothing goes on there before); a command it had detached, a server for example, lives on.

- **A run with a previous session.** `run` without `--revise` or `--fresh`, when the
  issue's latest run of that kind left a session to go on with, is refused (exit `5`) with
  the choice on stdout (`choose`: `resume` first for one that stopped): whether its cache is still warm, what resuming it would cost
  and what a fresh run would. `--revise` needs a `--note`. **A session with little room left**
  before its context limit (the choice's `room`: `{context, limit, state}`, `state` `enough`,
  `little` or `none`) says so before anything starts: `--revise` is refused (`5`) with how much is
  left, and goes on only with `--anyway`. One at its limit (`none`) is refused always, and the
  choice is `["fresh"]` alone: `--fresh --note` its report (`run show`), or raise the limit on Setup.

- **`wait`** wakes on any change of the runs named (a run's status, a new ask, an
  ask's answer), never because an ask is already pending; `--until ask` on a new
  ask or a run's end, `--until end` on a run's end, which an ended run gives at once.
  **A notice wakes every form**, `"woke": "notice"` with its `event`: `run.over_time` (the run works
  longer than its kind's minutes: how long, what it does or waits for, whether it is quiet; nothing
  stops it, and it comes again only once, if the run goes quiet after), `run.context_high` (its
  context nears its limit: `warn`, `high`) and `run.context_limit` (it reached it and is stopping).
  The run still runs: decide, then wait again from `after`.
  Its answer's `after` is the next wait's `--after`, so nothing between two waits is
  missed. A timeout is exit `0` with `"woke": "timeout"`. Every answer's `runs` is the
  ids watched. A wait that fails once its cursor is taken (the app gone under the
  long-poll, a failed read) still prints `{"woke": "error", "after", "runs"}` on stdout,
  with the failure's exit code and its reason on stderr: the next wait starts from that
  `after`, so nothing that happened meanwhile is skipped.

- **`wait --mine`** (JSW-111) watches every run of the calling session's own instead of
  the runs named (the two are exclusive, exit `2`): the app links a run to the agent
  session whose token queued it, and a revision, a resume (the user's, or one waiting
  for the reset) and its executor's QA run keep that link, so nobody keeps the list.
  A lead's own are the **seat's** (JSW-115): every live run any lead session started,
  so a new lead watches what an earlier one left running, and the app's resumes of
  it, with nothing written at the handover; its `pending` is the seat's too. Any
  other session's are its own only.
  The set (`GET agent/runs/?live=1&after=N`: the live ones and those with an event
  after the cursor, so an end between two waits is read from its event, and the answer's
  `after` moves past it: a run that ended is answered once, `--until end|ask` included)
  is read at the start, each round (60 s at most) and when a round brings an event of a
  run outside it: a run queued during the wait joins it. Its own `run.queued`
  (`by_agent_session` itself) doesn't wake it; a run queued on its behalf does. With no
  run of its own and nothing `pending` (a feature's start whose run isn't queued yet, an
  executor run whose QA isn't read yet) it answers at once, `"woke": "idle"` (exit `0`),
  so a loop around it ends. A revision or a resume of a run whose session has ended (a
  lead handed over) is the asking session's. An agent session's
  only: no token or a 401 is `3`, a staff session `5`; an app from before JSW-111
  answers 404, said as an older app (`4`). Additive: `API_VERSION` stays 1.
  Its **landings** (JSW-116) are in the set by the same rules: `agent/runs/`'s `landings`
  (`[{id, issue_key, project, status, requested_by, asked, created, finished, error}]`),
  the ones it asked for with `merge` (`Landing.agent_session`; a lead's, the seat's) and,
  `asked` false, the ones anybody else started (the user's Merge) on an issue one of its
  runs worked, live or with an event after the cursor. A landing's end is
  `landing.finished` (done, failed, paused) or `landing.cancelled`; its own
  `landing.queued` (`by_agent_session` itself) doesn't wake it. A landing's wake has the
  landing in `landing` and `run` null; every answer's `landings` is the ids watched. An
  app from before JSW-116 has no `landings` key: runs only, as before.

- **`wait --landing KEY|ID`** (JSW-116): a landing isn't a run, so `wait RUN…` can't take
  one. ID is `merge`'s answer's `id`; a KEY is the issue's newest landing (`GET issues/KEY/work/`'s `landings`, exit `4` with none). It reads `GET landings/ID/` (the
  landing as its tab shows it: `status`, `error`, `steps`, `merged`, `project`,
  `agent_session`), and answers `"woke": "end"` at once when the landing has ended (any
  status but queued or running), whatever `--until` says (the default, `change`, too: an
  ended landing has no event left); else on its
  `landing.finished` or `landing.cancelled`; `--until change` also on its
  `landing.started` and each `landing.step`. `--until ask` is refused (`2`): a landing
  never asks. Its answer is `wait`'s, with the landing in `landing`. The newest landing may be
  an old one, so with a KEY it says on stderr which it is and when it was asked for.
  `--queued-after N` (with a KEY) takes only a landing queued after event N and waits while
  there is none, until its timeout: the way to ask after a `merge` that wasn't confirmed.

- **`events --follow`** prints each event as it commits until its `--timeout` (none:
  until stopped); `--limit` caps a page, never a follow. A watch that must end on one
  event says so (JSW-116): `--first` exits `0` after the first event the filters match,
  `--until-type T` after the first event of type T (a family as `landing.*`), each one
  before it printed; a timeout first is exit `0` too, with a line on stderr that the
  event never came. Both are refused without `--follow`, and together (`2`).

- **`ask answer`** answers a question card with `--option` / `--recommended`, as the
  agent; with `--relayed` it records the user's own answer, given in chat (`by` is
  then `admin (relayed by lead-3)`), which needs the options named, never
  `--recommended`. The lead answers as itself only under away mode's "Answer
  question cards" box; with the user present it relays. A permission card is
  decided with `--allow` / `--deny` (`--note` for the run to read): the user's,
  and the lead's only under away mode's "Answer permission cards" box, for that
  call alone (never a rule for the run or the project). The app refuses the rest
  with its reason (`5`).

- **`approve KEY`** approves an issue on its review: the user's, and the lead's
  under away mode's "Approve an issue" box.

- **Teams** (JSW-61). A team is a station's named set of worker profiles, one per
  role (`assigner`, `executor`, `reviewer`, `qa`); a backlog request picks its team at
  planning, and every run of its issues takes its role's profile from it. `teams`
  prints `{station, roles, default, teams, builtin}`: `default` the station's default
  team's name (`null`: none, so the built-in default applies), each team
  `{id, name, default, roles}` with each role `{profile, model, effort}` (`profile`
  `null`: that role's built-in model and effort), `builtin` each role's
  `{model, effort}`. `backlog request plan ID --team NAME` sends the team's id; without
  `--team` the body names none and the app presets the station's default team.
  `--profile` is the assigner run's own override, not the request's team.
  `backlog request team ID NAME` changes a `planning` or `planned` request's team; it
  applies to the runs not yet queued (a queued or running one keeps its profile). An
  unknown team name is `4`, before any write, the reason listing the teams; a request
  past `planned` is `5` (the app's 409). Both writes are the plan scope's, as `plan`.

- **An item's writes** (JSW-127): the lead's, recorded under its own name (never a
  typed `--by`, as `manage.py backlog` takes). `edit ID` changes a new or triaged
  item's `--title`, `--what`/`--what-file`, `--why`/`--why-file`, `--urgency` and
  `--impact` (staff and the lead; a manager is refused, `5`); `--ref R` **adds** to its
  refs and `--no-refs` clears them first, in whatever order given, so
  `--no-refs --ref X` leaves exactly `[X]`; a field given twice is `2`. `merge ID --into ID` (a duplicate), `reject ID --reason R` (its text, refs and history kept) and
  `reopen ID` (a merged or rejected item back to new) are the plan scope's, as
  `triage`. `done ID --issue KEY` closes an item the work of an issue settles: planned
  with `KEY` in its `issue_keys` (a planned item gets `KEY` added), the issue's Done-ness
  read from the Jira read model like any planned item's; any well-formed key, synced or
  not; refused (`5`) in a request, merged or rejected, and for a malformed key. Each
  prints the item as the app answers it.

- **An item's tags** (backlog 1020): which part of the app or which kind of work it is
  about, several per item, from **one list per project**. `backlog tags` prints the list,
  `{tags: [{name, open, total}]}`, `open` a tag's items not planned yet: read it before
  you add an item, and tag the item from it (`add --tag T…`; `edit ID --tag T… --no-tag T…`,
  which goes on an item in any state). A name the list hasn't is `5`, the reason naming the
  closest one and the list: never make a tag to get past it, unless you hold the plan scope
  and none of them fits. `list --tag T…` prints the items that have **all** of them. Who
  may add an item may tag it (the `backlog` scope); `tags add|rename|merge|remove`, which
  change the list and every item that has the tag, are the plan scope's.

- **`backlog idea`** (JSW-54) works ideas, the stage before the backlog: a "what if",
  explored, then promoted into backlog items (`promote ID --item TITLE…` or
  `--item-file F`, a JSON list of `{title, what?, why?, urgency?, impact?}`), parked or
  dropped (`status ID dropped --reason R`). `add` takes `--title` and
  `--words W | --words-file F` (the user's words), `--body-file F` (the design),
  `--source`, `--ref R…`, `--conversation` (a conversation's id or session id) and
  `--moment`; `edit ID` the same text, `--ref R… | --no-refs`, and
  `--depends-on`, `--alternative-to`, `--part-of` (comma lists of idea ids: each kind
  given replaces that kind, `''` empties it). A field given twice (a flag and its
  `-file`) is a usage error. The writes are the plan scope's, as `triage`: a staff
  session or the lead conversation, with no seat to take.

- **`backlog idea question answer ID N (--answer A | --answer-file F) --relayed`** records
  the user's own words, given in chat, as the answer to an idea's open question: an
  agent's answer is refused (`5`) without `--relayed`, which is how the app tells the
  user's words from an agent's. The others:
  `question add ID --text T [--suggestion S | --suggestion-file F]`,
  `question withdraw ID N [--reason R]`; `question list` is the "waiting on you" list
  across every project.

- **Jobs, version 2** (`machine …`): a job whose steps a state machine decides (the
  first: `web-research`, planner → the user's card → researchers → checker → writer →
  the user's card). It runs by itself between cards; each agent is an app run
  (`machine show` names it, `run show RUN`), with the model, effort and tools its role
  was given at the start: `web` (search, open pages), `project` (read the project's
  files, never its secrets), or none. **A card is the user's**: a session relays the
  answer they gave in chat (`--relayed`, recorded as theirs), and is refused (`5`)
  without it. A `stuck` job says why in `error`: `machine retry` or `machine cancel`.
  One whole job:

  ```bash
  jsw.sh machine start web-research --project app --set topic="Tea" --set roles.checker.model=sonnet
  jsw.sh machine wait 7                      # woke: card, its questions in job.blocks[-1].show
  jsw.sh machine answer 31 approve --relayed # 31: job.card.id
  jsw.sh machine wait 7                      # the report's card
  jsw.sh machine answer 38 approve --relayed
  jsw.sh machine show 7                      # output.report
  ```

- **Jobs** (JSW-62): work for the system itself (an architecture review, an
  investigation, an audit) as a project's job: a skill or a prompt, a manager and
  its agents, every one an app run. The manager holds the skill's judgment in steps: **plan**
  (`job plan --propose -`, a JSON list of nodes `{id, title, size, brief, role}`:
  `role` is the team seat its agent takes, `reviewer` by default, `brief` all it sees),
  then the user shapes the plan on the app's plan card (merge, drop, add, or revise
  with a note) and runs it; **start** (`job agent start --node ID` once per node,
  `--brief-file -` to rewrite a merged or added node's brief; never sub-agents of its
  own); then, once every agent ended, **report** (`job report -`, the report's text,
  kept by the app; a terminal job's conversation may hand `job report FILE`, a file in
  the project's notes folder, instead). An agent's final message is its output
  (`job show` lists each node's run, `run show RUN` its report).

  - **Where it runs, and with what** (JSW-101): a job's **environment** is chosen at
    its start (`--environment`, else its kind's default): `main`, the project's main
    checkout, notes-only; `worktree`, a dedicated worktree made at the start (branch
    `job/<id>`); `instance`, that worktree with its own running instance of the
    stack. The step mover starts nothing until it is made; a make that fails stops
    the job (`job retry` makes it again). As the job ends it is released once (an
    instance is stopped, the worktree kept). `job show`'s `environment` says where
    and in what state (`making`, `ready`, `failed`, `released`, `wiped`).

    **Wipe** (`job wipe`, or the job page) is the user's; the lead's only when the
    user said so, under its away mode's Wipe box or the user's `wipe` grant on the
    project; never another agent's or a job's run's (`5`). It is refused while the
    job runs, and fails, removing nothing, while the worktree holds uncommitted work
    or a commit on no remote (`repos.sh remove-check`, as an issue's worktree).

    The **manager** is the same everywhere: `Read`, `Grep`, `Glob`, `jsw` and
    AskUserQuestion, and no other built-in tool is offered (`--tools`); any other
    call is refused by the app without a card. The app allows `jsw` only as
    `bash <the plugin's jsw.sh> <verb> …` by that absolute path, for the manager's
    verbs (`job show|plan|agent|report|wait`, `run show`, `backlog add`), with plain
    words and quoted strings (no `$`, backslash, backtick or `#`), no option before
    the verb and no `--url` (and `jsw.sh` refuses `--url` to another host while
    `JSW_TOKEN` is set), every file operand `-` (`--propose`, `--edits`,
    `--brief-file`, `--what-file`, `--why-file` and `job report`'s FILE: a path would
    carry any file it can read into the app), fed at most one `<<'EOF'` … `EOF`:
    that is how it hands the plan, a brief, an item's text and the report. What the app can't see: Claude Code's own
    read-only commands (`ls`, `cat`, `git log`) run without asking it, and so would a
    `permissions.allow` rule in a Claude Code settings file.

    **Agents** get `Read`, `Grep`, `Glob` (and the project's `WebFetch`, `WebSearch`
    and `Skill` rules); in a dedicated environment, the extended boxes ticked at the
    start (`--tools`, none by default) add: `shell`, Claude Code's read-only
    commands (any other is a card); `web`, `WebFetch` and `WebSearch`; `write`,
    `Write`, `Edit` and `Bash`. Monitor runs commands: no agent gets it. A run given
    `write` takes its environment's one checkout slot, so two never write there at
    once. `--tools` in the main checkout is refused (`5`).

  - **What it runs** (JSW-63): a job starts from a **kind** (`--kind NAME`) or a
    **prompt** (`--prompt-file F`, `-` for stdin). A kind is a skill the user added
    in the app (Jobs → Kinds; the app never scans for skills) by the name Claude
    Code invokes it by (`architecture-review`, `plugin:skill`) or its folder's
    path, with a card: title, purpose, the manager's seat and the role its agents
    take when the plan names none, and defaults (team, who drives, arguments) that
    fill what `job start` doesn't give. `job kinds` lists them, each with its
    skill's check read now (found where, its frontmatter, `invoke`). A bare name
    resolves to the project's `.claude/skills/<name>`, then `~/.claude/skills/<name>`;
    `plugin:skill` to that plugin's `skills/<skill>` (`jira-sdlc` is the app's own);
    a path is invoked by its frontmatter `name` when that name finds the same
    folder, and otherwise its manager is told to read its `SKILL.md` and follow it.
    A kind whose skill isn't found for the job's project is refused at the start
    (`5`). A prompt is the job's instruction, written in the skill's place on the
    manager's first prompt and kept with the job (`job show`'s `prompt`): the same
    steps, plan card, agents and report; it takes no `--args`. `--skill` went with
    JSW-63 (`2`; the API refuses `skill` with `5`): a skill runs as a job once it
    is a kind.

  - **The jsw job contract, for skill authors**: a skill written for jobs (it
    calls the verbs above itself) declares it in its frontmatter, under the Agent
    Skills format's `metadata` map:

    ```yaml
    metadata:
      jsw-job: "1"
    ```

    The kind's card shows whether its skill declares it. It is information, not a
    gate: the app's step texts tell every manager the verbs, so any skill, and any
    prompt, can run as a job. Outside a job (no app), such a skill falls back to
    sub-agents of its own.

  - **Who drives** (`--drive`): `fresh`, the app runs a fresh manager run per step;
    `continue`, the app resumes one manager conversation step by step; `terminal`,
    this conversation runs the skill itself (signed in: its own session drives the
    job, `cwd` its folder; the lead, since starting a job is `plan`), shows the plan in
    its chat, and the user runs it on the app's plan card: this conversation is refused
    `job plan --run` and `--revise` on its job, whatever session it holds and after a
    Take over too (JSW-100: the conversation that proposed a plan doesn't approve it).
    The app runs the agents in
    every mode, and takes a terminal job over (the user's Take over) once that
    conversation has gone quiet.

  - **A manager run's token**: the app gives each manager run `JSW_TOKEN`, `JSW_URL`
    and `JSW_JOB` (so `JOB` may be left out), bound to that run's own session and
    good only for its job's verb of its step (`plan --propose` in the plan step,
    `agent start` in the start step, `report` in the report step), gone when the run
    ends (`3`). Any other write is refused (`5`).

  - **`job wait`** answers at once when the job is already where `--until` asks
    (`plan`: a plan proposed, the card waiting; `agents`: every agent ended, the
    report due), and a job that is `done`, `stopped` or `cancelled` ends every wait
    (`"woke": "end"`). A `stopped` job (an agent that failed, a step that ended
    without its output) waits for whoever drives: `job retry` queues that run's
    step or node again. A node stopped by the usage limit, or lost to a restart,
    resumes by itself; `job show`'s `paused` says until when.

- Exit codes: `0` ok · `1` unexpected · `2` usage · `3` auth (401) · `4` not found ·
  `5` refused, with its reason (a 429, too many calls, too) · `6` the app unreachable ·
  `7` a version mismatch · `8` the user denied the sign-in · `9` a sign-in request
  nobody answered · `10` the app was asked and didn't answer in time, or broke off: it may
  have done it, or still do (`6` is only nobody there: nothing was asked). `merge` then prints
  the landing queued since it asked, exit 0, or says "asked, not confirmed yet" with the
  command that shows it, `jsw wait --landing KEY --queued-after N` (never the landing from
  before the question): look before asking again.
  Tests: `jsw.test.sh`, against a stub server.

### A run's environment

A skill the app runs headless (an executor, a reviewer, a QA run, a job's run, …) gets
these in its environment, from an allow-list (never the app's own secrets), and reads
them by name; each is unset in a run outside the app.

| Variable | What it holds |
| -- | -- |
| `JSW_RUN` | the run's id in the app: the run a record names (`repos.sh record review`, JSW-87) |
| `JSW_TOKEN`, `JSW_URL`, `JSW_JOB`, `JSW_PROJECT` | a job's manager run only (JSW-62): its job token and where the app is, for `jsw` (above) |

**No run is stopped for its time**, and none is told a time. What a run has is a context limit
(900,000 tokens by default, by project and kind: Setup → Workers → Run limits). The app tells it at
its start (in its system prompt, a resumed one in its prompt), with the words a message about it
begins with: `Context limit reached (from the jira-sdlc app)`. When the conversation reaches the
limit, that message comes after its next tool call (a hook of the run's `--settings`): it takes no
new work, finishes its step, commits, and ends with its usual report and what is left to do, then
`CONTEXT LIMIT REACHED`, alone (contract: run-marks). It ends `failed` with the `outcome`
`context_limit`, an interruption, its `error` saying so; one that goes on is ended before its
window is full. The next round is a fresh run, started by the user or the lead with that report as
its note. The runs' `--settings` also turn Claude Code's auto-compact off, whatever the computer's
own settings say.

### The app's side, call by call

What the app answers to each call, and where it serves it (paths in
`jira-sdlc-web/backend/server/`). These were the workspace's contract rows until JSW-60;
`contracts/jsw-api.txt` holds the version handshake every call starts with, which both
members test. A change to one of these is a change to both members, made in one issue.

| Call | What the app answers | Where |
| -- | -- | -- |
| `jsw.sh` (JSW-43), the other way round: a session's command over the app's API, for each call below | its handshake: `GET status/version/`, `{api, events}`; every call stops (exit 7) unless both are the ones it speaks (`JSW_API`, `JSW_EVENTS` in `jsw.sh`). A refusal (400, 403, 409) is `{"error": reason}`, exit 5; 401 exit 3; 404 exit 4 | where the app serves it: `core/version.py` (`API_VERSION`), `core/events.py` (`EVENTS_VERSION`) |
| `jsw.sh login --code C`, `whoami`, the conversation's id on every call (JSW-55) | `POST agent/exchange/` `{code}` → `{token, session}` (the token kept `0600` in `<config>/jira-sdlc/jsw/<URL>.<conversation id>.json`, a file per app URL and conversation, never printed; `<URL>.no-conversation.json` outside one; the per-URL file of before is never read), then `Authorization: Bearer` on every call. **Every call, the exchange included, carries `X-Jsw-Conversation: <CLAUDE_CODE_SESSION_ID>`** (none outside Claude Code): the app binds the session to it at the exchange (`session.conversation_id`) and answers a bound session's token from another conversation, or from none, with a 401 whose reason names the bound one (`lead-3 is bound to conversation <id>: this call comes from …`; `jsw` exit 3). A lead's code is refused (403) without the header, unused. `claude --resume` / `--continue` keep the id (checked on 2.1.332), `--fork-session` doesn't. `GET agent/me/`: `{kind, name, session}`; a lead's `session.away` is its away grant as it stands now, `{on, until, ended, boxes: {merge, done, wipe, approve, answer, permission}, in_force, set_by, set_at}`, read there by the lead before each action a box gates, never from memory | `core/agent_views.py`, `core/agents.py` (`exchange`, `session_for_token`, `conversation_of`, `away`), `core/actors.py`, `core/front_door.py` |
| `jsw.sh login --request`, `login --wait` (backlog 49; `contracts/jsw-api.txt`, `login-request`) | `POST agent/requests/` `{label?, scopes?, lane?, hours?, again?, replaces?}` → 201 `{request: {id, check, label, scopes, lane, hours, left_out, expires_at, minutes, path, web}, secret}`: from loopback only (403), 10 a minute (429), five waiting at most (409), refused to the live lead's conversation (409). The link is `web` + `path` and is not enough for the token; `secret` is, kept `0600` in `<URL>.<conversation id>.request`, never printed. `POST agent/requests/state/` `{secret, wait}` (0-25 s) → `{state}`: `pending`, `allowed`, `denied`, `ended`, `collected`, never the token; `POST agent/requests/collect/` `{secret}` → 201 `{token, session}` once, from the conversation that asked (409 else). The user's side is staff only, by session and CSRF: `GET agent/requests/`, `GET agent/requests/<id>/`, `POST …/<id>/allow/` `{scopes?, hours?}` (less, never more), `POST …/<id>/deny/`. Near a session's end every answer to it carries `X-Jsw-Ends-In: <seconds>` | `core/login_request_views.py`, `core/login_requests.py`, `core/front_door.py` |
| the lead conversation (JSW-55): the app's Lead view (Settings → Lead) and the plugin's `/jira-sdlc:lead <code>` | the view makes one at `POST agent/lead/` (staff) `{without_brief?}` → `{session, code, command}`, `command` the start line (JSW-56, below), shown once; **the gate** (JSW-59): while the predecessor has no brief, a 409 naming it and the ways on (its `/jira-sdlc:handover`, a late one), unless `without_brief: true` (the user's explicit choice, kept on the row); `GET agent/lead/` is the view (`lead`, `waiting`, `past`, `boxes`, `instructions`, `predecessor` with `handover` and `handover_run`; each lead's `start_brief` `{of, version, without}`), `PUT agent/lead/away/` `{on?, boxes?, until?}` the user's away grant (staff only: an agent, the lead included, is refused). The skill runs `jsw.sh login --code` (exit 0: bound, and the previous lead ended in the same transaction, its token from then on a 401 naming the handover; 5: the code used, expired, or exchanged outside a conversation), then reads `whoami` (`session.role` `lead`, `state`, `conversation_id`, `away`), `status` (`rows[].group`, `waiting_on`, `latest_run`) and `backlog idea question list`; without a code it goes on only when `whoami` says this conversation is the live lead. A lead has every scope, no lane, no expiry (`expires_at` null); its `plan` writes need no seat taken and the staff session is never refused. What a box gates is refused with a reason naming the box (403), and each use is an `agent.away_used` event | `core/agents.py` (`create_lead`, `exchange`, `set_away`, `lead_payload`, `AWAY_BOXES`), `core/lead_start.py` (`starting_with`, the gate), `core/actors.py` (`_check`, `actor_allows`), `core/agent_views.py` (`LeadView`, `LeadAwayView`); the plugin's `skills/lead/SKILL.md` |
| the lead's start line (JSW-56, JSW-59) | `command`, built by `core.lead_start.start_line`: `claude --plugin-dir '<JSW_PLUGIN_ROOT>' --append-system-prompt '<the standing instructions>' '/jira-sdlc:lead <code>` + newline + `<the predecessor's brief>'`, each argument in single quotes, each `'` as `'\''`, newlines kept; no instructions → no `--append-system-prompt`. The brief is the predecessor's (the live lead when the code is made, else the latest that started) latest version when the code is made, after a header line, `Handover brief of <label> (v<N>, <how>):`, then a blank line and its text; never in the system prompt, and no recap on the line. No predecessor → nothing after the code; started without a brief by the user's choice → one line, `The user chose to start without <label>'s handover brief: it has none. Its facts:` and the recap's command, `jsw recap --session <id>`, in backticks. The skills' names are the contract: `/jira-sdlc:lead` reads its arguments' first word as the code and the rest as the brief (naming `$ARGUMENTS` once: measured on Claude Code 2.1.332, the arguments reach the model once in the command message plus once per placeholder, or once in an appended `ARGUMENTS:` line with none), `/jira-sdlc:handover` is what a handover run starts | `core/lead_start.py` (`start_line`, `line_for`, `starting_with`, `brief_text`, `without_line`, `LEAD_SKILL`, `HANDOVER_SKILL`); the plugin's `skills/lead/SKILL.md` |
| `jsw.sh lead instructions [--text]`, and `whoami`'s `session.lead` (JSW-56) | `GET agent/lead/instructions/` (anyone): `{version, text, by, at, versions}`; `PUT` `{text}` staff only (a new version; 409 for the current text; an agent, the lead included, 403). `whoami`'s lead session carries `lead: {instructions: {started, current, moved}, handover: {version, how, at} \| null, brief: {of: {id, label} \| null, started, current, moved, without}}` (JSW-59: the brief it started with in place of `recap_of` / `recap_cut`; `started` the version its line carried, `current` the predecessor's latest, `moved` true when they differ, `without` the user started it without one): the lead reads the instructions again when theirs moved, and the brief alone (`jsw.sh lead brief [--of ID] [--version N] [--text]`, `GET agent/lead/<id>/brief/`, read scope: `{lead, version, text, how, by, at, run, chars, versions}`, 404 when it has none) when its `moved`, and after a compaction | `core/lead_start.py` (`save_instructions`, `instructions_state`, `brief_state`, `brief_payload`), `core/agents.py` (`payload`, `_lead_start`), `core/agent_views.py` (`LeadInstructionsView`, `LeadBriefView`) |
| `jsw.sh lead handover (--body-file F \| --text T)` (JSW-56), from `/jira-sdlc:handover` | `PUT agent/lead/handover/` `{text}` with the live lead's token only (any other session, the user's included, 403; a token handed over 401): a new `LeadHandover` version on its row, `how` `lead`, an `agent.handover_written` event (the text isn't in it). **No budget, one guard** (backlog 992; JSW-59's 8,000 characters are gone): the start line's last argument, whole (command, code, header, brief), may be 100,000 bytes (`ARGUMENT_MAX`; Linux takes 131,072 in one argument); a longer one is a 400, `the brief is too long for the next lead's start command: the part that carries it would be <N> bytes, …`, with how many bytes to take off. The app reads nothing in it: `## Last message to the user`, and an older or a late brief's `## Open threads`, are the two skills' agreement (`contracts/lead-start.txt`) | `core/lead_start.py` (`write_handover`, `too_long`, `ARGUMENT_MAX`), `core/agent_views.py` (`LeadHandoverView`); the plugin's `skills/handover/SKILL.md` |
| `jsw.sh lead thread list\|read\|add\|edit\|close\|reopen` (backlog 992; `contracts/jsw-api.txt`, `lead-threads`) | `GET agent/lead/threads/?status=open\|closed\|all` (read scope; `open` the default, the user's first; the last 100 closed): `{threads: [{id, text, waits_on, ref, link: {kind, label, title, state, path, url} \| null, may_be_finished, status, by, created, closed_at, closed_by, ending, user_change}], counts: {open, closed}}`, before them `changed: [{number, id, change, status, text, waits_on, ref, ending}]`; `POST agent/lead/threads/` `{text, waits_on, ref?}` → 201; `PATCH …/<id>/`; `POST …/<id>/close/` `{ending}` (the lead's says how it ended, the user's may leave it out); `POST …/<id>/reopen/` (the plan scope or staff; 400 a value refused, 403, 404, 409 closed or open already, or the lead's write on a thread with a change of the user's it hasn't confirmed, whose words the reason shows); `POST …/read/` `{changes: [number, …]}` → `{read, unread}`, the live lead's alone (409, none marked, when one isn't an unread change). `X-Jsw-Threads-Changed` on every answer to the live lead while the user's changes aren't confirmed read. Events `lead_thread.*` | `core/lead_threads.py`, `core/agent_views.py` (`LeadThreadsView`, …), `core/front_door.py` (`THREADS_HEADER`) |
| the late handover run (JSW-56): `POST agent/lead/<id>/handover-run/` (staff; `GET` the estimate) | a `Run` of kind `handover` (`lead` the lead), queued only when the lead has no brief, none is under way and its transcript is on this station (`409` otherwise, the reason said): `claude -p --resume <its conversation id> --fork-session --session-id <a new uuid> … --allowedTools Read Grep Glob --disallowedTools Bash Edit Write NotebookEdit`, stdin `/jira-sdlc:handover mode=late`, in the folder the conversation ran in (its transcript's `cwd`), its model the conversation's. Its final message is stored as the lead's brief (`how` `late`, `by` `run <id>, asked by <user>`), unless it is too long for a start line to carry (the same guard): then nothing is stored, never clipped, the run's `outcome` is `brief_too_long` and its payload's `refused` the reason (the Lead view shows it); the old conversation stays as it was. The estimate: the transcript's context × its model's 1-hour cache-write price, plus a brief's output | `core/lead_start.py` (`handover_estimate`, `queue_handover_run`, `handover_run_ended`), `core/setup_runs.py` (`_queue_handover`, `command`, `prompt`) |
| `jsw.sh recap [--since T] [--until T] [--session L\|ID] [--conversation ID] [--issue K] [--project S] [--markdown]` (JSW-56) | on demand only (JSW-59: no start line carries it; `jsw recap`, the Lead view's page, a late handover's input): `GET recap/` with the same query (`as=markdown` → `{markdown}`; read scope, anyone the front door lets in): `window` (`since`, `until`, `session`, `conversation`, `default`: the last 24 hours with no filter), `handover` (a lead's: `{state: present, text, version, how, by, at, run}` or `{state: missing, reason}`), `events` (`id, at, type, by, mine, key, project, subject, summary`, newest 300; `by` counts), `runs` (`id, kind, status, outcome, key, by, report` clipped, `prs, waiting, live`), `live`, `waiting`, `git` (each project's and member's base branch: `git log --first-parent`, read-only), `prs` (`listed` by the window's runs, `merged` by its landings), `jira` (status moves), `transcript` (`turns`, `compaction`, the conversation's last 12), `gaps` (what couldn't be read: never shown as none), `after_handover` (counts; each fact's `after_handover`). Times ISO 8601; 404 an unknown session, conversation or project, 400 a bad time | `core/recap.py` (`recap`, `markdown`, `window`), `core/agent_views.py` (`RecapView`) |
| `jsw.sh status`, `issue`, `run show`, `runs cost` | `GET active/`; `GET issues/<KEY>/work/` (`project.slug`, `shown`: the instance a run goes to, `runs.<kind>[0]` with `go_on` and `followup`); `GET runs/<id>/` (`status`, `go_on`, `asks`, `own_cost_usd`, `session_cost_usd`, …; `unfinished_subagents`, on a playground's turns too: `[{id, description, state, parent}]`, the subagents that stopped or failed in it and never finished, `state` `limit` (the usage limit), `failed`, `stopped` or `lost`); `GET prices/` (`window_k_usd`); `GET profiles/` (a profile's name → its id) | `core/issue_work.py`, `core/stream_views.py` (`RunDetail`), `core/setup_runs.py` (`payload`, `detail`), `core/run_costs.py` |
| `jsw.sh run executor\|reviewer`, `ask answer`, `approve` | `POST projects/<slug>/instances/<id>/runs/` `{kind, note, profile}`; `POST projects/<slug>/runs/<id>/revise/` `{note, anyway?}` (`anyway`: in a session with little room left; 400 with how much without it, and always at its context limit; a run's `room`); `POST projects/<slug>/runs/<run>/asks/<ask>/answer/`, the ask's run and project read from its `ask.created` event: a question card `{answers: [{id, pick}]}`, with `relayed: true` (`--relayed`, JSW-55) when it is the user's own answer given in chat (recorded `human:<user> (relayed by <label>)`, the `ask.answered` event's `relayed` true; the `answer` scope, no away box); a permission card `{allow, note?}` (`--allow` / `--deny`), which the app refuses any agent but the lead under away mode's box, and never with a `scope` (a rule for the run or the project stays the user's). `approve KEY`: `POST projects/<slug>/issues/<KEY>/review/approve/`, the slug from `GET issues/<KEY>/work/` | `core/views.py` (`instance_runs`, `issue_approve`), `core/setup_views.py` (`run_revise`, `run_answer`, `_answer_scope`), `core/asks.py` |
| `jsw.sh run relink RUN` (JSW-128) | `GET runs/<id>/` (its `project` slug), then `POST projects/<slug>/runs/<id>/relink/` `{}` → 200, the run as `GET runs/<id>/` has it, its record read from the world again, and `relinked`: `{kind, keys` or `prs, was, request}`. A run's record is never its final message's wording: an assigner's `issue_keys` are the issues its Jira account (the assigner role's) created in the run's window, read from Jira, with or without its `Assignment report` line (its `outcome` then says `planned`, `unmarked`, `asked` or `no_issues`), and the backlog request it plans moves on (`backlog.run_ended`); an executor's (resolve mode's too) or a reviewer's `prs` and `pr_url` are each repo's PR by the issue's branch, as `repos.sh next` reads them (members first, the root's last; `pr_url` the last). A run whose end couldn't read its PRs ends done with none, its `error` saying so until a relink reads them. Refused (409, exit 5): a live run, another kind, a world that couldn't be read or was read only in part (`repos.sh next` unknown, or a repo row in `error`: never "no PR"), an assigner run whose kept issues Jira reads none of (never erased) (its reason). Who: staff or the lead (`plan`). `run.relinked` `{by, kind, was, now, request}` | `core/setup_views.py` (`run_relink`), `core/setup_runs.py` (`relink`, `keep_made`, `world_keys`, `world_prs`) |
| `jsw.sh run cancel RUN` (JSW-177) | `GET runs/<id>/` (its `project` slug), then `POST projects/<slug>/runs/<id>/cancel/` → 200, the run: `cancelled`, `finished` null while its process still ends; 400 when it isn't queued or running. Who, by the run's kind: an executor's, a reviewer's, QA's and a chat turn, `run` on its issue; an assigner's and a Convert to issue, `plan`; the Stack tab's steps and a handover, the user alone; a job's run, its job's rule (`plan`). Recorded under the caller's name (`run.cancelled`, `by`) | `core/setup_views.py` (`setup_run_cancel`, `RUN_SCOPE`), `core/setup_runs.py` (`cancel_run`) |
| `jsw.sh run resume RUN [--note FILE] [--now] [--anyway]`, `job resume [JOB]` (JSW-65, JSW-177) | `GET runs/<id>/` (its `project` slug, and `queued_resume`: the id of its limit resume queued now, or null), then `POST projects/<slug>/runs/<id>/resume/` `{now?, note?, anyway?, little_room?}` → 201, the run that goes on in the session (`revises`, `continues`), never a fresh run, a job's run too; 400 with the rule's reason when it can't, or when it finished (`--revise`). After a cancel, a failure or a lost run it goes on at once, with `note`; `now` is refused there. `anyway`: with little room left too. **After the usage limit** (`limit_resume`), without `now` it waits for the reset (`not_before`), and a run whose resume is already queued is refused (`… is already queued for the reset: Resume now (--now) starts it at once`, exit 5); `now: true` resumes at once (a queued resume is released, never a second one queued) and records the user's word that the usage window is open (a `WindowWord`, `limit.window_open`): every queued run of the station waiting for the window is released (`run.released` with `by`, `why`, `now`). `POST jobs/<id>/resume/` `{now: true}` (409 unless the job is paused on the limit) → 200, the job: the word, its held nodes released, a limit-stopped node's session resumed, `job.resumed`. Who: a run's resume, staff or an agent with `run` (the lead under its run scope); a job's, staff or the lead (`plan`, JSW-100); the event's `by` is the caller's recorded name. If the window is still closed, the runs stop on the limit again and the hold comes back by itself | `core/setup_views.py` (`run_resume`), `core/job_views.py` (`JobResumeView`), `core/go_on.py` (the rule), `core/setup_runs.py` (`queue_resume`, `detail`), `core/jobs.py` (`resume_run`, `resume_job`, `window_open`, `limit_hold`) |
| `jsw.sh wait`, `events` | `GET events/?after=&types=&wait=N` (the long-poll, 0–60 s; `count`, `next` and `results` as every page): `wait` reads `run.*` / `setup_run.*` by their `Run` subject and `ask.*` by `payload.run`. `wait --mine` (JSW-111) first reads `GET agent/runs/?live=1&after=N` (an agent session's only: 401 with no token, 403 a staff session or a job's run, 400 a bad `after`) → `{session: {id, label}, runs: [{id, kind, status, outcome, issue_key, project, revises, limit_resume, not_before, requested_by, created, finished}], pending: [{kind, id, issue_key}], landings: [{id, issue_key, project, status, requested_by, asked, created, finished, error}]}` (`landings`, JSW-116: the ones it asked for and the user's on its runs' issues, 50 at most; `GET landings/<id>/` reads one, `wait --landing`'s; `landing.*` events by their `Landing` subject, `landing.queued`'s `by_agent_session` as `run.queued`'s) (`pending` with `live` only: a story's Start not finished, `story_start`, and an executor run of its own that ended done whose QA isn't read yet, `qa`, for 10 minutes at most), the session's own runs (`Run.agent_session`, set where the run is queued from the caller's token, kept along `revises` while that session is live (an ended one's chain is the asking session's), and on its executor's QA run; null for a staff session's and the app's own; `runs/<id>/`'s `agent_session` `{id, label}`), newest first, 100 at most; `run.queued`'s `agent_session` and `by_agent_session` tell a run it queued from one queued on its behalf. A live run's `run.activity` (JSW-47, one per heartbeat) is left out unless `include=activity`, so `wait` wakes on a run's changes of state and its notices only (`run.over_time`, `run.context_high`, `run.context_limit`, whatever `--until` says); a usage-limit stop is `status` `failed` with `outcome` `limit_stopped` (and `run.limit_stopped`), and a scheduled resume stays `queued` until its `not_before` | `core/views.py` (`EventViewSet`), `core/events.py`, `jira-sdlc-web/docs/events.md` |
| `jsw.sh backlog` | `projects/<slug>/backlog/items/` (list, add, show, triage; JSW-127: edit as a PATCH `{title?, what?, why?, urgency?, impact?, refs?, add_refs?}`, `refs` replacing and `add_refs` adding after it, the `edited` event's `refs: {was, now}`; backlog 1020: `tags` on an add, `add_tags` and `remove_tags` on an edit, `?tag=` (repeated) on the list, names from `projects/<slug>/backlog/tags/`: `{tags: [{name, open, total}]}`, a POST `{name}`, a PATCH `{name}` or DELETE of `…/tags/<name>/`, a POST `{into}` to its `merge/`, each answered with the list; 400 an unknown tag on an item or a filter, 404 on the list's routes, 409 a name taken; the contract's `backlog-tags` case; merge `{into}`, reject `{reason}`, reopen, done `{issue}`: 200 the item, 409 not in the state it acts on, 400 a bad value or a malformed key; done is `backlog.done_by_issue`, planned with the key and a `backlog_item.planned` event `{by, keys, issue, via}`; the contract's `backlog` case) and `…/requests/` (list, make, show, edit as a PATCH, discard, plan `{profile?, team?}`, team `{team}`: 200 the request, 409 unless `planning` or `planned`, 400 an unknown team). A request's JSON carries `team` (`{id, name}` or `null`) and `team_changes` (`[{by, at, from, to}]`, oldest first). Who adds an item (JSW-100): the `backlog` scope, so a staff session, the lead, a manager whose start code ticked it, or a job's manager run by its own token on its job's project; never a station, a signed-in user who isn't staff, nor an executor's or a reviewer's run. Who edits one: staff and the lead (its tags alone: whoever may add one); who merges, rejects, reopens and closes one as done, and changes the list of tags: the plan scope (staff and the lead). Each item's `added_by` is `{kind, session, run}`, from the token: `kind` `staff`, `agent`, `run`, `command` (`manage.py backlog`) or "" (from before); `session` `{id, label, role, name, conversation}` and `run` `{id, kind, job, node, issue, conversation}`, each or null | `core/backlog_views.py`, `core/backlog_tags.py`, `core/teams.py` |
| `jsw.sh teams` (JSW-61) | `GET teams/` (anyone): `{teams: [{id, name, default, roles: {<role>: Profile \| null}, created, updated}], default: <id> \| null, builtin: {<role>: {model, effort}}, roles, station}`, a Profile `{id, name, model, effort, note, retired}`; `jsw` resolves a team's name to its id here for `request plan --team` and `request team` | `core/teams.py` (`payload`, `change_request_team`), `core/router.py` |
| `jsw.sh job …` (JSW-62, JSW-63) | `GET jobs/kinds/` (anyone) `{kinds, seats, agent_roles, drives, contract: {key, version}}`, each kind `id, name, title, purpose, skill, manager_seat, agent_role, defaults: {team, drive, args}, by, created, updated, jobs, check: {skill, found, where, path, looked, name, description, contract, invoke, problems}`; `POST jobs/kinds/` `{skill, name?, title?, purpose?, manager_seat?, agent_role?, team?, drive?, args?}`, `PATCH`/`DELETE jobs/kinds/<id>/` (staff, an agent with `settings`), `POST jobs/kinds/check/` `{skill, project?}` (staff, an agent with `settings`, JSW-100: it reads any path it is given; writes nothing); `POST projects/<slug>/jobs/` `{kind \| prompt, args?, title?, drive?, team?, cwd?}` (`kind` a kind's name or id, its defaults for what is left out; `skill` refused; staff, the lead, `plan`, JSW-100; `terminal`: the lead, bound to its conversation, which drives it) → 201, the job; `GET projects/<slug>/jobs/` `{jobs}`; `GET jobs/?state=S,…` every project's (none: all), with `project_name`; `GET jobs/<id>/` (anyone): `id, project, title, skill, args, type` (`skill` / `prompt`), `kind` (`{id, name, title}` or null), `manager_seat, agent_role, drive, state` (`planning`, `plan_ready`, `running`, `reporting`, `done`, `stopped`, `cancelled`), `team, by, driver, session_id, nodes, runs, live_runs, agents` (`{total, live, done}`), `cost_usd, seconds, stop_reason, paused` (`{window, resumes_at}` or null), `report`, `plan_proposed, plan, plan_edits, plan_notes, plan_run_by, plan_run_at, node_runs` (each node with `runs, run, status, outcome, cost_usd, seconds`), `steps` (`[{step, run, status, outcome}]`), `run_details` (each run as `runs/<id>/` gives it, with `job_node`, `role`), `report_path, report_at, report_text, stopped_from, stop_run, can_take_over, prompt`. The verbs: `POST jobs/<id>/plan/` `{nodes}`, `…/plan/run/` `{edits}`, `…/plan/revise/` `{note}`, `…/agents/` `{node, brief?}` (201, the run), `…/report/` `{path, text}`, `…/cancel/`, `…/retry/`, `…/take-over/` (staff). Who: `plan/`, `agents/`, `report/`: the job's manager run's token in its step, a terminal job's driver, staff; the plan card's Run and Revise: staff and the lead (`plan`), never the conversation that proposed the plan (JSW-100: its driver's session, or any session of the job's conversation, whatever the drive, after a Take over too); cancel, retry, resume: staff and the lead (`plan`, JSW-100), and so is cancelling one of the job's runs (`POST projects/<slug>/runs/<id>/cancel/`). A refusal is 400 (the body), 403 (who), 409 (the job's state) | `core/job_views.py`, `core/jobs.py` (`refusal`, `run_for_token`, `detail`), `core/job_kinds.py` (`check`), `core/actors.py` (`RunUser`) |
| `jsw.sh merge <KEY>` | `POST issues/<KEY>/merge/` (JSW-44); a 404 that isn't the app's JSON refusal is "not in this app yet", exit 5. The app answers 201 with the queued landing (`landing_payload`: its `id`, which `wait --landing` takes, `status`, `after`, `project`, `agent_session`; JSW-116), 409 naming the condition that failed (the merge setting, the approval, the gate, the base, the head, CI), 403 without the `merge` scope or off the lane, a JSON 404 without a live worktree | `core/views.py` (`IssueMergeView`), `core/merge_policy.py` |
