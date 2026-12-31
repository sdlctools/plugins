---
slug: /submodules/repos-sh
sidebar_position: 5
sidebar_label: repos.sh reference
---

# `repos.sh` reference

`plugins/jira-sdlc/skills/_shared/scripts/posix/repos.sh`: Linux and macOS only (its Windows twin, `win/repos.ps1`,
was retired with the story machine in JSW-93; statuscheck on Windows says so). It's the only script the skills call
for repo work. Run it from anywhere inside the
project: it resolves the project root itself, including from inside a member. It takes no credentials of its own: its
`gh` calls go through `gh.sh`, which runs each one with the project's `GITHUB_PAT_TOKEN` and logs nothing in (JST-331).

```text
bash repos.sh <verb> [--branch <b>] [--state all|open] [--base <b>] [--check]
                     [--add <paths>] [--title <t>] [--body-file <f>] [--against <branch>…]
bash repos.sh cut <KEY> --role <role> [--add <paths>] [--base <b>]
bash repos.sh next|story|advance <KEY> --role <role>
bash repos.sh refresh [<KEY>] --role <role> [--at R1|R2|R3|R4|R5|R6]
bash repos.sh record review approved|changes-requested [<KEY>] --role <role>
bash repos.sh land <KEY> --role <role> | land --check --commit <sha> [--base <b>]
bash repos.sh lease take|clear|show [--holder <h>]
bash repos.sh playground <name> [--base <b>]          # from the main checkout
bash repos.sh diff [--fetch] [--base <b>]
bash repos.sh to-issue <KEY> <slug> [--push]          # in a playground's worktree
```

`--branch` defaults to the root's current branch. `--base` is the root PR's expected base, defaulting to the
workspace's base, its `stack.d/stack.conf`'s `BASE_BRANCH`. A member's base is its own: its own
`<member>/stack.d/stack.conf`'s (JSW-148, JSW-151; no fallback, and `.gitmodules`' `branch` isn't read) — except
for a story's feature (JSW-72): when `--base` names an issue branch (`feature/<KEY>-…`, a story's), or there is no
`--base` and the root's `branch.<branch>.parentbranch` names one (a feature's worktree, as `cut` leaves it), that
branch is the base of **every** repo in the set, since a story's branch has the same name in the workspace and each
member it touches. So a feature's member PRs target the story's branch, and `sync` and `open-prs` need nothing else
to work on it (`next`, `advance` and `land` read the base from the story machine: a feature's from its Jira parent).

## Verbs

| Verb | Prints | Exit |
| -- | -- | -- |
| `strategy` | `strategy=single\|submodules`, `root=`, `members=`, `pinned=` (key=value) | 0; 2 + `error=` if `MEMBERS` (`stack.d/stack.conf`) is invalid or can't be read |
| `list` | TSV `repo role initialized slug base branch dirty ahead`, root first. Local only, no network | 0; 2 + `error=` |
| `prs` | TSV `repo slug pr state base url`: one row per PR, `none` for a repo without one, `error` for one that couldn't be read. `--state open` keeps only OPEN | 0; 4 if any row is `error` |
| `conflicts [--against <branch>…]` | TSV `repo against result files sensitive recipe`: per repo, the branch's dry-run merge with its base, then with each `--against` branch ([below](#conflicts)). Only git runs, no GitHub API | 0; 4 if any row is `error` |
| `resolutions` | TSV `repo commit by files`: the conflict-resolving merges on `origin/<branch>` that its base lacks, newest first ([below](#resolutions)) | 0; 4 if any row is `error` |
| `since --repo <repo> --commit <sha>` | `verdict=`, `reason=`, then TSV `commit kind`: does an approval at `<sha>` still cover `origin/<branch>` in `<repo>` ([below](#since)) | 0; 4 with `verdict=error` |
| `land <KEY> --role <r>` | the lander ([below](#the-lander)): `result=` (`landed`, `nothing`, `refused`, `unknown`), `key=`, `branch=`, `commit=`, `members=`, `pr=`, `record=` (landed), `reason=` ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-land.txt)) | 0 landed or nothing; 1 refused; 4 unknown |
| `land --check --commit <sha> [--base <b>]` | is `<sha>` a lander commit, by the rule: `commit=`, `record=` (its `jsw/land` status: `landed`, `invalid`, `none`), `covers=` (what a review must cover; `base` when nothing of the root's own), TSV `repo gitlink pr result`, then `check=` | 0 a lander commit; 1 not; 4 unknown |
| `provision` | `provisioned=` (members now on the issue branch), `pinned=`. Checks out every member first, so it is what makes a fresh worktree's empty member folders usable, even with nothing in scope | 0; 1 + `error=` |
| `provision --add <paths>` | Same, after creating and pushing the issue branch in each listed member, from `origin/<base>` (space- or comma-separated; every path must be a member) | 0; 1 + `error=` |
| `sync` | `synced=`; or `conflict=`, `files=` with the merge left for the user | 0; 1 on conflict |
| `push` | `pushed=` (members first, `.` = the root, last) | 0; 1 + `error=` |
| `open-prs` | TSV `repo slug pr action url`, `action` = `created` or `exists` | 0; 1 + `error=` |
| `remove-check` | TSV `repo result detail` (`ok`, `dirty`, `unpushed`, `unknown`), then `safe=yes\|no` | 0 safe; 1 not |
| `cut <KEY> --role <r> [--add <paths>]` | `cut=`, `branch=`, `base=`, `worktree=`, `members=` — a ready feature's branch and worktree, a story's branch, or the story's worktree once every feature merged ([below](#the-story-machine-next-story-advance-cut)) | 0; 1 + `error=` when refused |
| `next <KEY> --role <r>` | the story machine (JSW-86): one issue's state and next action as key=value fields, then TSV `repo slug pr state base head review ci` ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-next.txt)) | 0; 3 blocked; 5 stopped; 4 unknown; 1 + `error=` |
| `story <STORY> --role <r>` | a story, its waits (`waiting=`), open findings (`finding=`), then TSV `key kind state action who code by reason` ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-story.txt)) | 0; 4 unknown; 1 + `error=` |
| `advance <KEY> --role <r>` | `did=` per action taken under the story's lock (`refs/jsw/lock/<STORY>` on origin), `remains=` per action left, `state=` | 0; 4 unknown (nothing written); 1 + `error=` (locked, or refused) |
| `refresh [<KEY>] --role <r> [--at R1…R6]` | merges the branch's parent into it (JSW-89, the spec's §7, §8): a feature's story branch, else development; members first, each from the commit its parent's workspace records for it; in plumbing, each push leased on the tip it read; a branch with nothing of its own moved, never merged; the verdict re-posted on the new head (`… · kept over a clean refresh of <sha12>`, an approval or changes requested). `result=` (refreshed, current, conflict, refresh-feature, waits, skipped, held), `refreshed=<repo> <old12> <new12>`, `kept=<repo>#<pr> <sha12> <state>`, `feature=` (a story's refresh feature, created once: the machine records it in `refs/jsw/created/<STORY>` and the next search reconciles it), `files=` and `sensitive=` (a conflict: nothing pushed anywhere), `reason=`. `advance` runs it at R1, R2, R4, `land` at R5, the executor's step 2 at R3 | 0; 1 + `error=` (`held`: a run's lease, or refused); 4 unknown |
| `lease take\|clear\|show [--holder <h>]` | a run's lease on the worktree it works in (`jsw-lease` in the worktree's git dir); `advance` never acts in a leased one | 0; 1 + `error=` when another run holds it |
| `record review approved\|changes-requested [<KEY>] --role <r>` | the reviewer's verdict as the `jsw/review` commit status on every open PR head of the set, each the HEAD checked out in this worktree (JSW-87, [the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/record-review.txt)): `recorded=<repo>#<pr> <sha12> <state> <createdAt>` per status, then `record=<description>` once every head has it. Every head is tried; a post GitHub refused or didn't answer is read back first, and one that isn't there is `missing=<repo>#<pr> <sha12> <why>`, one that can't be read back `unknown=…` (JSW-179): the same command again is safe, and the way on (once another run's verdict came after this run's on a head of the set, it is refused before any post: the newest status wins, and it would take that verdict back); the run named from `JSW_RUN` (the web app's) or `CLAUDE_CODE_SESSION_ID`. The lock's release keeps what it posted (`refs/jsw/posted/<STORY>`), so a read that doesn't show it yet is `unknown`. The verdict is this status, never a comment's text: the reviewer's report is narrative | 0; 4 unknown (a read wasn't complete, nothing posted; or a head isn't known to have it: no answer from GitHub); 1 + `error=` (refused, or GitHub refused a post) |
| `playground <name> [--base <b>]` | a worktree with no issue ([below](#playgrounds-playground-diff-to-issue)): `playground=`, `branch=`, `base=`, `worktree=`, `members=`, `instance=`, `bootstrap=` (`ok`, `failed`, `absent`, `skipped`), `urls=`, and `reason=` when it isn't ready ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-playground.txt)) | 0; 3 made, not ready; 1 + `error=` (refused, nothing made) |
| `diff [--fetch] [--base <b>]` | what this worktree changed, one key=value block per repo: `repo=`, `branch=`, `base=`, `changed=`, `ahead=`, `behind=`, then `commit=`, `file=` and `uncommitted=` lines ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-diff.txt)). Read-only | 0; 4 when a repo's block is `error=` |
| `to-issue <KEY> <slug> [--push]` | the playground's branches renamed in place to `feature/<KEY>-<slug>`, members first; `--push` pushes them, members first: `from=`, `branch=`, `base=`, `renamed=`, `pushed=` ([the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-to-issue.txt)) | 0; 1 + `error=` (refused: nothing renamed; or a failed push); 4 an origin unread |
| `merge`, `relink`, `dismiss`, `fixes`, `release-hold`, `record qa override` | the user's decisions, each run through `user.sh` (JSW-91: `merge <KEY>`, `land <STORY>`, `relink`, `dismiss`, `confirm-fixes`, `override`, `release-hold`; [the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/user-commands.txt)): `repos.sh merge` merges the set's PRs in the machine's order, then runs the lander, the landing PR last; no answer from GitHub is exit 4, never a refusal, and running it again merges nothing twice (JSW-179) | as the contract |
| `record qa`, `record finding` | a story's QA round as the `jsw/qa` status, and a finding as a comment on the story (JSW-90, [record-qa](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/record-qa.txt), [story-findings](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/story-findings.txt)) | as the contract |

Usage errors print to stderr only, and exit 2.

### The machine's states

`next` answers every kind of issue, a single issue, a story's feature or a story, with one state and its next action
(`state=`, `action=`, `who=`, `code=`, `from=`): `ready`, `in-progress`, `in-review`, `approved`, `merging`,
`landing`, `merged`, `conflict`, `stopped`, `unknown`, and `blocked` for a feature; a story reads its own states
(`planned`, `collecting`, `refresh`, `qa`, `failed`) until its QA gate is passed. Precedence: `unknown` > `stopped` >
`blocked` > `conflict` > the lifecycle. The states and their rules are
[`stories-spec.md`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/stories-spec.md) §6 (one branch) and §9 (a story), generated from the
machine's rules (`machine/rules/*.json`); the output is [the contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/repos-next.txt).

`conflict` comes from the same dry run as `conflicts`, each repo's branch against its base: a real conflict (not
`gitlink`, which the lander fixes) pauses the issue, `from=` naming the state it came from, `reason=` each repo and its
files (`conflicts with origin/development in app: core/landing.py`). Its sensitive files always go to a human,
whatever a grant says. A read that couldn't complete (a failed fetch, a member not checked out, a partial GitHub or
Jira answer) is `unknown` (exit 4), never "no conflict" and never "no PR": read again. The machine needs git 2.38 or
later.

### `conflicts`

Each row is one dry-run merge, `git merge-tree --write-tree` of `origin/<branch>` with `origin/<base>` (or with
`origin/<against>`), after one `ls-remote` and one fetch per repo. Nothing in a worktree or an index moves, and the
branch is read off origin, so unpushed work doesn't count. Needs git 2.38 or later.

| `result` | Means |
| -- | -- |
| `clean` | Merges clean. Against the base, the branch also contains it already |
| `behind` | Against the base only: merges clean, but the branch lacks it |
| `conflict` | Real conflicts; `files` names them |
| `gitlink` | The only conflicted paths are member pointers, and in each one side's commit contains the other's: git fast-forwards the submodule, but GitHub, which doesn't look inside submodules, calls it a conflict |
| `error` | It couldn't be read; `files` is the reason: git too old, a fetch failure, a branch missing from the root's origin, a member not checked out. Never `clean` |

Two more columns mark the conflicted files (`-` when none), the plugin's reading so a caller keeps no list of its own:

| Column | Means |
| -- | -- |
| `sensitive` | The files a human resolves, grant or not: `.jst/`, `stack`, `stack.d/`, `.github/workflows/` and migrations |
| `recipe` | `<recipe>:<path>` for the files a mechanical recipe resolves, never also sensitive: `gitlink` (a member pointer one side's commit contains) and `migration-number` (a numbered migration this branch added shares its number with one the other side added in the same folder since the merge base, at the same path or under another name: renumber this branch's onto the other's leaf). Two names merge clean in git, so the row lists both files and reads `conflict` though git saw none |

A member whose origin has no `--branch` takes no part, and gets no rows; likewise a member whose origin lacks an
`--against` branch (that other issue doesn't touch it). `--against` may be repeated, or list several branches, space-
or comma-separated. The web app runs it for every live issue worktree of a project, each against the others.

### `resolutions`

Each row is a merge on `origin/<branch>` that its base lacks and whose parents, merged again, conflict: a merge that
resolved a conflict. `by` is `agent` when its message carries a `Conflict-Resolved:` trailer (the executor's resolve
mode), else `hand`; `files` is what it resolved; newest first. The reviewer's resolution review keys on it: a merge
the PR's last approval didn't contain is code no review saw. `git show --remerge-diff <commit>` shows the resolution.
A repo that can't be read is an `error` row (`by` = `error`, its reason in `files`) and exit 4.

### `since`

The reviewer's step 3a: its latest verdict on a PR is an approval, of the commit `--commit`, and the PR's head may have
moved since. Each commit on `origin/<branch>` since `<sha>` that the base lacks, oldest first, has a `kind`:
`resolution` (a merge whose parents, merged again, conflict: a `resolutions` row), `base-merge` (only base commits
merged in, and its tree is git's clean merge), `merge` (another branch, an octopus, or a clean merge carrying edits of
its own) or `commit`. `verdict=approved` when nothing or only base merges came since; `resolution-review` when the
rest are resolutions (the resolution review reads only those); `full` on any `merge` or `commit`, and when the branch
doesn't contain `<sha>` at all (a rebase, a force push). `--repo` is `.` for the root.

### The lander

`repos.sh land <KEY> --role <r>` (JSW-88, stories-spec.md §13) acts only when `next` reads `landing`: every member PR of
the set merged, their pointers not on the root's base nor on its branch yet. In plumbing (a scratch index, no worktree,
no checkout), it writes one commit on the root's issue branch moving each pointer to its PR's merge commit, pushes it
with a lease on the tip it read, posts `jsw/land` on it, and opens the landing PR (the root's own PR when it has one:
it merges last). Two landings that move the same member pointer conflict on GitHub, though `git merge` fast-forwards
the pointer: when the root's branch is behind its base that way, the commit merges the base in and keeps, for each
pointer, the commit that contains both sides; a landing PR the other landing overtook is re-landed the same way. When
the root's PR merged before its members, it refuses (`next` reads `stopped half-merged`): nothing reaches the base without a landing PR and its checks. A refused push reads everything again
and lands again (three rounds). One landing at a time per project (`refs/jsw/lock/landing`). `advance` runs it too, so
a crash between the member merges and the pointers is finished by the next `advance`.

`land --check --commit <sha>` is its rule: the commit's subject is `<KEY>: land …`; with one parent it changes nothing
but member pointers, with two (the branch, then its base) nothing that differs from their merge but member pointers;
each pointer it moves goes forward, to the merge commit of a PR of `<KEY>` merged into that member's base for the set
(the story's branch for a feature; with `--base` the workspace's production, a hotfix's landing, JSW-149, the
member's own production; else the member's own base) and still on it (or, merging the base in, to the base's
own pointer); a second parent must be on the base, merging the two may conflict on member pointers only, and no
pointer may stay behind the second parent's (a merge keeping an old pointer would roll another landing back). These
are checked against the commit's own parents, which is what the lander had when it wrote it. That is why a lander commit needs no review, and why a landing PR whose head is one is
covered by the review of the commit under it (`covers=`). A hand-made pointer commit (`./stack land`'s) is refused.
Each pointer's PR is the one the commit's body names (`(<member>#<n>, merged)`, the lander's line), read by number:
GitHub answers that consistently the moment the PR merges, while its commit-to-PR index (`commits/<sha>/pulls`) fills a
minute or more later, and the landing queue checks seconds after the merge (JSW-102). A commit naming no PR falls back
on that index, whose empty answer is `check=unknown` (exit 4: read again), never `not-lander`: only a complete read
says no.

### The story machine: `next`, `story`, `advance`, `cut`

A story (JSW-72) is a Jira `Story` whose features are its `Subtask`s, ordered by `Blocks` links ("B depends on A": A
blocks B). The design is [`stories-spec.md`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/stories-spec.md), what each skill does with
a story its §19; these verbs are its machinery, and need `--role` because they read Jira (through `jira.sh`, which
has no default credential).

The machine is the one place readiness and every state are computed: `next` for one issue, `story` for a story and its
features in dependency order (ties by issue number), with what it waits for (`waiting=`) and its open findings. A
feature is `blocked` by the unmerged features it depends on (a cycle says so), whether or not its branch exists.

`advance` does what is due for the script, under the story's lock: cuts the story's branch, each ready feature, and
the story's worktree for QA; refreshes (R1, R2, R4); runs the lander; reconciles the Jira statuses (never Done).

`cut` does one cut by `next`'s answer, from the main checkout or any worktree, never moving the checkout it runs in: a
ready (or in-progress) feature gets its branch from the latest `origin/<story branch>` (pushed), its `parentbranch`,
its worktree `<WORKTREES_DIR>/worktree-<KEY>` and `provision --add` with the members the story's branch is on; a story
with no branch gets one from `origin/<--base or the workspace's base>`, and with `--add` in those members too, pushed to
each one's origin from its own base without a checkout; a story past its features (`qa`, or its own branch's
lifecycle) gets its worktree. It refuses while `next` reads the feature blocked, stopped, unknown or merged, a story
still collecting, and `--add` anywhere but a new story's branch.

`provision --add` on a feature grows the story into a member that lacks its branch: it pushes the story's branch there
from the member's own base first, then cuts the feature's from it.

### Playgrounds: `playground`, `diff`, `to-issue`

A playground (JSW-119's story) is live work with no issue yet: a running instance changed with an agent while you watch
it, then, once it's right, made into one issue whose PRs carry the work. The three verbs are its plumbing, the same for
every project, so the web app and a project's own `./stack` call one script.

- **`playground <name>`**, from the main checkout: `<WORKTREES_DIR>/worktree-playground-<name>` on `playground/<name>`,
  cut from `origin/<base>` (`--base`, default the workspace's base), and in every member `playground/<name>` from
  `origin/<its own base>`; each repo's `branch.<b>.parentbranch` is its base, and no branch tracks anything. With a
  `./stack` under the stack contract 4, `./stack clone` makes all that and records its instance (the lowest free N of
  `PLAYGROUND_RANGE`), then `./stack start --instance N` starts it (no hook for a stack project): its output goes to
  stderr, its `{"instance": N, "urls": …}` line comes back as `urls=`. A project with no stack runs its
  `.jst/bootstrap.sh` with the `JST_*` variables (`JST_ISSUE_KEY` empty) instead. Nothing
  is pushed, no PR is opened, Jira isn't touched. A name is lowercase letters, digits and single hyphens (50 at most).
  It refuses, making nothing, when the name is invalid, the branch exists in any repo (locally or on its origin), the
  worktree's folder exists, or it isn't run from the main checkout. A playground whose clone failed after making the
  worktree, or whose start (or bootstrap) failed, is made all the same, exit 3, `reason=` saying why.
- **`diff [--fetch]`**, in a playground's worktree (or any): per repo, its commits ahead of `origin/<base>`, the files
  they change since the merge base, and its uncommitted paths (the root's member pointers and untracked `.jst/` files,
  `ensure_local_env`'s copies, aren't work). `--fetch` fetches each base first. A repo it can't read is `error=` and
  exit 4, never "no changes".
- **`to-issue <KEY> <slug> [--push]`**: renames `playground/<name>` to `feature/<KEY>-<slug>` in every repo
  (`git branch -m`, which keeps its `parentbranch`), refusing unless the root and every member are on the same
  `playground/*` branch, each is clean, and the target exists nowhere, locally or on any origin. `--push` pushes each
  with `-u`, members first, the root last (`push.recurseSubmodules=check` refuses a root that names an unpushed member
  commit). It never merges or rebases, and the instance's claim stays (it is the checkout's path), so the ports stay
  as they were. Then the worktree is an ordinary issue worktree: `provision`, `push`, `open-prs` take it.

**Converting a playground** is the assigner's playground mode (JSW-121): `/jira-sdlc:jira-task-assigner` run in the
playground's worktree reads `diff`, creates one Jira issue describing what the diff does, runs `to-issue --push`, opens
the PRs with `open-prs`, posts the PR-target comment and the Assignment report, moves the issue to In Review, and ends
on `CONVERTED <KEY> <PR url> [<PR url> …]` (or `NOT CONVERTED: <reason>`; [the
contract](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/convert-markers.txt)).
The ordinary reviewer then reviews it from that worktree, and the landing lands it.

**Removing a playground loses its members' commits.** A member's git directory in a linked worktree lives inside that
worktree's own (`<main>/.git/worktrees/worktree-playground-<name>/modules/<member>`), so `git worktree remove --force`
deletes it, and with it every commit on the member's `playground/<name>`: nothing was pushed, and no other clone has
them (`check-repos.sh` proves it). The root's branch stays in the main checkout (`git branch -D playground/<name>`
deletes it). So a Discard (`.jst/teardown.sh`, then the worktree's removal) is final for the members' work, and says so.

## Which repos a verb touches

- **single** (`MEMBERS=none` in `stack.d/stack.conf`): the root only. `provision` and `sync` do nothing; `push` always pushes; `open-prs`
  opens the root's PR into `--base`, with no PR-set section; `land` has nothing to land (`result=nothing`).
- **submodules:** the root plus every member, in `MEMBERS` order (`stack.d/stack.conf`). `provision` puts a member on the issue branch
  when that branch exists on its origin. The member **takes part**, for `next` and `open-prs` alike, only once it has
  commits ahead of its base or a PR on the branch; an empty issue branch doesn't count. `open-prs` opens a root PR
  when the root has commits of its own (it merges last, after the lander), and always when no member takes part (a
  workspace-only issue, whose PR goes into `--base` like a single repo's).
- **A hotfix** (a `hotfix/` branch, JSW-149), either layout: every repo's base is its production branch, the root's
  and each member's own (its `stack.d/stack.conf`): `provision --add` cuts from it, `open-prs` targets it (and refuses a
  root `--base` that isn't the root's production), `prs` and `sync` read it, and `next` reads each row against it.

## What the web app reads

The jira-sdlc web app runs `next`, `story`, `advance`, `cut`, `conflicts`, `sync`, `push`, `remove-check` and `merge`
(its landing queue), and `playground` and `diff` (its playgrounds, JSW-122), and parses what they print (`resolutions`
and `since` are the reviewer's); `to-issue` has its contract ahead of the app's Convert to issue (JSW-123), which will
read it. Each verb's output, its
error and exit-code forms included, is a contract file in
[`skills/_shared/contracts/`](https://github.com/sdlctools/plugins/blob/main/plugins/jira-sdlc/skills/_shared/contracts/README.md) (`repos-next.txt`, `repos-story.txt`,
`repos-conflicts.txt`, `repos-sync.txt`, `repos-remove-check.txt`, `repos-resolutions.txt`, `repos-merge.txt`,
`repos-land.txt`, `repos-playground.txt`, `repos-diff.txt`, `repos-to-issue.txt`): `check-repos.sh` and `check-machine.sh` compare the real output with it, and the web app's tests
parse it. A change to an output is a change to both members, made in one issue, with its contract file.

## Contributing

- **Tests:** `bash scripts/check-repos.sh` (which also checks the contract files above), `scripts/check-machine.sh`
  for the story machine (`next`, `story`, `advance`, `refresh`, `record`, the lander, on real git with stateful fakes
  of GitHub and Jira), plus `scripts/check-ensure-local-env.sh` for the credentials rule. They build throwaway repos
  with local bare remotes, behind GitHub-shaped URLs (`url.*.insteadOf`), and a fake `gh`; the verbs that read Jira
  also get a fake Jira (a fake `curl` under `jira.sh`).

  Run them after any change to `repos.sh`, the strategies, `machine/`, `_jst_root` or statuscheck.

- **A new layout is a new strategy:** `strategies/<name>.sh`, defining `s_<verb>` for every verb, usually
  by delegating to the shared `v_<verb>` functions. Only the strategy selection in `repos.sh` changes; the skills
  don't.
