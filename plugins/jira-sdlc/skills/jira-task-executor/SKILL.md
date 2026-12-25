---
name: jira-task-executor
description: Implements the Jira issue whose worktree you are standing in — branch, status transition, investigation, implementation, tests, commit, push, PR — and reports the PR link and new status. Run it bare from inside the issue's own worktree (created by jira-task-assigner); the issue key comes from the branch name, never from an argument. Re-run it the same way after a review rejects the PR — it reads the reviewer's findings from the issue and updates the existing PR instead of opening a second one. Any argument you pass is treated as free-form notes for this run.
disable-model-invocation: true
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/check_assignee.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/pr_base.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/ensure_local_env.sh"), Bash(JST_ISSUE_KEY=* JST_WORKTREE_DIR=* JST_BRANCH=* JST_PARENT_BRANCH=* JST_PROJECT_KEY=* JST_MEMBERS=* bash .jst/bootstrap.sh), Bash(./stack start --instance auto --kind issue), Bash(./stack status --instance auto), Bash(pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(powershell -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(pwsh -NoProfile -File .jst\bootstrap.ps1), Bash(powershell -NoProfile -File .jst\bootstrap.ps1), Bash(git *), Bash(jq *), Bash(cat *), Bash(ls *), Bash(cd *), Bash(mkdir *), Bash(printf *), Bash(echo *), Bash(sed *), Bash(awk *), Bash(grep *), Bash(head *), Bash(tail *), Bash(wc *), Bash(sort *), Bash(test *), Bash(printenv JSW_RUN_LIMIT_MIN JSW_RUN_DEADLINE), Bash(date -u *), Read, Grep, Glob, Edit, Write, AskUserQuestion, TaskStop
---

<!-- contract: qa-plan-line (contracts/qa-plan-line.txt) contract: resolve-markers (contracts/resolve-markers.txt): the jira-sdlc web app parses it -->

You are acting as the engineer picking up a single Jira issue end-to-end.
Run this from inside the issue's own worktree — no issue-key argument;
the issue key is derived from the current branch (see Discovery below).

**Conventions used below:**

- `<KEY>` = the issue key from Discovery's `issue_key` row, parsed off the
  branch (`feature/<KEY>-<slug>` / `hotfix/<KEY>-<slug>`).
- `$ARGUMENTS`, when non-empty, is free-form notes about this run
  (constraints, focus areas, context) — never parsed as an issue key.
  Fold it into steps 4–6 alongside the issue description, which it
  supplements rather than replaces.
- **Resolve mode** — when the notes' first line is exactly
  `mode=resolve-conflicts`, this run resolves the merge conflict that
  paused the issue (the machine's `state=conflict`) instead of implementing it:
  after Discovery and step 1 (provision and the fetch; not the bootstrap
  hook), read `../_shared/resolve-conflicts.md` and
  follow it in place of steps 2–12. Only that line asks for it; every other
  run keeps step 2's rule and never resolves a conflict.
- **`CLAUDE_PLUGIN_ROOT`** is this plugin's root, and every script path below
  hangs off it. Unset (a non-Claude client) → resolve it from this skill's own
  directory instead, which puts the scripts at `../_shared/scripts/posix/`
  relative to it on every platform. If even that isn't derivable, the
  platform-by-platform skills locations are in
  [INTEGRATIONS.md](https://github.com/sdlctools/plugins/blob/main/INTEGRATIONS.md)
  → "Locating the shared scripts".
- **Scripts run by their literal path, never through a variable**:
  `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/<X>.sh" …`, as the
  blocks below write them (Windows: `pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/<X>.ps1" …`
  (`powershell` for `pwsh` on 5.1), the arguments as in the POSIX block: the one Windows form allowed-tools pre-approves).
  Claude Code pre-approves no command whose script is a variable (`bash "$S/…"`),
  nor one that uses a variable set in the same command, a heredoc or a
  redirection into a file: each stops for a prompt. Carry a value from one
  call to the next by reading it off the output and writing it into the next
  command (`<PR_BASE>` below); write files with the Write tool.
- **Jira access is the `jira.sh` / `jira.ps1` client, not a global CLI.** The
  steps write Jira calls as `jira.sh <cmd>` for brevity — actually invoke it as
  `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" <cmd>`
  (POSIX) / the `win/jira.ps1` port (Windows). It authenticates
  **per-request as `--role executor`** (`../_shared/jira-api-reference.md` §9).
- **GitHub access is `gh.sh` / `gh.ps1`, never a bare `gh`.** It takes any `gh`
  arguments and runs gh with this project's `GITHUB_PAT_TOKEN` for that one
  command; gh itself holds no login for this project, so a bare `gh` would act
  as whoever logged it in last. Written `gh.sh <cmd>` below, invoked like
  `jira.sh`. `repos.sh` already uses it.
- **`<RUN_DIR>`** is `/tmp/jira-sdlc-${CLAUDE_SESSION_ID}`, this conversation's own
  folder. Every file this run writes to post goes there, under the name its step
  gives; the Write tool makes the folder, and a resumed run finds its own files
  in it. Never a bare `/tmp/<KEY>-…` name: an older run's file may be there, Write
  refuses it, and the post would send that older text. So **post a file only once
  its Write succeeded**. An id that isn't filled in, and what to do when the wrong
  text was posted: `../_shared/jira-api-reference.md` §11.
- **Jira comment mechanics**: comments are written to a file in `<RUN_DIR>` and posted
  with `jira.sh --role executor issue comment add <KEY> --body-file <file>`.
  There is no inline-body form — the body always comes from a file, so backticks
  in it are never at risk of shell substitution; `jira.sh` stores plain text as
  ADF (one paragraph per non-blank line). See
  `../_shared/jira-api-reference.md` §11.
- **Task memory (Jira comments as durable per-task memory)**: the issue's
  Jira comments are this task's long-term memory across sessions — step 4
  reads what earlier runs left, step 6 records what this one learns, so a
  later run recovering or reimplementing this issue inherits the context
  instead of starting cold. Every memory comment begins with the marker line
  `Task memory (jira-task-executor)`, which keeps it greppable and distinct
  from the assigner's `Assignment report`, the `PR target branch:` comment
  and the final run report (step 12).
  **Routing**: durable or architectural decisions belong in the code docs
  (README / CLAUDE.md / AGENTS.md / inline) — a memory comment is a pointer
  for the next session, not a permanent home for design the codebase owns.
- `<STATUS_*>` resolve from `.jst/jira-sdlc-tools.env` — the team-shared,
  committed, secret-free file, and the only one those names live in; it
  carries this project's confirmed status names. Every
  other `<TOKEN>` comes off the Discovery healthcheck's rows. **Never dump
  `.jst/jira-sdlc-tools.local.env`**, nor open a credential profile: they hold
  all three role Jira API tokens and the GitHub PAT (`../_shared/project-config.md` § *Reading
  config safely*).

**Script dispatch — settle this before running any script below.** Every
script this skill invokes ships twice: the POSIX `…/scripts/X.sh` and its
Windows twin `…/scripts/win/X.ps1` (PowerShell 5.1+; identical args, output,
exit codes). Pick the branch from your own runtime *before the first call* —
you know your OS without running anything — and use it for every script
here, credential block included; the blocks below are the POSIX form.
Statuscheck's `platform` row only *confirms* that choice afterwards, so it
can't decide how statuscheck itself is run. **One exception, `repos.sh`, has no
Windows twin yet** (backlog item 160), and this skill runs it for every issue
(steps 1a, 2, 9 and 10), a single repo's too: on Windows it doesn't work for any
issue yet (statuscheck's `story_machine` row says so), so run it under WSL.

**Get local credentials and confirm you own the issue — run these FIRST,
before the healthcheck.** Both are idempotent and take no decisions of their
own; a non-zero exit from either means **STOP** — relay its stderr verbatim and
do not transition status, branch, commit, comment, or work the issue. There is
no "become the executor" login step: `jira.sh` authenticates per-request as
`--role executor`, so ownership is *confirmed* here, not *assumed* by switching
a global account.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/ensure_local_env.sh"                 # 1. worktree gets its .jst/, local.env ignored
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/check_assignee.sh" --role executor   # 2. <KEY> must be assigned to the executor
```

Run them as two calls, the second only when the first exited 0.

(`check_assignee.sh` resolves the executor identity via
`jira.sh --role executor whoami` and takes the key from the branch, as the
healthcheck does.)

**Discovery and healthcheck — run before step 1.** The rest of this skill
transitions Jira status, commits, pushes and opens a PR, all of which assume
the right starting point and working credentials; finding a busted
environment mid-flow (a rejected GitHub PAT failing at step 10, *after* the
implementation is written and pushed) wastes the run and can leave commits on
the wrong branch. One script bundles every check. Send it as the only tool
call in its message, because its rows decide whether the next step happens at
all — anything batched alongside it has already run before that decision
existed:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" --role executor
```

`--role executor` is required (there is no default credential) and no issue-key
argument is passed: the branch is the only source of the key.

It resolves `<PROJECT-KEY>` from the env files and `<PROJECT_BASE>` from
`stack.d/stack.conf` (its `BASE_BRANCH`; none → the `base_branch` row FAILs,
naming `/stack:survey`) itself, so you don't pre-resolve tokens for this section, and prints one
markdown table (`check | status | detail`) — `OK`, `FAIL` (blocks, with a
remedy line printed under the table), `WARN` (suspicious, not blocking),
`INFO` (context only) — exiting non-zero if any row is `FAIL`.

Only the rows this skill reads in a role-specific way, or relies on later,
are spelled out here; the rest are role-independent preconditions defined
in `statuscheck.sh` itself (their `detail` column is self-explanatory in
the printed output — that live output, not this table, is what the skill
actually acts on). The first two are INFO for every role because the script
leaves that judgement to each skill; **for the executor they are stop
conditions, decided in the rows themselves — there is no second reading
note below**:

| row | what it verifies / gathers |
| -- | -- |
| `worktree` | INFO: *linked worktree* (`.git` is a file) vs. *main checkout* (`.git` is a directory). **Anything but a linked worktree → stop**: this skill runs only from an issue's own worktree. `cd` into the one `jira-task-assigner` created (`worktree-<KEY>`) and rerun |
| `branch` | INFO: base branch vs. `feature/*`/`hotfix/*` issue branch (`../_shared/jira-api-reference.md` §12) vs. neither. **Anything but an issue branch → stop** (same remedy) — sitting on `<PROJECT_BASE>` means you're not in an issue's worktree |
| `issue_key` | the key derived from the branch name — becomes `<KEY>` for the rest of the run |
| `parent_branch` | INFO: `git config branch.<branch>.parentbranch` — step 10's resolver reads it for itself (step 2's refresh reads the parent from Jira) |
| `production_branch` | INFO: `<PROD_BRANCH>` — this skill's only source for it, consumed by step 10's prefix/base sanity check |
| `stack` | INFO (WARN for an older contract): whether `./stack` follows the stack contract. `stack contract 4` → step 1a starts this worktree's instance with `./stack` itself; anything else → no instance from a stack |
| `bootstrap` | INFO, printed only for a project with no contract-3 stack: whether it ships an optional `.jst/bootstrap.sh` (POSIX) / `.jst/bootstrap.ps1` (Windows). Present → step 1 runs it; absent → nothing to do, and most projects won't have one |
| `jira_account_url` | INFO: `<JIRA_ACCOUNT_URL>` — step 10 builds the PR body's issue link from it, so it never has to open the credential-bearing `.jst/jira-sdlc-tools.local.env` |
| `repo_strategy` | `single`, or `submodules` with its member repos — the issue's work can then span several repos, one PR per member it touches. Steps 1, 2 and 6–12 cover them through `repos.sh`, which does nothing extra for a single repo |

Two of those other rows matter later: `gh_auth` and `gh_repo_access` together
are what step 10's PRs depend on (a PAT that authenticates *and* can see
this repo), so a FAIL there is not a problem to discover at step 10.

Reading the result: **Any FAIL row** → stop, relay the script's remedy
line to the user, and wait — don't try to re-create worktrees, switch
branches, or re-auth CLIs yourself; the executor doesn't self-repair its
own preconditions.

Otherwise the `issue_key` row's derived key is `<KEY>` for the rest of this
run. Before your first call after the healthcheck, state what each of the rows
above read (a message batched with the healthcheck can't: the values don't
exist yet). Then continue to step 1, carrying the INFO rows forward as
context.

01. **Start the worktree's instance, then fetch the issue.**

    **1a. Put the member repos on the issue branch, then start the instance.** First,
    always — for a single repo it prints `provisioned=` and does nothing:

    ```bash
    bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" provision   # POSIX only: repos.sh has no Windows twin (statuscheck's story_machine row)
    ```

    `provisioned=` lists the members whose issue branch exists — they take part
    in this issue, and are now checked out on it; `pinned=` lists the rest,
    left at their recorded commits. `error=` → relay it and stop.

    A worktree is a source tree, not a running instance. Close that gap from the worktree root,
    **automatically — no confirmation prompt**, by the first of these that applies:

    **A contract stack** (Discovery's `stack` row read `stack contract 4`): `./stack` gives
    this worktree its instance itself, with no hook (a `.jst/bootstrap.sh` there is never run):

    ```bash
    cd "<the worktree root>"
    ./stack start --instance auto --kind issue; echo "start exit: $?"
    ```

    `auto` takes the lowest free N of the stack's issue range and records it (on a re-run, the N
    this worktree already holds); never compute N from the key. Its last stdout line is
    `{"instance": N, "urls": {…}}`: put N and those URLs in the final report, with
    `./stack status --instance auto` (and, for whoever removes the worktree,
    `./stack teardown --instance auto`, run from it first). Exit 2 with `full:` in its reason (no
    free N) → relay that line in the final report: the human frees one.

    **No contract-3 stack (none, or a project's own `./stack` without the marker), and Discovery's `bootstrap` row
    read *present*:** run the project's hook,
    passing the `JST_*` contract (`../_shared/project-config.md` § *the optional worktree hook*
    defines every variable):

    ```bash
    cd "<the worktree root>"
    JST_ISSUE_KEY=<KEY> JST_WORKTREE_DIR="<the worktree root>" JST_BRANCH="<the branch row>" \
    JST_PARENT_BRANCH="<parent_branch row, empty when unset>" JST_PROJECT_KEY="<PROJECT-KEY>" \
    JST_MEMBERS="<provision's provisioned= value>" \
      bash .jst/bootstrap.sh; echo "bootstrap exit: $?"
    ```

    (Windows: no contract stack runs there, so set the same six as `$env:JST_*`, then
    `pwsh -NoProfile -File .jst\bootstrap.ps1`.)
    **Fail-soft, always**: report a non-zero exit and its output (the stack's last
    `::step-failed::<step>` line names where it stopped) in your final
    report, then carry on with the issue — a broken instance is the project's
    environment problem, not a reason to abandon work the executor can still do.
    Neither applies → say nothing and go straight to 1b. Re-runs start it again
    by design; tolerating that is the stack's (or the hook's) job, not yours.

    **1b. Fetch the issue** —

    ```bash
    bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role executor issue view <KEY> \
      --fields 'summary,description,issuetype,status,parent,subtasks,comment'
    ```

    Reads print raw JSON on stdout. The field list's source of truth is
    `../_shared/jira-api-reference.md` §10 — resolve there rather than here if
    the two ever disagree — and it's sized to everything this skill reads,
    including `comment` (scanned in step 4). Pull out: summary, description,
    current status (steps 3 and 11 branch on it) and `fields.parent.key` when
    `fields.issuetype.subtask` is `true` — store it as `PARENT_KEY`, which step
    10's base resolver and step 11's routing both read. A Story, Task or Bug's
    parent is its epic: `PARENT_KEY` stays empty, the issue runs top-level (§10).

    - Also check `fields.subtasks` (§10's canonical list names it explicitly,
      so the narrowed payload keeps it):
      - **Non-empty** → `<KEY>` is a story: its features are the
        implementation surface, each in its own worktree, and this worktree
        exists for the story's final QA and landing. Implementing here
        bypasses the features' PRs and their order. Confirm with the user
        before continuing — not on a "this one's small" call.
      - **Empty** → `<KEY>` is a leaf: a single top-level issue, or — with a
        `PARENT_KEY` — a feature of a story, whose base is the story's branch.
        Proceed; a feature first runs
        `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" next <KEY> --role executor`:
        **exit 3 (`state=blocked`) → stop**, quoting its `blocked_by=` and
        `reason=` (building on code that lacks a blocker is what the order
        prevents); exit 4 (unknown) → run it once more, still unknown → stop.

02. **Refresh first (R3), then bring the worktree current.** Discovery already
    guaranteed you're on `<KEY>`'s own issue branch inside its own linked
    worktree (an issue with no branch/worktree yet is provisioned *before* this
    skill runs, by `../_shared/jira-api-reference.md` §12's no-assigner recipe).
    What the branch *can* be is **stale**: the branch it was cut from may have
    moved since, most commonly another feature merging into the story's branch.
    Bringing it in is the machine's refresh (`../_shared/stories-spec.md` §7),
    never a hand merge:

    ```bash
    bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" refresh --at R3 --role executor; echo "refresh exit: $?"   # POSIX only: the story machine (stories-spec.md §13)
    ```

    A **feature** gets its story's branch merged in (members first, in plumbing,
    pushed); a single issue or a story is refreshed at gates, so R3 skips it.
    (POSIX only, as every `repos.sh` verb: see *Script dispatch*.) Act on `result=`:

    - `refreshed`, `current`, `skipped`, `waits` → go on.
    - `conflict` (`files=`, `sensitive=`) → stop and ask: resolving a conflict
      is resolve mode's job, and only when a run asks for it.
    - `held` (exit 1) → another run holds this worktree: stop and say so.
    - `unknown` (exit 4) → run it once more; still unknown → stop and relay
      its `reason=`.

    Then catch the worktree up with origin, in the root and in each member
    step 1a provisioned (`git -C <member> …`): `git fetch origin`, then
    `git merge --ff-only origin/<branch>`. Not a fast-forward (commits of
    yours not pushed yet) → `git merge origin/<branch> --no-edit`; a conflict
    there → stop and ask. A branch never pushed (no `origin/<branch>`: the
    no-assigner recipe doesn't push) has nothing to catch up with: skip it.

    One abort is **not** a conflict and is safe to clear yourself: git refuses
    to overwrite *untracked* files, so the first merge after this project
    commits its `.jst/` folder dies with
    `error: The following untracked working tree files would be overwritten by merge`
    naming paths under `.jst/`: `ensure_local_env`'s provisioning copies, which
    it can't drop itself (statuscheck still reads them at step 1). Delete
    exactly the paths git named and merge again. **Only when every named path is
    under `.jst/`**; a named path anywhere else is real work, so stop and ask.

03. **Transition the issue to `<STATUS_IN_PROGRESS>`** — unless step 1b's
    `status` already reads it, which is the normal state on a re-run after a
    reject (the reviewer put it back there). Workflows generally offer no
    transition into the status an issue already occupies, so asking anyway
    exits 8, and `jira-api-reference.md` §9's "non-zero is a stop condition"
    would abort the re-run
    before step 4 ever reads the reviewer's findings. Already there → note it
    and continue.

    `jira.sh --role executor issue transition <KEY> --to "<STATUS_IN_PROGRESS>"`
    (by target status *name*; `jira.sh` resolves it to the id).

04. **Investigate** — read the affected code (Grep/Read/Glob) before
    writing anything. Understand existing patterns, not just the issue text.
    Read the issue's prior comments first — step 1's fetch already includes
    `fields.comment.comments` — so you inherit earlier context instead of
    rediscovering it cold, in this order of authority:

    - **The reviewer's latest report, when it requested changes** (its
      `jsw/review` record is a failure: `repos.sh next`'s repo rows read
      `review` `failure`; the report is the reviewer's latest Jira comment,
      `## Review Status: …`, and its PR comments). On the re-run after a
      reject (step 11) it outranks everything else here: its per-dimension
      `file:line` findings *are* the specification for this pass, and a run
      that ignores them gets rejected again.
    - **The assigner's `Assignment report`** — how this issue was scoped.
    - **Any `Task memory (jira-task-executor)` notes** an earlier session
      left — on a re-run, how you avoid repeating its dead ends.
    - **The previous run report** (step 12), which deliberately carries no
      marker: find it by position — the most recent long comment that isn't
      one of the above — not by grepping a prefix.

05. **Clarify** — if the issue's description/acceptance criteria leaves
    something materially ambiguous (an implementation choice that would
    change the result), ask the user before writing code. Don't guess on
    anything that matters. Step 3's transition stands while you wait —
    someone *has* picked the issue up — so don't roll it back to
    `<STATUS_TODO>` even if the answer never comes.

06. **Implement** the change. With member repos, each member's files are
    changed in its folder, on the issue branch. A **pinned** member isn't part
    of the issue yet: run `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" provision --add <path>` before
    changing it (that creates its issue branch, from the story's branch on a
    feature, which it first cuts in that member when missing), and say so in
    the report.

    - **Record task memory as you go — but only when it's worth preserving.**
      Post a `Task memory (jira-task-executor)` comment (per the Task-memory
      preamble bullet) when you learn something a later session would
      otherwise rediscover: a finding, a design decision *and its rationale*,
      a gotcha in already-touched code, recovery context. This is
      task-recovery memory, **not** running commentary — skip the trivial and
      self-evident, and one note at the end is enough if it captures
      everything worth keeping. The first can surface as early as step 4.

07. **Test before committing**, within the run's time:

    - **The run's budget.** A run the web app started is told its time limit
      (`../_shared/jira-api-reference.md` §14, *A run's environment*):

      ```bash
      printenv JSW_RUN_LIMIT_MIN JSW_RUN_DEADLINE; date -u +%Y-%m-%dT%H:%M:%SZ
      ```

      `JSW_RUN_DEADLINE` (ISO 8601, UTC) is when the app stops the run, as at
      its start. Waiting on a card moves the real one later, never earlier, so
      it is a safe lower bound: plan against it, never treat it as exact. Read
      it again (the same command) before each long check. Both unset (a run
      outside the app) → skip the arithmetic; the other rules below still hold,
      because a run killed mid-check loses whatever wasn't pushed.

      - **Commit and push before any long check** (a full suite, a failure
        sweep, anything that takes minutes): a `<KEY> wip: <what>` commit,
        staged as step 8 says, pushed with step 9's `repos.sh push`.
      - **Never block on a long check**: run it in the background or by shard,
        and read its result when it ends.
      - **Run only the checks your change touched** (the sweeps of the verbs,
        parts or areas you changed, as the project's docs name them); the full
        sweep set is CI's, read on the PR.
      - **The time left can't cover what remains** → don't start a check you
        can't finish: push, open or update the PRs (step 10), skip step 11's
        transition (the issue stays `<STATUS_IN_PROGRESS>`), and report
        (step 12) what's done, what's left and which checks didn't run. Its QA
        line is step 12's: work a browser would show with no plan written yet
        (7d), or a revision's plan not yet updated for this run's change →
        `QA: owed`; `QA: none` only when nothing would show in a browser.

    - **7a. Find this project's test commands.** Which runner a project
      uses, how it selects a single test, and how it runs the whole suite
      all vary too much to ship a plugin default. Look for `CLAUDE.md`,
      `AGENTS.md`, a "Tests" section in `README.md`, or similar in the
      repo root — and with member repos, in each member you changed: every
      repo has its own commands, and each one gets tested.

      - **Both forms documented** (run a single test, run the full suite) →
        use those commands throughout the rest of this step.
      - **The repo has tests, but the commands are missing or half-documented**
        — the common case: CI runs them and no `CLAUDE.md` line says how, or
        the docs give the full-suite command and nothing for selecting one
        test → recover the missing form(s) from `package.json` scripts,
        `Makefile` targets, README sections and CI config, and sanity-check
        each candidate (`--listTests`, a dry run, one trivial pass) before
        relying on it. **Suggest** — don't silently edit — that the user add
        the two resulting commands to `CLAUDE.md` / `AGENTS.md`.
      - **The repo has no test layer at all** → ask whether to install a runner
        and the testing dependencies now. That is its own task; don't decide it
        on their behalf.
        - Yes → once it's in, fold the "run one test" / "run full suite"
          commands into `CLAUDE.md` / `AGENTS.md` so the next session doesn't
          re-derive them.
        - No → skip 7b–7c, note in the final report that testing was
          skipped and why, and continue to 7d (the QA plan still applies).

    - **7b. Run tests for this change.** If test coverage exists already,
      identify the affected tests; if it doesn't, add the new test(s) to
      the relevant suite file first. Run each new/affected test
      individually, one at a time — don't move on until the current one
      passes. Use the project's documented single-test command; if its
      exact form doesn't fit your runner, adapt it (filter by name or
      pattern) — the policy matters more than the exact invocation. Once
      every individual test passes,
      run the whole affected suite to catch regressions.

    - **7c. Handle suite-level failures.** If the full suite run reports
      failures, don't treat that as final — timing/flakiness can fail a
      test that's actually fine on its own. Re-run just the failed tests
      individually (not the whole suite again):

      - If they pass individually → treat the suite as passing overall.
        Don't re-run the whole suite a second time.
      - If an individually re-run test fails again → stop. Report the
        failure and wait for instructions — don't commit or push anything
        past your `wip` commits, don't open a PR, and don't keep retrying on
        your own. The report still carries step 12's QA line: `QA: owed`
        when the work has anything a browser would show.

    - **7d. Write the QA plan** — the steps `/jira-sdlc:jira-task-qa` follows
      in a browser, on a cheaper model that has never seen the code. Read
      `../_shared/qa-plan.md` and write `docs/qa/<KEY>.md` (in the member whose
      UI it checks) to its format: the instance's URLs, the data each step needs
      set up, exact clicks and expected text, and a coverage row for every
      "Done when" criterion. A re-run whose fix changes the UI updates the plan
      in the same commits. Nothing a browser shows (backend only, docs,
      scripts) → no plan; step 12 says why.

08. **Commit** — stage the files this change touched explicitly
    (`git add <file>…`, not `-A`, which can sweep in strays), then
    `git commit -m "<KEY> <short message>"`. Split into multiple commits
    if the change has logically separate pieces; one is fine for a small
    change. Step 7's `wip` commits stay as they are: this commits the rest. With member repos, commit in each member you changed
    (`git -C <member> …`), and **never stage a member's folder in the root**:
    that records a move of its gitlink, which is landing's job, after the
    member PRs merge.

09. **Push** — every repo with work, members before the root:
    `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" push`. `error=` → relay it and stop.

10. **Open the PRs — or update the ones already open.** A single repo has
    one; with member repos, each member you committed in has its own, and so
    does the root when it has commits of its own (that PR merges last, after
    the lander has put the members' pointers on it) — and when no member takes
    part (no commits ahead of its base, no PR), the root's PR is the only one,
    as a single repo's. `open-prs` decides which.

    - **Check for existing PRs first.** After a reject (step 11) this skill
      re-runs on branches that already have PRs, step 9's push has already
      updated them, and a second `gh pr create` would fail. Read them from
      every repo at once — **not** from Discovery's `current_pr` row, which
      sees the root only, and never with a hand-typed `gh pr list`: `gh`
      answers a filter that misses with `[]`, so a variant (an `owner:branch`
      head, an added `--base`) reads an open PR as none (JST-310):

      ```bash
      bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" prs --branch "<branch-name>"   # POSIX only
      ```

      A row in state `error` is unknown, never none: stop and say which repo.

      - **Each OPEN row** → that PR now carries this run's commits. Write what
        changed in its repo to `<RUN_DIR>/<KEY>-fix-summary-<pr>.md`
        (with the Write tool) and post it with
        `gh.sh pr comment <pr> -R <slug> --body-file <that file>`, so the reviewer's next
        pass sees the fix instead of re-reading the whole diff.
      - **Then run `open-prs` (below) every time**, even when every PR is
        already open: it creates the missing ones, leaves the OPEN ones alone,
        and keeps the PR-set section current in all of them.

    - Resolve the PR base with `pr_base.sh`, which *is*
      `../_shared/jira-api-reference.md` §13 (git config → the Jira
      `PR target branch:` comment → a parent-branch search for sub-tasks → the
      project's base, stack.d/STACK.md's, for top-level issues only). Passing step 1's `PARENT_KEY`
      is what keeps a sub-task from defaulting to the project's base:

      ```bash
      bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/pr_base.sh" --role executor \
        --parent-key "<PARENT_KEY, empty for a top-level issue>"; echo "rc=$?"   # win/pr_base.ps1 on Windows
      ```

      It prints `base=` (`<PR_BASE>` below) and `source=` and exits non-zero when unresolved. Act
      on that before running `open-prs`:

      - **`source=unresolved`** (exit 1) — a sub-task whose parent-branch
        search matched zero or several branches. **Stop and ask the user which
        branch is the base.** Don't open the PR, and don't substitute
        `<PROJECT_BASE>`: a sub-task's base is its parent's branch, and
        silently defaulting is the bug this resolver exists to prevent.
      - **`source=branch-search`** — the two recorded sources were both empty
        and the base was recovered by searching. Proceed, and name the branch
        explicitly in the final report.
      - **`source=stack-default`** — top-level issues only (`stack.d/STACK.md`'s
        base). Proceed, and say so
        explicitly in the final report.
      - **Prefix and base disagree** (top-level issues only — the §13 sanity
        check): you're on `hotfix/…` but `<PR_BASE>` isn't `<PROD_BRANCH>`
        (Discovery's `production_branch` row), or on `feature/…` but it is.
        §12 ties the prefix to the base, so one of
        the two is wrong — **stop and ask.** A hotfix that fell through to
        `source=stack-default` is the realistic case, and
        retargeting a production fix at staging neither ships it nor gets it
        versioned. A sub-task is exempt: its base is its parent's branch.

    - Link the issue from the PR body as
      `https://<JIRA_ACCOUNT_URL>/browse/<KEY>`, built from Discovery's
      `jira_account_url` row and from nothing else — not the REST `self` URL,
      not the git remote you just read for the PR
      (`../_shared/project-config.md` § *Issue browse links*).

    - Write the PR body to `<RUN_DIR>/<KEY>-pr-body.md` with the Write tool — same
      reason as Jira comments — and open the PRs. `--base` is the root's (`<PR_BASE>`); a member's PR targets
      that member's own base, on a `hotfix/` branch its own production branch (`open-prs` reads each member's
      `stack.d/STACK.md`, and refuses a hotfix whose `--base` isn't `<PROD_BRANCH>`). With member repos, say in the body which repo
      merges first and why (what depends on what); the script appends the
      PR-set section listing every PR, and keeps it current in all of them:

      ```bash
      bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" open-prs --title "<KEY>: <summary>" \
        --body-file "<RUN_DIR>/<KEY>-pr-body.md" --base "<PR_BASE>"
      ```

      One row per PR: `created` or `exists`, with its URL — carry them into
      steps 11 and 12.

    - Discovery already confirmed `gh` is installed and its PAT works, so an
      `error=` here is something else (a repo-permission problem, a transient
      network issue). Don't fail silently — report it and still hand back the
      compare URL per repo, so the user can open the PR by hand:
      `https://github.com/<slug>/compare/<base>...<branch-name>?expand=1`
      (`<slug>` from that repo's `prs` row).

11. **Update Jira — status transition, no comment yet:**
    Once step 10 shows a PR open for every repo you committed in (whether
    this run created it or updated an existing one), the work is under
    review — transition it unless it
    already reads `<STATUS_IN_REVIEW>` (step 3's exit-8 reason, and by now the
    work is committed and pushed, so a hard stop here would be the worst place
    to take one):
    `jira.sh --role executor issue transition <KEY> --to "<STATUS_IN_REVIEW>"`.
    How it later reaches `<STATUS_DONE>` depends on whether step 1 set
    `PARENT_KEY`:

    - **Set (a story's feature)** → the reviewer, run from this
      worktree, reviews its PRs into the story's branch; the human merges
      them there (with member repos the lander then moves the pointers,
      and the landing PR merges last), and the reviewer cuts the features
      that become ready. If the reviewer
      rejects it, the feature moves to `<STATUS_IN_PROGRESS>` and the
      executor must re-run `/jira-sdlc:jira-task-executor` (bare, from this
      same worktree) to fix it — that re-run reads the reviewer's findings
      at step 4 and updates the same PRs at step 10.
    - **Empty (a top-level issue, an epic's or not)** → the reviewer, when run
      on that issue, will review this PR targeting the
      base branch, and merging is the human's. `<STATUS_DONE>` is never
      this skill's: once merged, the machine says the issue is ready for
      Done, and the human moves it (or their project's automation).

12. **Report back.** First end every background task this run started (a CI
    watcher, a check, a follow): stop it with TaskStop, or wait for it to end.
    One still running delivers its notice as a new turn after the report, and a
    reply to it becomes the run's last message, which a caller may take for the
    report (JSW-116: run 258's report was lost that way). Then the report:
    branch name, what was implemented, test results,
    commit(s), the PR link — with member repos, each repo's PR and the merge
    order — the issue's new status, and on a line of its own exactly one of
    `QA plan: <path from the worktree root>` (7d; a caller queues the QA run
    from it), `QA: none, because <reason>` (nothing a browser would show) or
    `QA: owed, because <reason>`. `QA: owed` is for a run that stopped
    before its plan covers its work (out of time, 7c's failing tests) on work
    a browser would show: no plan written yet, or a revision that changed the
    UI and stopped before updating an earlier round's plan (a `QA plan:` line
    would queue QA on the stale plan, whose pass would clear unfinished work).
    The app reads `QA: none` as QA cleared, which would let unfinished work
    past "QA required", and `QA: owed` as still owed (no run queued). It ends with the
    "Found outside this issue" section (`../_shared/found-outside.md`: what
    you noticed beyond the issue, never fixed in the diff; `None` when empty).
    Post this same report
    to the user in chat **and** as a single Jira comment: it is the one
    comprehensive **run report**, so don't fragment it (no separate trivial
    "PR opened" comment earlier). Step 10's fix-summary on a re-run isn't a
    second run report: it's a *GitHub* PR comment, for the reviewer. Post the
    report from a file, as every comment:

    ```bash
    bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role executor issue comment add <KEY> --body-file "<RUN_DIR>/<KEY>-executor-report.md"   # win/jira.ps1 on Windows
    ```

    (Write it to `<RUN_DIR>/<KEY>-executor-report.md` first, with the Write tool.)

Reference: `../_shared/jira-api-reference.md` — the `jira.sh` command surface,
field lists, comment mechanics and git/branch conventions this skill depends
on.
