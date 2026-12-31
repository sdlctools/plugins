# Stories end to end: the normative design

The target design of jira-sdlc's story machine, and the reference every step of its build (§17) implements. It was
accepted with the user on 2026-12-02 (decisions D1–D16 and Q1–Q6, in the user's words in §16) after an audit of the
first story support (JSW-72, JSW-73), a design review and a spike that measured what Jira, GitHub and Claude Code
really allow.

**The one document.** The first story support's commands (`repos.sh plan`, `gate` and the reviewer's verdict line)
were deleted in §17's step 6 (JSW-93), and the skills' guide to stories, `stories.md`, was folded in here as §19.
Where the code and this text differ, a step of the build changes the code toward this text, never the other way
round. The jira-sdlc web app's `docs/architecture.md` points here and repeats nothing.

**Its contracts.** Every output the new machine prints, and every record it posts, has a contract file in
[contracts/](contracts/README.md), marked `planned` until the step that builds it makes it live (the README says what
that means and how a planned contract is checked):

| Contract | What | Built in |
| -- | -- | -- |
| [repos-next](contracts/repos-next.txt) | `repos.sh next <KEY>`: one issue's state and next action (§6, §12) | step 2 (JSW-86): live |
| [repos-story](contracts/repos-story.txt) | `repos.sh story <KEY>`: a story's state, its features, its waits and findings (§9) | step 2 (JSW-86): live |
| [record-review](contracts/record-review.txt) | the `jsw/review` commit status (§10) | step 3a (JSW-87): live |
| [record-land](contracts/record-land.txt) | the `jsw/land` commit status (§10, §13) | step 3b (JSW-88): live |
| [repos-land](contracts/repos-land.txt) | `repos.sh land <KEY>`, the lander, and `land --check`, its rule (§13, invariants 2 and 4) | step 3b (JSW-88): live |
| [record-qa](contracts/record-qa.txt) | the `jsw/qa` commit status, the QA override included (§10) | step 3d (JSW-90): live |
| [story-findings](contracts/story-findings.txt) | a story's findings: `Finding:`, `Finding dismissed:` and `Findings taken:` comment lines (§9) | step 3d (JSW-90): live |
| [user-commands](contracts/user-commands.txt) | `user.sh`'s verbs and what they print (§11) | step 4 (JSW-91): live |

______________________________________________________________________

## 1. The strategy in one page

A **story** is one piece of work too big for one issue: a Jira Story whose **features** are its sub-tasks, ordered by
"depends on" links. Its features are built on a **story branch**, tested together there, and the story lands into
`development` **once**.

Story support was built in two halves (JSW-72 in the plugin, JSW-73 in the app) and ran end to end once (JSW-74).
The audit found the **parts** good and the **whole** not one machine: the next step is decided in three places
(scripts, skill prose read by the model, the app), they disagree, and the cases a real project hits were never
designed end to end. An independent review then tested the design against the code and against failure.

The strategy:

1. **One machine, in the plugin's scripts**, for **every** issue: it reads Jira and git, computes each branch's and
   each story's state **and the next actions**, and runs the deterministic ones itself.
2. **Two layers**: layer 1 is the lifecycle of one branch (any issue); layer 2 is the story (children, order, QA).
   Layouts (one repo, submodules) sit underneath as strategies.
3. **The model only judges**: writing code, reviewing, resolving a real conflict, QA, writing text.
4. **People keep the decisions that are theirs**: merging, landing a story, taking a feature out of a story, creating a fixes
   feature, Done. Enforced by the app's gates, and without the app by a prompt the model can't skip; where only the
   app can enforce a gate, the spec says so.
5. **Skills work without the app.** The app is one more caller: it schedules, applies grants, shows the UI, and keeps
   no rule of its own.

```mermaid
flowchart LR
  subgraph today [Today: the next step decided in three places]
    direction TB
    T1[repos.sh plan / gate<br/>states as free-text reasons]
    T2[skill prose<br/>the model decides]
    T3[web app<br/>its own copies of the rules]
    T1 -. disagree .- T2
    T2 -. disagree .- T3
    T1 -. disagree .- T3
  end
  subgraph target [Target: one machine, many callers]
    direction TB
    M[repos.sh next / story / advance<br/>states + next actions as fields<br/>every issue, every layout]
    S[skills, headless] --> M
    A[web app] --> M
    U[the user, by hand] --> M
  end
  today ==> target
```

______________________________________________________________________

## 2. What the audit found

| Area | Found | Example |
| -- | -- | -- |
| **Bugs** | the executor's "don't start a blocked feature" guard can never fire | `plan` computes `blocked` only for a feature with no branch; a cut feature always has one |
|  | a merged feature whose branch was deleted reads `ready` again | `plan` reads features only through their branch on origin |
|  | the story's worktree starts on a stale local story branch | QA would test code without the features; the story's landing push is rejected |
|  | a story stops at `qa`: nothing starts the story's reviewer | the web app's `core/stories.py` |
|  | `plan` and `gate` contradict each other in two cases | root merged with a member open; commits with no PR |
|  | a merged issue stays paused after a failed resolution (item 150) | nothing treats "merged" as ending a pause |
| **Never designed** | `development` moving under an open story, a dropped or reopened feature, the story's Jira status, finishing a half-done cut |  |
| **The model reads prose** | the root merge, the advance-after-merge loop, routing on the story's state, story creation, collecting QA plans, Jira status moves |  |
| **Decided twice** | what a story is, who approved, a feature's base (three ways), cycle checks, starting ready features |  |
| **Never exercised** | parallel features, any conflict inside a story, two landings racing, story QA, the app landing a story, a headless story |  |
| **Ancestry** | the old design of one parent with steps as sub-tasks: the base kept in machine-local git config and a model-written comment, "the reviewer lands", single-issue branches cut by hand |  |

The design review confirmed every claim above against the code.

______________________________________________________________________

## 3. Principles

1. **Jira and git are the system of record.** Structure is Jira (the Story, its sub-tasks, Blocks links, statuses,
   resolutions, findings). Progress and approvals are git and GitHub (branches, PRs, merges, commits, **commit
   statuses**). Nothing keeps a lifecycle of its own; every state is derived, every time.
2. **One machine in the plugin**, for every issue. States and next actions are printed as fields (`state=`,
   `action=`, `who=`, `code=`), never as prose a caller interprets.
3. **Collect, decide, act.** A few fixed reads collect the facts; a pure *decide* function turns facts into states and
   actions; *act* performs the deterministic ones. Decide is tested with fixtures, case by case.
4. **Deterministic steps are scripts; the model judges.**
5. **Every command is idempotent, resumable and locked.** A re-run after a crash finishes the step or names what
   remains; a refused command changes nothing; two callers never write the same story at once.
6. **Gates are mechanical where they can be, and honest where they can't** (§11).
7. **Headless parity.** Everything the app does for a story, a skill can do with the scripts alone.
8. **Layout-blind.** The machine speaks of "the set of repos"; single repo and submodules differ only in the
   strategy commands underneath.
9. **Reads are complete or `unknown`.** A partial answer is never read as "none": each read is complete by its own
   sign (Jira's `isLast`, a comment list's `total`, GraphQL with no `errors` and no `hasNextPage`), else `unknown`; a
   gate never acts on a read that doesn't yet show the machine's own last write (GitHub returned stale data in the
   probe).

______________________________________________________________________

## 4. The picture: a story's branches

Three features: F1 first, then F2 and F3 in parallel (both depend on F1). `development` moves while the story is open.

```mermaid
%%{init: {'gitGraph': {'mainBranchName': 'development'}}}%%
gitGraph
  commit id: "dev"
  branch story
  checkout story
  commit id: "story cut"
  branch F1
  checkout F1
  commit id: "F1 work"
  checkout story
  merge F1 id: "F1 lands"
  checkout development
  commit id: "dev moves"
  checkout story
  merge development id: "R1 refresh"
  branch F2
  checkout F2
  commit id: "F2 work"
  checkout story
  branch F3
  checkout F3
  commit id: "F3 work"
  checkout story
  merge F2 id: "F2 lands"
  checkout F3
  merge story id: "R2 F3 refreshed"
  checkout story
  merge F3 id: "F3 lands"
  checkout development
  commit id: "dev moves again"
  checkout story
  merge development id: "R4 before QA"
  checkout development
  merge story id: "story lands once"
```

- A feature's branch is cut **from the current story branch, only when it is ready**.
- After F2 lands, F3 is **refreshed** with the story branch before its review and merge: that is where a conflict
  between parallel features really appears, and is handled.
- `development` enters the story only by a **refresh**, at fixed points (§7). A clean refresh is a merge commit the
  script pushes; a refresh that conflicts becomes its own small feature (§8).
- The story's QA tests all features together on current code, then the story lands into `development` once. QA
  writes no commit: its result is a commit status on the story's head (§10).

With member repos (this workspace), the same picture exists in the workspace and in every member the story touches;
the workspace's member pointers follow each landing (§13).

______________________________________________________________________

## 5. The architecture: collect, decide, act over two layers

```mermaid
flowchart TB
  subgraph callers [Callers]
    direction LR
    SK[skills<br/>assigner, executor, reviewer, QA<br/>headless or interactive]
    APP[web app<br/>schedules, grants, UI, events]
    USR[the user<br/>by hand, user commands]
  end
  subgraph machine [The machine: repos.sh, POSIX]
    direction TB
    CMD[next KEY · story KEY · advance KEY<br/>refresh · record · merge · finding]
    COL[collect<br/>one Jira search + the story's comments<br/>one GraphQL query + one fetch per repo<br/>Actions runs for gated heads]
    DEC[decide: a pure function, bash + jq<br/>layer 2 the story over layer 1 a branch]
    ACT[act<br/>cut, refresh, land, open PRs,<br/>statuses, Jira moves]
    LOCK[(lock<br/>a ref on origin)]
    CMD --> COL --> DEC --> ACT
    ACT --- LOCK
  end
  subgraph strategies [Strategies: the layout]
    direction LR
    SG[single<br/>one repo, or a monorepo]
    SM[submodules<br/>a workspace and its members]
  end
  subgraph record [System of record]
    direction LR
    J[Jira<br/>structure, statuses, resolutions,<br/>findings, narrative]
    G[git + GitHub<br/>branches, PRs, merges,<br/>commit statuses, CI runs]
  end
  SK --> CMD
  APP --> CMD
  USR --> CMD
  COL --> J
  COL --> G
  ACT --> SG
  ACT --> SM
  SG --> G
  SM --> G
  ACT --> J
```

| Kind of issue | Uses | Its base | Refresh policy |
| -- | -- | -- | -- |
| **single issue** | layer 1 | `development` | at gates |
| **feature** | layer 1, with `blocked` / `ready` from layer 2 | its story's branch | eager |
| **story** | layer 2 up to its QA gate, then layer 1 for its own branch | `development` | at gates |

- **Layer 1** holds every branch rule once (refresh, conflict, records, merge, land) and never asks what kind of
  issue it serves. Its inputs: the branch, its base, its PRs, its records, a `blocked` flag and a refresh policy.
- **Layer 2** is the only place that knows children, order, findings and story QA.
- **Composition rule:** a story shows layer-2 states until its QA gate is passed, then exactly its own branch's
  layer-1 state.
- **Decide is a declaration** (JSW-103, idea 24): `machine/facts.jq` names the facts collect read (three-valued:
  true, false, or unknown when the read was incomplete), `machine/rules/layer1.json` and `layer2.json` are ordered
  rule lists over them (States, Rules, Actions; §6's and §9's tables are generated from them), `machine/eval.jq` is
  the generic evaluator (the first rule whose condition holds wins; a condition still unknown reads `unknown`) and
  `machine/answer.jq` composes the layers and shapes the answer. A new rule is a line in a list, not code. The app's
  machine (JSW-92) and a machine editor adopted for the platform are to read the same rules; today only the plugin does. The format
  and the facts' names: `contracts/machine-rules.txt`.
- **Why two layers:** one branched machine is easy to get wrong; two machines would carry the same rules twice
  (today's `plan` and `gate` are effectively two machines over the same branches and already disagree).
- **Single issues move onto layer 1 in this build** (Q2): the reviewer and the landing queue are one track for every
  issue, so moving only stories would fork both.

______________________________________________________________________

## 6. Layer 1: a branch's lifecycle

```mermaid
stateDiagram-v2
  [*] --> ready
  ready --> in_progress: cut (script)
  in_progress --> in_review: PRs opened (script)
  in_review --> approved: jsw/review success on these commits
  in_review --> in_progress: jsw/review failure (changes requested)
  in_progress --> in_review: a head moved since the failure (new commits, no record)
  approved --> in_review: new commits (not a verified clean refresh)
  approved --> merging: merge (user, or grant)
  merging --> landing: every member PR merged (with members)
  merging --> merged: PR merged (one repo)
  merging --> stopped: half merged and a head moved
  landing --> merged: pointers landed (script)
  merged --> [*]
  in_progress --> conflict: refresh found a conflict
  in_review --> conflict: refresh found a conflict
  approved --> conflict: refresh found a conflict
  conflict --> in_progress: resolved, from in_progress
  conflict --> in_review: resolved, from in_review
  conflict --> approved: resolved and resolution approved, from approved
```

The states and the rules are `machine/rules/layer1.json`'s (JSW-103: the machine is a declaration, §5): these two
tables are generated from it (`scripts/gen-machine-tables.sh`; never edit between the markers). Three lists, in
order: `stops` (each repo's PRs, the first repo with a stop), `l1` (the lifecycle) and `top` (the precedence over
both); a list's first rule whose condition holds wins, over the named facts `machine/facts.jq` computes
(three-valued: a fact whose read was incomplete is unknown, and a rule it decides reads `unknown`).

**Changes requested, then a fix** (JSW-93): `record review` posts its verdict on every head of the set at once, so a
head with no record of its own beside one that carries a failure has moved since the verdict (or its PR opened since).
A fix rarely touches every repo, so the set is due for review again as soon as one head moves (`changes-moved`:
`in-review`, `review`), whether or not a PR of the set merged; it stays the executor's (`changes`, `merged-changes`) only
while every open head still carries the verdict. The review then records on every head again.

<!-- machine-table: layer1 states -->

| State | Means | Next action, by whom | Exit |
| -- | -- | -- | -- |
| `ready` | nothing in its way, no branch yet | `cut` by script | 0 |
| `in-progress` | a branch, no PR; or changes requested, no head moved since; or CI red on an approval | `execute` by model | 0 |
| `in-review` | PRs open, no `jsw/review` success covering the current commits | `review` by model | 0 |
| `approved` | a `jsw/review` success covers the current commits (or a verified clean refresh of them) | `merge` by user (or a grant) | 0 |
| `merging` | some PRs of the set merged, the others approved: merge the rest, in order | `execute` by model, `merge` by user (or a grant) | 0 |
| `landing` | with members: member PRs merged, the workspace pointers not yet moved | `land` by script | 0 |
| `merged` | the PR merged **and** its merge commit reachable from the base's current tip; "ready for Done" notice |  | 0 |
| `conflict` | a refresh found a real conflict; remembers the state it came from (`from=`) | `resolve` by model (or the user) | 0 |
| `stopped` | a case no rule covers; `code=` says which | `decide` by user | 5 |
| `unknown` | Jira or GitHub couldn't answer completely: retry; never read as "none"; no writes | `retry` | 4 |

<!-- /machine-table -->

<!-- machine-table: layer1 rules -->

| List | Rule | When | Then |
| -- | -- | -- | -- |
| `stops` (each of repos) | 1. `several-open` | `repo.several_open` | → `stopped`, code `several-open` |
|  | 2. `off-base-open` | `repo.open_off_base` | → `stopped`, code `off-base` |
|  | 3. `reopened-after-merge` | `repo.reopened` | → `stopped`, code `reopened-after-merge` |
|  | 4. `merged-not-in-base` | `repo.merged_unreachable` | → `stopped`, code `merged-not-in-base` |
|  | 5. `off-base-merged` | `repo.merged_off_base` | → `stopped`, code `off-base` |
|  | 6. `closed-pr` | `repo.closed_only` | → `stopped`, code `closed-pr` |
|  | 7. `record-invalid` | `repo.record_invalid` | → `stopped`, code `record-invalid` |
| `l1` | 1. `ready` | `set.no_pr` and not `set.has_branch` | → `ready`, `cut` by script |
|  | 2. `no-pr` | `set.no_pr` | → `in-progress`, `execute` by model |
|  | 3. `half-merged-root` | `mem.any` and `mem.all_merged` and not `set.landed` and not `root.open` and `root.merged` | → `stopped`, `decide` by user, code `half-merged` |
|  | 4. `landing` | `mem.any` and `mem.all_merged` and (not `set.landed` and (not `set.staged` or not `root.open`) or `set.reland`) | → `landing`, `land` by script |
|  | 5. `commits-no-pr` | `set.bare` | → `stopped`, `decide` by user, code `commits-no-pr` |
|  | 6. `merged-ready` | `set.all_merged` and `set.landed` and not `issue.done` | → `merged`, notice `ready-for-done` |
|  | 7. `merged` | `set.all_merged` and `set.landed` | → `merged` |
|  | 8. `refresh-broke-gates` | `review.kept_broken` | → `stopped`, `decide` by user, code `refresh-broke-gates` |
|  | 9. `changes-moved` | `review.any_failure` and `review.any_unrecorded` | → `in-review`, `review` by model |
|  | 10. `merged-changes` | `set.any_merged` and `review.any_failure` | → `in-progress`, `execute` by model |
|  | 11. `merging-red` | `set.any_merged` and `review.all_success` and `ci.red` | → `merging`, `execute` by model |
|  | 12. `merging` | `set.any_merged` and `review.all_success` | → `merging`, `merge` by user |
|  | 13. `half-merged-moved` | `set.any_merged` | → `stopped`, `decide` by user, code `half-merged` |
|  | 14. `changes` | `review.any_failure` | → `in-progress`, `execute` by model |
|  | 15. `approved-red` | `review.all_success` and `ci.red` | → `in-progress`, `execute` by model |
|  | 16. `approved` | `review.all_success` | → `approved`, `merge` by user |
|  | 17. `in-review` | always | → `in-review`, `review` by model |
| `top` | 1. `unknown` | not `read.complete` | → `unknown`, `retry` |
|  | 2. `stop` | `stops` is `stopped` | as `stops`, `decide` by user |
|  | 3. `l1-stopped` | `l1` is `stopped` | as `l1` |
|  | 4. `done-not-merged` | `issue.done` and not `l1` is `merged` and not `set.any_open` and not `set.any_merged` | → `stopped`, `decide` by user, code `done-not-merged` |
|  | 5. `conflict` | `conflict.any` and (`l1` is `in-progress` or `l1` is `in-review` or `l1` is `approved`) | → `conflict`, `resolve` by model |
|  | 6. `lifecycle` | always | as `l1` |
| annotation | `done-early` | `issue.done` and `set.any_merged`, unless `merged` or `unknown` | its reason adds `done_early` |

<!-- /machine-table -->

`stopped` codes include: `closed-pr`, `off-base`, `several-open`, `commits-no-pr`, `half-merged`,
`merged-not-in-base` (a deleted or force-pushed base), `foreign-commit` (a commit on a story branch that is not a
covered merge, a lander commit or a verified refresh), `refresh-broke-gates`, `record-invalid`,
`reopened-after-merge`, `done-not-merged` (Done in Jira, nothing of the set merged and nothing open: §9). Done in Jira
once a PR of the set has merged is no stop (JSW-99): a merge automation or a person moved it before the landing, so
the layer-1 state stands (`merging`, `landing`: the lander still runs) and its reason adds "Jira moved it to Done
before the landing"; once landed it reads `merged`, with no "ready for Done" notice.

**Precedence** when several apply: `unknown` > `stopped` > `blocked` > `conflict` > the layer-1 state.

States are computed from PRs found in **one GraphQL query per repo** (measured: one rate-limit point), not from the
branch's existence, so a deleted branch doesn't turn a merged feature back into `ready`:

- **by head**, one alias per known branch (`pullRequests(headRefName:)`), which shows `off-base` and `several-open`;
- **by base**, the story branch (`pullRequests(baseRefName:)`), which finds a merged feature whose branch is gone and
  any PR into the story from outside the plan;
- the issue key comes from `headRefName` (`^(feature|hotfix)/<KEY>(-|$)`), never from a PR title; cross-repo PRs are
  ignored.

**`merged`** = the PR merged **and** its merge commit an ancestor of the base's tip in the fetched git
(`git merge-base --is-ancestor`: 0 reachable, 1 `stopped code=merged-not-in-base`, 128 `unknown`). The query's own
ref oids are a cross-check against the fetch: if they differ, the base moved between reads, and the answer is
`unknown` (read again).

**Refresh policy**: with `eager` (a feature: base = story branch), `behind` → `refresh` at the next `advance` once
the worktree is free, and `merge` refuses while behind; with `at gates` (a single issue or a story: base =
`development`), `behind` is information and refresh runs only at R1, R4, R5 and by hand.

______________________________________________________________________

## 7. Refresh: how `development` and siblings come in

**`repos.sh refresh`** merges a branch's parent into it:

- a **dry run first** (nothing in any worktree changes; plumbing, so no worktree is needed);
- **members first** (§13): each member's branch is refreshed, then the workspace pointer is set to the member's
  refreshed head; from `development`, the script merges what `development`'s workspace records, not a member's tip;
- a **clean** merge is pushed directly, and stays clean only if its tree equals `git merge-tree` of the two sides
  (checked again on every read) **and** CI is green on it (read through GitHub's Actions API);
- a **real conflict** pushes nothing anywhere: on a feature or a single issue it sets `conflict`; on a **story** it
  creates a **refresh feature** (§8).

| # | When | Direction | Enforced by |
| -- | -- | -- | -- |
| R1 | before a feature is cut | story ← development, then cut from it | `advance`, before its cut (layer 2's `r1-before-cut`); a conflict creates the refresh feature and the cut proceeds from the current story branch |
| R2 | right after a feature lands: every other open feature (eager policy) | feature ← story | `advance` (layer 2's `eager-refresh`); a feature a run is working in waits for its lease to end (`r2-leased`) |
| R3 | when an executor starts or resumes on a feature | feature ← story | the executor's first step calls `repos.sh refresh --at R3`; a single issue or a story is skipped (`r3-at-gates`) |
| R4 | before story QA | story ← development, then the story worktree moved to it | `advance` (layer 2's `refresh`), before it cuts the story worktree |
| R5 | before the story lands | story ← development if it moved since QA | `land` (layer 2's `r5-before-land`, once the story's own PRs are open: `refresh` by user, the Land's, never `advance`'s); what happens to QA is the project setting `JST_STORY_QA_ON_REFRESH` (§10, step 3d) |
| R6 | any time, by hand | by where it runs | `repos.sh refresh [<KEY>]` (the key of the branch it runs on by default) |

- **Never** in a worktree a run holds, and **never** automatically on every push to `development`.
- A verified clean refresh **keeps** a review approval (`jsw/review` is re-posted on the new head by the script, which
  states why in its description: `… · kept over a clean refresh of <sha12>`); a resolved conflict needs the
  resolution review. A kept approval holds only while the refresh verifies, on every read: the head's first parent is
  the commit it names, its second is on the parent branch, its tree is git's merge of the two (a member pointer the
  commit that contains both sides, or the member's own verified refresh of them), and CI isn't red on it; else
  `stopped code=refresh-broke-gates` (layer 1).
- **The plumbing:** the dry run is `git merge-tree` in each repo (a member against the commit its parent's workspace
  records, so a member's tip that hasn't landed yet never comes in), the merge a `git commit-tree` of that tree pushed
  with a lease on the tip it read: no worktree and no checkout, so it runs from any checkout. A worktree on the branch
  catches up with `git merge --ff-only` (the executor's step 2).

What one refresh does is `machine/rules/refresh.json`'s, over the same named facts as layer 1 (generated here as §6's;
never edit between the markers):

<!-- machine-table: refresh states -->

| State | Means | Next action, by whom | Exit |
| -- | -- | -- | -- |
| `current` | nothing to bring in: it has its parent's commits, or it merged, or it has no branch |  | 0 |
| `clean` | merges clean: merged in plumbing and pushed, members first; a `jsw/review` success on the old head kept on the new one | `push` by script | 0 |
| `pointer` | only member pointers conflict, one side containing the other or the member's own refresh clean: each set to the commit that contains both, pushed | `push` by script | 0 |
| `conflict` | a real conflict: nothing pushed in any repo; the branch reads `conflict` (layer 1), its files listed and sensitive paths flagged | `resolve` by model (or the user) | 0 |
| `refresh-feature` | the story conflicts with development: a refresh feature "Refresh: development into the story" is created (once, keyed) and cut from the story's branch; nothing pushed | `create` by script | 0 |
| `waits` | the story's refresh feature is open: development comes in through it, nothing pushed |  | 0 |
| `held` | a run holds its worktree's lease: never refreshed under it (refreshed once the lease ends) |  | 1 |
| `skipped` | asked at R3 for a single issue or a story: those are refreshed at gates |  | 0 |
| `unknown` | Jira or GitHub couldn't answer completely: nothing written | `retry` | 4 |

<!-- /machine-table -->

<!-- machine-table: refresh rules -->

| List | Rule | When | Then |
| -- | -- | -- | -- |
| `refresh` | 1. `unknown` | not `read.complete` | → `unknown`, `retry` |
|  | 2. `merged` | `set.all_merged` | → `current` |
|  | 3. `no-branch` | not `set.has_branch` | → `current` |
|  | 4. `r3-at-gates` | `refresh.at_r3` and not `key.feature` | → `skipped` |
|  | 5. `held` | `refresh.held` | → `held` |
|  | 6. `current` | not `refresh.due` | → `current` |
|  | 7. `story-waits` | `key.story` and `refresh.feature_open` | → `waits` |
|  | 8. `story-conflict` | `key.story` and `refresh.conflict` | → `refresh-feature`, `create` by script |
|  | 9. `conflict` | `refresh.conflict` | → `conflict`, `resolve` by model |
|  | 10. `pointer` | `refresh.pointer` | → `pointer`, `push` by script |
|  | 11. `clean` | always | → `clean`, `push` by script |

<!-- /machine-table -->

```mermaid
sequenceDiagram
  participant U as user (or grant)
  participant M as machine (advance)
  participant SB as story branch
  participant F3 as F3 (open)
  participant F4 as F4 (a run is working)
  U->>M: merge F2 (approved)
  M->>SB: F2 merged (with members, pointers landed)
  M->>F3: R2 refresh, dry run
  alt clean, tree verified, CI green
    M->>F3: merge pushed, jsw/review re-posted, review continues
  else conflict
    M->>F3: state conflict, action resolve
    M-->>U: card in Waiting on you
  end
  M-->>F4: waits (worktree leased by a run)
  Note over F4: refreshed when the lease ends, or at R3
```

______________________________________________________________________

## 8. Conflicts: one flow everywhere

| Where | Detected by | Resolved |
| -- | -- | -- |
| a feature vs the story branch | refresh (R2, R3) | on the feature's own branch: resolve mode, or the merge screen, then the resolution review |
| a single issue vs `development` | refresh (R6), or `next` reading `conflict` | on its own branch, the same way |
| **the story vs `development`** | refresh (R1, R4, R5) | **a refresh feature**: a sub-task "Refresh: development into the story" created by the script, cut from the story branch; its run (resolve mode) merges `development` and resolves; reviewed and merged like any feature. Nothing unreviewed reaches the story branch |
| a member pointer only, one side contains the other | refresh's dry run | the script, always |
| two landing PRs moving one pointer | the lander | the lander re-lands (script) |

```mermaid
flowchart TD
  A[refresh: dry-run merge, members first] --> B{result}
  B -->|clean| C[push, verify tree and CI, carry on]
  B -->|pointer only, one side contains the other| D[script fixes it, push]
  B -->|real conflict on a feature or single issue| E[nothing pushed<br/>state conflict, files listed<br/>sensitive paths flagged]
  B -->|real conflict on the story| R[refresh feature created<br/>an ordinary feature, base = story branch]
  R --> E
  E --> G{who resolves}
  G -->|resolve-conflicts grant, no sensitive path| H[resolver run<br/>executor in resolve mode]
  G -->|the user clicks Resolve by agent| H
  G -->|the user| I[merge screen, or by hand]
  H --> J[resolution review]
  I --> J
  J -->|approved| K[back to the state it came from<br/>advance resumes the waiting step]
  J -->|rejected| H
  E -.->|PRs merged outside meanwhile| L[conflict ends, state re-derived]
```

- **What stops:** a conflict on a feature blocks only that feature's review and merge. A story conflict doesn't block
  new cuts (they proceed from the current story branch); it blocks story QA and Land until its refresh feature merges.
- **How it is raised:** `state=conflict, action=resolve` in the machine's output; in the app a pause, an event, a card
  in Waiting on you, a push when the user is away; headless, the skill stops and names the resolve-mode run.
- **Sensitive paths** come from one list, in the machine (today's code list `.jst/`, `stack`, `stack.d/`, workflows,
  migrations, plus `.gitmodules` and credentials); they always ask the user. Known recipes (the member-pointer fix,
  migration renumbering) are the script's.

______________________________________________________________________

## 9. Layer 2: the story

```mermaid
stateDiagram-v2
  [*] --> planned
  planned --> collecting: story branch cut
  collecting --> collecting: a feature lands, R2 on the others
  collecting --> refresh: every feature merged
  refresh --> qa: story is current (R4), QA on
  refresh --> branch: story is current, QA off
  refresh --> collecting: conflict, refresh feature created
  qa --> failed: QA failed
  failed --> collecting: the user confirms a fixes feature
  failed --> stopped: round limit reached
  qa --> stopped: QA incomplete, no browser, no plans
  qa --> branch: QA passed, or reported
  branch --> [*]: the story's own branch follows layer 1
```

The story's states and rules are `machine/rules/layer2.json`'s, generated here as §6's: `feature` (a feature's
`blocked` over its layer-1 state), `feature-answer` (what `next` says of a feature on its own: the eager refresh),
`l2` (the story until its QA gate) and `story` (the composition). **After the QA gate** (an `l2` rule that passes to
`own`, the story's own branch): the story's own branch, by layer 1: open the story's PRs (body written by the script
from the features, QA record and findings), review the whole, approved, Land, landing, merged.

<!-- machine-table: layer2 states -->

| State | Means | Next action, by whom | Exit |
| -- | -- | -- | -- |
| `blocked` | a feature it depends on isn't merged (or is outside the story, or the story has no branch yet), whether or not its own branch exists |  | 3 |
| `planned` | the Story and its features exist in Jira, no story branch | `cut` by script | 0 |
| `collecting` | features still open (including refresh and fixes features) |  | 0 |
| `refresh` | every feature merged, `development` not yet in | `refresh` by user, `refresh` by script | 0 |
| `qa` | current, QA due (`JST_QA` = reported or required): cut the story worktree (or bring it to the story's tip), then one QA run per feature plan, plus the open findings | `cut` by script, `qa` by model | 0 |
| `failed` | a QA round failed | `confirm-fixes` by user (or an away box) | 0 |
| `stopped` | the round limit reached; QA couldn't run; a foreign commit; an invalid QA record; closed without landing | `decide` by user | 5 |
| `unknown` | Jira or GitHub couldn't answer completely, for the story or a feature | `retry` | 4 |

<!-- /machine-table -->

<!-- machine-table: layer2 rules -->

| List | Rule | When | Then |
| -- | -- | -- | -- |
| `feature` (each of features) | 1. `unknown` | `l1` is `unknown` | as `l1` |
|  | 2. `stopped` | `l1` is `stopped` | as `l1` |
|  | 3. `merged` | `l1` is `merged` | as `l1` |
|  | 4. `outside` | `deps.outside` | → `blocked` |
|  | 5. `no-story-branch` | not `story.branch` | → `blocked` |
|  | 6. `waits` | `deps.waiting` | → `blocked` |
|  | 7. `ready` | `l1` is `ready` | as `l1` |
|  | 8. `lifecycle` | always | as `l1` |
| `feature-answer` (each of features) | 1. `r2-leased` | (`feature` is `in-progress` or `feature` is `in-review` or `feature` is `approved`) and `branch.behind` and `branch.leased` | as `feature` |
|  | 2. `eager-refresh` | (`feature` is `in-progress` or `feature` is `in-review` or `feature` is `approved`) and `branch.behind` | as `feature`, `refresh` by script |
|  | 3. `blocked` | `feature` is `blocked` and not `deps.outside` and `story.branch` | as `feature` |
|  | 4. `r1-before-cut` | `feature` is `ready` and `story.behind` and not `story.refreshing` | as `feature`, `refresh` by script |
|  | 5. `ready` | `feature` is `ready` | as `feature` |
|  | 6. `as-read` | always | as `feature` |
| `l2` | 1. `unknown` | not `read.complete` | → `unknown`, `retry` |
|  | 2. `feature-unknown` | `features.any_unknown` | → `unknown`, `retry` |
|  | 3. `own-unknown` | `own` is `unknown` | as `own` |
|  | 4. `planned` | not `story.branch` | → `planned`, `cut` by script |
|  | 5. `foreign-commit` | `story.foreign` | → `stopped`, `decide` by user, code `foreign-commit` |
|  | 6. `own-merged` | `own` is `merged` | as `own` |
|  | 7. `done-not-merged` | `issue.done` and `own.none_merged` and `own.none_open` | → `stopped`, code `done-not-merged` |
|  | 8. `no-features` | `features.none` | → `collecting` |
|  | 9. `collecting` | not `features.all_merged` | → `collecting` |
|  | 10. `r5-before-land` | `story.behind` and `own.has_prs` | → `refresh`, `refresh` by user |
|  | 11. `refresh` | `story.behind` | → `refresh`, `refresh` by script |
|  | 12. `qa-invalid` | `qa.any_invalid` | → `stopped`, `decide` by user, code `record-invalid` |
|  | 13. `qa-off` | `qa.off` | as `own` |
|  | 14. `qa-passed` | `qa.all_passed` | as `own` |
|  | 15. `qa-incomplete` | `qa.any_incomplete` | → `stopped`, `decide` by user, code `qa-incomplete` |
|  | 16. `qa-reported` | `qa.any_failed` and `qa.reported` | as `own` |
|  | 17. `qa-rounds` | `qa.any_failed` and `qa.rounds_spent` | → `stopped`, `decide` by user, code `qa-rounds` |
|  | 18. `qa-failed` | `qa.any_failed` | → `failed`, `confirm-fixes` by user |
|  | 19. `own-prs-open` | `own.has_prs` and not `qa.required` | as `own` |
|  | 20. `qa-behind` | `story.worktree_behind` | → `qa`, `cut` by script |
|  | 21. `qa` | `story.worktree` | → `qa`, `qa` by model |
|  | 22. `qa-cut` | always | → `qa`, `cut` by script |
| `story` | 1. `review-whole` | `l2` passed to `own` and `own` is `in-progress` and `own` acts `execute` and `own.none_merged` and `own.none_open` | as `l2`, `review` by model |
|  | 2. `approved` | `l2` passed to `own` and `own` is `approved` | as `l2` |
|  | 3. `as-l2` | always | as `l2` |

<!-- /machine-table -->

**Abandoning a story** is the user's, by hand (D15); the machine has no command for it. The instruction:

1. Close the story's open PRs in every repo: the features', the story's own and any landing PR (don't merge them).
2. In Jira, move the Story and its open sub-tasks to Done, with a comment on the Story saying it was abandoned and why.
3. Optionally delete the story's branches (`feature/<KEY>-…` in the workspace and each member) and remove its
   worktrees (`git worktree remove`).
4. If the story holds the landing lock (`JST_STORY_QA_ON_REFRESH=hold`: other landings are refused, naming it;
   `repos.sh story <KEY>`'s `hold=` line says so, and since when), release
   it with a reason: `user.sh release-hold <KEY> --reason <text>` (the reason goes on the story). Once the story reads
   closed, the next `advance`, or the next landing the hold would refuse, releases it too; `JST_QA_HOLD_TTL` is the
   backstop.

The machine then reads the story as **closed without landing**: Done in Jira, every PR closed, none merged. It shows
that once and nothing waits on it. (A single feature is different, D12: a feature Done with nothing merged holds its
story, because the story still waits for it.)

### Features: order, taken out, stopped

- **`blocked`**: a feature it depends on isn't merged, whether or not its own branch exists. The executor's guard asks
  the machine (`next F`, exit code), so it can fire.
- **Starting a ready feature** is the Start button, or the `start-features` grant; headless, the user runs the
  executor.
- **There is no "dropped" feature** (D12). A feature is finished only when its PR is merged; Jira's Done never
  finishes it. A feature the user decides not to build is **taken out of the story by the user, in Jira** (delete
  the sub-task, or convert it to a standalone issue). Until then:
  - the feature shows `stopped code=done-not-merged` when it is Done in Jira with nothing merged and nothing open (or
    `closed-pr` when its PR was closed), and the story stays `collecting`, its wait naming the feature and why
    ("waiting for B: Done in Jira, nothing merged"), in the skills' output and on the story page;
  - a feature that depends on it stays `blocked`, naming it; once it is taken out of the story, a dependency on an
    issue outside the story stays `blocked` ("C depends on B, which is not in the story") until the user removes
    the link in Jira. The machine never decides by itself that a feature can start without what it depends on.
  - D12 means nothing merged: a feature Done in Jira whose PR has merged into the story's branch was built, and Done
    came early (§6). It reads its layer-1 state (`landing` until its pointers are on the story's branch, then
    `merged`), and the story doesn't wait on it.
- No `.jst/` key, no label, no resolution and no user command for this: it is the user's, by hand, and the machine
  only has to make the wait visible.

### Findings and fixes

```mermaid
flowchart LR
  subgraph during [While features are built]
    R1[an executor or reviewer<br/>notices a problem<br/>outside its own feature] --> FC[finding<br/>a comment on the STORY<br/>fixed first line, by a script]
    R1 -->|it stops the run| BL[run stops<br/>the user decides]
  end
  FC --> LIST[the story read lists them<br/>findings=3]
  LIST --> QA[story QA round N<br/>feature plans + open findings]
  QA -->|passed| REV[the story's review and landing]
  QA -->|failed| ASK[the user confirms<br/>one fixes feature, split,<br/>leave out, or dismiss a finding]
  ASK --> FIX[Fixes: round N<br/>an ordinary feature]
  FIX --> QA2[story QA again]
  QA2 -.->|round limit, default 3| STOP[stopped: the user looks]
```

- A run **records** a finding; it never fixes, reopens or creates anything. The commands that create features belong
  to the assigner and to the user commands (§11).
- **The user can dismiss a finding** with a reason (recorded on the story; never checked again). Confirming a fixes
  feature takes the findings it fixes (`Findings taken: <ids> · into <KEY>` on the story), which closes them: its own
  QA plan checks them (contracts/story-findings.txt). Its description records them (`Findings: <ids>`, or `none`) as
  the user confirmed them: a re-run takes those and nothing else. The user may split a round (`--part <n>`, each part
  its own fixes feature) while its first part is open, and leave findings out (they stay open).
- **A round runs in the story's worktree at its branch's tip.** It is cut once, for the first round; a fixes feature
  merged since leaves it behind, so before the next round the machine reads it behind (`qa-behind`: `cut` by script)
  and `advance` fast-forwards it to origin's story branch, its members too (JSW-117). Never a reset: a worktree with
  local changes, commits origin lacks, or a run's lease on it is refused, naming it.
- **A round** is one QA run per feature plan (`docs/qa/<KEY>.md` on the story's branch) plus a `findings` run when
  findings were open as it began; each run records its plan's result (`repos.sh record qa … --plan`), and `jsw/qa` is
  posted on the story's heads once every plan has one (failed, else incomplete, else passed: contracts/record-qa.txt).
- A merged feature is final; a fixes feature is a new feature. After the story has landed, a fix is a new issue.
- The **round limit** is `JST_STORY_QA_ROUNDS` in `.jst/` (default 3). It is `required`'s: past it the story is stopped
  and no fixes feature is made. Under `reported` a failed round never holds the story (§10), so neither does the limit.

______________________________________________________________________

## 10. Records: commit statuses, QA and settings

**The record the machine gates on is a GitHub commit status** on the exact commit, posted by a script (Q1):

| Context | Posted by | Means |
| -- | -- | -- |
| `jsw/review` | the reviewer, through `repos.sh record review` | `success` approved · `failure` changes requested; the description names the run and the role |
| `jsw/qa` | the QA run, through `repos.sh record qa` | the story's QA round on these commits: `success` · `failure` · `error` (incomplete) |
| `jsw/land` | the lander | the pointer commit is a lander commit, proven by `land --check`'s rule (so it needs no review) |

- With member repos, a record is posted on each repo's head commit of the set, same context.

- **Why statuses** (probed on the free plan with the bot's token): GitHub binds them to the commit, so new code has no
  status; they can't be edited, only superseded (the newest per context wins; history is kept); GitHub records who
  posted them; they come back in the per-repo GraphQL query the machine already makes; they show on the PR next to
  CI. No paid plan: required checks (rulesets) aren't available for private repos on the free plan, so enforcement is
  the machine's. A custom Jira field was considered: it isn't bound to code, can be edited by anyone who can edit the
  issue, and needs per-project Jira admin setup.

- **The Jira comment** stays as the readable narrative (the review report, the QA report), never parsed.

- **Validity:** a status counts only if its context and version are known and it was posted by the bot's account; in
  an app run, the app also checks it names a reviewer or QA run it started for that issue (today's guarantee,
  kept). A look-alike → `stopped code=record-invalid`.

- **Read as** `Commit.status { context(name: "jsw/review") … }` in the per-repo query, never through
  `statusCheckRollup`: the rollup includes check runs, which the fine-grained token can't read (measured: FORBIDDEN,
  partial data, gh exit 1), and it mixes CI with the records.

- **Reads after writes:** right after posting, GitHub can still return the old status (seen in the probe). Act trusts
  the response to its own write and ends the step there; a gate acts only on a later collect, and a collect that
  doesn't yet show a status this machine posted (same context and commit, `createdAt` at or after the write's) is
  `unknown` and is read again, never acted on. The lock's release records each status posted (commit, context, id,
  `createdAt`) so the next process can compare. Jira's search is eventually consistent too: after its own Jira write,
  the next search passes the written issues' ids in `reconcileIssues` (measured: Jira accepts it).

- **The machine's own records on origin**, beside the commit statuses: none is bound to a commit, so each is a ref on
  the root's origin (a commit of the empty tree whose message holds its lines), written under the story's lock with
  a lease on the one read, and brought by collect's one fetch of the root:

  | Ref | Holds | Read by |
  | -- | -- | -- |
  | `refs/jsw/lock/<STORY>`, `refs/jsw/lock/landing` | the lock: its holder and since when (§12) | every writer |
  | `refs/jsw/posted/<STORY>` | each status this machine posted (`posted=<sha> <context> <id> <createdAt>`) | collect: a read that doesn't show it yet is `unknown` |
  | `refs/jsw/created/<STORY>` | each refresh or fixes feature it creates (§8, §9): `creating=<create-key> <epoch>` pushed **before** the Jira create, `created=<create-key> <KEY> <id> <epoch>` after it | collect (the ids, for `reconcileIssues`) and the next create |
  | `refs/jsw/qa/<STORY>` | each QA round's plans (§9, JSW-90): `round=<heads> <n> <findings open as it began>` once, `result=<heads> <plan> <result> <run>` per plan run, the heads `<repo>=<sha12>,…` | `record qa` (posts jsw/qa once every plan has a result), collect (the reason names the plans left) |

  `refs/jsw/created` is a write-ahead note about an issue that may not exist yet, found by story, so a re-run never
  makes a second refresh feature whatever Jira's search shows: a create recorded with no result, or whose issue the
  search doesn't show yet, holds every later create for that story until `JST_CREATE_SETTLE` seconds (default 600)
  have passed with its label still unfound; then it never happened, and the next create goes ahead. A pending create
  holds only the create: the step's other actions (the cuts) go on (a story's conflict never blocks new cuts). Like
  the lock and the ledger, it is trusted as git's credential is (whoever can push to origin), never a verdict.

- **CI** is read through the Actions API (`/actions/runs?head_sha=…`), with the token's existing "Actions" permission
  (a fine-grained token has no "Checks" permission); one read per head a gate is about to rule on, and a second one, of
  the repo's newest runs (`/actions/runs`, matched by the exact commit), when the first leaves something open: a count
  above its runs, or a required workflow without a run (measured on 25 December: a count of 1, then 2, then 0, without a
  run, for over 20 minutes, while the plain list had both, green). The one way both lists are read, by the machine and by
  the app, is written in `contracts/gh.txt` with those answers as its cases (JSW-178). A head's CI then reads:

  | Reading | When | What it does |
  | -- | -- | -- |
  | `green` | every required workflow passed on this commit | merges |
  | `red` | one failed on it, in either list | refuses; its name is said |
  | `pending`, running | one hasn't finished | waits |
  | `pending`, not started | one has no run in either list | waits; the merge names it (`unstarted=`), and after five minutes the app's Landing tab says what to do |
  | `pending`, can't tell yet | GitHub's count is above the runs of both lists | waits, never green; on any open head of a set it holds the set's first merge back, unless what can't be told is declared after-land |
  | `after-land` | the workspace's PR, below | holds no member back; judged on the lander's commit |
  | unknown | a read failed, or a full page whose count is higher | `unknown`: nothing merges |

- **Which CI a gate waits for is the project owner's, declared in `.jst/`** (D13), never guessed from an empty run
  list (measured: "no CI" and "not started yet" look the same). Two lists, by where a PR goes, because an owner may
  test the story's PR and not each feature's:

  - `JST_CI_REQUIRED`: the workflows every PR into `development` (an issue's, a story's own) must pass;
  - `JST_CI_REQUIRED_FEATURES`: the workflows every feature PR into a story branch must pass.

  Empty = no CI gate there. A listed workflow with no run yet is `pending`; the newest run per (workflow, event)
  counts, a re-run is pending again, `skipped` and `neutral` pass. statuscheck checks that each named workflow exists
  in the repo.

  **The checks only the merge can turn green** (JSW-178) are declared too, in `JST_CI_AFTER_LAND`: the workspace's own
  workflows whose result says something about the recorded pair of members and about nothing else. Before the members
  have merged, such a check runs on their old commits, so its red says nothing about the set (measured on 12 December: a
  workspace PR recording the new plugin beside the older web app). While a member PR of the set is open, or a merged
  one's commit is the lander's to put on the workspace's branch, a workspace PR whose every check that isn't green is
  declared there reads `after-land`: neither red nor pending, so `ci.red` doesn't count it (`approved-red`,
  `merging-red`, `refresh-broke-gates`). It is judged, not skipped: the lander's commit makes it run again, it counts as
  any other from that commit on, and the workspace's PR merges last, only when it is green there. Any other red check of
  the workspace, and every red check of a member, still refuses. A name counts only when a gate declares it and the
  workspace's base has that workflow. Empty (the default): every check counts before the merge.

  Running CI on feature PRs (a `pull_request` trigger on story branches) is the owner's choice in their
  workflow files; jira-sdlc's own repos turn it on.

**QA settings, in the project's `.jst/`** (edited in the app's project settings; a headless run reads the same):

| Key | Values | Meaning |
| -- | -- | -- |
| `JST_QA` | `off` · `reported` · `required` | off: no story QA · reported: QA runs and is shown at Land, a failure doesn't hold · required: QA must pass before Land, with the user's recorded override |
| `JST_STORY_QA_ON_REFRESH` | `keep-if-clean` (default) · `hold` · `ask` | what R5 does when `development` moved since QA: keep the result if the refresh was clean and CI is green (a resolved conflict → QA again; "run QA again anyway" offered: `refresh --qa again`, recorded so nothing carries the old result) · hold the project's landing lock from R5 until the story lands or closes (its own features and fixes features land under it; the user's `release-hold` for a stopped or abandoned story) · ask the user |
| `JST_STORY_QA_ROUNDS` | a number, default 3 | under `required`, failed rounds before nothing more is automatic; under `reported` a failure never holds, nor does the limit |
| `JST_QA_HOLD_TTL` | seconds, default 86400 | how long `hold`'s landing lock blocks every other landing before it is stale (JSW-90); an expired hold with a landing of its story's own busy under it is still that landing's lock, stale only past `JST_LOCK_TTL` (JSW-113) |
| `JST_CI_REQUIRED` | workflow names, per repo, or empty | CI every PR into `development` must pass (D13) |
| `JST_CI_REQUIRED_FEATURES` | workflow names, per repo, or empty | CI every feature PR into a story branch must pass (D13) |
| `JST_CI_AFTER_LAND` | the workspace's own workflow names, or empty | those of them that only the merge can turn green: judged on the lander's commit, not before the members merge (JSW-178) |

**The QA override** ("Land without passing QA", the user's, with a reason) is itself recorded: a `jsw/qa` status
`success` whose description says "override by the user: <reason>", on the exact commits, so it never covers later
code; the reason also goes on the story as a comment.

**The story's QA section** in the app is the same as an issue's QA tab: every round kept (round 1 failed → its fixes
feature → round 2 …), each with its plans' results, steps, screenshots and report, the findings it checked, the
fixes feature it produced. The evidence stays in the app's per-run store (headless: the run's report folder); the
status is what gates.

______________________________________________________________________

## 11. Who does what, and how honest each gate is

**Threat model:** the machine protects against **mistakes** (a model misreading, a stale read, a crash, a person
merging out of order), not against a hostile caller holding the bot's token: every role shares that token, and any
holder can post a status or call a script. The app's server-side checks are the strongest gates; headless, the
strongest gate is a prompt the model can't skip.

| Step | Who | Gate |
| -- | -- | -- |
| plan the story (features, order) | the assigner proposes, **the user confirms** | the assigner asks once |
| create the Story, its features, links | script (one resumable command, a key per create) | the assigner's role |
| cut, refresh, open PRs, land pointers, the pointer fix, statuses' re-post after a clean refresh | **script** | inside the commands |
| execute, review, resolve a real conflict, QA, write the review and QA narratives | **model** |  |
| record a verdict, a QA result, a finding | the model decides, **a script records** | validity rules (§10) |
| start a ready feature | **user** (Start), or the `start-features` grant | app; headless, the user runs the executor |
| merge a feature's or an issue's PRs | **user**, or a merge grant | app: grants · headless: a user command |
| land the story into `development` | **user**, or the `land-story` grant | app: the Land button, the away box · headless: a user command |
| take a feature out of a story (in Jira, by hand), re-point a dependency, confirm a fixes feature, dismiss a finding, the QA override | **user** | user commands |
| In Progress, In Review | **script**, reconciled by `advance` (a crash never leaves Jira stale) |  |
| Done | **user**: a click in Jira, or the project's own automation | the machine only notifies "ready for Done" |

**User commands** live in their own script, `user.sh` (merge, land, relink, confirm-fixes, dismiss, override, and
release-hold: JSW-90, JSW-113), separate from `repos.sh` (JSW-91: the `repos.sh` verbs under them, `merge`, `relink`,
`fixes`, `dismiss`, `record qa override` and `release-hold`, refuse unless `user.sh` runs them, and refuse inside an app
run: the skills pre-approve `repos.sh`):

- the skills' `allowed-tools` are narrowed to the commands each skill needs, one rule per script anchored on its
  literal path, so no skill pre-approves `user.sh`, not even through a `user.sh` call's arguments;
- **no hook** (D16): a `user.sh` call is an ordinary permission request. `jst-install` writes one "always ask" rule
  for it into the project's Claude settings (`permissions.ask`, `Bash(*user.sh*)`), which Claude Code documents as
  prompting in every mode, auto included. In a terminal the user gets the prompt; in an app run it becomes a
  permission card, for the user, or for the lead under the away box, as every permission request does today; with
  `claude -p` and nobody to ask, Claude Code denies it;
- inside an app run `user.sh` refuses: there, the app's landing queue and its buttons are the route;
- what's **app-only**: a gate on a grant, on an away box, or on "a run the app started" exists only when the app
  drives. Headless, the user's prompt is the gate, and the spec says so rather than calling it enforced.

**Merging with no app:** the skill stops at `merge` and lists the PRs in their order; the user merges on GitHub, or
says "you merge" and the skill runs `user.sh merge`, behind the prompt, merging in the scripted order only commits a
`jsw/review` success covers.

**Jira statuses:** nothing moves an issue to Done. When an issue merges, a feature merges into its story, or a story
lands, the machine notifies (the skill's report; in the app an event and an item in Waiting on you), and Done is the
user's, by hand or by an automation the project chooses, as long as one member's merge never closes an issue whose
other PRs are open.

______________________________________________________________________

## 12. Running it: the loop, the lock, failures

```mermaid
sequenceDiagram
  participant C as caller (skill or app)
  participant M as machine (repos.sh)
  participant L as lock (ref on origin)
  participant W as Jira + GitHub
  C->>M: next KEY
  M->>W: collect (one Jira search, one GraphQL query per repo, CI runs)
  M-->>C: states + actions (who=script, model, user)
  C->>M: advance KEY
  M->>L: take the story's lock (atomic ref create)
  M->>W: act on every due who=script action
  M->>L: release
  M-->>C: what it did, what remains
  alt who=model
    C->>C: skill does it · app queues that run
  else who=user
    C->>C: skill stops and says so · app shows a card or a button
  end
```

- **The lock** is a ref on origin (`refs/jsw/lock/<STORY>`, and a project-wide one for landings), created atomically;
  it works across stations. A stale lock expires after a stated time and is reported. It is refused only when somebody
  else holds it: one GitHub didn't answer about is unknown (exit 4), and one's own is one's own, a push whose answer was
  lost and whose commit is on origin, or a lock an earlier call of the same landing of the app's left (JSW-179).
- **No answer from GitHub is never a no** (JSW-179). Every fetch, push and `gh` call goes through `github`
  (`machine/fetch.sh`), which holds the one time limit and says "no answer from GitHub in 30 s (`<owner>/<repo>`)" when it
  ends one. What the call was to write may be there all the same, or come later: a merge, a lock, the lander's push and a
  recorded verdict are read back, and what still isn't known is exit 4, never exit 1. The next call reads everything anew
  and pins each merge to the head it read, so asking again never merges twice, nor what moved in between.
- **A worktree lease**: a run writes one at start and clears it at end; the app and `advance` honour it; a lost run's
  lease is cleared by the app's liveness sweep or by age.
- **Every Jira create carries a key** (the plan's hash and ordinal; the QA round; a refresh feature's story and
  `development`'s tip), looked up before creating, so a re-run never makes a second story, feature, fixes feature or
  refresh feature; the refresh feature's create is also recorded by the machine itself (`refs/jsw/created`, §10), so
  the look-up never depends on Jira's search being current. **Every feature the machine creates** (a refresh feature,
  a fixes feature) **is assigned to the executor's account in the same create** (`get_assignee_email.sh`, as the
  assigner's are, JSW-117): its run starts at `check_assignee`, which stops on an unassigned issue. The account can't
  be resolved: nothing is created; a create found already made unassigned is assigned then.
- **Failures:** a rejected push means "read again"; an `unknown` read stops every write on that story; a partial read
  is `unknown`: a Jira search without a final `isLast: true` page (a short page is not the end), a comment list whose
  `total` exceeds what came back, a GraphQL answer with `errors` (HTTP 200 with partial data; the script parses
  `errors` itself), `hasNextPage`, or `totalCount` above the nodes returned, or a PR head that differs from its last
  commit; a crash between steps leaves a state the next read names.
- **Cost:** a story read is a constant number of reads per repo, whatever the number of features: one Jira search of
  the story and its sub-tasks with their links (`key = S OR parent = S`, paged to `isLast`; the linked issues come
  with their status), the story's comments (`GET /issue/S/comment`, page 100), one GraphQL query and one fetch per
  repo; plus one Actions read per head a CI gate is about to rule on (the Actions API takes one commit per request).
  Each read is complete by its own sign or `unknown`.

______________________________________________________________________

## 13. Layouts

| Step | single repo / monorepo | submodules (a workspace and its members) |
| -- | -- | -- |
| a branch's PRs | one PR | one per member it touches, plus the workspace's landing PR |
| landing | the PR merge is the landing; `land` does nothing | after the member PRs merge, the lander moves the workspace's pointers (plumbing, no worktree), `jsw/land` on its commit |
| refresh | one merge | members first, then the workspace pointer set to each member's refreshed head (checked to contain both sides); from `development`, the pointers `development`'s workspace records |
| one member conflicts | n/a | nothing is pushed in any repo |
| a member added mid-story | n/a | the story branch grows into that member |

Every difference lives in `strategies/single.sh` and `strategies/submodules.sh`. **POSIX only** (Linux and macOS):
the old `win/` twins of `repos` are retired with the old commands; statuscheck on Windows says the machine isn't
supported there yet; full Windows support is backlog item 160. Requirements checked by statuscheck: git ≥ 2.38
and jq (its own row). No bash 4: the scripts stay bash 3.2-safe (macOS's); the old `repos.sh plan`'s associative
arrays (`declare -A`, the reason it broke on a stock Mac) went with it, its readiness into decide, in bash + jq (D14).

______________________________________________________________________

## 14. Invariants: each becomes a test

01. A feature branch is cut only when its feature is `ready`, from the current story branch.
02. A story branch changes only by: a PR of its features (including refresh and fixes features) merging, a lander
    commit, or a verified clean refresh. Nothing else; a commit that is none of these is `foreign-commit`.
03. Every member pointer on a story branch names a commit on that member's story branch; on `development`, a commit
    on the member's `development`.
04. A merge is pinned to commits a `jsw/review` success covers (directly, or through a verified clean refresh or a
    lander commit).
05. `development` enters a story branch only through refresh, at R1, R4, R5 or by hand.
06. A story lands into `development` once, after its QA gate (per `JST_QA`) and its approval.
07. No two writers on one story at once (the lock); no refresh in a leased worktree; landings one at a time per
    project.
08. Every command is idempotent; a partial failure leaves a state the next read names and `advance` finishes.
09. Nothing about a story's progress lives only in a run note, a handoff or the app's database.
10. Nothing moves an issue to Done but the user or the project's own automation.
11. A story read costs a constant number of reads per repo, plus one Actions read per head a CI gate rules on; each
    read is complete by its own sign or `unknown`.
12. `merged` means reachable from the base's current tip.

______________________________________________________________________

## 15. The gap list: what changes

**Plugin scripts**

01. Collect, decide, act; `next` for every issue, `story`, `advance`; states from one GraphQL query per repo; actions as
    fields.
02. `refresh` (R1–R6, members first, the pointer recipe, tree and CI verification) built into `cut`, `advance`, the
    story-worktree cut and `land`; the root included.
03. Refresh features for story conflicts; fixes features on the user's confirmation; the round limit.
04. The lander: plumbing, `jsw/land`, one merge decision covers the set.
05. `record` (review, QA, finding), the validity rules, the re-post after a clean refresh.
06. The lock, the worktree lease, keys on Jira creates, reads complete or `unknown`; `jira.sh`: `issue search` (pages
    to `isLast`, non-zero unless complete), `comment list` checks `total` and pages; `gh.sh api graphql` as it is.
07. `user.sh` (merge, land, relink, confirm-fixes, dismiss, override); narrowed `allowed-tools`; the "always ask"
    rule written by `jst-install` and checked by statuscheck (D16).
08. Jira status moves reconciled by `advance`; "ready for Done" notices.
09. A feature's base from its Jira parent; `parentbranch` a cache that `next` verifies.
10. The `.jst/` keys (§10) and statuscheck rows; one sensitive-path list; jira-sdlc's own workflows (web `ci.yml`,
    the workspace's `contracts.yml`, the plugin's gates) also triggered by PRs into story branches (D13).

**Skills**
11\. Executor: the guard through `next`; `refresh` first; resolve mode on a refresh feature.
12\. Reviewer: reviews only (no landing); records through `record review`; routes on the machine's action; reviews
root commits that ride a landing PR.
13\. Assigner: story creation through the script; the plan reaches each feature's executor.
14\. QA: story QA per the listed plans and findings; records through `record qa`; the story worktree gets an instance.
15\. No "move to Done?" question anywhere.
16\. The ancestry removed: `SDLC.md` (story branches are long-lived integration branches), the old track's name in the wording, unused
scripts.

**Web app**
17\. Reads states and actions from the machine for every issue; deletes its own rules: what a story is, bases by
branch name, the cycle walk, QA sequencing and clearance, the pairwise check for stories, the approval rules in
`landing.refusal`, the `land()` rounds, the pause lifecycle (`Resolution` rows record attempts only).
18\. Queues what the machine asks for (including the story's reviewer after QA); its landing calls the same `merge` and
lander as headless, adding the queue, grants and the CI wait; retries a failed Start.
19\. The story page: findings (dismiss), the QA section with every round, confirm-fixes, the override with a reason,
the project's QA settings, "ready for Done" notices.
20\. Cutover for work in flight: old approvals name no commits (re-review once, or read as legacy v0), QA clearance
backfilled as statuses, `landing`'s new meaning never sent through the old contract.

**Tests**
21\. The decide layer with fixtures: every (state, event) pair of both layers, every invariant.
22\. A scenario suite on real git (a single repo, and a workspace with two members; stateful fakes for Jira and
GitHub in python3), both strategies.
23\. The app's tests against the contract cases.
24\. A live test story in a throwaway project: two parallel features that conflict, `development` moving, a story
conflict with `development` (a refresh feature), QA on with a failed round and a fixes feature, a finding, a
feature taken out of the story by hand (the wait shown, then gone), the app landing it.

______________________________________________________________________

## 16. Decisions and the user's words

| # | Decision | The user, 2026-12-01–02 |
| -- | -- | -- |
| D1, D2 | One `refresh` command, scripted, at R1–R6; clean → pushed, conflict → paused; one conflict flow | "just give rules when this refresh would run, so we can script it … Not just by word instructions?" · "Okay, I like this plan." |
| D3 → Q1 | The record is a commit status (`jsw/review`, `jsw/qa`) on the exact commit; the Jira comment is the narrative; no paid plan; not a custom Jira field | "I prefer to continue commenting on the PR rather than the approving" · "Run the probe first if it could be performed on the free plan … I prefer not to [pay]" · "I updated the token permission" · "you decide which is better, the commit statuses or custom field in Jira issue?" |
| D4 | ~~Dropped = Done + the "won't do" resolution~~ (replaced by D12); a story read costs a constant number of requests | "I don't want to introduce new states" · "can be done in … two requests, one to Jira, one to GitHub?" · "Option A." |
| D5 + Q4 | Merged is final; fixes are new features; findings are comments on the story; one fixes feature per failed round, **confirmed by the user**; a round limit; findings dismissable | "we will open the QA fixes branch …" · "Trying to simplify it." · "Agreed." · "Agreed." |
| D6 | QA recorded by a script; the story's QA section like an issue's, all rounds kept; QA holds Land for everyone with a recorded override | "Can we make same QA section for the story? And then we will keep all the results?" · "c" |
| D7 | Headless, the user merges, or says so and one gated command merges | "I just tell him you made the merge, and it makes it with order he says, so I'm okay with this option." |
| D8 | A story always starts from `development` and lands back into it | "a" |
| D9 | Scripts move In Progress / In Review; Done is never automatic | "Done is a separate click of me, and we will remove that question from the skill and just add some notifications." |
| D10 | No early warning between features in progress; after each landing every open sibling is refreshed | "it's better to check after one finished … one by one, and after each one finished" |
| D11 + Q2 | One lifecycle in two layers; layouts as strategies; **single issues onto layer 1 in this build** | "should we have multiple state machines … or one which would include all the kinds?" · "Yeah, I'm good with it." · "Let's go with it." |
| Q3 | QA after a refresh before landing is a project setting: `keep-if-clean` (default), `hold`, `ask` | "Let's make it selectable in the project settings, so I can pick a strategy." |
| Q5 | `JST_QA = off · reported · required` in `.jst/` | "Agreed" |
| D12 (details confirmed: taken out = the sub-task deleted or converted to a standalone issue; the wait reads "Done in Jira, nothing merged") | No "dropped" state: a feature is finished only by its merge; one that won't be built is taken out of the story by the user in Jira; until then the story waits and names why; dependents wait too. Replaces D4's resolution, which team-managed projects can't set | "If issue is dropped, then user must explicitly drop it or move out from the story or whatever. It's on the user and we don't care about this case. The story stays stuck, so user will see that he has some dropped task." · "Yes, do it." |
| D13 | The CI a gate waits for is declared per project in `.jst/`, separately for PRs into `development` and feature PRs into a story branch; empty = no gate; running CI on features is the owner's choice; jira-sdlc's own repos turn it on | "it's on the end user … to add CI to specific feature flow or not … I prefer that we add CI to the each feature … when it open at PR into the story, and it can run on each new commit … If owner decides not to add CI to its features, then it won't be." · the `.jst/` lists: "Ok," |
| D14 | Decide is written in bash + jq, both already required: no new dependency. Python3 only in the tests, as today | "Can it be done in Bash … I prefer to stay with less dependencies." · "ok" |
| D16 | No hook for user commands: no skill pre-approves `user.sh`, and one "always ask" rule makes every call a normal permission request (a prompt in a terminal, a card in the app, escalated to the user or the lead); bypass mode isn't part of the flow | "Can we just work just like we working now, that if we can run it in normal or auto mode, and if some permission request arrives, then we escalate it up to the lead or to the user?" · "yes" |
| D15 | Abandoning a story is the user's, by hand, with a written instruction (§9); no command | "Okay, I'll do it, just write an instruction" |
| Q6 | Linux and macOS only for now | "b, we'll make a total windows support later, currently only linux/macos" |

The design review's fifteen fixes are folded into §6–§15 and needed no decision.

______________________________________________________________________

## 17. Build order: by contract, additive first, old commands last

```mermaid
flowchart TB
  S0[0. Spike<br/>Jira search and resolution,<br/>GraphQL per repo, CI runs,<br/>the hook, decide's language] --> S1[1. The normative spec<br/>beside the old one,<br/>contract files]
  S1 --> S2[2. Collect, decide, act<br/>next for every issue, story read,<br/>the lock, fixtures and harness<br/>old commands untouched]
  S2 --> S3a[3a. Review record<br/>jsw/review, end to end:<br/>script, reviewer, app]
  S3a --> S3b[3b. The lander<br/>jsw/land, end to end;<br/>no reviewer run lands]
  S3b --> S3c[3c. Refresh<br/>R1 to R6, members first,<br/>refresh features]
  S3c --> S3d[3d. Story QA record and settings<br/>jsw/qa, .jst keys,<br/>fixes features, findings]
  S3d --> S4[4. advance and user.sh<br/>status reconcile, notices,<br/>narrowed allowed-tools]
  S4 --> S5[5. The app on the machine<br/>its copies deleted,<br/>story page, cutover]
  S5 --> S6[6. Old plan and gate deleted<br/>win twins retired,<br/>ancestry docs]
  S6 --> S7[7. Live test story]
```

- **Additive first:** steps 1–2 add new commands and contract files beside the old ones; nothing the app parses
  changes.
- **By contract:** each of 3a–3d changes the script, the skill and the app's parser for one record **in one issue**,
  for every kind of issue at once, so the app never sees a half-changed interface.
- **Old commands last:** `plan`, `gate` and the old verdict line are deleted in step 6, once nothing uses them.
- **Planned contracts become live with their step:** the step that builds an output (the table at the top) adds its
  source's `contract:` line, the check that produces its cases and the app's parser, and drops `planned` from its
  file, in its one issue. It may correct the planned text on the way: the file in that PR is the contract.
- Ordinary issues in sequence (the story machine doesn't carry its own rebuild); the live test story (7) is the first
  story on the new machine.

______________________________________________________________________

## 18. Out of scope, and later

- Full Windows support (item 160).
- The same "check after landing, not before" argument for the app's pairwise check between parallel **single** issues.
- A story into a release branch (D8).
- Reviewing a story before its QA instead of after (cheaper when a story review finds something; raised by the
  review, not decided).
- GitHub-side required checks, if the organisation ever moves to a paid plan: the same `jsw/review` and `jsw/qa`
  contexts become required, and GitHub itself refuses an uncovered merge.

______________________________________________________________________

## 19. The skills' part

What each skill does when its run meets a story (it was `stories.md` until JSW-93). Every state and next action is
the machine's; a skill reads it and never re-derives it from Jira links or PRs.

### What a story is

- **A Jira `Story`** (the container) whose **features are its `Subtask`s**. A piece of work that is one cohesive change
  stays a single `Task`/`Bug`; a `Story` always means this container.
- **One kind of edge, "depends on"**: B depends on A ⇔ Jira's `Blocks` link, A blocks B
  (`jira.sh issue link add <B> --blocked-by <A>`). B waits until A is merged into the story's branch. Features with no
  edge between them run in parallel, even when they touch the same files.
- **Branches** (`jira-api-reference.md` §12): the story owns `feature/<STORY-KEY>-<slug>`, a long-lived integration
  branch cut from `<PROJECT_BASE>` in the workspace and every member it touches (§4). Each feature's branch is
  cut from the story's branch **when the feature is ready** (never up front, never stacked on another feature's), and
  its PRs target the story's branch in each repo.
- **Worktrees**: each feature gets its own when it is cut; the story gets one only when every feature has merged, for
  its QA and its one landing into `<PROJECT_BASE>`.
- **Members**: a feature that needs another member grows the story into it (`repos.sh provision --add`). Hotfixes stay
  single issues; with members (JSW-149) each repo's base is its own production branch (`repos.sh`'s hotfix rule), and
  the lander lands the members' merge commits into the workspace's production through its landing PR, as for planned
  work.

### The commands

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" next <KEY> --role <your role>      # one issue's state and next action
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" story <STORY> --role <your role>   # the story, its features, waits, findings
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" advance <KEY> --role <your role>   # the script's due actions: cuts, refresh, the lander
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/repos.sh" cut <KEY> --role <your role>       # one cut, by next's answer
```

POSIX only (§13). Their formats are `contracts/repos-next.txt` and `repos-story.txt`; the states and actions are §6
and §9. `cut` on a feature cuts its branch from the latest `origin/<story branch>`, pushes it, sets its
`parentbranch`, adds `<WORKTREES_DIR>/worktree-<KEY>` and provisions the story's members, refused while `next` reads it
blocked, stopped, unknown or merged; on a story without a branch it cuts and pushes the story's (`--add "<members>"`
in those members too); on a story whose features have all merged it adds the story's worktree. It prints `cut=`,
`branch=`, `base=`, `worktree=` and `members=`; `error=` and exit 1 when refused: relay that line. `advance` does the
same cuts when the rules call for them, and more (§12). Run either from the main checkout or any worktree: neither
moves the checkout it runs in.

### Planning a story (`jira-task-assigner`)

**When to propose one.** After investigating, if the request splits into *logically different* pieces, propose a
story, including pieces that must run in sequence: an edge expresses the order. Show the proposal and ask one question
(`AskUserQuestion`; headless, the question ends the run and the reply comes as a revision): **a single issue, or a
story with these features in this order**. The proposal lists each feature (what it changes, which repos), each edge
(`B depends on A`, and why B needs A's code), and which features run in parallel. A single cohesive change is never
split to look like a story.

**Edges.** Add one only when B needs A's result to start. Don't add one because two features *might* touch the same
files: parallel features meet in the story's branch, and a conflict there goes through the conflict flow (§8). Only
when an overlap is **certain** from the issues themselves (both add a database migration, both add strings to the same
catalog) may you propose waiting, as a suggestion the user accepts or not.

**Creating it**, once the user chose a story (step 6 of the assigner, in place of 6A–6C; `<A>` is
`--assignee "$ASSIGNEE_EMAIL"` on every create, every body from a file):

1. The story: `jira.sh --role assigner issue create --project <PROJECT-KEY> --type Story --summary … --desc-file … <A>`
   (plus `--parent <EPIC-KEY>` when the request names an epic, assigner step 6) → `<STORY-KEY>`. Its description
   carries the request, the acceptance criteria and the plan (features, edges, what runs in parallel).
2. Its branch, in the workspace and each in-scope member (5D), from the main checkout:
   `repos.sh cut <STORY-KEY> --role assigner [--add "<members>"]`. No worktree yet: none is due.
3. Each feature: `issue create … --type Subtask --parent <STORY-KEY> …` → `<FEATURE-KEY>`, its description its own
   scope and acceptance criteria.
4. Each edge: `jira.sh --role assigner issue link add <B> --blocked-by <A>`. Then
   `repos.sh story <STORY-KEY> --role assigner` must list every feature in the order you meant; a feature whose
   reason names a cycle is a mistake to fix now.
5. A `PR target branch:` comment on every feature, blocked ones included (the story's branch is its base):
   `PR target branch: <story branch>. Worktree: <WORKTREES_DIR>/worktree-<FEATURE-KEY>.`, and on the story:
   `PR target branch: <PROJECT_BASE>. Story branch: <story branch>.`
6. `repos.sh advance <STORY-KEY> --role assigner` cuts every feature that is ready (its branch, worktree and
   members). The blocked ones get theirs later, from the story's branch as it is then, when `advance` runs again (the
   web app's read, or the reviewer once a feature merges).

The report (assigner step 7) lists the story, each feature with its link, the edges, `story`'s rows, each worktree
`advance` cut (its `did=` lines), and which features wait for which.

### A feature (`jira-task-executor`)

A feature is a leaf issue whose base is the story's branch. At step 1b, with a `PARENT_KEY`, run
`repos.sh next <KEY> --role executor`: **exit 3 (`state=blocked`) → stop**, quoting `blocked_by=` and `reason=` (its
branch was cut by hand ahead of its blockers; building on code that lacks them is what the order prevents). Step 2's
refresh (R3) then merges the story's branch into it, members first; the PRs target the story's branch in every repo
(`pr_base.sh` reads it from `parentbranch`).

### Reviewing (`jira-task-reviewer`)

**From a feature's worktree** the feature is reviewed as a single issue whose `<BASE_BRANCH>` is the story's branch:
the same state check (`repos.sh next`), review, record (`repos.sh record review`, on the feature's heads) and outcomes.
Landing its member pointers on the story's branch is the lander's, never the reviewer's; every Jira comment lands on
the feature. Merging stays the user's (or the app's, under its grant). When the feature's state is `merged`, also:

1. `repos.sh advance <STORY-KEY> --role reviewer`: it cuts each feature that became ready, and the story's worktree
   once every feature has merged. Name the new worktrees (its `did=cut …` lines) with the executor command for each;
   when it refuses, relay its `error=` line.
2. `repos.sh story <STORY-KEY> --role reviewer`, its lines in the report (`### Story`).
3. The story in `qa` → tell the user: QA the story in its worktree (every feature's QA plan, together: one
   `/jira-sdlc:jira-task-qa` run per plan, its note `plan=<path>` and `issue=<FEATURE-KEY>`, plus one
   `findings=<ids>` run when the story has open findings, `qa-plan.md` §4), then run the reviewer from that worktree.
   The web app does that cut and queues those runs by itself. Each run records its plan's result
   (`repos.sh record qa … --plan`): `jsw/qa` is posted on the story's heads once every plan of the round has one, and
   `JST_QA` decides whether a failure holds the Land (§10). A failed round under `required` waits for the user: a
   fixes feature (`user.sh confirm-fixes <STORY>`), a finding dismissed (`user.sh dismiss`), or "Land without
   passing QA" (`user.sh override`, with a reason). No skill runs these on its own: they are the user's.

**From the story's worktree** (`<RUN-KEY>` is the story), the state check reads layer 2 until the story's QA gate is
passed (§9):

- `planned`, `collecting`, `refresh` → no review and no verdict: report `story`'s lines (and what `advance` cut, when
  you ran it), in chat and as a plain Jira comment on the story, and stop: features are reviewed from their own
  worktrees.
- `qa`, `failed` → the story's QA isn't done: say what `next`'s action asks (QA runs, the user's confirm-fixes or
  override) and stop.
- Past the gate, the story's own branch by layer 1: no PRs yet (`in-progress`, action `review`) → open them with
  `repos.sh open-prs --title "<STORY-KEY>: <summary>" --body-file <file> --base <BASE_BRANCH>` (with members, each
  member with commits gets one, and so does the root, whose PR is the story's landing PR, merged last); the body links
  the story and lists its features. Then, and in every later state, the single-issue track on the story's branch
  against its base. The review is of the whole: integration across the features, anything that only shows when they
  combine, and the story's QA report (dimension 8) when there is one; each feature's own diff was reviewed already.

### The user's commands (`user.sh`, JSW-91)

What is the user's decision about a story or an issue is a command of its own, `user.sh` (§11,
`contracts/user-commands.txt`): `merge <KEY>` (an issue's or a feature's PRs, in the machine's order, only commits a
`jsw/review` success covers), `land <STORY>` (the story's Land: R5 first, its QA gate, then as merge; under
`JST_STORY_QA_ON_REFRESH=hold` it takes the landing hold in every layout, and its merge ends it),
`relink <B> --drop <A> | --add <A>`, `confirm-fixes`, `dismiss`, `override`, `release-hold`.

- **No skill pre-approves it**: each skill's `allowed-tools` names its own commands, and `jst-install` writes one
  "always ask" rule for it into the project's Claude settings (`permissions.ask`: `Bash(*user.sh*)`; statuscheck's
  `user_ask` row checks it), so every call is a permission the user grants: a prompt in a terminal, a card in the app,
  denied with nobody to ask.
- **A skill runs it only when the user says so** ("you merge"), never to get past a refusal; its `error=` is the
  answer. Headless, the skill stops at `merge` and lists the PRs in their order; the user merges on GitHub, or says
  "you merge".
- **Inside an app run it refuses** (`JSW_RUN` set): there the app's landing queue and its buttons are the route.

### Jira statuses: In Progress and In Review reconciled, Done never moved

The skills move `<STATUS_IN_PROGRESS>` and `<STATUS_IN_REVIEW>` as they go, and `repos.sh advance` reconciles both with
what the machine reads (`did=jira …`): a branch with no PR, or changes requested and no head moved since, is In
Progress; PRs open (a fix pushed since changes were requested too), approved,
merging or landing are In Review; a story collecting, refreshing or in QA is In Progress, except one whose own PRs are
open and only behind its base (R5, the Land's refresh): it stays In Review unless changes were requested. It moves
only out of To Do, In Progress or In Review, and only on a complete read. **Nothing moves an issue to Done**: once an
issue merges, a feature merges into its story, or a story lands, `advance` prints `notice=<KEY> ready-for-done`; Done
is the user's, by hand or by the project's automation.

### A feature that won't be built, an abandoned story

There is no "dropped" feature (D12). A feature Done in Jira with nothing merged reads `stopped code=done-not-merged`
(`closed-pr` when its PR was closed), its story stays `collecting` and names it (`waiting=B Done in Jira, nothing merged`), and a feature that depends on it stays `blocked`. To go on without it, the user takes it out of the story in
Jira (deletes the sub-task, or converts it to a standalone issue); a dependency on an issue outside the story stays
`blocked` until the user removes the link: in Jira, or `user.sh relink C --drop B`.

**Abandoning a story** is the user's, by hand (D15); the machine has no command for it:

1. Close the story's open PRs in every repo: the features', the story's own and any landing PR (don't merge them).
2. In Jira, move the Story and its open sub-tasks to Done, with a comment on the Story saying it was abandoned and why.
3. Optionally delete the story's branches (`feature/<KEY>-…` in the workspace and each member) and remove its
   worktrees (`git worktree remove`).
4. If the story holds the landing lock (`JST_STORY_QA_ON_REFRESH=hold`: other landings are refused, naming it),
   release it with a reason: `user.sh release-hold <KEY> --reason <text>`. Once the story reads closed, the next
   `advance`, or the next landing the hold refuses, releases it too; `JST_QA_HOLD_TTL` is the backstop.

The machine then reads the story as **closed without landing** (`stopped code=done-not-merged`: Done in Jira, no PR
open, none merged), once: nothing waits on it, and `advance` does nothing on it.
