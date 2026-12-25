---
name: jira-task-reviewer
description: Reviews the pull requests for the issue implied by the current worktree's branch — no issue-key argument. A single issue's PRs are reviewed against its base; a story's feature's against the story's branch, after which it reports the story's state and cuts the features that became ready; from a story's own worktree, once every feature has merged, it opens and reviews the story's PRs into its base. Records the verdict as the jsw/review commit status on each head (repos.sh record review), posts the report to GitHub and Jira, sends rejected issues back to In Progress, and stops at the story machine's next action. Never merges, never lands, and leaves the Done status to the user; ends at the story machine's next action, listing the PRs to merge in their order.
disable-model-invocation: true
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/pr_base.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/check_assignee.sh" *), Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/ensure_local_env.sh"), Bash(STATUSCHECK_RERUN="rerun /jira-sdlc:jira-task-reviewer" bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" *), Bash(pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(powershell -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/*), Bash(git *), Bash(jq *), Bash(cat *), Bash(ls *), Bash(cd *), Bash(mkdir *), Bash(printf *), Bash(echo *), Bash(sed *), Bash(awk *), Bash(grep *), Bash(head *), Bash(tail *), Bash(wc *), Bash(sort *), Bash(test *), Bash(printenv JSW_RUN_LIMIT_MIN JSW_RUN_DEADLINE), Bash(date -u *), Read, Grep, Glob, Write, AskUserQuestion
---

<!-- contract: reviewer-note (contracts/reviewer-note.txt): the jira-sdlc web app parses it -->

You are acting as the code reviewer for the **`<PROJECT-KEY>`** project. Run
this from the issue's own worktree — no issue-key argument; the issue is
derived from the current branch (see Discovery below).

> **Scope is set by the worktree you're standing in**: you review that one
> issue's PR set and nothing else. A **feature** of a story is reviewed like a
> single issue whose base is the story's branch; the **story**'s own worktree
> exists only once every feature has merged, for its final QA and its one
> landing (`../_shared/stories-spec.md` §19).

**Script dispatch — settle this before running any script below.** Every
script this skill invokes ships twice: the POSIX `…/scripts/X.sh` and its
Windows twin `…/scripts/win/X.ps1` (PowerShell 5.1+; identical args, output,
exit codes). Pick the branch from your own runtime *before the first call* —
you know your OS without running anything — and use it for every script
here, credential block included; the blocks below are the POSIX form. On Windows, run each as
`pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/win/<X>.ps1" …` (`powershell` for `pwsh` on 5.1), the arguments as in the POSIX block: the one Windows form allowed-tools pre-approves.
Statuscheck's `platform` row only *confirms* that choice afterwards, so it
can't decide how statuscheck itself is run. It takes a required `--role reviewer` (no default credential) and no issue-key argument.
**One exception, `repos.sh`, has no Windows twin yet** (backlog item 160), and this skill runs it for every issue (the
state check's `next`, `prs`, step 4's `record review`), a single repo's too: on Windows it doesn't work for any issue
yet (statuscheck's `story_machine` row says so), so run it under WSL.

**Conventions used below:**

- `<RUN-KEY>` = the Jira issue key derived from the current branch (the
  Discovery healthcheck's `issue_key` row); `<BRANCH>` = that branch,
  `feature/<RUN-KEY>-<slug>` or `hotfix/<RUN-KEY>-<slug>`; `<BASE_BRANCH>` =
  what `<BRANCH>` merges into (step 1 resolves it: the story's branch for a
  feature).
- `$ARGUMENTS`, when non-empty, is free-form notes about this run (focus
  areas, constraints, context) — fold them into the review criteria (3c); a
  re-review request in them also overrides 3a's already-approved skip. A
  `qa-report=<path>` line names a QA report (dimension 8). Never parsed as an
  issue key.
- **`CLAUDE_PLUGIN_ROOT`** is this plugin's root, and every script path below
  hangs off it. Unset (a non-Claude client) → resolve it from this skill's own
  directory (given at the top of the loaded SKILL.md): the scripts are at
  `../_shared/scripts/posix/` relative to it on every platform. If even that
  isn't derivable, INTEGRATIONS.md → "Locating the shared scripts" lists each
  platform's skills locations.
- **Jira access is the `jira.sh` / `jira.ps1` client**
  (`../_shared/jira-api-reference.md` §9), **GitHub access is `gh.sh` /
  `gh.ps1`** — any `gh` arguments, run with this project's PAT for that one
  command (gh holds no login, so a bare `gh` acts as whoever logged it in
  last). The steps write `jira.sh <cmd>` / `gh.sh <cmd>` for brevity; run
  every script by its literal path,
  `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/<X>.sh" …`, as the
  blocks write it, never through a variable: Claude Code pre-approves no
  command whose script is a variable, nor one with a heredoc or a redirection
  into a file (write files with the Write tool). It authenticates **per-request as `--role reviewer`** —
  no login step and no stored credential; every Jira write below carries
  `--role reviewer` and picks up the reviewer credential on that one call.
- **Your GitHub identity** = `gh.sh api user --jq .login` — resolve it once
  before the review loop and substitute the value as `<SELF>` wherever the
  steps show it; 3a's idempotency check and the verdict-comment detection
  both key on it. Both verdicts land as **review comments** rather than review states,
  and the Jira transition is the actual workflow gate — 3d says why.
- **`<RUN_DIR>`** is `/tmp/jira-sdlc-${CLAUDE_SESSION_ID}`, this conversation's own
  folder. Every file this run writes to post goes there, under the name its step
  gives; the Write tool makes the folder, and a resumed run finds its own files
  in it. Never a bare `/tmp/<KEY>-…` name: an older run's file may be there, Write
  refuses it, and the post would send that older text. So **post a file only once
  its Write succeeded**. An id that isn't filled in, and what to do when the wrong
  text was posted: `../_shared/jira-api-reference.md` §11.
- **Body mechanics** (`../_shared/jira-api-reference.md` §11, which owns
  them): every body this skill posts is multi-line and goes to a file in
  `<RUN_DIR>` passed as `--body-file` — Jira comments via `jira.sh --role reviewer issue comment add <KEY> --body-file <file>`, GitHub ones via `gh.sh pr review` /
  `gh.sh pr create`. Never inline `--body "…"`: `gh` accepts it, and backticks
  in it would hit shell substitution. The verdict header those bodies open
  with is a detection contract — see *The canonical review report*.
- `<STATUS_*>` resolve from `.jst/jira-sdlc-tools.env` — the team-shared,
  committed, secret-free file, and the only one those names live in. Every
  other `<TOKEN>` comes off the Discovery healthcheck's rows. **Never dump
  `.jst/jira-sdlc-tools.local.env`** or a profile: they hold the three Jira tokens
  and the GitHub PAT (`../_shared/project-config.md` § *Reading config
  safely*).

**Make sure local credentials exist — run FIRST, before the healthcheck.**
`ensure_local_env` fills in only what `.jst/` lacks, so run it
unconditionally; on non-zero, relay its stderr and **stop**. There's no login
step to follow it (see the Jira-access bullet) — this only provisions config,
never an unignored credential.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/ensure_local_env.sh"
```

**Discovery and healthcheck — run before step 1**, as the only tool call in
its message: its rows decide whether the next step happens at all, and
anything batched alongside it has already run before that decision existed (a
busted environment found mid-review wastes a pass and can leave an
inconsistent verdict trail). Override its rerun hint to name this skill:

```bash
STATUSCHECK_RERUN="rerun /jira-sdlc:jira-task-reviewer" \
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" --role reviewer
```

It prints one markdown table (`check | status | detail`; status `OK`,
`FAIL` — blocks, remedy printed under the table — `WARN`, or `INFO`) and
exits non-zero on any `FAIL`. `gh_auth` and `jira_auth` (the reviewer
credential) carry every verdict, PR lookup and transition; `jira_account_url`
is the site domain for `https://<JIRA_ACCOUNT_URL>/browse/<KEY>` links — their
only source, so no step opens the credential-bearing
`.jst/jira-sdlc-tools.local.env` (`../_shared/project-config.md` § *Issue
browse links*). The table spells out only the rows this skill reads in a
role-specific way; the live output of the rest explains itself.

| row | what it verifies / gathers |
| -- | -- |
| `worktree` | INFO, never FAIL — *linked worktree* (`.git` is a file) vs. *main checkout* (`.git` is a directory). **Stop unless it reads linked**: the issue's own (`worktree-<RUN-KEY>`, per `jira-task-assigner` or `repos.sh cut`; a converted playground keeps its `worktree-playground-<name>`, on the issue's branch) |
| `branch` | INFO, never FAIL — base branch vs. `feature/*`/`hotfix/*` issue branch (§12) vs. neither. **Stop unless it reads a feature/hotfix issue branch**: that is `<BRANCH>` |
| `issue_key` | the key derived from the branch name — `<RUN-KEY>` |
| `parent_branch` | INFO: `git config branch.<branch>.parentbranch` — the base step 1's resolver reads first (a feature's is its story's branch) |
| `repo_strategy` | `single`, or `submodules` with its member repos — an issue's PRs can then sit in several repos; *Reading PRs* reads them all either way |

Reading the result: **any FAIL row** → stop, relay the script's remedy line
to the user, and wait — don't self-repair. Apply the `worktree` and `branch`
stop conditions from the table yourself, since those rows never FAIL.
Otherwise, state what the role-specific rows read — `worktree`, `branch`,
`issue_key`, `parent_branch`, `repo_strategy` — before your first call after the healthcheck;
a message batched with the healthcheck can't state them, because the values
don't exist yet.

## 1. Resolve the issue, its base, and what kind it is

- `git fetch origin --prune` first: branches pushed or merged from other
  worktrees may not be visible locally yet.

- Fetch the issue: `jira.sh --role reviewer issue view <RUN-KEY> --fields 'summary,description,issuetype,status,parent,subtasks'` (reads print raw JSON
  on stdout; source of truth for this review-fetch field list:
  `../_shared/jira-api-reference.md` §10 — resolve there rather than here if the
  two ever disagree).

- **`<PARENT_KEY>`** is `fields.parent.key` when `fields.issuetype.subtask` is
  `true`, else empty: a Story, Task or Bug's parent is its epic, never its
  story or base (§10 *What a parent means*).

- **Resolve `<BASE_BRANCH>`** with §13's resolver, passing `<PARENT_KEY>`
  (empty for a top-level issue — the only case where the project's base,
  `stack.d/STACK.md`'s, is reachable):

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/pr_base.sh" --role reviewer --parent-key "<PARENT_KEY>"; echo "rc=$?"   # win/pr_base.ps1 on Windows
  ```

  Its `base=` is `<BASE_BRANCH>`. Act on `source=`: `git-config` or `jira-comment` → proceed;
  `branch-search` or `stack-default` → proceed but flag it in the report;
  `unresolved` (exit 1) → ask the user. Then apply §13's prefix/base sanity
  check to a top-level issue: a `hotfix/` `<BRANCH>` sitting on
  `<PROJECT_BASE>` means the project's default fired on a production fix, so
  the state check below would read the PR against the wrong base. Stop and ask
  which base is right. With members, a hotfix's member PRs each target that
  member's own production branch: `repos.sh next`'s rows show each base, and a
  row off it stops the state check.

- **What kind of issue it is** — the run's walk:

  | `<RUN-KEY>` | means | walk |
  | -- | -- | -- |
  | no `<PARENT_KEY>` (an epic's or none), no `subtasks` | a single issue | state check → 3 → 4 *(or 5)* → 6 → 7 |
  | a `<PARENT_KEY>` | a **feature** of the story `<PARENT_KEY>`; `<BASE_BRANCH>` is the story's branch | read `../_shared/stories-spec.md` § *19. The skills' part* → *Reviewing*; then as a single issue, plus that section's steps once the state is `merged` |
  | has `subtasks` | the **story** itself | read `../_shared/stories-spec.md` § *19. The skills' part* → *Reviewing*: the state check reads the story's layer 2 (`planned`, `collecting`, `refresh`, `qa`, `failed`) until its QA gate is passed, and that section says what each means here; past it, as a single issue |

### Reading PRs — `repos.sh`, never a hand-typed `gh pr list`

PRs come from two verbs, each covering every repo of the set (a single repo is
a set of one): `next` for this issue — the state check below runs it, and its
repo rows name each PR — and `prs` for any other branch:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" prs --branch "<other-branch>" [--state open]   # POSIX only (the story machine)
```

`next` prints its fields, then a row per repo (`repo slug pr state base head review ci`); `prs` prints PR rows alone. Every row carries `slug`: pass it as
`-R <slug>` to **every** `gh.sh pr` command below.
**Statuscheck's `current_pr` row is not a substitute**: it sees the root repo
only, so on a project with member repos it misses every member PR. Don't
re-query by hand either — `gh` answers a filter that misses with `[]`, not an
error, so a narrowed query reads an open PR as none (JST-310); the script asks
the one exact query twice before it says `none`. A row in state `error` is
unknown, never none: stop and name the repo.

### The state check

Read the issue's state from the story machine and act on its `state=` — never on
`current_pr`, which can't see member repos, and never on your own reading of the
PRs (`../_shared/contracts/repos-next.txt` is the format):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" next <RUN-KEY> --role reviewer   # POSIX only (the story machine)
```

| state | means | do |
| -- | -- | -- |
| `ready`, `in-progress` | the executor's turn: no PR yet (a branch with no PR, or none), or changes requested and no head moved since (a fix pushed in any repo of the set reads `in-review`), or CI red on an approval | report `reason=` as "the executor's turn — the reviewer runs once the executor has pushed" and exit |
| `in-review`, `approved` | PRs open (`approved`: a `jsw/review` success covers them) | step 3 on the repo rows whose PR is `OPEN`; 3a says when one is already approved |
| `merging`, `landing` | some of the set merged, the rest is the merge's or the lander's | step 5: merging and landing aren't this run's |
| `conflict` | the branch conflicts with its base (`reason=` names the repo and files): the issue is paused | report `reason=` as the finding and exit: no review, no landing. Resolving is a human's or an executor run's, never this run's |
| `merged` | the set merged (with members, the landing PR too) | the step-6 report with S-MERGED (R-COMPLETE with members), then exit |
| `blocked` | a feature whose blockers haven't merged (`blocked_by=`) | report it and exit: nothing of it is due |
| `stopped` | `code=` says why (a closed PR, an off-base one, commits with no PR, …) | relay `code=` and `reason=` and ask; never read it as "no PR", never open a second one |
| `unknown` (exit 4) | a read failed | read once more; still unknown → relay `reason=` and stop |

## The canonical review report

Every report-shaped output this skill emits (3d, 6) is **one and the
same report**, so a person following the review across GitHub, Jira, and chat
sees one layout. The template, its `<VERDICT-HEADER>` rules, and the ten
outcome blocks live in **`../_shared/templates/review-report.md`** — read it
once before your first emission (normally 3d; 6 if this run skips the
review loop), then fill it rather than composing a shape of your own.

Two things from it are load-bearing enough to state here as well:

- The report has no verdict line: the verdict is step 4's record (`jsw/review`
  on each head), which 3a reads back.
- The already-merged outcomes (S-MERGED, R-COMPLETE) end their run at
  the step-6 report: no wrap-up comment, and no further action on the issue
  from this skill — it is ready for Done, and `<STATUS_DONE>` is the user's.

## 3. Sequential per-PR review loop

**The run's budget.** A run the web app started is told its time limit
(`../_shared/jira-api-reference.md` §14, *A run's environment*); read it now and
again before each long check (a test suite, a sweep):

```bash
printenv JSW_RUN_LIMIT_MIN JSW_RUN_DEADLINE; date -u +%Y-%m-%dT%H:%M:%SZ
```

`JSW_RUN_DEADLINE` (UTC) is a lower bound on when the app stops the run: plan
against it, never treat it as exact (both unset: a run outside the app, no
arithmetic). Run long checks in the background. Before one, write what you
have so far into the report (`<RUN_DIR>/<RUN-KEY>-review-<prNumber>.md`, with the Write tool), so a
stopped run leaves its findings. The time left can't cover a check plus
recording the verdict → don't start it: say in the report which check didn't
run and why (dimension 5), and record the verdict (step 4) on what you could
check, or, when the approval rests on that check, none, saying so: a run cut off
mid-check records nothing at all.

Iterate through **the PR set** — the OPEN rows the state check read. Treat each PR individually — do not hold results for
a batch. The loop body below is the same for every PR in the set.

Resolve this skill's GitHub identity **once, before the loop**, and
**substitute the value literally** as `<SELF>` in 3a — never a shell
variable: each Bash call is a fresh shell, and an unexpanded `$SELF` makes the
jq filter `== ""`, so 3a silently reports "not reviewed yet" forever.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" api user --jq .login    # -> <SELF>, e.g. task-executor-bot; win/gh.ps1 on Windows
```

If this errors, gh isn't installed or the PAT is missing or rejected: see *Edge cases*.

### 3a. Check idempotency — already reviewed by me?

Before reviewing a PR, read whether a verdict of this skill's already covers
it. The verdict is the record (`jsw/review`), never a comment's text:

- **The state check's row for this PR reads `review` `success`** (a record
  covers its head) → report "already approved — waiting for manual merge" and
  move on — **unless `$ARGUMENTS` asks for a re-review**, the manual override;
  then 3b. **In a run the web app started** (`JSW_RUN` is set), skip only when
  that record names an app run — its description (`gh.sh api repos/<slug>/commits/<head>/status --jq '.statuses[] | select(.context == "jsw/review") | .description'`)
  contains `run app:`; a `session:` record is no verdict the app counts (it
  reads it as `record_invalid`), so review (3b) and record again.

- **Otherwise**, find the commit this identity (`<SELF>`, resolved once before
  the loop above) last reviewed, and its record there:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" pr view <prNumber> -R <slug> --json reviews --jq '[.reviews[] | select(.author.login == "<SELF>") | .commit.oid] | last'
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" api repos/<slug>/commits/<that oid>/status --jq '.statuses[] | select(.context == "jsw/review") | .state'
  ```

  - `success` there (approved, and commits pushed since) → `repos.sh since --branch <BRANCH> --repo <this PR's repo, . for the root> --commit <that oid>`
    reads every commit pushed since, and its `verdict=` decides:
    `resolution-review` (conflict-resolving merges, the rest clean base
    merges) → the **resolution review**, for this PR: read
    `../_shared/resolution-review.md` and follow it in place of 3b–3d.
    Anything else (`approved`: clean merges only, but no record on the head —
    only a record counts as an approval; `full` or `error`: a plain commit, a
    rebase or force push, a clean merge carrying edits of its own) → 3b, a full
    re-review, `mode=resolution-review` or not: calling those approved lets
    code no review read merge.
  - `failure`, none, or no review of this identity → 3b (a fix-and-re-run, or
    a first review).

### 3b. Fetch the diff

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" pr diff <prNumber> -R <slug>
```

Read the full diff. If it's very large (>1000 lines), list changed files via
`gh.sh pr diff <prNumber> -R <slug> --name-only` and `Read` relevant files for
context — a member PR's files sit under that member's folder in this
worktree. Do not skip any file in the diff.

### 3c. Review criteria

Evaluate the diff against these dimensions — all must pass to approve,
except where a dimension itself carves out an exception (dimension 3 does):

1. **Correctness** — Does the code fulfill the Jira description without
   bugs?
2. **Pattern consistency** — Matches codebase naming, structure, and idioms?
3. **No scope creep** — The change only addresses what the PR's issue
   describes. Unrelated refactors, formatting changes, or "while I'm here"
   additions belong in a separate issue. Flag these but don't block on
   trivial cases (e.g. a typo fix in an adjacent comment is fine; a refactor
   of an unrelated module is not). More of the same bug class in code older
   than the PR goes in the report's "Found outside this issue" section and
   doesn't block, unless it breaks the issue's own acceptance.
4. **No obvious regressions** — Won't break imports, types, or dependencies.
5. **Test coverage** — Has corresponding test coverage if changes are
   non-trivial. Run what runs as it is; **never source, copy or read a
   project's secrets** (`.env*`, credential files) to make a test run —
   a review is no reason to put them in this session. Report what wasn't
   run, and why, instead.
6. **Build hygiene** — No debug leftovers (`console.log`, TODO markers not
   in original codebase style), no accidentally-committed files (`.env`,
   large binaries, etc.).
7. **Consistency across the set** — only when the set spans member repos.
   An interface one PR changes (an API field, a CLI flag, an event name, a
   shared constant) is matched by the PR on the other side — the project's
   docs say which interfaces cross repos — and no repo the change needs is
   missing. Decide the merge order (what's depended on merges first) and
   state it in the report.
8. **QA** — only with a QA report (a `qa-report=` line, or one the human
   names): judge the plan as well as the report, as `../_shared/qa-plan.md`
   §8 says. A `fail` is a finding to weigh, not an automatic rejection; a
   `couldn't perform` is no failure; QA's clicking is never redone.

### 3d. Execute verdict immediately

Post the report as a **review comment** — both verdicts go through `gh.sh pr review <prNumber> -R <slug> --comment --body-file`: in this plugin's default
deployment the executor and reviewer share one `gh` account, and GitHub's
self-review restriction blocks an author from approving *or* requesting
changes on their own PR, so neither verdict can use a state-based review. The
verdict that counts is the set's record, step 4's `jsw/review` status: the
comment is the readable report (3a reads only the commit it was posted on),
never parsed.

The GitHub verdict comment carries the **full canonical review report** (see
*The canonical review report* above), scoped to this one PR — not a terse
one-liner. Jira gets no per-PR comment: step 6's run-level report on
`<RUN-KEY>` is the single Jira record, and covers this PR.

- **If APPROVE (all dimensions pass):** fill the canonical template with the
  per-PR approve outcome **for this kind of PR** — **S-APPROVED** for the
  issue's own PR, **R-MEMBER-APPROVED** for a member repo's PR. Set `### Verdict recorded` → GitHub: review comment on PR #<n> (approved); Jira: — (step 6),
  status not moved. Write the report (the full canonical report, scoped to this PR) to `<RUN_DIR>/<RUN-KEY>-review-<prNumber>.md` with the Write tool, then post it:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" pr review <prNumber> -R <slug> --comment --body-file "<RUN_DIR>/<RUN-KEY>-review-<prNumber>.md"
  ```

  Don't move the Jira status here: the PR is only approved, not merged, and
  `<STATUS_DONE>` is never this skill's (step 7).

- **If REQUEST_CHANGES (one or more dimensions fail):** fill the same
  canonical template with the per-PR reject outcome **for this kind of PR** —
  **S-CHANGES-REQUESTED** for the issue's own PR, **R-MEMBER-CHANGES-REQUESTED**
  for a member repo's PR; the `file:line` findings for each failed dimension go in the
  report's `### What I reviewed` section (never dropped). Write it to `<RUN_DIR>/<RUN-KEY>-review-<prNumber>.md` with the Write tool, post it, then
  transition the issue back to `<STATUS_IN_PROGRESS>`:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/gh.sh" pr review <prNumber> -R <slug> --comment --body-file "<RUN_DIR>/<RUN-KEY>-review-<prNumber>.md"
  bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role reviewer issue transition <RUN-KEY> --to "<STATUS_IN_PROGRESS>"
  ```

  Remember this PR as blocked. Continue the loop — review the next PR.

## 4. After the PR set has been reviewed (loop complete): record the verdict

The run ends with a report **even if some were rejected**; the human fixes and
re-runs. First **record the set's verdict** — `approved` only when every PR of
the set was approved, else `changes-requested` — whenever this run reviewed a
PR (3d, or the resolution review): the script, not a comment, is what the
story machine and the web app read (`jsw/review` on each PR's head commit,
naming this run):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" record review <approved|changes-requested> --role reviewer   # POSIX only (the story machine)
```

`recorded=` per head and `record=` → done; `error=` → relay it and stop (it
refuses a head this worktree hasn't checked out: code pushed since your review
is code you never read); exit 4 → read again in a few seconds. Then read where
the issue stands, and end the run there:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" next <RUN-KEY> --role reviewer
```

Its `state=`, `action=`, `who=` and `reason=` are the next step: say it in the
report. `unknown` right after the record is GitHub catching up: read again. The
issue's own PR: **approved** → **S-APPROVED**; **changes requested** →
**S-CHANGES-REQUESTED**. Member PRs instead: every one approved →
**R-MEMBERS-APPROVED** (its `Next step` carries the merge order); any rejected
→ **R-SOME-BLOCKED**. Use that outcome's `Next step` wording from the template.
Merging is the user's (or the app's, under its grant) — for a feature, into the
story's branch; for the story, into its base.

## 5. Landing is not this run's

*(On `next`'s `merging` or `landing`.)* Some of the set is merged; with
members, the workspace's member pointers still name the old commits. Merging
the rest is the user's (step 7), and moving the pointers is the
lander's (`repos.sh next` reads `landing`, action `land`, who `script`: the
app's landing queue runs `repos.sh land`, headless `repos.sh advance <RUN-KEY>`
does), never a reviewer run's: don't run `repos.sh land`. Its commit on the
root's PR (the landing PR, merged last) needs no review: the root's own commits
under it were reviewed with the set, and `repos.sh land --check` proves the
rest. Report **R-MEMBERS-MERGED** with `next`'s lines, and exit.

## 6. Report back

Post the review summary to the user in chat **and** as a single Jira comment
on `<RUN-KEY>` via the §11 `--body-file` convention (`jira.sh --role reviewer issue comment add <RUN-KEY> --body-file "<RUN_DIR>/<RUN-KEY>-reviewer-report.md"`). This is the
**run-level** render of *The canonical review report* (defined above): the
*whole run's* PR set in its `### Pull Request Summary`, and its
`### Review Status` saying the run's overall verdict (changes requested if any
PR was rejected, else approved). Fill the template; don't re-spell its shape.
For a feature it lands on the feature, never on the story.

Pick **exactly one** run-level outcome from the catalogue in
`../_shared/templates/review-report.md` — chosen by the state (decided in step
4, or detected by the state check): the `S-*` blocks, or the `R-*`
ones when the set spans member repos. Add the template's `### Story` section
whenever this run read `repos.sh story` — every run from the story's worktree,
and a feature's run once its state is `merged`: `story`'s lines, and what this
run's `advance` did (`../_shared/stories-spec.md` § *19* → *Reviewing*). A
feature still in review has none.

## 7. Merging and Done are the user's

This skill never merges and never moves an issue to `<STATUS_DONE>`, and it
asks about neither: the report's `Next step` is where it stops. **The report is
the run's final chat message**, its "Found outside this issue" section last: a
note this step adds (the PRs to merge, the user's command) goes inside the
report's `Next step` or before the report, never after it, since a caller reads
the final message as the report. Approved with
no app driving (`JSW_RUN` unset), list the PRs to merge in their order (step
4's `next` rows: the member PRs first, the root's landing PR last) and leave it
to the user: they merge on GitHub, or they say "you merge", and then this
session runs the user's command, which asks their permission (the project's
"always ask" rule) and merges, in that order, only commits a `jsw/review`
success covers:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/user.sh" merge <RUN-KEY>   # a story's Land: user.sh land <STORY>; POSIX only (the story machine)
```

Never run it unasked, nor to get past a refusal: its `error=` is the answer
(relay it). Inside an app run it refuses: there the app's landing queue
merges. Once merged, the machine says the issue is ready for Done (`repos.sh advance <RUN-KEY>`'s `notice=`); moving it there is the user's, by hand or by
their project's automation (stories-spec.md §11).

## Edge cases

- **A story's feature without a branch or a PR** → report it with `next`'s
  state and reason; the user re-runs later. Never write code or open a
  feature's PRs — that's the executor's job (the reviewer's are
  `repos.sh advance` after a feature merges, and the story's own PRs).
- **A review (or approval) from someone else**: the skill always does its
  own review — an existing review by another account doesn't skip the
  code-review step. The 3a idempotency check reads the `jsw/review` record,
  and the commit *this skill's own* last review comment (by `<SELF>`'s login)
  was posted on.
- **`gh` missing, or its PAT missing or rejected** → step 3's identity resolution fails:
  report the error and hand the user the PR URLs.

Reference: `../_shared/jira-api-reference.md` is the operational + REST
reference — the `jira.sh` command surface, confirmed issue types, and
git/branch conventions this skill depends on; `../_shared/project-config.md`
describes every `<TOKEN>` used above; `../_shared/stories-spec.md` covers stories (§19: the skills' part).
