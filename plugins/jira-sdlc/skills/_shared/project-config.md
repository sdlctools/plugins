# Project configuration reference

This file describes every variable used in `jira-sdlc-tools.env` and
`jira-sdlc-tools.local.env`. Both live in a **`.jst/` folder at the project
root** — `.jst/jira-sdlc-tools.env` and `.jst/jira-sdlc-tools.local.env` — and
that is the only location the skills read; a leftover copy at the root itself
is ignored. All project-specific values live in these two files — nothing else under `skills/`
should need editing after they're filled in. The credentials may instead come
from a machine-level **credential profile** the project names (*Credentials*
below), and then the second file is optional.

Each skill's "Conventions used below" section names the tokens it needs
(e.g. `<PROJECT-KEY>`). Resolve them from the **healthcheck table** each
skill prints in its first step — `statuscheck` reports `PROJECT-KEY`,
the base and production branch (*The branches* below), `WORKTREES_DIR` and
`JIRA_ACCOUNT_URL` as rows precisely so a run never has to open the files
to get them. The tables below describe what each variable means; read
*Reading config safely* before opening either file yourself.

## What lives in `.jst/`

| File | Purpose | Committed? |
| -- | -- | -- |
| `.jst/jira-sdlc-tools.env` | Team-shared settings (project key, status names). Same for every developer. | **Yes** — checked into the repo |
| `.jst/jira-sdlc-tools.local.env` | Developer/machine-specific settings (worktrees path, and the credentials unless a profile supplies them). Different per machine; optional when the project uses a profile. | **No** — ignored by `.jst/.gitignore`, which lists it as `jira-sdlc-tools.local.env` |
| `.jst/.gitignore` | One line, `jira-sdlc-tools.local.env` — keeps the credential file out of git. It lives here rather than in the root `.gitignore` so it travels with any copy of `.jst/`, into a worktree for instance. | **Yes** — checked into the repo |
| `.jst/bootstrap.sh` / `.jst/bootstrap.ps1` | **Optional.** A script, not variables: turns a fresh worktree into a *runnable* instance. `jira-task-executor` runs it. Absence is normal — see below. | **Yes** — checked into the repo |

Both env files are parsed (never sourced) by one reader, `_jst_config.sh` /
`_jst_config.ps1`, which every script uses. Values in
`jira-sdlc-tools.local.env` override those in `jira-sdlc-tools.env` if both
define the same variable — except the credential group, which comes from one
source as a whole (*Credentials* below). A value may be quoted: one matching
pair of surrounding quotes (`"x"` or `'x'`) is taken off, by the reader, for
every key.

### Reading config safely

The two files are **not equally sensitive**, and the split is uneven — which
is why "just read the config" is the wrong instinct:

| File | Contents | Reading it |
| -- | -- | -- |
| `jira-sdlc-tools.env` | `PROJECT_KEY`, `JIRA_ACCOUNT_URL`, the four `STATUS_*` names, and the optional `JST_CREDENTIALS` | Committed and secret-free — read it whole, freely |
| `jira-sdlc-tools.local.env` | `WORKTREES_DIR`, `CONVERSATIONS_*`, maybe a `JIRA_ACCOUNT_URL` override — **mixed in with** `JIRA_{ASSIGNER,EXECUTOR,REVIEWER}_TOKEN` and `GITHUB_PAT_TOKEN` when the project carries its own credentials | **Never dump it.** One `cat` puts three live Jira API tokens and a GitHub PAT into the session transcript |
| a credential profile (`~/.config/jira-sdlc/profiles/<name>.env`) | the three role pairs, `GITHUB_PAT_TOKEN`, `PROFILE_GITHUB_OWNERS` | **Never read it at all**: it is nothing but secrets. statuscheck's `credentials` row names the profile and its owners |

Almost nothing needs the second file (or a profile): `statuscheck`'s rows already carry
`PROJECT-KEY`, `WORKTREES_DIR`, `JIRA_ACCOUNT_URL` and the two branches
(`base_branch`, `production_branch`), so read the value off the row you already printed.

When a value genuinely has no row, read **that one key** — the file never has
to be opened whole:

```bash
grep -E '^[[:space:]]*WORKTREES_DIR[[:space:]]*=' .jst/jira-sdlc-tools.local.env
```

⚠️ **Don't reach for a redaction filter instead.** The obvious one is worse
than useless: `sed 's/=.*TOKEN.*/=<redacted>/'` requires `TOKEN` to appear
*after* the `=`, but these lines read `JIRA_EXECUTOR_TOKEN=…` — the word is
before it. Nothing matches, the command still exits 0, and the tokens are in
the transcript with no error to notice. A filter that silently fails open is
exactly how this leaked once already; a single-key `grep` can't fail that way.

### `.jst/bootstrap.sh` / `.jst/bootstrap.ps1` — the optional worktree hook

The two env files above are required; this one is not, and **most projects
won't have it**. **A project with a stack never has one** (stack contract 4, JSW-133): its
`./stack` gives each checkout its instance itself, and the executor, the reviewer's cleanup,
the QA skill and the web app call it directly (*With a stack*, below); statuscheck prints no
`bootstrap` row for it, and a hook there is never run. **jira-sdlc removes it** (JSW-137): delivering
a `stack/build` whose `./stack` line 2 is `# stack-contract: 4` (`repos.sh deliver`, which the web app's
Stack tab and a terminal both use) first commits, on that branch, the removal of whichever of
`.jst/bootstrap.sh`, `.jst/bootstrap.ps1`, `.jst/teardown.sh` and `.jst/teardown.ps1` it tracks, so the
build's PR carries it. The stack plugin never touches them (they are jira-sdlc's), and its survey never
asks about them. Nothing warns, blocks, or fails when it's missing — the
`bootstrap` healthcheck row reports either way as INFO, and the executor says
nothing about it.

Write one when a fresh worktree of your project isn't *runnable* until
something is provisioned for it: a cloned database, an instance index that
picks the ports, a compose stack scoped to the checkout, installed
dependencies. The plugin creates N worktrees; it can't know what your stack
needs to become N running instances, so this script is where your project
writes that down once instead of it living in one developer's head. To draft
one, start from the shipped example pair,
[`bootstrap.example.sh`](https://github.com/sdlctools/plugins/blob/main/docs/examples/bootstrap.example.sh) /
[`bootstrap.example.ps1`](https://github.com/sdlctools/plugins/blob/main/docs/examples/bootstrap.example.ps1).

It's **tracked**, unlike the gitignored `jira-sdlc-tools.local.env`, and that's
the point: a linked worktree is born with it, with no copy step to arrange (the
reason `ensure_local_env` exists for local.env). Ship `bootstrap.sh` on POSIX
projects and `bootstrap.ps1` on Windows ones — both if your team spans the two;
the OS dispatch rule is the same one every other script pair here uses, so each
side runs its own port and the `bootstrap` row names the one resolved for the
current OS.

**Who runs it, and when.** `jira-task-executor` does, in its step 1 — once per
worktree, at the moment someone is about to work in it. Deliberately *not* the
assigner: an assigner run planning a story creates several worktrees in one unattended pass
and would stand up N running environments at once. It runs **automatically,
with no confirmation prompt** — that automatic execution is the whole point,
and it's a tracked, reviewed file in your own repo. `statuscheck` only reports
whether the file exists; it never executes it, so a hook's output lands in the
executor's transcript rather than being swallowed inside a reporting script.

**Fail-soft, always.** A non-zero exit is reported in the executor's output and
the run continues — a broken hook never blocks the executor, fails the
healthcheck, or aborts the issue. Provisioning is environment setup; the issue
is still workable without it.

**Idempotency is your script's job.** Re-invoking the executor in the same
worktree (a re-run after a rejected review, say) re-runs the hook, so write it
to tolerate running twice: create-if-missing rather than create, reuse an
existing container/volume rather than erroring on it.

**Environment contract.** The executor exports these before invoking, and both
ports use identical names:

| variable | value |
| -- | -- |
| `JST_ISSUE_KEY` | the issue key derived from the branch, e.g. `PROJ-402`; empty in a playground's worktree (`repos.sh playground`, which runs the hook too, on `playground/<name>`, for a project with no stack) |
| `JST_WORKTREE_DIR` | absolute path of *this* worktree's root (the script's working directory), not `WORKTREES_DIR` |
| `JST_BRANCH` | the current branch, e.g. `feature/PROJ-402-some-slug` |
| `JST_PARENT_BRANCH` | the PR base from `git config branch.<branch>.parentbranch`; empty when unset |
| `JST_PROJECT_KEY` | `<PROJECT-KEY>` from `jira-sdlc-tools.env` |
| `JST_MEMBERS` | the member repos on the issue branch, space-separated (`repos.sh provision`'s `provisioned=`), already checked out when the hook runs; empty for a single-repo project |

Env vars rather than positional arguments so the set can grow later without
breaking scripts already written against it — a script that ignores a variable
it doesn't know about keeps working. A project deriving **per-instance ports**
derives them deterministically
from `JST_ISSUE_KEY` (hash or parse the numeric part into an index; `JST_BRANCH` in a playground, where the key is empty) so the same
worktree gets the same ports on every run, and check they are free: two keys can
hash to the same index.

**With a stack, no hook.** The stack plugin's `/stack:survey` and `/stack:build` write the
stack for you: a project `./stack` against the stack contract 4 (the stack plugin's
`skills/_shared/contract.md`), which hands out its own instance numbers. When `./stack`'s line 2
is `# stack-contract: 4`, the executor runs `./stack start --instance auto --kind issue` in the
issue's worktree (the lowest free N of `ISSUE_RANGE`, recorded in N's home's `owner` file, created
exclusively; on a re-run, the N the worktree already holds), the QA skill reads it back with
`./stack status --instance auto`, the reviewer's cleanup runs `./stack teardown --instance auto`
(which frees N) before the worktree goes, and the web app does the same for a job
(`--kind job`) and a playground (`./stack clone`, then `./stack start --instance N`). N is never
computed from the key. A stack under an older contract is refused, with no compatibility:
`/stack:build` regenerates it.

The companion section is [Parallel instances](https://sdlctools.github.io/plugins/docs/running-multiple-copies):
its overview is how to *decide* what each worktree's instance shares versus
isolates (database, cache, storage, queue, ports), and it carries three worked
examples — a [Python toolchain](https://sdlctools.github.io/plugins/docs/parallel-instances/python),
a [React / Vite SPA](https://sdlctools.github.io/plugins/docs/parallel-instances/react)
and a [multi-service docker-compose stack](https://sdlctools.github.io/plugins/docs/parallel-instances/docker-compose).
This script is where your project records the answer it landed on, in runnable
form.

⚠️ Not to be confused with the **no-assigner provisioning** procedure in
[`jira-api-reference.md` §12](jira-api-reference.md) — that one creates a
branch and worktree for an issue the assigner never touched (git-level setup,
before the executor runs). This hook runs *inside* an existing worktree and
provisions the app's runtime around it.

Every skill's pre-flight healthcheck (`statuscheck`) has a `jst_dir` row that
FAILs — before any other check runs — when `.jst/` is missing, so a checkout
without it halts rather than running half-configured.

## Required (in `.jst/jira-sdlc-tools.env`)

| Token | What it is | Example |
| -- | -- | -- |
| `<PROJECT-KEY>` | Your Jira project key. | `PROJ` |
| `<JIRA_ACCOUNT_URL>` | Your Jira Cloud site URL (the `*.atlassian.net` domain). It belongs to the **project**, not to an account: one Atlassian account (all three roles) works on several sites, so a credential profile carries no site. `jira.sh` uses it to resolve the cloud id (from `_edge/tenant_info`), and it is the only source for issue browse links — see below. `jira-sdlc-tools.local.env` may still set it (overriding this one), which is where projects set up before JSW-37 keep it. | `your-site.atlassian.net` |
| `<STATUS_TODO>` | Status used for newly created issues. No skill reads or transitions to this value — it exists so it can be documented/offered as the default landing status, and so the optional `jira_issue_transition_on_branch.yml` GitHub Action (see https://sdlctools.github.io/plugins/docs/state-transitions-with-github-actions) has a value to mirror into its hardcoded `SOURCE=` literal, since that workflow can't read this file. | `To Do` |
| `<STATUS_IN_PROGRESS>` | Status `jira-task-executor` transitions an issue to when it starts work. | `In Progress` |
| `<STATUS_IN_REVIEW>` | Status used when a PR is opened and under review. | `In Review` |
| `<STATUS_DONE>` | Final status reached when PRs are merged (typically by GitHub-for-Jira automation when a PR is merged into the base/parent branch). No skill transitions to this state, nor asks to (stories-spec D9): once merged, `repos.sh advance` prints a "ready for Done" notice, and the move is yours (by hand, or a manual `jira.sh issue transition <KEY> --to "<STATUS_DONE>"`) or your project's automation's. Must match your workflow's real status name exactly. | `Done` |

## The branches and the members (in `stack.d/stack.conf`, not `.jst/`)

A repo's base and production branch, and a workspace's member repos, are the stack's
record, never `.jst/` config (JSW-148, JSW-151: the keys `DEFAULT_BASE_BRANCH`,
`PRODUCTION_BRANCH` and `JST_MEMBERS` are retired, with no fallback). The record is the
repo's own `stack.d/stack.conf` (stack contract 4: the stack plugin's
`skills/_shared/contract.md` defines it, its cases are the stack plugin's
`skills/_shared/contracts/stack-conf.txt`), which the stack plugin's `/stack:survey`
writes: `MEMBERS`, `BASE_BRANCH`, `PRODUCTION_BRANCH`, `RELEASE_BUMP`, `RELEASE_MEMBERS`.
`stack.d/STACK.md` is for people: nothing here parses it. The scripts read the file
through one reader (the stack plugin's `stackconf_read` block in `_jst_config.sh`, behind
`jst_branches` and `jst_members`; `Read-JstStackConf` in its twin), and statuscheck prints
the values as rows:

| Token | What it is | Row | Example |
| -- | -- | -- | -- |
| `<PROJECT_BASE>` | The branch new top-level work starts from when there's no parent context yet: the root's `BASE_BRANCH`. | `base_branch` | `development` |
| `<PROD_BRANCH>` | The production branch that hotfixes branch from and target: the root's `PRODUCTION_BRANCH`. | `production_branch` | `main` |
| `<MEMBERS>` | For a project that holds its repos as **git submodules** of a parent repo: the submodule paths that take part in issues, separated by single spaces, as `git submodule status` prints them (not the `.gitmodules` section names); `none` is a single-repo project, even when the repo has submodules. Every unlisted submodule (a vendored library, say) stays pinned and never gets an issue branch. `repos.sh` reads it, and statuscheck's `repo_strategy` row shows the result on every run (FAIL when a listed path isn't a top-level submodule, or the file can't be read), with one `member_repo[<path>]` row per member. An issue is done when its workspace **landing PR** merges, not its first member PR: scope any merge → Done automation (GitHub for Jira, a Jira rule) to the parent repo. Design: https://sdlctools.github.io/plugins/docs/submodules | `repo_strategy` | `threejs-skeleton threejs-skeleton-server` |

**jira-sdlc requires the record.** A project with no `stack.d/stack.conf`, or an
invalid one (a key missing, repeated, unknown or malformed, or one branch named
twice), FAILs statuscheck's `base_branch` row, naming `/stack:survey` (and
`repos.sh` refuses its verbs, never assuming a single repo); jst-install runs the
survey when it is missing (a project with nothing to run gets its short document
and the file). With member repos, **each member's branches are its own**
`<member>/stack.d/stack.conf`'s (never `.gitmodules`' `branch =`, never the
workspace's), read by `repos.sh` (each repo's `base` column) and checked on each
`member_repo[…]` row. To change a value, edit the file (or survey again) and merge it
like any change.

## Optional (in `.jst/jira-sdlc-tools.env`)

| Token | What it is | Example |
| -- | -- | -- |
| `<JST_CREDENTIALS>` | The name of the machine's **credential profile** this project runs on (*Credentials* below). It names no secret, so it is tracked; `jira-sdlc-tools.local.env` may override it. Unset: the project's own credentials, else the machine default profile. | `sdlctools` |

**The story machine's keys** (`repos.sh next`, `story`, `advance`; `stories-spec.md` §10, §12), all optional, in the
same file (a local env may override each, as any plain key):

| Token | What it is | Default |
| -- | -- | -- |
| `<JST_QA>` | Story QA (`stories-spec.md` §9, §10): `off` (none: the story passes its QA gate as soon as it is current), `reported` (QA runs, its result is shown at Land, a failure doesn't hold), `required` (QA must pass on the exact heads that land, or the user's recorded override, "Land without passing QA": a push since QA makes it due again). A value that is none of these reads as `required` (statuscheck's `story_qa` row warns) | `reported` |
| `<JST_STORY_QA_ON_REFRESH>` | what the Land (R5) does when the base branch moved since the story's QA: `keep-if-clean` (refresh, and keep the QA result on the refreshed heads when the refresh is clean, re-posted as `… · kept over a clean refresh of <sha12>` and verified on every read; a resolved conflict is QA'd again), `hold` (refresh, QA again, and hold the project's landing lock for the story until it lands, so nothing else lands meanwhile: the story's own work, its features and fixes features, lands under it; it ends when the story lands or closes, or by the user's `user.sh release-hold <STORY> --reason <text>` for a stopped or abandoned story), `ask` (stop, and let the user choose: `repos.sh refresh <STORY> --qa keep` or `--qa again`). An invalid value reads as `ask` | `keep-if-clean` |
| `<JST_STORY_QA_ROUNDS>` | under `JST_QA=required`, failed QA rounds before nothing more is automatic (the story reads `stopped code=qa-rounds`; no fixes feature past it). Under `reported` a failure never holds the story, so neither does the limit: the user may confirm a fixes feature after any failed round (`stories-spec.md` §10) | `3` |
| `<JST_QA_HOLD_TTL>` | seconds a `hold` on the landing lock (`JST_STORY_QA_ON_REFRESH=hold`) blocks every other landing before it is stale: the backstop, for a story nobody lands, closes or releases (a landing of the story's own busy under an expired hold still holds the lock until `JST_LOCK_TTL`) | `86400` |
| `<JST_CI_REQUIRED>` | the CI every PR into the base branch must pass: space-separated `<repo>:<workflow file or name>` items (`.` or a bare workflow is the root's), e.g. `.:validator.yml jira-sdlc-web:ci.yml`. A listed workflow with no run yet is pending; empty is no CI gate | empty |
| `<JST_CI_REQUIRED_FEATURES>` | the same, for every feature PR into a story's branch (the workflow must run on PRs into story branches: a `pull_request` trigger on `feature/**`, the owner's choice) | empty |
| `<JST_CI_AFTER_LAND>` | for a project with members: the workspace's **own** workflows (file name or name, written word for word as `<JST_CI_REQUIRED>` or `<JST_CI_REQUIRED_FEATURES>` names them) that only the merge can turn green, because their result says something about the recorded pair of members **and about nothing else**. While a member PR of the set is open, one of them red or unfinished on the workspace's PR doesn't hold the members back; the lander's commit makes it run again, and the workspace's PR merges last, only when it is green there. **That is the condition for naming a workflow here**: one that also checks the workspace's own files doesn't belong in it, since a red it reports about them would be seen only after the members have merged. A member's item, a name no workflow of the workspace has and one no gate names change nothing (each counts as any other check): statuscheck's `ci_after_land` row says so | empty: every check counts before the merge |
| `<JST_LOCK_TTL>` | seconds after which a story's lock (`refs/jsw/lock/<STORY>` on origin) is stale, taken over and reported | `600` |
| `<JST_LEASE_TTL>` | seconds after which a run's worktree lease (`repos.sh lease`) is stale | `21600` |
| `<JST_CREATE_SETTLE>` | seconds a refresh or fixes feature's create, recorded by the machine (`refs/jsw/created/<STORY>`) but not yet in Jira's search, holds a second create: after it, with its label still unfound, the create never happened and the next one goes ahead (`stories-spec.md` §10) | `600` |

statuscheck's `story_qa` row shows the three QA settings as the machine reads them (`(default)` after an unset one),
and warns about a value that is none of the allowed ones.

statuscheck's `ci_required` and `ci_required_features` rows check each listed workflow is one of its repo's (by its
file under `.github/workflows/`, or its `name:`), read from the checkout: a gate waits for a listed workflow until it
has run, so a misspelled one would hold every merge (WARN). Its `ci_after_land` row names what
`JST_CI_AFTER_LAND` declares, and warns about each name that changes nothing, saying why. This repo's own
`.jst/jira-sdlc-tools.env` declares its lists as an example.

## Required (in `.jst/jira-sdlc-tools.local.env`)

| Token | What it is | Example |
| -- | -- | -- |
| `<WORKTREES_DIR>` | Where per-issue worktrees are created. **Must be an absolute path** — a relative one resolves against a different base depending on where a skill runs (the main checkout for `jira-task-assigner`, a linked worktree for the other two), so statuscheck FAILs on it. A sibling of your repo is still the sensible place; just spell it out in full. Must already exist — `jira-task-assigner` will not create it. On **Windows**, absolute means the drive-letter form (`C:\…` or `C:/…`) or a UNC share, since that is what Windows git and the `win/` PowerShell ports both resolve; the MSYS form Git Bash's `pwd` prints (`/c/…`) is rooted only for Git Bash, so statuscheck WARNs on it. | POSIX `/home/you/src/myapp-worktrees`; Windows `C:\Users\you\projects\myapp-worktrees` |

### Issue browse links — one form, one source

Every human-facing link to an issue, in a report, a Jira comment or a PR body,
is built as:

```
https://<JIRA_ACCOUNT_URL>/browse/<ISSUE-KEY>
```

- **Domain**: always `JIRA_ACCOUNT_URL`, read off statuscheck's
  `jira_account_url` row — never by opening an env file
  (*Reading config safely* above).
- **Scheme**: the value is stored **without** one
  (`your-site.atlassian.net`), so prepend exactly one `https://` — never
  zero, never doubled.
- **Never assemble it from anything else**, however URL-shaped that thing
  looks. Each of these has drifted in precisely because it's plausible: the
  REST `self` field, which every read response hands you but is a gateway API
  endpoint (`https://api.atlassian.com/ex/jira/<cloudId>/rest/api/3/issue/<id>`),
  not a browsable page; the git remote or repository name from
  `git remote get-url origin`, which the same run reads for PR work but names
  GitHub, not your Jira site; and a hardcoded or half-remembered domain, which
  is right on the machine it was copied from and wrong on every other install.

There is no browse-URL subcommand and no browse URL in any response to lift —
`issue create` prints the bare key — so the link is always *assembled* from
the template above, never found.

The three **role credential pairs** and `GITHUB_PAT_TOKEN` are required too —
from the project's own local env or from a profile. They're the whole of the
auth model, so they get their own sections below.

### Auth — per-request, no login step

There is **no login and no keyring**. The `jira.sh` / `jira.ps1` client
(`skills/_shared/jira-api-reference.md` §9) authenticates **per-request**:
every call resolves its credential through the reader (the project's env files,
or its credential profile) and sends it as Basic auth on that one request. Nothing to set up before first use — fill in the
variables above plus the three role pairs below and the skills work.

Every token is the raw token value; a file path is not accepted. Create the
tokens at `id.atlassian.com` → Security → API tokens (classic or scoped both
work through the gateway — see `jira-api-reference.md` §5).

Each skill picks its role identity per-request with `jira.sh --role assigner|executor|reviewer`, which selects that role's pair below. `--role` is
**required** — there is no default account to fall back on. Because auth is
per-request, different roles can run **concurrently** as different identities
with no shared, machine-global "active account" to race over — the reason the
earlier login-based model was replaced.

GitHub works the same way (JST-331): `GITHUB_PAT_TOKEN` is never a `gh` login.
`scripts/posix/gh.sh` / `scripts/win/gh.ps1` take any `gh` arguments and hand
the token to gh as `GH_TOKEN` for that one command, which gh ranks above any
stored credential. Nothing writes `~/.config/gh` or the keyring, so the
developer's own `gh` session survives every run, and two projects with
different PATs can't take each other's identity. A missing token is an error
(exit 4), never a fallback to whatever `gh` happens to be logged in as.

### Credentials — the project's own, or a profile

The **credential group** is seven keys: the three role pairs
(`JIRA_{ASSIGNER,EXECUTOR,REVIEWER}_{EMAIL,TOKEN}`, below) and
`GITHUB_PAT_TOKEN`. A machine usually runs many projects on the same three
accounts and one PAT; instead of a copy in each project's local env (and each
worktree's), it can hold one **credential profile** per organization, outside
every repo:

- **Where:** `~/.config/jira-sdlc/profiles/<name>.env` (`$XDG_CONFIG_HOME`
  honored; `%APPDATA%\jira-sdlc\profiles\` on Windows), same `NAME = value`
  format. `<name>` is letters, digits, `.`, `_`, `-`.
- **What:** the seven keys and `PROFILE_GITHUB_OWNERS` (the GitHub owners its
  PAT is for, space-separated). No site: `JIRA_ACCOUNT_URL` stays the project's.
  Template:
  [`credential-profile.env.example`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/templates/credential-profile.env.example).
- **Mode 0600.** A profile group or others can read is refused, with the
  `chmod` to run (POSIX only: on Windows `%APPDATA%` is the user's own).
- **Naming one:** `JST_CREDENTIALS = <name>` in `.jst/jira-sdlc-tools.env`
  (tracked: it names no secret), which the local env can override. A **machine
  default** lives in `~/.config/jira-sdlc/default` (one line, a profile name),
  used when the project names none.

**Precedence is per group, never per key.**

0. **Never the committed team file.** A key of the group in
   `.jst/jira-sdlc-tools.env` is refused, not used: every script stops on an
   error naming the keys (move them to the local env or a profile, delete them
   there, rotate any token that was committed), whatever else is set.
1. The project's `.jst/jira-sdlc-tools.local.env` sets **any** key of the group → the project is the
   source and must set **all seven**; no profile is read. A partial set is an
   error naming what's missing, never filled in from a profile.
2. Otherwise the profile `JST_CREDENTIALS` names (missing → an error, not the
   default).
3. Otherwise the machine default.
4. Otherwise an error: no credentials.

**The match check.** A profile is used only when every GitHub owner of the
project's remotes — the root's `origin` and, with members, each member's — is in
its `PROFILE_GITHUB_OWNERS`. Otherwise every script refuses, naming both sides.
A fine-grained PAT is scoped to an owner, so this is what keeps a project from
running on another organization's token. There is no Jira-site half: accounts
legitimately span sites.

**Worktrees get no token.** With a profile, `ensure_local_env` copies the local
env into a worktree *without* the group, and a main checkout with no local env
at all is fine. A project with its own credentials is copied whole, as before.

statuscheck's **`credentials`** row shows the source — `project .jst/` or
`profile <name> (<file>)` with how it was chosen and the owners matched — and
FAILs with the remedy on an owner mismatch, a partial set, loose permissions, a
named profile that doesn't exist, a key in the team file, or no credentials at
all. The local env template ships the seven keys commented out, so a project
made from it runs on its profile until someone uncomments all seven. Its `env_local` row
is INFO, not FAIL, for a missing local env when a profile supplies the
credentials. Nothing prints a value.

**Moving projects onto a profile:**
`bash scripts/posix/jst-credentials.sh migrate --roots <dir>… [--apply]` (a dry
run by default). For each project under the roots whose local env holds exactly
one profile's seven values, and whose owners the profile covers, it sets
`JST_CREDENTIALS` in that local env and removes the group from it and from its
worktrees' copies. Every other project is reported and left alone.

## Required — per-role Jira accounts (in the local env or a profile)

Each skill runs as its **own** Jira account, so the board shows who did
what: the assigner filed it, the executor implemented it, the reviewer
approved it. All six variables below are required — each role needs BOTH its
own email and its own token, and there is no default pair behind them. The
three accounts may of course be the same Atlassian account if you'd rather not
split them; state it explicitly in all three pairs.

| Token | What it is | Example |
| -- | -- | -- |
| `<JIRA_ASSIGNER_EMAIL>` / `<JIRA_ASSIGNER_TOKEN>` | The account `jira-task-assigner` runs as — it creates the issues and their comments. | `assigner@example.com` / `ATATT3xFfGF0…` |
| `<JIRA_EXECUTOR_EMAIL>` / `<JIRA_EXECUTOR_TOKEN>` | The account `jira-task-executor` runs as. Doubles as the **assignee**: the assigner puts this email on every issue it creates, and the executor refuses to work an issue that isn't assigned to it. | `executor@example.com` / `ATATT3xFfGF0…` |
| `<JIRA_REVIEWER_EMAIL>` / `<JIRA_REVIEWER_TOKEN>` | The account `jira-task-reviewer` runs as — it posts the verdict comments. | `reviewer@example.com` / `ATATT3xFfGF0…` |

Tokens are the raw API token **value**, never a path to a file. A role missing
either half is an error, not a fallback: `jira.sh --role <role>` stops and
names the variable to set, rather than quietly acting as somebody else.

**What this enables.** The assigner assigns every issue it creates
(top-level and sub-task) to the executor's email rather than leaving it
unassigned for board triage — the previous default. The executor then
**gates on ownership**: before any status transition or work, it refuses an
issue not assigned to the executor, prints the command to assign it, and
exits without transitioning, branching, committing, or commenting. The gate
holds against whichever account `JIRA_EXECUTOR_EMAIL` names — including the
case where all three roles point at one Atlassian account.

**It's in the scripts, not in skill prose.** All of them read the config through
the one reader, `_jst_config.sh` / `_jst_config.ps1` (the `NAME = value`
parser, local over team, the credential group from one source), and the gate
scripts are driven by their **exit code**. There
is no login script to run first — each call simply picks its role:

<!-- skill-allow-check: not run (how the scripts pick their role; each skill runs these by the literal path its SKILL.md writes) -->

```bash
# jira-task-assigner — the address to put on the new issues' assignee, and nothing else:
ASSIGNEE_EMAIL=$(bash skills/_shared/scripts/posix/get_assignee_email.sh) || exit 1

# jira-task-executor — the issue must belong to the executor identity:
bash skills/_shared/scripts/posix/check_assignee.sh --role executor   # 0 = continue, non-zero = stop
```

`check_assignee.sh` resolves its own identity by calling `jira.sh --role <role> whoami` (the account that role's credential authenticates as) and
compares that account's `accountId` to the issue's assignee. `--role` is what
decides which identity is demanded — no ambient logged-in state to consult.
Unassigned, assigned to someone else, unreadable, or a hidden assignee email
are all the same answer: halt, with the `jira.sh issue assign …` command to fix
it on stderr.

Because auth is per-request, there is **no machine-global side effect** and
nothing to restore at the end of a run: the executor authenticating as the
executor for its own calls doesn't change what any other shell or a parallel
skill sees. This is the concrete payoff of the per-request model over the old
single-active-account login — parallel runs as distinct identities simply
can't race.

## Worked example

The README's usage walkthrough assumes these filled-in files:

**`.jst/jira-sdlc-tools.env` (committed):**

```
PROJECT-KEY           = PROJ
JIRA_ACCOUNT_URL      = your-site.atlassian.net
STATUS_TODO           = To Do
STATUS_IN_PROGRESS    = In Progress
STATUS_IN_REVIEW      = In Review
STATUS_DONE           = Done
```

**`stack.d/stack.conf` (committed; `/stack:survey` writes it):**

```
MEMBERS=none
BASE_BRANCH=development
PRODUCTION_BRANCH=main
RELEASE_BUMP=minor
RELEASE_MEMBERS=none
```

**`.jst/jira-sdlc-tools.local.env` (gitignored):**

```
WORKTREES_DIR         = /home/you/src/myapp-worktrees
# on Windows:  WORKTREES_DIR = C:\Users\you\projects\myapp-worktrees
# The project's own credentials — all seven, or none (then a profile):
JIRA_ASSIGNER_EMAIL   = assigner@example.com
JIRA_ASSIGNER_TOKEN   = ATATT3xFfGF0…
JIRA_EXECUTOR_EMAIL   = executor@example.com
JIRA_EXECUTOR_TOKEN   = ATATT3xFfGF0…
JIRA_REVIEWER_EMAIL   = reviewer@example.com
JIRA_REVIEWER_TOKEN   = ATATT3xFfGF0…
GITHUB_PAT_TOKEN      = github_pat_…
```

**Or, on a profile:** `JST_CREDENTIALS = acme` in the committed file, the local
env holds only `WORKTREES_DIR`, and `~/.config/jira-sdlc/profiles/acme.env`
(mode 0600) holds the seven keys plus `PROFILE_GITHUB_OWNERS = acme`.
