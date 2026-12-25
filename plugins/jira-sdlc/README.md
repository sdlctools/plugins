# jira-sdlc

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/LICENSE)

A Claude Code plugin with three skills — **`jira-task-assigner`**,
**`jira-task-executor`**, and **`jira-task-reviewer`** — that turn a
feature request into parallel, Jira-tracked implementation work using git
worktrees, and then review and merge the result as a single unit.

You describe the work once. The assigner plans it into Jira issues,
branches, and worktrees. An executor runs in each worktree and does the
implementation. The reviewer works through the resulting PRs, approves what
passes and flags what doesn't for the human to fix, and never merges anything
— leaving merges and the final release to a human.

## Contents

- [Overview](#overview)
- [Quick start](#quick-start)
- [How the three skills relate](#how-the-three-skills-relate)
- [Core concepts](#core-concepts)
  - [Running multiple copies across worktrees](https://sdlctools.github.io/plugins/docs/running-multiple-copies)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Repository layout](#repository-layout)
- [Configuration](#configuration)
- [Usage walkthrough](#usage-walkthrough)
- [Re-run behavior](#re-run-behavior)
- [Safety model](#safety-model)
- [Known limitations](#known-limitations)
- [First-run verification checklist](#first-run-verification-checklist)
- [Troubleshooting / FAQ](#troubleshooting--faq)
- [The branching model this assumes](#the-branching-model-this-assumes)
- [Contributing](#contributing)
- [License](#license)
- [Acknowledgments](#acknowledgments)

## Overview

Splitting a feature into parallel work usually means someone manually
creates the Jira sub-tasks, manually sets up branches or worktrees for
each, manually tracks which PR targets what, and manually reviews and
merges everything back together at the end. This toolkit automates all
of that *except* the two decisions that should stay human: the final
merge into your base branch, and anything genuinely ambiguous along the
way.

Three skills, three jobs:

| Skill | Runs | Does |
| -- | -- | -- |
| `jira-task-assigner` | Once, on a task description | Plans: creates the Jira issue(s), asks whether a request that splits is a single issue or a story (features with "depends on" edges), creates branches and `git worktree`s for what can start now. Never writes code. |
| `jira-task-executor` | Once per leaf issue, inside its worktree | Implements: branch/worktree setup, Jira status transition, investigation, implementation, tests, commit, push, PR. |
| `jira-task-reviewer` | Inside the issue's worktree, once its PRs are up | Reviews: approves or requests changes per PR (continuing past rejections), posts findings to Jira, records its verdict (`jsw/review`), never lands (the lander, `repos.sh land`, moves member pointers); for a story's feature, then reports the story and cuts the features it unblocks; from the story's worktree, reviews the story's one landing. Never merges anything — all merges are manual. |

Between the executor and the reviewer, an optional QA run:

| Skill | Runs | Does |
| -- | -- | -- |
| `jira-task-qa` | After the executor, in the issue's worktree, when its run report names a `QA plan:` | Follows the executor's QA plan (`docs/qa/<KEY>.md`) in Chrome through Claude in Chrome, on the issue's instance: checks the plan covers every acceptance criterion, records each step as pass, fail or couldn't perform with screenshots and a GIF, and ends with a report and a `QA PASSED` / `FAILED` / `INCOMPLETE` / `NOT NEEDED` marker the reviewer reads. Never edits code or posts anywhere. Claude Code only (`--chrome`). See [QA](https://sdlctools.github.io/plugins/docs/task-lifecycle-qa). |

A fourth skill sits outside that lifecycle and runs before it:

| Skill | Runs | Does |
| -- | -- | -- |
| `jst-install` | Once per project, before the first assigner run | Sets up: walks [Step-by-step installation](https://sdlctools.github.io/plugins/docs/step-by-step-installation) — local tooling, GitHub repo prep, Jira board prep, healthcheck — verifying each with `statuscheck` before advancing. Writes the team-shared `.jst/jira-sdlc-tools.env`; never reads or writes the secrets in `.jst/jira-sdlc-tools.local.env`. |

A project's running instances come from a second plugin of this marketplace, **stack**
([its README](https://github.com/sdlctools/plugins/blob/main/plugins/stack/README.md)): `/stack:survey` writes
`stack.d/STACK.md` (the project's members, components, and what each worktree shares with the main checkout versus
gets its own copy of), `/stack:build` builds `./stack` from it and tries it end to end. Each commits on a local branch
(`stack/survey`, `stack/build`) and never pushes: jira-sdlc delivers the branch with its own credentials,
`repos.sh deliver` from the main checkout (members first, one PR each), and the web app's Stack tab runs both skills and
delivers for them. Merging the survey's PR confirms the document. The survey is required, not only for a stack:
it also writes `stack.d/stack.conf`, the project's base and production branch and its members, which every jira-sdlc script reads from it
(statuscheck's `base_branch` and `production_branch` rows), so `jst-install` runs `/stack:survey` when it is missing. Once `./stack` carries `# stack-contract: 4`, the
executor starts each issue worktree's instance with `./stack start --instance auto --kind issue` (the stack hands out
the numbers), and the reviewer's report says to `./stack teardown --instance auto` before the worktree goes: a stack
project has no `.jst/bootstrap.sh`. jira-sdlc removes its own hooks (`.jst/bootstrap.sh`, `.jst/teardown.sh` and their
`.ps1` twins) when it delivers that build: `repos.sh deliver` commits their removal on `stack/build` before it pushes.
The survey never asks about them.

And one for a project managed by the jira-sdlc web app:

| Skill | Runs | Does |
| -- | -- | -- |
| `lead` | Once per lead conversation, with the line the app's Lead view shows: `claude --plugin-dir … --append-system-prompt '<instructions>' '/jira-sdlc:lead <code>` + the previous lead's handover brief `'` | Starts the lead conversation, the one conversation the user plans with: logs in with `jsw.sh` so the app binds the lead to this Claude Code conversation (and ends the previous lead: the handover), reads the previous lead's brief again (`jsw lead brief`) only when the app says it was rewritten since the line was built, then shows the previous lead's last message that still waits for the user's answer, says back the open threads the app keeps (`jsw lead thread`) for the user to correct (it starts, resumes and files nothing before they answered), shows the away grant (what the user lets the lead do while away), the issues in flight and what waits on the user, and says in one line that it asks before anything that is the user's. Claude Code only, POSIX only. |
| `handover` | In the live lead conversation, before the user starts the next lead: `/jira-sdlc:handover` | Writes the lead's handover brief into the app (`jsw lead handover`), a new version each time: what only the conversation holds (intent, the user's unrecorded words, what was tried and dropped, the next step, and word for word the last message that still waits for the user's answer), after bringing the app's list of open threads up to date (`jsw lead thread`), never the facts the app's recap gathers by itself. The next lead's start line carries it. Its final message is the brief, so the app can also run it headless in a fork of an ended lead's conversation (`mode=late`). Creates no code, starts nothing. Claude Code only, POSIX only. |

## Quick start

```
/plugin marketplace add sdlctools/plugins
/plugin install jira-sdlc@sdlctools
```

Set the project up — `/jira-sdlc:jst-install` walks it with you, or do it by
hand from [Configuration](#configuration) — then:

```
/jira-sdlc:jira-task-assigner "Add CSV export to the reports page"

# cd into each worktree it creates, run this in each one (no key —
# derived from that worktree's branch):
/jira-sdlc:jira-task-executor

# optional, when the executor's report names a QA plan (Chrome with Claude in Chrome):
claude -p --chrome --allowedTools 'mcp__claude-in-chrome__*' '/jira-sdlc:jira-task-qa'

# once its PRs are up, in the same worktree:
/jira-sdlc:jira-task-reviewer
```

The rest of this document explains what's actually happening at each of
those steps, and what to configure before you rely on it.

## How the three skills relate

```mermaid
flowchart TB
    U[Feature request] --> A["/jira-sdlc:jira-task-assigner"]
    A --> J1[Story + features + depends-on links in Jira]
    A --> SB[(Story branch)]
    A --> W1[Worktree: feature 1]
    A --> W2[Worktree: feature 2]

    W1 --> E1["/jira-sdlc:jira-task-executor"]
    W2 --> E2["/jira-sdlc:jira-task-executor"]
    E1 --> R1["/jira-sdlc:jira-task-reviewer"]
    E2 --> R2["/jira-sdlc:jira-task-reviewer"]
    R1 -->|human merges| SB
    R2 -->|human merges| SB
    R1 -->|cuts feature 3 once 1 merged| W3[Worktree: feature 3]
    W3 --> E3["/jira-sdlc:jira-task-executor"]
    E3 --> R3["/jira-sdlc:jira-task-reviewer"]
    R3 -->|human merges| SB

    SB -->|every feature merged| WS[Story worktree: final QA]
    WS --> RS["/jira-sdlc:jira-task-reviewer"]
    RS -->|opens + reviews the story PRs| BASE[(Base branch)]
    BASE -->|human merges manually| DONE([Released])
```

The diagram shows a story: feature 3 depends on feature 1, so it gets its
branch and worktree — cut from the story's branch — only once feature 1 has
merged there; feature 2 runs in parallel. A single issue is just the issue
and its worktree, its PR targeting the base branch directly.

Nothing here gets passed by hand. Two mechanisms carry state between the
three skills:

- **`git config branch.<branch>.parentbranch`** — set by the assigner on
  every branch it creates (`repos.sh cut` too), read by the executor (to find
  its PR base) and the reviewer. Local to a clone.
- **Jira comments** — `"PR target branch: ..."` posted by the assigner as
  a durable fallback for the same information. These survive a fresh clone
  or a different machine, which the git config alone doesn't.

The executor and reviewer both check the git config first and fall back to
the Jira comment if it's missing.

## Core concepts

**Worktrees are the parallelism mechanism.** Each leaf issue (a
self-contained single task, or one feature of a story) gets its own
`git worktree`, so multiple executors — separate terminals, or separate
subagents — can implement different pieces at the same time without
switching branches out from under each other in a single checkout.
Worktrees isolate the *source tree*, but not anything the running app
touches outside it (a database, cache, storage, or port) — see
[Running multiple copies across worktrees](https://sdlctools.github.io/plugins/docs/running-multiple-copies)
for how to decide, per external asset, whether each worktree's instance
shares it or gets its own. A project records the answer it landed on in
an optional, tracked [`.jst/bootstrap.sh` / `.jst/bootstrap.ps1`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/project-config.md#jstbootstrapsh--jstbootstrapps1--the-optional-worktree-hook)
hook ([example](https://github.com/sdlctools/plugins/blob/main/docs/examples/bootstrap.example.sh)); when it exists,
`jira-task-executor` runs it in the worktree it's about to work in — once
per worktree, automatically, fail-soft. A project with a stack (the stack plugin's `./stack`, contract 4)
needs no hook: the executor runs `./stack start --instance auto --kind issue` instead.

**What the assigner creates.** The assigner runs from a long-lived branch,
normally your base branch — invoke it from an existing feature/hotfix branch
and it stops, telling you to checkout the base branch first (it doesn't append
features to an existing story). When the request splits into logically
different pieces, it proposes a story and asks you: one issue, or a story with
these features in this order. Then:

- **A single issue** (`Task`/`Bug`) — one branch and worktree; the executor
  runs there, and the PR targets the base branch directly.
- **A story** (a Jira `Story`) — its features are `Subtask`s, and "B depends
  on A" is a Jira `Blocks` link (A blocks B). The story owns a branch; each
  feature gets its own branch, worktree and PRs into the story's branch, cut
  from it when the feature is ready — at once for a feature with no edge, after
  the features it depends on have merged for the rest. The story gets a worktree
  only when every feature has merged: its final QA runs there, and the story
  lands into the base branch once. The story machine computes every issue's
  state and next action (`repos.sh next`, `repos.sh story` for a story and its
  features) and `repos.sh advance` does what's due: cuts ready features,
  refreshes, the story's worktree, the lander
  ([the stories spec](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/stories-spec.md), §19).
  A story without edges is one whose features all run in parallel. Works with
  member repos (Linux and macOS).

**Emergency hotfixes.** Branches are `feature/` off the base branch by
default. When you *explicitly* ask for an emergency production fix, the
assigner instead cuts a single-issue `hotfix/` branch from
`origin/<PROD_BRANCH>` and points its PR at production
([SDLC.md](https://sdlctools.github.io/plugins/docs/sdlc) §4) — urgency wording alone won't trigger it, and it
confirms with you before creating anything. The cut comes from the fetched
remote ref, so you can invoke it from either the base branch or the production
branch; production is never required to be checked out.

**Every feature gets a dedicated branch.** Each feature has its own
branch, worktree, and PRs into the story's branch — regardless of size. A
one-line fix and a multi-file feature both go through the same
branch → worktree → PR → review → manual merge path. There's no "small
enough to commit straight to the story" shortcut, and no stacking one
feature's branch on another's: a feature that depends on another starts from
the story's branch after the other has merged.

**Picking the issue type.** `Story` means a story (the container above); a
single issue is a `Task`, or a `Bug` for a defect or regression, whatever its
size.

**Jira shape assumed.** Two-level hierarchy with no `Epic` level:
`Story`, `Task`, and `Bug` are the top-level types (peers), with
`Sub-task` underneath (a story's features), and the standard `Blocks` link
type for the order between features.

**Jira status flow across the three skills.** Each skill drives the issue's
Kanban status explicitly with the four status names from
`.jst/jira-sdlc-tools.env`, so board progress reflects the work without
relying on opaque GitHub-for-Jira transition rules:

- New issues created by `jira-task-assigner` start in `<STATUS_TODO>`
  (Jira's default initial status for new issues — no explicit move needed).
- `jira-task-executor` transitions a leaf issue to `<STATUS_IN_PROGRESS>`
  when it starts work (step 3), then to `<STATUS_IN_REVIEW>` once its PR is
  open (step 11). Each transition is skipped when the issue already reads
  that status — the normal case on a re-run after a rejection.
- `jira-task-reviewer` transitions a rejected issue back to
  `<STATUS_IN_PROGRESS>` (step 3d, `REQUEST_CHANGES` path) so the executor
  can pick it up again. No skill moves anything to `<STATUS_DONE>`, nor asks
  to (stories-spec D9): once an issue's PRs merge, `repos.sh advance` says it
  is ready for Done, and moving it is yours, or your project's automation's.
  `repos.sh advance` also reconciles `<STATUS_IN_PROGRESS>` and
  `<STATUS_IN_REVIEW>` with what git and GitHub say, so a run that stopped
  between a step and its own Jira move is repaired by the next advance.

**Member repos (git submodules).** A project whose repos are git submodules
of a workspace repo records them in its `stack.d/stack.conf`'s `MEMBERS` (the stack plugin's, written by
`/stack:survey`; `.jst/`'s old `JST_MEMBERS` is retired): one issue then spans
them, with one branch name and one PR per member; once they merge, the
workspace's member pointers are landed by the lander (`repos.sh next` names
it), never by the reviewer. Single-step planned work only, for now.
[Submodules](https://sdlctools.github.io/plugins/docs/submodules) has
setup and the full story.

## Prerequisites

- **Claude Code**, a version with plugin support.

- **A bundled REST client (`jira.sh` / `jira.ps1`)** — the primary script these skills
  drive Jira through. It wraps `curl` (POSIX) or `Invoke-RestMethod` (Windows)
  and authenticates per-request. The shared reference (`skills/_shared/jira-api-reference.md`)
  documents the API endpoints and the exact `jira.sh` flag behavior the skills invoke,
  with a detailed companion (`docs/JIRA-REST.md`) for rationale and discovery procedures.
  It reads `JIRA_ACCOUNT_URL` and the three role credential pairs
  (`JIRA_{ASSIGNER,EXECUTOR,REVIEWER}_{EMAIL,TOKEN}`) from
  `.jst/jira-sdlc-tools.local.env` (see [Configuration](#configuration)) directly —
  there is no interactive login step to run first.

- **GitHub CLI (`gh`)** — installed; it needs no login. The skills run every
  `gh` command through the bundled `gh.sh` / `gh.ps1`, which passes
  `GITHUB_PAT_TOKEN` from `.jst/jira-sdlc-tools.local.env` to gh as `GH_TOKEN` for
  that one command, so your own `gh` session is never read or changed, and
  projects with different PATs can run side by side.

- **Optional: the jira-sdlc web app, driven with `jsw.sh`.** Where a project is
  managed by the web app, a coding assistant's session drives it with the bundled
  `jsw.sh` (POSIX): it runs the executor and the reviewer, waits on their asks and
  ends, reads their reports and costs, answers their question cards and works the
  backlog, through the app's API with an agent session's token (`jsw login --request`: a link
  you allow in the app, nothing to copy).
  The skills don't need it. Its command surface is in the shared reference's §14.

- **[GitHub-for-Jira](https://github.com/github/github-for-jira)**
  connected between your Jira project and GitHub repo — automatic
  branch-to-issue linking depends on it.

- **Git with worktree support** (any reasonably current git).

- **A documented way to run tests** — the executor's test step reads
  the project's `CLAUDE.md` / `AGENTS.md` (or similar) for "one
  test" and "full suite" commands; they no longer live in
  `.jst/jira-sdlc-tools.env`. If the project doesn't document them,
  the executor will ask whether to install a runner — and skip the
  test step if you decline.

- **A worktrees directory that already exists**, as a sibling of your
  repo — the assigner refuses to create it for you. `WORKTREES_DIR` must
  name it with an **absolute** path: `/home/you/src/myapp-worktrees`, or on
  Windows the drive-letter form `C:\Users\you\projects\myapp-worktrees` (not
  the `/c/…` MSYS path Git Bash's `pwd` prints).

## Installation

### Option A — Plugin + marketplace (recommended)

1. Add the marketplace at `sdlctools/plugins` and install the
   plugin:

   ```
   /plugin marketplace add sdlctools/plugins
   /plugin install jira-sdlc@sdlctools
   ```

2. Fill in `.jst/jira-sdlc-tools.env` in the project root — see
   [Configuration](#configuration), or run `/jira-sdlc:jst-install` and let it
   walk you through the whole setup, checking each stage as it goes.

3. The three lifecycle skills are now available as
   `/jira-sdlc:jira-task-assigner`, `/jira-sdlc:jira-task-executor`, and
   `/jira-sdlc:jira-task-reviewer` — plus `/jira-sdlc:jst-install` for setup.

   Self-hosting or forking? Push the repo to your own GitHub and
   `marketplace add` *that* `owner/repo` instead.

**Why the layout matters:** a marketplace install only copies the
plugin's own root directory into Claude Code's plugin cache. `_shared/`
lives at `skills/_shared/` — *inside* the plugin root — specifically so
the `../_shared/...` relative paths the three skills use still resolve
after install. Don't restructure this into three independent plugins that
each try to reach a `_shared/` sitting outside themselves; that path
won't survive the copy.

**If you rename the plugin** (the `name` field in
`.claude-plugin/plugin.json`), also update the self-referential
`/jira-sdlc:...` mentions inside `jira-task-assigner` (its step 1
Discovery & healthcheck `STATUSCHECK_RERUN` override, and step 8),
`jira-task-executor` (step 11 and its Discovery & healthcheck error
messages), `jira-task-reviewer` (its own Discovery & healthcheck
section's `STATUSCHECK_RERUN` override, plus steps 4a/4b/4c and 6), and
`jst-install` (its `STATUSCHECK_RERUN` overrides and the hand-off commands in
step 4c) to match your new name — those are the only places the plugin name
is hardcoded into the skill bodies themselves.

### Option B — Drop-in (no marketplace)

```bash
cp -r plugins/jira-sdlc/skills/* ~/.claude/skills/   # personal, all projects
# or
cp -r plugins/jira-sdlc/skills/* .claude/skills/     # project-level, commit it to your repo
```

Run from the root of your `sdlctools/plugins` clone.

Invocation is then the bare form: `/jira-task-assigner`,
`/jira-task-executor`, `/jira-task-reviewer`, `/jst-install` — there's no
plugin namespace. If you go this route, edit the three `/jira-sdlc:...`
references mentioned above back down to their bare form. Note that this copies
`skills/` only, so `jst-install`'s `../../docs/…` pointers land on files that
aren't there — the skill says to cite the GitHub copies instead, and its one
real file dependency (the local.env template) ships inside `skills/_shared/`
for exactly this reason.

## Repository layout

```
plugins/                        # marketplace root (this repo)
├── .claude-plugin/
│   └── marketplace.json           # single-plugin marketplace manifest
└── plugins/
    └── jira-sdlc/                 # ← plugin root (what install copies)
        ├── .claude-plugin/
        │   └── plugin.json        # plugin metadata (the only file in here)
        ├── skills/
        │   ├── jira-task-assigner/
        │   │   └── SKILL.md
        │   ├── jira-task-executor/
        │   │   └── SKILL.md
        │   ├── jira-task-reviewer/
        │   │   └── SKILL.md
        │   ├── jira-task-qa/
        │   │   └── SKILL.md                 # follows the executor's QA plan in Chrome, reports for the reviewer
        │   ├── jst-install/
        │   │   └── SKILL.md                 # guided first-time setup — run once, before the other three
        │   ├── lead/
        │   │   └── SKILL.md                 # starts the web app's lead conversation: jsw login, the brief, the away grant, the state
        │   ├── handover/
        │   │   └── SKILL.md                 # writes the lead's handover brief into the web app (jsw lead handover)
        │   └── _shared/
        │       ├── jira-api-reference.md    # direct REST API — verified curl examples
        │       ├── project-config.md        # ← reference: describes each .env variable
        │       ├── qa-plan.md               # the QA plan, the QA report and its markers (executor, QA, reviewer)
        │       ├── stories-spec.md          # the story machine: states, refresh, QA, landing, and each skill's part (§19)
        │       ├── stories.md               # a pointer to stories-spec.md
        │       ├── templates/
        │       │   ├── review-report.md     # jira-task-reviewer's report template + outcome catalogue
        │       │   └── jira-sdlc-tools.local.env.example  # placeholder local.env jst-install copies into place
        │       └── scripts/
        │           └── posix/jsw.sh                   # the web app's command: runs, waits, asks, backlog (§14)
        ├── docs/
        │   ├── examples/
        │   │   ├── bootstrap.example.sh   # start here to write a project's .jst/bootstrap.sh
        │   │   └── bootstrap.example.ps1  # …and its Windows twin, .jst/bootstrap.ps1
        │   ├── JIRA-REST.md          # detailed REST client companion — rationale + commands no skill invokes
        │   ├── JIRA-GITHUB-API.md
        │   ├── JIRA-KANBAN-BOARD.md
        │   ├── JIRA-STATE-MOVEMENTS.md  # overview hub: which of the four mechanisms moves a card where
        │   ├── JIRA-STATES.md     # who moves a card to which state, and when (skill-side detail)
        │   ├── STATE-TRANSITIONS-WITH-GITHUB-ACTIONS.md  # driving Jira status from CI
        │   └── SDLC.md            # the branching/release policy these skills assume
        ├── LICENSE                # Apache-2.0
        ├── NOTICE
        └── README.md
```

The marketplace root (`plugins/`) hosts `marketplace.json`; `plugins/jira-sdlc/`
is the plugin root Claude Code copies on install. `_shared/` lives inside it
deliberately — see [Installation](#installation) for why that matters.

## Configuration

All project-specific values live in two files in a **`.jst/` folder at the
project root**. That folder is the only location read — a leftover copy at the
root itself is ignored, and every skill's healthcheck FAILs on a missing
`.jst/` (the `jst_dir` row) before it does anything else.

| File | Purpose | Committed? |
| -- | -- | -- |
| `.jst/jira-sdlc-tools.env` | Team-shared settings (project key, Jira workflow status names) | ✅ Yes |
| `.jst/jira-sdlc-tools.local.env` | Machine-specific settings (worktrees directory, Jira account URL/email, token path) | ❌ No — gitignored |

See `skills/_shared/project-config.md` for a description of each variable.

Copy the templates from the marketplace root:

```bash
mkdir -p .jst
cp /path/to/jira-sdlc-tools/.jst/jira-sdlc-tools.env .jst/
cp /path/to/jira-sdlc-tools/.jst/jira-sdlc-tools.local.env.example .jst/jira-sdlc-tools.local.env
# then fill in .jst/jira-sdlc-tools.local.env with your machine-specific values
echo 'jira-sdlc-tools.local.env' >> .jst/.gitignore   # inside .jst/, so it travels with the folder
```

Nothing else under `skills/` should need editing. It covers:

- Your Jira project key and worktrees directory (required)
- Your Jira workflow's real status names — these are flagged as "confirm once" inside the skills themselves, since status *names* aren't standardized across Jira projects
- The three Jira role credential pairs (`JIRA_{ASSIGNER,EXECUTOR,REVIEWER}_{EMAIL,TOKEN}` — each token the raw API token value itself, not a path to a file containing one). All three are required; auth is role-scoped with no default account

Test commands are **not** here anymore — `jira-task-executor` step 7 reads them from the project's own `CLAUDE.md` / `AGENTS.md`.

Your base and production branch, and your member repos, aren't in `.jst/` (JSW-148, JSW-151): the project's
`stack.d/stack.conf` records them (`BASE_BRANCH`, `PRODUCTION_BRANCH`, `MEMBERS`: stack contract 4), which the stack
plugin's `/stack:survey` writes beside its document (see above). jira-sdlc requires it: `jst-install` runs the survey
when it is missing (a project with nothing to run gets its short document and the file), and an existing project is
surveyed once, from the web app's Stack tab or by `jst-install`.

Open `.jst/jira-sdlc-tools.env` and read it top to bottom before your first run; it's short, and every skill points back to it.

### Generating the Jira API token

Create the token at
[`id.atlassian.com` → Security → API tokens](https://id.atlassian.com/manage-profile/security/api-tokens).
Atlassian offers two kinds, and the choice matters because Basic auth on the `*.atlassian.net` domain (which `jira.sh` uses) handles them differently than the `api.atlassian.com` gateway:

- **Classic, unscoped — "Create API token".** *Always works*, everywhere:
  with `jira.sh` (what the three skills drive Jira through) and with every
  REST endpoint. It carries the full Jira permissions of the account it
  belongs to, so scope it down by restricting **that account's project
  role/permissions**, not the token. **This is the recommended token type for
  the three role tokens**.

- **Scoped — "Create API token with scopes".** Least privilege, but with
  a hard constraint: a scoped token is **rejected by Basic auth on the
  `*.atlassian.net` site domain**. It only works when you call the REST API
  directly through the **`https://api.atlassian.com/ex/jira/<cloudId>` gateway**.
  Since `jira.sh` now supports gateway URLs directly, you *can* use a scoped token,
  but you must set `JIRA_ACCOUNT_URL` in your `.env` to the full gateway base
  (`api.atlassian.com/ex/jira/<cloudId>`) instead of your `.atlassian.net` domain,
  and you must grant a wide array of coarse scopes (e.g. `read:jira-work`,
  `write:jira-work`, `read:jira-user`) to cover the API surface the skills touch.

In short: **classic token for straightforward setup; a scoped token via the REST gateway if you specifically require least privilege.**

## Usage walkthrough

Say you're on `development` and want: *"Add CSV export to the reports
page: backend endpoint, frontend button, feature-flag config."*

**1. Plan it:**

```
/jira-sdlc:jira-task-assigner "Add CSV export to the reports page: backend endpoint, frontend button, feature-flag config"
```

The assigner investigates the codebase, asks anything genuinely
ambiguous, and finds three logically different pieces: the button calls the
endpoint, so it depends on it; the flag config doesn't. It asks: a single
issue, or a story with these features in this order? You pick the story, and
it creates:

- `PROJ-401` (the Story) on `feature/PROJ-401-csv-export` — no worktree yet
- `PROJ-402` (backend endpoint) → branch from the story's + worktree
- `PROJ-403` (frontend button), depends on `PROJ-402` → no branch yet
- `PROJ-404` (feature-flag config) → branch + worktree

It reports the keys, the edge, `repos.sh story`'s output, branches and
worktree paths in chat, and posts the same as a Jira comment on `PROJ-401`.

**2. Implement what's ready — in parallel:**

In two terminals (or two subagents, one per worktree):

```
cd /home/you/src/myapp-worktrees/worktree-PROJ-402 && claude
> /jira-sdlc:jira-task-executor
```

No key argument — it's derived from that worktree's own branch
(`feature/PROJ-402-...`). ...and the same for `PROJ-404`. Each executor
implements, tests, commits, pushes, and opens a PR into
`feature/PROJ-401-csv-export`, then reports the PR link.

**3. Review each feature, in its own worktree:**

```
/jira-sdlc:jira-task-reviewer
```

The reviewer reads the issue's state (`repos.sh next`), skips a PR whose
current commits it already approved, reads the full diff, and evaluates it
against its criteria. The verdict is recorded as the `jsw/review` commit
status on each PR head (`repos.sh record review approved|changes-requested`);
the report itself is narrative, posted as a review comment
(`gh pr review --comment --body-file`) — the executor and reviewer share one
`gh` account, and GitHub blocks self-approve and self-request-changes, so
state-based reviews can't be used. On approve, the PR is left for you to
merge. On changes requested, the reviewer moves the issue back to
`<STATUS_IN_PROGRESS>` and posts its findings.

You merge `PROJ-402`'s approved PR into the story's branch (on GitHub, the web
app's Merge, or `user.sh merge PROJ-402`); re-run the reviewer in its
worktree, and it runs `repos.sh advance`, which cuts `PROJ-403` — its branch
from the story's branch as it is now, with `PROJ-402` in it — and its
worktree, for the next executor, then reports the story (`repos.sh story`).

**4. Land the story:**

Once every feature has merged, `advance` refreshes the story with
`development` and cuts the story's worktree (`worktree-PROJ-401`): QA the
whole there, then run the reviewer from it. It opens the story's PR into
`development`, reviews the whole, records its verdict, and leaves the Land to
you — always your decision: the web app's Land, or `user.sh land PROJ-401`.
The story lands into `development` once. Done stays yours too: the machine
only says an issue is ready for Done.

**A single issue** skips the story: the reviewer reviews its PR directly,
records its verdict and posts its report; you merge it (GitHub, the web app's
Merge, or `user.sh merge <KEY>`), and move it to Done.

## Re-run behavior

All three skills check "what phase am I in" before acting, so re-invoking
mid-flight is safe by design:

- **Assigner**, run again from the base branch → a fresh planning pass
  that provisions a brand-new top-level issue. It aborts if invoked from
  an existing feature/hotfix branch — it doesn't append features to an
  existing story, so checkout the base branch first.
- **Executor**, run again on an issue with an existing branch → resumes
  it rather than creating a second branch for the same issue.
- **Reviewer** — reads the issue's state and next action first
  (`repos.sh next`), and for a story's feature or the story itself, the
  story's (`repos.sh story`): a merged PR is reported and the run exits; a story that is still collecting
  is reported from its worktree with no review; features already cut aren't
  cut again. Re-reviewing a PR it already approved is skipped unless you ask
  for it in the run's free-form notes.

## Safety model

Deliberately never automated, regardless of how routine a run looks:

- **Merging a PR** — a feature's into the story's branch, a story's or an
  issue's into its base. Always a manual step for a human (or the web app's
  landing queue, under its grant) — the reviewer only ever prepares and
  approves the PRs.
- **`jira.sh issue delete <KEY> --yes`.** The skills hand back
  a ready-to-paste command instead of running it, even for throwaway
  issues created in the same session.
- **Resolving an ambiguous branch match.** Zero or multiple branches
  matching a key means the skill asks, rather than guessing which one
  you meant.
- **Conflict resolution.** A merge conflict — a feature into its story, or
  an issue into its base — stops the relevant skill for you to resolve by
  hand (or for the executor's resolve mode, when a run asks for it).
- **Continuing past a rejected PR.** One `REQUEST_CHANGES` moves the
  issue back to `<STATUS_IN_PROGRESS>` and continues reviewing the rest of
  its PRs. The full state is reported at the end.

## Known limitations

- Built around **GitHub + GitHub-for-Jira** specifically — branch-to-issue
  linking relies on that integration. Adapting to GitLab/Bitbucket means
  replacing that mechanism, not just swapping CLI commands.

- Assumes **no `Epic` type** and doesn't create or group under Epics —
  `Story`, `Task`, and `Bug` (peers) are the top-level types it creates.

- The assigner runs **only from a long-lived branch** — your base branch,
  or the production branch when you're asking for an emergency hotfix.
  Invoked from an existing feature/hotfix branch, it stops and tells you to
  checkout the base branch first — it doesn't append features to an existing
  story (that case is TBD per the skill).

- A story's **order has one edge kind**, "depends on" (Jira's `Blocks`): no
  "land after" or "build in parallel against a contract". Its blocked features
  are cut only once the features they depend on have merged into the story's
  branch, so a long chain is as slow as its links.

- An AI code review is not a substitute for the human judgment still
  required at the one step that's never automated (the final merge) —
  treat the automated review as a strong first pass, not a replacement
  for your own team's standards.

- Worktrees give each issue its own **source tree**, not its own
  **running app instance**. Anything the app touches outside its source
  (a database, cache, storage, queue, or port) is shared across worktrees
  by default and can collide when several run at once — see
  [Running multiple copies across worktrees](https://sdlctools.github.io/plugins/docs/running-multiple-copies)
  for the per-asset share-vs-isolate decision (and the Django database
  worked example). Projects that need per-worktree provisioning put it in
  an optional
  [`.jst/bootstrap.sh` / `.jst/bootstrap.ps1`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/project-config.md#jstbootstrapsh--jstbootstrapps1--the-optional-worktree-hook),
  which the executor runs per worktree, or a `./stack` from the stack plugin
  (`/stack:survey`, `/stack:build`), which the executor starts per worktree —
  jira-sdlc itself still ships nothing that provisions an instance; it only runs
  what your project has, and reports (never blocks on) a non-zero exit.

## First-run verification checklist

A few things the skills themselves flag as "confirm once against real
output" rather than assume — worth running deliberately before your first
real task, not discovering mid-failure:

- [ ] `bash plugins/jira-sdlc/skills/_shared/scripts/posix/jira.sh issue view <any-existing-key> --fields 'summary,description,issuetype,status,parent,subtasks'`
  (the review-fetch field list; source of truth: `skills/_shared/jira-api-reference.md` §10) —
  confirm `fields.subtasks` is shaped the way the skills expect (an array of objects with
  a `.key`, not bare strings).
  - Prints your project's real workflow status names — fill the confirmed
    values into `<STATUS_TODO>` / `<STATUS_IN_PROGRESS>` /
    `<STATUS_IN_REVIEW>` / `<STATUS_DONE>` in `.jst/jira-sdlc-tools.env`.
- [ ] `bash plugins/jira-sdlc/skills/_shared/scripts/posix/jira.sh issue comment add --help` — the skills write
  multi-line comments to a temp file and post with `--body-file <real file>`.
  Confirm that form works.
- [ ] Browse URL — The skills build the
  issue link as `https://<JIRA_ACCOUNT_URL>/browse/<KEY>` from the
  `JIRA_ACCOUNT_URL` token; confirm that resolves to your instance.

## Troubleshooting / FAQ

**A story's feature with an open PR is not being reviewed.**
The reviewer reviews the issue of the worktree it runs in: run it from that
feature's worktree (`<WORKTREES_DIR>/worktree-<FEATURE-KEY>`), not from the
story's.

**I fixed an issue the reviewer rejected, but its state still reads
changes requested.**
The verdict is the `jsw/review` commit status on the PR's head, not a review
state or a comment. A failure covers the commits it was posted on; once you
push new commits (in any one repo of the set), `repos.sh next` reads the issue `in-review` again, and
re-running the reviewer reviews the fresh code and records a new verdict. If
all findings are addressed it records an approval, and the PR is ready for
you to merge.

**A PR was closed instead of merged.**
`repos.sh next` reads `stopped code=closed-pr`, and the reviewer stops and
asks what you want to do rather than reopening it or creating a replacement
PR on its own.

**`gh` isn't installed, or isn't authenticated.**
The relevant skill reports the problem and gives you the PR/compare URLs
directly so you can review or merge manually.

**Zero, or more than one, branch matches an issue key.**
Both the assigner and reviewer stop and ask rather than guessing — this
usually means a stale branch, a naming typo, or two branches that
shouldn't both reference that key.

**A full test suite run reports failures, but the individual tests
passed.**
The executor treats this as likely flakiness: it re-runs only the failed
tests individually before deciding whether the suite actually passed. A
second individual failure stops the run for your input — it won't keep
retrying on its own.

**I renamed the plugin and now the reviewer's "re-run" instructions in
its own report are wrong.**
See the note in [Installation](#installation) — three self-references
inside `jira-task-assigner` and `jira-task-reviewer` hardcode the
`jira-sdlc:` prefix and need a matching update.

## The branching model this assumes

[`docs/SDLC.md`](https://sdlctools.github.io/plugins/docs/sdlc) is the full branching and release policy
these skills were written against: `main` / `development` /
`feature/*` / `hotfix/*` / `release/*` branches, a two-week sprint
cadence with a feature-freeze cut, an emergency hotfix flow that bypasses
`development` entirely, SemVer tagging on `main`, and feature flags for
anything that spans more than one sprint. It also includes a short set of
directives aimed specifically at AI coding assistants (branch naming,
target-branch defaults, feature-flag policy, and how the release branch's
name — not PR labels or commit messages — drives the version bump).

If your branching model differs, adapt that document to match yours, then
update the base and production branch in the project's `stack.d/stack.conf`
(`BASE_BRANCH`, `PRODUCTION_BRANCH`) and the
`feature/`/`hotfix/` prefix logic in `jira-task-assigner` and
`jira-api-reference.md` §12 accordingly — the skills follow whatever
policy `docs/SDLC.md` describes, not the other way around.

## Contributing

Issues and PRs welcome. If you're proposing a change to one of the three
`SKILL.md` files, please describe which step of the assigner's planning
flow (a single issue or a story), or

which review/execution step, it affects — the control flow between the
three skills is easy to get subtly wrong at the seams (git-config vs.
Jira-comment fallback, phase detection, In Review filter, idempotency), so a
concrete before/after scenario in the PR description goes a long way.

## License

[Apache License 2.0](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/LICENSE) (SPDX `Apache-2.0`); see also [NOTICE](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/NOTICE).

Copyright 2026 The sdlctools authors

## Acknowledgments

- The **Jira REST API** — which the bundled `jira.sh` client targets directly.
- [GitHub-for-Jira](https://github.com/github/github-for-jira) — automatic
  branch-to-issue linking.
- Built for [Claude Code](https://claude.com/claude-code).
- [A successful Git branching model](https://nvie.com/posts/a-successful-git-branching-model).
