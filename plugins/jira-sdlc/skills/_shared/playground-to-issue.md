# Playground to issue: the assigner converts a finished playground into one issue

<!-- contract: convert-markers (contracts/convert-markers.txt): the jira-sdlc web app parses it -->

`jira-task-assigner` loads this file only in a playground: a linked worktree whose root is on `playground/<name>`
(made by `repos.sh playground`), or when its notes' first line is exactly `mode=playground-to-issue`. Run from the
main checkout or on any other branch, the assigner works as its steps 1 to 8 say and never reads this file.

A playground is work done first, with no issue: a live session changed a running instance until its behaviour was
right. What is left is the paperwork, and this mode does all of it: **one** Jira issue saying what the diff does, the
branches renamed in place to the issue's and pushed, the PRs, the PR-target comment and the Assignment report, and the
issue moved to `<STATUS_IN_REVIEW>`. No executor runs, because the work is done. The converted issue then goes the
ordinary way: the ordinary reviewer, unchanged, from this worktree, and the landing.

Three rules hold throughout:

- **One issue**, a `Task` (or a `Bug` when the diff fixes something broken), never a story: a playground converts
  whole, whatever its size.
- **The code is the truth.** The issue describes what the diff does. The session's requests (the notes after the mode
  line, when there are any) are context only, written as `asked: …; also changed: …`.
- **Never merge, rebase, reset or amend** during the conversion. The branches are renamed with their commits as they
  are. Compare against `origin/<base>`, because a member clone has no local base branch. A playground behind its base
  is the review's concern: say so in the report. The instance's claim and its ports stay (they are keyed by the
  checkout's path), and the worktree keeps its folder name.

Run each script by its literal path, as written below, never through a variable: the skill's allowed-tools
pre-approve no other form. Write every file with the Write tool, in `<RUN_DIR>` (this conversation's own folder: the
assigner's step 6 says which), and post it only once its Write succeeded. Everything here is POSIX only, because
`repos.sh` has no Windows twin.

**The run ends on a marker**, its last line, which the web app's Convert to issue reads:

- `CONVERTED <KEY> <PR url> [<PR url> …]`: the PRs in merge order, members first, the root's last.
- `NOT CONVERTED: <reason>`: any stop. The reason names whatever was already created (the key, renamed branches),
  because nothing detects orphans: never retry from the top, which would make a second issue.

## C1. Healthcheck

```bash
STATUSCHECK_RERUN="rerun /jira-sdlc:jira-task-assigner" bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/statuscheck.sh" --role assigner
```

Send it alone, as step 1 does. Any FAIL row → relay its remedy and end with `NOT CONVERTED: <the row>`. Then read:

- `worktree` must read *linked worktree*. `branch` reads `playground/<name>`, which the table calls *neither*: that
  is this mode's start, not a stop. On anything else, end with `NOT CONVERTED: not a playground worktree (<branch>)`.
- `branch_project` and `issue_key` WARN because no issue exists yet. That is expected.
- Carry `<PROJECT-KEY>` (`env_config`), `jira_account_url` and `repo_strategy` forward. `worktrees_dir` isn't needed:
  no worktree is made.

State the `worktree` and `branch` rows, then go on.

## C2. What the work is

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" diff --fetch
```

It prints one block per repo (the root first): `changed=`, `ahead=`, `behind=` against `origin/<base>`, then
`commit=`, `file=` and `uncommitted=` lines.

- **Exit 4** (an `error=` block) means the repo is unknown, never "no changes": end with
  `NOT CONVERTED: <repo>: <error>`.
- **`changed=no` in every block** → end with `NOT CONVERTED: the playground has no changes against its base`.
- **`uncommitted=` lines** → ask (AskUserQuestion), listing them per repo: commit them with the work, or stop. Never
  commit them unasked, because an untracked file may be scratch. On a stop, end with
  `NOT CONVERTED: uncommitted changes in <repos>`. On a yes, C4 commits exactly those paths.

Then read the work itself, in each repo with `changed=yes`: `git -C <repo> log origin/<base>..HEAD`,
`git -C <repo> diff origin/<base>...HEAD`, and `git -C <repo> diff` for its uncommitted part. Read the code where the
diff alone doesn't say what it does. Note every `behind=` above 0 for the report.

## C3. Describe it

- **The type**: `Bug` for a fix of something broken, `Task` for anything else.
- **The summary**: a title for what the diff does. `<slug>` is the summary slugified, as
  `../_shared/jira-api-reference.md` §12 says.
- **The description**, plain text in a file: what changed, per repo, read from the diff; the acceptance criteria, the
  behaviour the diff delivers, each one checkable by the reviewer; and, when the notes carry the session's requests,
  one context line, `asked: <what was asked>; also changed: <what the diff does that wasn't asked>`. Where a request
  and the diff disagree, the diff is what the issue says, and the line names the difference.
- **An epic** only when the notes name one (`Epic: <KEY>`): check it as step 6 does, and pass `--parent <EPIC-KEY>`.

Ask only about what you can't read from the code. The behaviour has already been reviewed by the user, live.

## C4. Create the issue

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/get_assignee_email.sh"
```

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role assigner issue create --project "<PROJECT-KEY>" --type "Task" --summary "<summary>" --desc-file "<RUN_DIR>/playground-<name>-desc.txt" --assignee "<ASSIGNEE_EMAIL>"
```

(`--type "Bug"` for a bug, and `--parent "<EPIC-KEY>"` under an epic.) It prints `<KEY>` on stdout. From here on,
every stop names it.

With uncommitted paths the user said yes to (C2), commit them now, in each repo they are in. Stage exactly the listed
paths, and never a member's folder in the root, because moving a member's pointer is landing's job:
`git -C <repo> add <path>…`, then `git -C <repo> commit -m "<KEY> <summary>"`.

## C5. Rename and push

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" to-issue <KEY> <slug> --push
```

It renames `playground/<name>` to `feature/<KEY>-<slug>` in every repo, members first, each keeping its
parentbranch, then pushes them in the same order.

- **Exit 0** → carry `branch=` (`<BRANCH>`) and `base=` (`<BASE>`, the root's PR base) forward.
- **Exit 1 with `error=` alone**: nothing was renamed. End with `NOT CONVERTED: <KEY> created, nothing renamed: <error>`,
  and hand back `jira.sh --role assigner issue delete <KEY>` for the human to run if the issue should go. Never run
  it yourself.
- **Exit 1 after `pushed=`** (a failed push): end with
  `NOT CONVERTED: <KEY> created; renamed <its renamed=>, pushed <its pushed=>: <error>`.
- **Exit 4** (an origin it couldn't read, nothing renamed): end as for exit 1 with `error=` alone.

A `playground/<name>` already on an origin (pushed by hand earlier; check with
`git -C <repo> ls-remote --heads origin playground/<name>` in each repo) is left there and named in the report:
deleting a remote branch is the human's call.

## C6. The PRs

Write `<RUN_DIR>/<KEY>-pr-body.md`: what the change does, the issue's link
(`https://<JIRA_ACCOUNT_URL>/browse/<KEY>`, built from the `jira_account_url` row and from nothing else), that it was
converted from the playground `<name>` with no executor run, and the merge order with its reason: members first, the
workspace's PR last, after the lander has put the members' pointers on it.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" open-prs --title "<KEY>: <summary>" --body-file "<RUN_DIR>/<KEY>-pr-body.md" --base "<BASE>"
```

It prints one row per PR, `created` or `exists`, with its URL. A root with no commits of its own gets no PR here: the
lander opens the landing PR when the member PRs merge. On `error=`, end with
`NOT CONVERTED: <KEY> created, <BRANCH> pushed, PRs not opened: <error>`, and give the compare URL per repo
(`https://github.com/<slug>/compare/<base>...<BRANCH>?expand=1`).

## C7. The comments

Both are posted on `<KEY>` with `jira.sh --role assigner issue comment add <KEY> --body-file <file>`, as step 6B and
step 7 post theirs. First the PR-target comment, in step 6B's exact form, with this worktree's path:

```
PR target branch: <BASE>. Worktree: <this worktree's absolute path>.
```

Then the Assignment report, in step 7's form (its first line exactly `Assignment report`): the issue and its link; the
scope, a single issue converted from the playground `<name>` (one playground, one issue); the base, and the branches
renamed in place (`playground/<name>` → `<BRANCH>`, never merged or rebased); this worktree and its PR target; each
PR, in merge order; each repo behind its base (C2); the instance it keeps; any `playground/<name>` left on an origin;
and the next step, `/jira-sdlc:jira-task-reviewer` from this worktree.

## C8. In review

The work is done and its PRs are open, so the issue goes to `<STATUS_IN_REVIEW>` through `<STATUS_IN_PROGRESS>`, the
ordinary path, which every workflow offers. Read the two names with
`grep '^STATUS_IN_' .jst/jira-sdlc-tools.env` (the team file: never the local one). The transitions run as the executor, because they
are the ones an executor run makes, and the assigner's role lists no transition among its calls
(`../_shared/jira-api-reference.md` §5), so its token may not carry one:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role executor issue transition <KEY> --to "<STATUS_IN_PROGRESS>"
```

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jira.sh" --role executor issue transition <KEY> --to "<STATUS_IN_REVIEW>"
```

A failed transition doesn't undo the conversion: say so in the report (the human moves it), and still end
`CONVERTED`.

## C9. Report

Post the Assignment report in chat too. Its last line is the marker, on a line of its own:

```
CONVERTED <KEY> <the PR urls from C6, members first, the root's last>
```
