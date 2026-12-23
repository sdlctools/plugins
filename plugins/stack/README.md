# stack: running and shipping a project

> **Bash only.** The stack contract, `./stack` and the plugin's scripts are bash, tested on
> Linux. **On Windows, run Claude Code and the stack inside WSL**; native Windows isn't
> supported.

A Claude Code plugin for running and shipping a project. Its first two skills give it a `./stack`:
one tool that runs the app in the main checkout every day and as **instance N** in any other
checkout (an issue's worktree, a playground, a job's environment), each on its own ports, data and
names, side by side. The third gives it its release workflows: how a version is cut, tagged,
published and merged back, and, in a workspace, how the whole set of repos ships at once.

| Skill | Does | Ends on |
| -- | -- | -- |
| `/stack:survey` | reads the repo as a new team member would, decides its member repos once, asks at most four questions, and writes `stack.d/STACK.md`: what runs, what another checkout shares with the main checkout or gets its own copy of, and its base and production branch. A project with nothing to run gets the short document: its type, its branches and its release | `SURVEY WRITTEN <branch>` · `SURVEY NOT WRITTEN: <reason>` |
| `/stack:build` | writes `./stack` and `stack.d/` from the confirmed document (stack contract 4), then tries it end to end with the trial, fixing what fails (two rounds per run) | `STACK WRITTEN <branch>` · `STACK WRITTEN, TRIAL NOT RUN: <reason> <branch>` · `STACK WRITTEN, TRIAL FAILED: <step> <branch>` · `STACK SKIPPED <branch>` · `STACK NOT WRITTEN: <reason>` |
| `/stack:release` | asks the release questions (the default bump, which members release with the workspace, the credential, the branches when a repo's document has none), records them in the document's Release and Branches sections (a member's branches in its own document), and copies the release workflows unchanged: `cut-release.yml`, `release.yml` and their logic, `release.sh`, and in a workspace `release-all.yml` | `RELEASE WRITTEN <branch>` · `RELEASE NOT WRITTEN: <reason>` |

The marker is the last line of each run, for a host that runs the skills headless.

## Using it

```bash
claude plugin marketplace add sdlctools/plugins
claude plugin install stack@sdlctools
```

Then, from the project's root (a workspace's root, with member repos):

1. `/stack:survey` → the document on the local branch `stack/survey`. Review it, and deliver it
   into your base branch (merge it, or push it and open a pull request).
2. `/stack:build` → `./stack` and `stack.d/` on the local branch `stack/build`, tried. Review and
   deliver it the same way.
3. `/stack:release` (any time after the survey) → the release workflows on the local branch
   `stack/release`. Deliver it the same way, then release from GitHub: Actions → Cut release (Release
   all in a workspace). The cycle: https://sdlctools.github.io/plugins/docs/step-by-step-installation/create-a-release-cycle

**The values scripts read live in `stack.d/stack.conf`** (stack contract 4, JSW-151), one per repo, which the survey
writes beside the document (the document is for people: no script parses it): `MEMBERS`, `BASE_BRANCH` and
`PRODUCTION_BRANCH` (the one record of where the repo's features merge and what it releases), `RELEASE_BUMP` and
`RELEASE_MEMBERS`. Each repo's file records its own branches, and only them: a workspace's names no member's, whose
branches are its own `stack.conf`'s (read in its checked-out folder, `release.sh branches <member>`, by `./stack clone`
for its playground branch, or by Release all at the commit the workspace pins, which refuses a member that records
none). The release workflows name no branch: `release.sh` reads the file, so the copies stay identical in every repo
whatever its branches are called, and hosts (jira-sdlc) read it too. Its format and its cases:
[`skills/_shared/contract.md`](skills/_shared/contract.md), `skills/_shared/contracts/stack-conf.txt`. A survey of a
contract-3 repo moves it whole (`stack-survey.sh move`: `./stack`'s marker, `main.sh` and the release files copied
again). A workspace's survey gives each member with none its own `stack.conf` (and, with no document, a member's short
one), committed on `stack/survey` in the member, the workspace's commit moving its pointer (`stack-survey.sh member`);
`/stack:release` still writes one in a member that releases with the workspace.

**A project with nothing to run** (a library, a CLI, a repo of scripts: the `toolchain` pattern) still gets a
document, the short one (what it is, its type, its branches, its release), and its `stack.d/stack.conf`. `/stack:build` has
nothing to build for it (`STACK SKIPPED`), and no `./stack` verb is required.

**The plugin never pushes.** Each skill works in its own worktree
(`<main checkout>-worktrees/worktree-stack-survey`, `…-build`, `…-release`), commits on its local branch and
names it in its marker; delivering the branch is yours, or your host's (jira-sdlc pushes it and
opens the pull request with its own credentials). A project with no `.jst/` and no host works
the same.

**A host's per-checkout hook** (jira-sdlc's `.jst/bootstrap.sh` and `.jst/teardown.sh`) is the
host's. The survey records what it does and never asks what becomes of its files; the build moves
what it did into `./stack` and leaves the files alone. Removing them is the host's: jira-sdlc does
it when it delivers a `stack/build` whose `./stack` is under contract 4.

Options, from the environment or as the skill's arguments (`/stack:build STACK_TRIAL=no`); none
is needed:

| Option | Skills | Means | Unset |
| -- | -- | -- | -- |
| `STACK_BASE` | all three | the branch to read and to cut the skill's branch from | the branch the main checkout is on |
| `STACK_WORKTREES_DIR` | all three, and `./stack clone` | the worktrees folder | `<main checkout>-worktrees` |
| `STACK_MEMBERS` | survey | a host's list of member repos: a suggestion only, the survey decides | none |
| `STACK_CONFS` | build | other projects' `stack.d/resources.conf`, colon-separated | `find ~ -maxdepth 5 -path '*/stack.d/resources.conf'` |
| `STACK_PREFIX` | build | the `NAME_PREFIX` to propose | the repo's name, lower case |
| `STACK_TRIAL` | build | `yes` or `no`: run the trial without asking | asked |

## What `./stack` does (stack contract 4)

```bash
./stack start                                   # the main checkout's app
./stack start --instance auto --kind issue      # in another checkout: the lowest free N of ISSUE_RANGE (16-31), recorded
./stack status --instance auto                  # its first line names N
./stack teardown --instance auto                # removes what N made (logs stay) and frees N
./stack clone <name> / discard <name> / update  # the main checkout's: a playground made and removed, a pull applied
```

`./stack` hands out its own instance numbers: N's home, `~/.local/state/<NAME_PREFIX>/i<N>`,
holds an `owner` file naming the checkout, created exclusively, so two checkouts never share an
N and no registry is needed. The default ranges are small (trials 2-3, jobs 4-7, playgrounds 8-15, issues 16-31), and
each instance gets the project's long-running services' count of ports, rounded up to a power of two: a block of
32 × that per project. The members are `stack.d/stack.conf`'s `MEMBERS`; a workspace whose instances are a member's has no `resources.conf`
of its own (its callers read the one member's). The whole
contract: [`skills/_shared/contract.md`](skills/_shared/contract.md).

## Inside

| Path | What |
| -- | -- |
| `skills/survey/`, `skills/build/`, `skills/release/` | the three skills |
| `skills/_shared/contract.md` | the stack contract, version 4 |
| `skills/_shared/survey-method.md`, `stack-doc-template.md` | how the survey reads a repo, and its document |
| `skills/_shared/writing-guide.md`, `readme-spec.md`, `host.md`, `patterns/` | how the build writes a stack, per run pattern |
| `skills/_shared/examples/vite-spa/` | a complete small stack: copy its `stack.d/lib.sh` and `main.sh` |
| `skills/_shared/release/` | the release workflows' templates (JSW-141, here since JSW-143): `cut-release.yml`, `release.yml`, `release-all.yml` and `release.sh`, the logic they call; `/stack:release` copies them unchanged |
| `skills/_shared/scripts/` | `stack-worktree.sh` (the skills' branch and worktree), `stack-build.sh` (the build's routine steps in it: the example's `lib.sh` and `main.sh` copied, a member put on `stack/build`), `stack-survey.sh` (the survey's: a contract-3 repo moved to 4, each member given its own `stack.conf` on `stack/survey`), `stack-release.sh` (the release's: the templates copied, a member given its pair on `stack/release`), `stack-resources.sh` (propose and check the host resources), `stack-trial.sh` (the trial), `_stack.sh` (their helpers) |

The checks, from a checkout of the marketplace repo: `bash scripts/check-stack.sh` (the example's
numbering, clone and discard, the scripts (propose's layout and block), and the example's whole
trial, with Node faked; `stack-release.sh`'s branch checks and the short document; `check-stack-processes.sh`: that a
stop reaches a stack's own processes only) and `bash scripts/check-release.sh`
(the release logic on scratch repos, the branches read from the document under any names, release-all with a fake
`gh`, and the repo's own copies of the templates).
