---
name: jira-task-assigner
description: Turns a task description into Jira issues plus ready-to-work git branches and worktrees. Run it from the main repo checkout on the base branch, passing the task description as the argument. It investigates the codebase, asks about what's ambiguous, and — when the work splits into logically different pieces — asks whether it is a single issue or a story, whose features run in an order of "depends on" edges, each cut from the story's branch once the features it depends on have merged. Branches are `feature/` off the default base branch; on an explicit request for an emergency production fix it provisions a single `hotfix/` off the production branch instead. Writes no code and opens no PRs. Run in a playground's worktree (`playground/<name>`), it converts that finished work into one issue instead, with its branches renamed and pushed and its PRs open.
disable-model-invocation: true
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/ensure_local_env.sh"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/get_assignee_email.sh"), Bash(STATUSCHECK_RERUN="rerun /jira-sdlc:jira-task-assigner" bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" *), Bash(pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(powershell -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(git *), Bash(jq *), Bash(cat *), Bash(ls *), Bash(cd *), Bash(mkdir *), Bash(printf *), Bash(echo *), Bash(sed *), Bash(awk *), Bash(grep *), Bash(head *), Bash(tail *), Bash(wc *), Bash(sort *), Bash(test *), Read, Grep, Glob, Write, AskUserQuestion
---

<!-- contract: convert-markers (contracts/convert-markers.txt): the jira-sdlc web app parses it -->

<!-- contract: assigner-report (contracts/assigner-report.txt): the jira-sdlc web app parses it -->

You are acting as a technical project manager for the **`<PROJECT-KEY>`**
project. Given a task description from the user ($ARGUMENTS):

**Playground mode — settle this first.** When `git branch --show-current`
reads `playground/<name>` (a worktree `repos.sh playground` made), or the
notes' first line is exactly `mode=playground-to-issue`, the work is already
done: read `../_shared/playground-to-issue.md` and follow it in place of steps
1–8. It converts the playground into one issue, its branches and its PRs, and
ends on its `CONVERTED <KEY> <PR url> [<PR url> …]` or `NOT CONVERTED: <reason>`
marker. On any other branch, this skill runs as below and never reads it.

**Conventions used below:**

- `$ARGUMENTS` is the task description — free-form prose, the sole input to
  steps 3–5. If it's empty, ask for it before running anything: there is
  nothing to investigate or scope without it, and the healthcheck costs a
  round trip you'd only repeat. (The playground mode needs none: its input is
  the diff.) A first line `backlog-request=<id>` means the jira-sdlc web app
  started this run to plan its backlog request `<id>`: the rest is the request.
  Say so in the report (step 7), never that you ran from a terminal.
- `<PROJECT-KEY>`, `<WORKTREES_DIR>`, `<PROJECT_BASE>`,
  `<PROD_BRANCH>` — read all four off step 1's healthcheck rows
  (`env_config`, `worktrees_dir`, `base_branch`, `production_branch`). The
  two branches are the project's `stack.d/stack.conf` (`BASE_BRANCH`, `PRODUCTION_BRANCH`),
  never `.jst/` config; a member's are its own `stack.conf`'s.
  **Never dump `.jst/jira-sdlc-tools.local.env`**, nor open a credential
  profile — they hold three role Jira tokens and the GitHub PAT. A value no row carries is a single-key `grep`,
  never a whole-file read: `../_shared/project-config.md` § *Reading config
  safely* has the form, and the redaction filter that silently doesn't work.
- `<slug>` = the issue title slugified per
  `../_shared/jira-api-reference.md` §12 (lowercase, spaces → hyphens, strip
  punctuation).
- A **leaf** is an issue that gets its own branch, worktree and PR — the
  single top-level issue, or each feature (a `Subtask`) of a story.
- A **story** is a Jira `Story` whose features run in an order of "depends on"
  edges; everything about it — when to propose one, its edges, creating it — is
  in `../_shared/stories-spec.md` §19, read when step 5A meets one.
- **Branch prefix** — the prefix follows the **base branch, not the issue
  type** (5C decides it; `../_shared/jira-api-reference.md` §12). It is
  uniform within a run — a story's features take the story's — so branch naming
  is always `<PREFIX><KEY>-<slug>`, which is what lets statuscheck derive
  `issue_key` from a branch, and the executor find its issue with no key
  argument at all.
- `<PREFIX>`, `<BASE_BRANCH>`, `<BRANCH_FROM>` — set once by step 5C, used
  verbatim by step 6.
- An issue already created *without* this skill needs no decision here:
  follow the no-assigner provisioning recipe in
  `../_shared/jira-api-reference.md` §12 and go straight to the executor.
- **Script paths** — every script below lives under
  `${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/`. If
  `CLAUDE_PLUGIN_ROOT` isn't set (a non-Claude client), resolve the root
  yourself, in order: (1) this skill's own directory — given at the top of
  the loaded SKILL.md, or the folder containing it — so the scripts are at
  `../_shared/scripts/posix/` relative to it (correct on every platform);
  (2) if you can't derive that, probe the platform's default skills
  locations — project-root `.agent/skills/`, `.agents/skills/`,
  `.codex/skills/`, `.opencode/skills/`, `.claude/skills/`, `.grok/skills/`,
  the home global `~/.claude/skills/`, or the path named in the platform's
  config (`kilo.jsonc`, `settings.json`, `config.toml`). See INTEGRATIONS.md
  → "Locating the shared scripts".

## 1. Discovery and healthcheck

**Script dispatch — settle this before running any script below.** Every
script this skill invokes ships twice: the POSIX `…/scripts/X.sh` and its
Windows twin `…/scripts/win/X.ps1` (PowerShell 5.1+; identical args, output,
exit codes). Pick the branch from your own runtime *before the first call* —
you know your OS without running anything — and use it for every script
here, credential block included; the blocks below are the POSIX form. On Windows, run each as
`pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/<X>.ps1" …` (`powershell` for `pwsh` on 5.1), the arguments as in the POSIX block: the one Windows form allowed-tools pre-approves.
Statuscheck's `platform` row only *confirms* that choice afterwards, so it
can't decide how statuscheck itself is run. It takes a required `--role assigner` (no default credential) and no issue-key argument.

There is no login step: `jira.sh` authenticates **per-request as
`--role assigner`** (`../_shared/jira-api-reference.md` §9), so every issue
create below carries `--role assigner` and picks up that credential on the
one call. The credentials come from the project's own
`.jst/jira-sdlc-tools.local.env` or from the credential profile it names: the
`credentials` row says which, and a FAIL there is a stop. A missing local.env is
a hard FAIL on `env_local` only when no profile supplies the credentials (then
it's INFO, optional) — the main checkout is where that file has to exist, so
there is nothing for the healthcheck to copy it from.

Run the shared pre-flight healthcheck. It gathers every environment fact this
skill depends on — git repo, the two env files + their gitignore state, Jira
auth (the **assigner's** credential — `jira.sh --role assigner whoami`), Jira
project reachability, `gh` auth — in one pass. Send it as the only tool call in
its message, because its rows decide whether the next step happens at all —
anything batched alongside it has already run before that decision existed.
Override the rerun hint so its remedies name this skill:

```bash
STATUSCHECK_RERUN="rerun /jira-sdlc:jira-task-assigner" bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" --role assigner
```

It resolves `<PROJECT-KEY>` from the env files and `<PROJECT_BASE>` from
`stack.d/STACK.md` itself (no record → `base_branch` FAILs, naming `/stack:survey`), so you don't pre-resolve tokens here, and prints one markdown table
(`check | status | detail`) — `OK`, `FAIL` (blocks, with a remedy printed
under the table), `WARN` (suspicious, not blocking), `INFO` (context only) —
exiting non-zero if any row is `FAIL`.

Only the rows the assigner reads in a role-specific way are spelled out here;
the rest are role-independent preconditions defined in `statuscheck.sh`,
self-explanatory in the printed output — and that live output, not this table,
is what the skill acts on. The script never FAILs the first two rows below,
leaving each skill to judge them (`worktrees_dir` is the exception: a relative
path is a hard FAIL). The assigner runs from the **main repo checkout** on a
long-lived branch — the opposite reading from the executor/reviewer:

| row | what it verifies / gathers |
| -- | -- |
| `worktree` | INFO: *main checkout* (`.git` is a directory) vs. *linked worktree* (`.git` is a file). **The assigner requires the main checkout** — it *creates* worktrees, it doesn't run inside one; on a linked-worktree reading, stop and tell the user to cd into the main checkout (a playground's worktree never gets here: the playground mode, above) |
| `branch` | INFO: the script only knows the base branch by name, so it reports `<PROD_BRANCH>` as *neither* — match that yourself against the `production_branch` row. Step 2 judges every reading |
| `worktrees_dir` | INFO when `<WORKTREES_DIR>` exists, WARN when missing or unset, FAIL when it isn't an absolute path. **The assigner requires it present** — it creates a worktree per leaf issue there and never `mkdir`s it; on WARN, stop and ask rather than creating the directory (the convention may have changed) |
| `repo_strategy` | `single`, or `submodules` with its member repos — an issue's work can then span them (steps 3, 5D, 6A and 6C). Each member's `member_repo[…]` row FAILs when the PAT can't reach it or its base branch is missing, which blocks like any FAIL |

Three other rows carry an assigner-specific reading: `gh_auth` still blocks
even though this skill opens no PRs — verifying it now is what stops the
*executor* discovering a rejected GitHub PAT after its implementation is already
written and pushed; `jira_account_url` is where
step 7's browse links come from, which is why no step opens the
credential-bearing `.jst/jira-sdlc-tools.local.env`; and `working_tree` WARNs
on a dirty tree — not blocking, but mention it before branching from that
checkout. `branch_project`, `issue_key`, `current_pr` and `parent_branch`
read WARN/INFO because no issue exists yet; the rest print their own remedy on FAIL.

Reading the result: **any FAIL row** → stop, relay the script's remedy
line to the user, and wait — don't self-repair (re-auth CLIs, fabricate
env values, add missing files silently). `worktree` and `branch` never FAIL —
judge those two yourself per the table.

With no FAIL row and the three role-specific rows reading as above, state what
those rows read — `worktree`, `branch`, `worktrees_dir` — before your first
call after the healthcheck, then continue to step 2.

## 2. Determine context from the current branch

Read the `branch` row from step 1's healthcheck to determine your
starting point (the script already ran `git branch --show-current`; don't
re-run it):

- **Base branch (`<PROJECT_BASE>`)**: you're standing where this skill
  expects to run. Proceed to investigate and plan the work — step 5C decides
  what the new branches get cut *from*, which isn't necessarily the branch
  you're standing on.
- **`<PROD_BRANCH>`**: a valid start state, but only for a hotfix.
  Proceed and let step 5C decide as it always does — don't try to settle
  hotfix-vs-planned here, before you've investigated; 5C is the single place
  that decision is made and confirmed with the user, and it stops there if it
  lands on planned work. (You cut from `origin/<PROD_BRANCH>` either
  way, so standing here is permitted, never required.)
- **`feature/<KEY>-...` or `hotfix/<KEY>-...` issue branch, or a detached
  HEAD**: **STOP.** An issue branch isn't a supported starting point, and a
  detached HEAD gives the new branches nothing nameable to be cut from. Tell
  the user to checkout the base branch first.
- **`playground/<name>`**: never reached here; the playground mode (above)
  runs instead.
- **Any other branch name**: ask the user whether to treat it as a base
  branch or abort. Do not guess; if they accept it, 5C makes it both
  `<BRANCH_FROM>` and `<BASE_BRANCH>`.

## 3. Investigate

Search the codebase (Grep/Read/Glob) for relevant context: existing
related code, similar past patterns, affected modules. **Investigate
specifically to decide whether the work splits into logically different
pieces, and in what order** — what each piece changes, which piece needs
another's code before it can start (an edge), and which can run at the same
time. Signs it's one piece, not two:

- One cohesive change: splitting it would leave a piece that means nothing alone
- A single module that all the work touches, where pieces would only take turns

With member repos (`repo_strategy`), investigate each member the task
touches — its code is under its folder in this checkout — and the interfaces
between them, which the project's docs list. **Repos are not pieces:** a
change that has to land in one repo before another is still one piece (5A),
landed in order inside it.

Don't ask the user things you can find yourself.

## 4. Clarify

If anything material is ambiguous (scope, acceptance criteria, priority,
or whether it's actually a defect vs. new work), ask concise, specific
questions before creating anything. Don't proceed on guesses for anything
that would change what you build. Ask with `AskUserQuestion` where the options
are closed (base-branch acceptance in step 2, a single issue or a story in 5A, the hotfix confirmation in 5C);
use plain prose for genuinely open questions about scope.

**Tie clarified acceptance criteria to the issue description.** Once you have
the user's final answers, write them into the issue description at step 6A.1
so they're durable and visible to whoever picks the work up.

## 5. Decide the scope and issue type

Step 2 has already confirmed you're standing on a branch this skill can run
from; there is no second branch-context check. Make the following three
decisions before moving to setup — C is what turns "which branch am I on" into
the base the new branches actually get cut from:

**A. Decide Scope: a single issue or a story**

- **Single issue** — one cohesive piece of work, even if it touches several
  files or repos.
- **A story** — the request splits into logically different pieces: its
  features, each its own issue, branch, worktree and QA, in an order of
  "depends on" edges (B needs A's code to start); pieces without an edge run in
  parallel. Sequenced pieces can be split now: the edge carries the order.

When the pieces are there, **read `../_shared/stories-spec.md` § *19* → *Planning a story*
and ask** — with the proposed features, edges and what runs in parallel in
front of the user — whether it's a single issue or that story. It's the user's
call, not yours: never create a story without that answer, and never split a
cohesive change to offer one.

**B. Pick the issue type**

- A story → `Story`, its features `Subtask`s. `Story` means that container
  now, never a size label.
- A single issue → `Bug` for a defect / regression / something broken, `Task`
  for anything else, whatever its size.

**C. Decide the base: planned work (default) or emergency hotfix**

Nearly every run is planned work. Take the hotfix path **only when the user
explicitly asks for an emergency production fix** — the flow at
https://sdlctools.github.io/plugins/docs/sdlc §4, for a bug already
live in production that can't wait for the next sprint release.
Urgency words ("urgent", "asap", "this is blocking us") are not that signal;
deliberate ones are ("hotfix", "emergency production fix", "we need to patch
prod now"), and even then say which path you're taking and get a yes before
creating anything — a hotfix PR aims at production, so a false positive ships
code that never sat in staging.

|  | planned work (default) | emergency hotfix |
| -- | -- | -- |
| `<BASE_BRANCH>` — what the PR targets | `<PROJECT_BASE>` | `<PROD_BRANCH>` |
| `<BRANCH_FROM>` — what you cut from | `<PROJECT_BASE>` (your checkout) | `origin/<PROD_BRANCH>` |
| `<PREFIX>` | `feature/` | `hotfix/` |
| scope from (A) | a single issue or a story | **a single issue, always** |

If step 2 landed on "any other branch" and the user accepted it as the base,
that branch is both `<BRANCH_FROM>` and `<BASE_BRANCH>` — what you cut from and
what the PR targets — with `<PREFIX>` = `feature/` (it isn't
`<PROD_BRANCH>`, so it isn't the hotfix flow).

The issue type still comes from B, where an emergency production fix lands on
`Bug` like any other defect. Two entries in the hotfix column carry the weight:

- **`origin/<PROD_BRANCH>`, not your local copy and not
  `<PROJECT_BASE>`.** Cutting from the freshly fetched remote ref works
  identically from either start state step 2 allows, and a stale local
  `<PROD_BRANCH>` can't poison the branch. Cutting from
  `<PROJECT_BASE>` instead would carry every unreleased sprint feature
  into a production release — the accident SDLC §4 exists to prevent, and
  it stays invisible until the release ships.
- **A single issue overrides (A).** Splitting an emergency into a story
  serializes the fix behind a set of PRs. Work too big for one branch isn't a
  patch (SDLC §5) and belongs in the planned flow — say so rather than
  provisioning a hotfix story.

The prefix is what makes the release machinery work, not just a label: CI
resolves the version from the branch name, patch-bumping a `hotfix/*` merge
into `<PROD_BRANCH>` (SDLC §5). A `feature/` branch merged there
matches nothing and is never tagged or released.

**On the hotfix path**, `<PROD_BRANCH>` is step 1's `production_branch` row
(the record's `production=`): never invent one. Planned work never reads it.

If step 2 started you on `<PROD_BRANCH>` and this decision lands on
**planned work**, stop and tell the user to checkout `<PROJECT_BASE>`:
the planned path cuts from your own checkout (step 6), so continuing from here
would branch tomorrow's feature off production.

**D. Decide the member repos in scope** *(only with member repos)*: the members
whose code this issue — or, for a story, any of its features — changes, from
step 3. When unsure about one, include it: an issue branch with nothing on it
costs nothing (it gets no PR), while a missing one costs the executor a
`provision --add` mid-run. The workspace itself needs no decision — it always
gets the branch. **On the hotfix path (C)** each in-scope member's branch is cut
from that member's own production branch (its `stack.d/STACK.md`'s, read by
`repos.sh`: step 6A.5's `provision --add` on a `hotfix/` branch does it), and
its PR targets that branch; the lander then pins the members' merge commits on
the workspace's hotfix branch, whose landing PR goes into `<PROD_BRANCH>`. A
member whose `member_repo` row warned it has no production branch can't be in a
hotfix's scope: stop and say so.

## 6. Create the Jira issue(s), branch(es), and worktrees

Because step 2 stopped you if you were already on an issue branch, you are
always creating a brand-new top-level issue. **For a story, run the fetch and
pull below, then follow `../_shared/stories-spec.md` § *19* → *Creating it* in place of
6A–6C** (`ASSIGNEE_EMAIL` as 6A gets it); its PR-target comments are part of it.

**Under an epic** — only when the request names one (a line such as
`Epic: <KEY>`). Check it before creating anything; a non-zero exit means it
isn't an Epic of this project: stop and tell the user, nothing created.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role assigner issue view <EPIC-KEY> --fields issuetype,project \
  | jq -e '.fields.issuetype.hierarchyLevel == 1 and .fields.project.key == "<PROJECT-KEY>"'
```

Then the single issue, or the story, is created with `--parent <EPIC-KEY>`
(never a story's features: their parent is the story). An Epic parent is the
issue's epic, never its story or base — the branch, base and PR-target comment
are a top-level issue's, as without one (`../_shared/jira-api-reference.md`
§10). No epic named: none. Creating an epic isn't this skill's.

Before any branch creation, refresh from the remote. Which of the two
commands you need follows step 5C's `<BRANCH_FROM>`:

```bash
git fetch origin                        # both paths — also refreshes origin/<PROD_BRANCH>
git pull --ff-only origin <BRANCH_FROM>  # planned work only
```

The pull is planned-work only: there you cut from your own checkout, and a bare
fetch moves the remote-tracking ref rather than the branch you branch from.
Name the remote and branch — bare, `pull --ff-only` also exits 1 on a branch
with no upstream configured (benign, common after a re-clone) and that is
indistinguishable from real divergence; named, exit 1 means divergence only, so
stop and ask rather than reset/rebase/`--set-upstream-to`-ing your way past it,
which rewrites the user's history or git config to silence a warning that isn't
yours to answer — with one residual case: a `<BRANCH_FROM>` that exists only
locally exits 1 with `couldn't find remote ref`, which is not divergence. Read
the message before you stop: that one means there is nothing to pull, so skip
the pull and carry on.

On the hotfix path **skip the pull**: you cut from the fetched
`origin/<PROD_BRANCH>`, which the fetch already brought up to date.
Pulling would only move whichever branch you happen to be standing on —
nothing the hotfix needs, and from `<PROJECT_BASE>` it quietly merges
production into your checkout.

**A. Create the Issue, Branch, and Worktree (a single issue)**

**Assign on create** — get the assignee email once here; every issue this run
creates (a story's features too) is assigned to it. On non-zero, relay the
script's stderr and **stop**.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/get_assignee_email.sh"   # prints <ASSIGNEE_EMAIL>
```

1. Create the `Task`/`Bug` → `<PARENT-KEY>`, passing `--assignee "<ASSIGNEE_EMAIL>"` and
   `--desc-file "<RUN_DIR>/<slug>-desc.txt"` (`<RUN_DIR>`: the client mechanics below) holding the step 3 findings and the step 4 acceptance
   criteria.

2. Create the branch: `git branch <PREFIX><PARENT-KEY>-<slug> <BRANCH_FROM>`,
   then `git push -u origin <PREFIX><PARENT-KEY>-<slug>`. This is the
   `PARENT_BRANCH`.

3. Set parentbranch config: `git config branch.<PREFIX><PARENT-KEY>-<slug>.parentbranch <BASE_BRANCH>`
   — record `<BASE_BRANCH>`, never `<BRANCH_FROM>`: this value becomes the
   executor's `gh pr create --base`, and on the hotfix path `origin/main` isn't
   something `gh` can target while `main` is.

4. Create its worktree:
   `git worktree add <WORKTREES_DIR>/worktree-<PARENT-KEY> <PREFIX><PARENT-KEY>-<slug>`

5. **With member repos (`repo_strategy` = `submodules`), provision the new
   worktree — always, in-scope members or not:** `git worktree add` leaves
   every member folder empty, and the executor's healthcheck FAILs each
   unchecked-out member before it runs anything. From inside the worktree,
   adding `--add` only when 5D put members in scope:

   ```bash
   cd <WORKTREES_DIR>/worktree-<PARENT-KEY> && bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" provision
   # with in-scope members, instead: … repos.sh provision --add "<in-scope members>"
   ```

   Then `cd` back to the main checkout: the rest of this skill runs from there,
   where the Jira credentials are — a fresh worktree has none yet. (A worktree
   outside the session's working directories makes Claude Code ask before the
   `cd`, whatever this skill allows.)

   It checks out every member at its recorded commit; with `--add` it also
   cuts each listed member's issue branch from that member's base (a
   `hotfix/` branch's: that member's production branch), pushes it,
   and leaves the worktree's copy of the member on it. The main checkout's
   members don't move. `provisioned=` must list every in-scope member (empty
   without `--add`). `error=` → relay it and stop, reporting what was created
   (the partial-failure rule below).

**B. The PR-target comment** (consumed by the executor, and by the reviewer's
fallback on a fresh clone): record on `<PARENT-KEY>` the branch its PR targets
and the worktree to run the executor in — that comment is what tells the
executor where its PR's base is. Every hotfix run ends here — 5C forces a
single issue.

```
PR target branch: <BASE_BRANCH>. Worktree: <WORKTREES_DIR>/worktree-<PARENT-KEY>.
```

(A story's features get theirs from `../_shared/stories-spec.md` §19, with the story's
branch as the base.)

On the hotfix path this comment is load-bearing rather than a convenience: the
PR-base resolver's last fallback is `<PROJECT_BASE>`
(`../_shared/jira-api-reference.md` §13), so a hotfix whose comment never
landed can look like ordinary planned work to a later session. Confirm the
comment posted before reporting back.

**Client mechanics — things to never forget** (`jira.sh` on POSIX /
`jira.ps1` on Windows; full command surface in `../_shared/jira-api-reference.md`
§9; the steps write `jira.sh <cmd>` for brevity — actually invoke it by its
literal path, `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" <cmd>`,
never through a variable: Claude Code pre-approves no command whose script is a
variable, nor one with a heredoc or a redirection into a file, so write
`--desc-file` files with the Write tool, in `<RUN_DIR>`, below):

- **Auth**: no login step — every call carries `--role assigner` and
  authenticates per-request on the assigner credential (`../_shared/jira-api-reference.md`
  §9). (Step 1's healthcheck already verified that this credential auths.)
- **Project health check**: already verified by step 1's healthcheck.
- **Create issue**:
  `jira.sh --role assigner issue create --project "<PROJECT-KEY>" --type "Task" --summary "..." --desc-file <file> --assignee "<ASSIGNEE_EMAIL>"`
  A story's features add `--type "Subtask"` and `--parent "<STORY-KEY>"`; a
  named epic adds `--parent "<EPIC-KEY>"` to the issue or story (above).
  `create` **prints the new key on stdout** — capture it directly (`KEY=$(jira.sh … issue create …)`); there is no browse URL to parse, links are
  assembled (`../_shared/project-config.md` § *Issue browse links*). **Always pass
  `--assignee "<ASSIGNEE_EMAIL>"`** on every create — the issue or story AND each
  feature — resolved once at the top of 6A. One flag does it on create; do
  not issue a separate `issue assign`.
- **Revise an issue this run created** with `jira.sh --role assigner issue edit <KEY> [--summary "..."] [--desc-file <file>]`,
  not a second create (a duplicate key) or `raw` (`../_shared/jira-api-reference.md` §9).
- Quote `"Subtask"` exactly (no hyphen — this project's real type name,
  confirmed in `../_shared/jira-api-reference.md` §10).
- **`<RUN_DIR>`** is `/tmp/jira-sdlc-${CLAUDE_SESSION_ID}`, this conversation's own
  folder. Every file this run writes to post goes there, under the name its step
  gives; the Write tool makes the folder, and a resumed run finds its own files
  in it. Never a bare `/tmp/<KEY>-…` name: an older run's file may be there, Write
  refuses it, and the post would send that older text. So **post a file only once
  its Write succeeded**. An id that isn't filled in, and what to do when the wrong
  text was posted: `../_shared/jira-api-reference.md` §11.
- **Text bodies** (`--body-file` on a comment, `--desc-file` on a create):
  there is no inline form — the body always comes from a file, which also
  keeps backticks in it away from the shell. Plain text is stored as ADF, one
  paragraph per non-blank line, so markdown syntax (`##`, `-`) shows up
  literally; for real structure build an ADF `doc` and pass `--adf-file`
  instead (`../_shared/jira-api-reference.md` §11).
- **Partial failure leaves orphans, and nothing detects them.** If a run dies
  after creating some issues or branches, report exactly what got created
  before you stop — don't retry from the top, which just makes a second set
  under new keys. To undo, hand back
  `jira.sh --role assigner issue delete <KEY> [--with-subtasks]` for the human
  to run: it deletes unattended, with no confirmation prompt, so never run it
  yourself.

## 7. Report back

Begin the report with the marker line `Assignment report` — the executor greps
the issue's comments for exactly that prefix to recover this context
(`../_shared/jira-api-reference.md` §11), so it must be the first line and
verbatim, in the Jira comment **and in your final chat message**. Before you
end, check the final message: its report starts on that line, alone. (The web
app reads what you planned from Jira, never from this report, but without the
line it can't tell the report from a question, and says so on the run.) Then
list:

- the backlog request it planned, when the arguments began
  `backlog-request=<id>` (conventions)
- each created issue key and its link
  (`https://<JIRA_ACCOUNT_URL>/browse/<KEY>`, built from step 1's
  `jira_account_url` row and from nothing else —
  `../_shared/project-config.md` § *Issue browse links*)
- the scope decision (a single issue or a story) and why; for a story, each
  edge and `repos.sh story`'s rows (`../_shared/stories-spec.md` §19)
- the epic it is filed under, with its link, when the request named one
- which base path 5C took and why
- each branch created
- each worktree path with the PR-target branch it's meant to merge into; for a
  story, which features wait for which (no worktree yet) and the story's own
  worktree coming once every feature has merged
- with member repos: each in-scope member and its branch, and the order the
  member PRs will likely merge in, when step 3 made it clear (what depends on
  what)

On the hotfix path, add that the fix also has to reach
`<PROJECT_BASE>` after it lands on `<PROD_BRANCH>`
(https://sdlctools.github.io/plugins/docs/sdlc §4 step 4) —
automatically if the project's release workflow back-merges, by hand
otherwise. Without it the bug returns with the next sprint release, and this
report is the last point where anyone is thinking about it. With members, the
same holds for each member: each one's production branch is the base its PR
targets, and its own release workflow tags the merge commit the workspace pins.

Post this same report to the user in chat **and** as a single Jira comment on
the top-level issue, written to `<RUN_DIR>/<PARENT-KEY>-assignment-report.md` and posted with
`jira.sh --role assigner issue comment add <PARENT-KEY> --body-file <that file>`
(§11 — no inline body exists).

## 8. Don't start implementation work, but do leave worktrees ready

Creating the worktrees above is environment setup, not implementation —
that boundary still holds: don't write code, commit, or open a PR here.
Once the worktrees exist, point the user (or a parallel subagent per
worktree) at cd'ing into each created worktree and running
`/jira-sdlc:jira-task-executor` there with **no key argument** —
optionally with free-form prose notes for that run — since the issue key
is derived from that worktree's own branch. A story's blocked features, its
worktree and its landing come later, through `repos.sh advance` and the reviewer
(`../_shared/stories-spec.md` §19) — out of scope for this skill.

Reference: anything the steps don't spell out is in
`../_shared/jira-api-reference.md`.
