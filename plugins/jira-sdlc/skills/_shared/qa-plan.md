# The QA plan and the QA report

<!-- contract: qa-markers (contracts/qa-markers.txt): the jira-sdlc web app parses it -->

Three skills share this file. `jira-task-executor` writes the plan (its step 7d),
`jira-task-qa` follows it in a browser and writes the report, and
`jira-task-reviewer` judges both (its dimension 8). The lines marked **contract**
are also read by a caller that runs these skills headless (the jira-sdlc web app
queues a QA run when an executor run names a plan, and passes the report to the
reviewer), so their wording is exact: rewording one breaks that caller silently.

```
executor → QA plan (committed with the change) → jira-task-qa → report.md → reviewer (diff + report)
```

The point of the split: QA runs on a cheaper model that has never seen the code, and
follows exact steps instead of judging the change, while the reviewer spends its
stronger model on the diff, the design and the risks. The executor is not the only
judge of its own test plan: QA checks the plan's coverage before it starts, and the
reviewer judges the plan as well as the code.

## 1. When there is a plan

The executor writes a plan when the change has anything a person would check in a
browser: a page, a form, a flow, text or a state the UI shows. A change with none
(backend only, docs, scripts, configuration) gets no plan, and the executor's run
report says why (§3). The reviewer may disagree with a `QA: none`.

## 2. The plan's path and format

**Path (contract):** `docs/qa/<KEY>.md` in the repo whose UI it checks. With member
repos, in that member (`<member>/docs/qa/<KEY>.md`), one plan per issue even when
the change spans members; it is committed on the issue branch with the change,
before the PR opens. A revision that changes the UI updates the plan in the same
commit set.

**Format.** Five sections, in this order:

```markdown
# QA plan: <KEY> — <issue summary>

## Instance

- N: <N> (`./stack status --instance auto`'s first line in the worktree, or the project's own way to run it)
- URLs: frontend <url> · api <url>        # by the names `./stack status --instance N` prints
- Start: `./stack start --instance auto --kind issue`   # or the project's own command
- Login: none on loopback | <how, without a secret value>

## Setup

1. <a command or a UI action that creates the data the steps need, and what it should print>

## Steps

| # | Do | Expect | Evidence | Touches |
| -- | -- | -- | -- | -- |
| 1 | open <exact URL> | the heading reads "<exact text>" | screenshot | `frontend/src/pages/Setup.tsx` |
| 2 | click the "<exact label>" tab | <exact text or state> | screenshot, console | `frontend/src/…` |

## Coverage

| Done when | Steps |
| -- | -- |
| <criterion 1, quoted from the issue> | 1, 2 |
| <criterion 2> | 3 |
| <criterion 3 — not a browser check> | none: covered by <the tests that do> |
```

How to write it, for a model that has never seen the code:

- **Exact, not described**: the full URL, the button's or tab's visible label, the
  field and the value to type, the text expected word for word (or the number, the
  colour name, the state: "disabled", "3 rows"). "Check the page looks right" is not a
  step: nobody can fail it.
- **One action and one check per step**, so a failure names one thing.
- **Data comes from Setup**, never from what happens to be in the database: a step
  that needs a project, an issue or a run gets it from a Setup command or an earlier
  step. Setup acts on the instance only (its API, its database, its folder), never on
  the main checkout, a remote service, git, Jira or GitHub.
- **Evidence** per step: `screenshot` (the default), `console` (the console's errors),
  `network` (failed requests), or a response or a log line to quote.
- **Touches**: the files or folders the step exercises (paths from the repo root,
  globs allowed). A rerun after a revision reruns the steps whose `Touches` the diff
  changed (§5); leave it empty and the step reruns every time.
- **No secret anywhere**: no token, password or key in the plan, and no step that
  shows one (a secrets form's value, a token page). Name an env variable, never its
  value.
- **Coverage**: every "Done when" criterion of the issue gets a row, in the issue's
  words. A criterion a browser can't check says which tests or commands cover it
  instead (`none: covered by …`): that is coverage, not a gap.
- **Step numbers are stable** across revisions: add new steps at the end, and mark a
  dropped one `removed` rather than renumbering, so a rerun can carry results over.

## 3. The executor's report line (contract)

The executor's run report (its final message and its Jira comment) carries exactly one
of these, on a line of its own:

- `QA plan: <path from the worktree root>` (e.g. `QA plan: web/docs/qa/PROJ-123.md`)
- `QA: none, because <reason>`
- `QA: owed, because <reason>`: the run stopped before writing its plan (at its context
  limit, or on failing tests) on work a browser would show. QA is still owed: it never clears
  "QA required" as a `QA: none` does

## 4. The QA run's note (contract)

`/jira-sdlc:jira-task-qa` with a note of `key=value` lines, each optional (a run by
hand passes none):

| line | means | default |
| -- | -- | -- |
| `plan=<path from the worktree root>` | the plan | `docs/qa/<KEY>.md` at the root, then in each member |
| `issue=<FEATURE-KEY>` | a story's final QA (`stories-spec.md` §19): run in the story's worktree, the plan is this feature's, so its "Done when" criteria are this issue's, read in its place; the run records its result as this plan's (`repos.sh record qa … --plan <FEATURE-KEY>`, JSW-90) | `<KEY>`, the worktree's own issue |
| `findings=<comment ids>` | a story's QA round's `findings` plan (JSW-90): no issue, no plan file; each of the story's open findings is one step (reproduce it; expect it gone), recorded as `--plan findings` | none |
| `evidence=<absolute dir>` | where the evidence and `report.md` go | `${TMPDIR:-/tmp}/jira-task-qa/<KEY>-<UTC stamp>/` |
| `previous=<absolute dir>` | a rerun after a revision: the previous QA run's evidence folder (its `report.md`) | none: a full run |
| `since=<sha>` | the commit the previous run checked | none: a full run |

`previous=` and `since=` come together; one without the other is a full run, said in
the report.

## 5. What a rerun reruns

With `previous=` and `since=`: find the repo that has `<sha>` (the root, then each
member: `git -C <repo> cat-file -e <sha>^{commit}`) and read
`git -C <repo> diff --name-only <sha>`. Rerun a step when any of these holds, and
carry the rest over:

- its `Touches` matches a changed file, or it has no `Touches`;
- the plan changed it since `<sha>` (the plan's own diff), or it is new;
- the previous report has it as `fail` or `couldn't perform`, or doesn't have it.

A carried step keeps its previous result, its line says `carried`, and its evidence
files are copied into this run's folder. Setup always runs again. `<sha>` in no repo,
or no readable previous `report.md` → a full run, said in the report.

## 6. The QA report (contract)

The QA run's final message and `<evidence>/report.md` are the same text, **on every
ending**: the skill makes the evidence folder before anything else, so `report.md` exists
after an early ending too (a healthcheck stop, no plan, `QA NOT NEEDED`, an instance that
didn't come up). A caller can always read the outcome from `<evidence>/report.md`'s last
line. An early ending's report is its header line, one line saying why, and the marker.

```markdown
# QA report: <KEY> — <plan path, or "no plan"> @ <short sha of the repo holding the plan>

Instance <N>: <frontend URL> · <full run | rerun since <sha>: steps 2, 5 rerun, the rest carried>

## Coverage

| Done when | Steps |
| -- | -- |
| <criterion> | 1, 2 |
| <criterion> | GAP: no step covers it |

## Steps

1. pass — <what was seen> — evidence: step-1-1.jpg
2. fail — expected "<expected>", saw "<seen>" — evidence: step-2-1.jpg, console.txt
3. couldn't perform — <the reason: the element wasn't there, the page didn't load> — evidence: step-3-1.jpg
4. pass — carried from <previous dir>: <what it saw then> — evidence: step-4-1.jpg
5. couldn't perform — it would show a secret — evidence: none

## Evidence

<the folder> · qa.gif (or: frames only, ImageMagick not installed) · console.txt · network.txt

QA FAILED 1/4: step 2 expected "<expected>", saw "<seen>"
```

Each step line is exactly `<n>. pass|fail|couldn't perform — <what was seen, or the reason> — evidence: <file names, or none>`,
with `—` (space, em dash, space) between its three parts, every time it is quoted. A step
with no evidence file (a step that couldn't be performed before anything showed, the
secret case) says `evidence: none`. A `removed` step gets no line. Then **one marker line, last**, with `<n>` the plan's
step count, `removed` steps not counted (0 when no plan was read), and nothing after it:

| marker | when |
| -- | -- |
| `QA PASSED <n>/<n>` | every step passed (carried passes count) and every criterion is covered |
| `QA FAILED <failed>/<n>: <first failure>` | any step failed: wins over the rest |
| `QA INCOMPLETE <done>/<n>: <reason>` | no failure, but a step couldn't be performed, a criterion has no step, the instance didn't come up, or no plan was found; `<done>` = the steps that passed |
| `QA NOT NEEDED: <reason>` | the plan, or the executor's latest run report, says `QA: none, because <reason>` |

**`fail` and `couldn't perform` are kept apart**, because the reviewer reads them
differently. `fail`: the step was done and the page showed something other than
`Expect`. `couldn't perform`: the step couldn't be done (the element wasn't found, a
click did nothing after a retry, the page didn't load, it would show a secret, the
plan's step is ambiguous). A flaky UI under a cheap model produces the second, and it
is not a bug in the change.

## 7. Evidence

In the evidence folder, nothing else:

- `step-<n>-<k>.jpg` (or `.png`): Claude in Chrome's own screenshots, saved to disk by
  its screenshot action and copied here. Never a browser download (a download can wait
  on a person's approval).
- `qa.gif`: built from the step screenshots in step order when ImageMagick is
  installed (`convert`, or `magick`); without it, the frames only, said in the report.
- `console.txt`, `network.txt`: the console errors and the failed requests seen, as
  text: method, URL without its query string, status. Never a header, a cookie or a
  request body.
- `report.md`: the report.

**No secret in the evidence**: no screenshot of a token, a password, a key or a secrets
form's value. A step that would show one is
`<n>. couldn't perform — it would show a secret — evidence: none`.

## 8. The reviewer's note (contract) and how it reads the report

A reviewer run's note may carry `qa-report=<absolute path to report.md>`, when a QA
report exists for the head under review; a human may point at one in the note too.
Without one, the reviewer reviews as before.

With one, the reviewer reads the report and the plan it names, and judges, under
dimension 8 (QA):

- **The plan**: does it cover every "Done when" criterion of the issue, are its steps
  the ones that show the criterion met (not just that a page loads), is a criterion
  marked `none: covered by …` really covered by those tests? A `QA: none, because …`:
  is the reason right, or does the change show in a browser after all?
- **The report**: a `fail` is a finding to weigh against the diff, not an automatic
  rejection: is it the change, the plan's wrong expectation, or the instance's data? A
  `couldn't perform` is not a failure: say which steps a human should check. A `GAP` is
  a plan finding. A report older than the head under review (its sha in the header)
  doesn't cover what was pushed since: say so.
- **Its own clicking**: none. The reviewer doesn't redo the steps QA performed; it
  reads the evidence it needs (a screenshot named on a failing line).

The findings go in the canonical report's `### What I reviewed`, like any dimension's.
