#!/usr/bin/env bash
# repos.sh — the set of repos an issue's work spans, behind one front door.
#
# A project is one repo (the "single" strategy) or a parent repo holding member
# repos as git submodules (the "submodules" strategy). The skills call this
# script for repo work and act on its output; which strategy applies, and what
# it means for each verb, lives in strategies/<name>.sh. A single-repo project
# is a set of one, so the same skill sentence covers both. Design:
# https://sdlctools.github.io/plugins/docs/submodules/repos-sh
#
# Usage: bash repos.sh <verb> [--branch <b>] [--state all|open] [--base <b>]
#                              [--check] [--add <path>] [--title <t>]
#                              [--body-file <f>]
#        bash repos.sh cut <KEY> --role <role> [--add <paths>] [--base <b>]
#        bash repos.sh next|story|advance <KEY> --role <role>
#        bash repos.sh refresh [<KEY>] --role <role> [--at R1|R2|R3|R4|R5|R6] [--qa keep|again]
#        bash repos.sh record review approved|changes-requested [<KEY>] --role <role>
#        bash repos.sh record qa passed|failed|incomplete [<STORY>] --role <role> [--plan <KEY>|findings]
#        bash repos.sh record qa override [<STORY>] --role <role> --reason <text>
#        bash repos.sh record finding [<KEY>] --role <role> --text <text>
#        bash repos.sh dismiss <STORY> --role <role> --finding <id> --reason <text>
#        bash repos.sh fixes <STORY> --role <role> [--findings <ids>] [--leave-out <ids>] [--part <n>]
#        bash repos.sh release-hold <STORY> --role <role> --reason <text>
#        bash repos.sh merge <KEY> --role <role> [--land]                  (the user's: user.sh merge, user.sh land)
#        bash repos.sh relink <B> --role <role> (--drop <A> | --add <A>)  (the user's: user.sh relink)
#        bash repos.sh land <KEY> --role <role> | land --check --commit <sha> [--base <b>]
#        bash repos.sh lease take|clear|show [--holder <h>]
#        bash repos.sh playground <name> [--base <b>]                     (from the main checkout)
#        bash repos.sh diff [--fetch] [--base <b>]
#        bash repos.sh to-issue <KEY> <slug> [--push]                     (in a playground's worktree)
#        bash repos.sh deliver --branch <b> --title <t> --body-file <f> [--base <b>] [--draft]   (from the main checkout)
#
# A story (JSW-72) is a Jira Story whose features are its Sub-tasks, ordered by
# Jira's "Blocks" links (B depends on A: A blocks B). Each feature's branch is
# cut from the story's branch, and its PRs target it; the story lands into its
# own base once every feature has merged. The base of every verb follows one
# rule: --base, when it names an issue branch (feature/<KEY>-…, hotfix/<KEY>-…,
# a story's), is the base of every repo in the set — the story's branch has the
# same name in the workspace and in each member it touches — and so is the
# root's branch.<--branch>.parentbranch when there is no --base and it names
# one (a feature's worktree, as cut leaves it). Otherwise the root's base is
# --base (default the root's base, its stack.d/stack.conf's BASE_BRANCH,
# JSW-148, JSW-151) and each member's is its own (the member's own stack.d/stack.conf).
# A hotfix (--branch hotfix/<KEY>-…, JSW-149) is based on production in every
# repo: the root's production branch (--base, when given, must name it for
# open-prs), each member's its own document's production: provision --add cuts
# from it, open-prs targets it, sync merges it.
#   strategy  which strategy applies — key=value lines:
#               strategy=single|submodules
#               root=<project root>
#               members=<paths, space-separated; empty for single>
#               pinned=<top-level submodules that aren't members>
#   list      one row per repo in the set, root first — tab-separated, with a
#             header: repo role initialized slug base branch dirty ahead.
#             Local facts only: no network.
#   prs       every PR whose head is --branch (default: the root's current
#             branch), in every repo of the set — tab-separated, with a header:
#             repo slug pr state base url. One row per PR; `none` when a repo
#             has none; `error` when it couldn't be looked up (exit 4). --state
#             open keeps only OPEN ones. The query is the one rule for reading
#             PRs (JST-310): --head is the bare branch name, every state, no
#             --base — `gh` answers a filter that misses with `[]`, not an
#             error, so a narrowed query reads an open PR as none — and an
#             empty answer is asked twice before it counts as none.
#   resolutions  the conflict-resolving merges on origin/--branch its base
#             lacks, per repo, newest first — tab-separated, with a header:
#             repo commit by files. A merge whose parents, merged again,
#             conflict; by is agent (a Conflict-Resolved: trailer, the
#             executor's resolve mode) or hand; files what it resolved.
#             An `error` in by (and its reason in files) when a repo can't be
#             read: exit 4. The reviewer's resolution review keys on them.
#   since     does an approval at --commit still cover origin/--branch in
#             --repo (. for the root)? verdict= (approved: nothing since, or
#             only clean merges of the base; resolution-review: the rest are
#             resolutions rows; full: a commit or another merge, or the branch
#             doesn't contain --commit — a rebase, a force push; error: exit 4),
#             reason=, then TSV commit kind: resolution, base-merge (its tree
#             is the clean merge's), merge (another branch, an octopus, or a
#             clean merge with edits of its own) or commit, oldest first.
#   conflicts does --branch merge with its base, and with each --against
#             branch? A dry run (git merge-tree --write-tree: no worktree or
#             index touched) of origin/--branch against origin/<base> (after a
#             fetch) and against each origin/--against, in each repo of the
#             set — tab-separated, with a header: repo against result files
#             sensitive recipe. against is origin/<base> or the other branch;
#             files are space-separated, `-` when none, an error's reason for
#             `error`. sensitive: the conflicted files a human resolves, grant
#             or not (.jst/, stack, stack.d/, .github/workflows/, migrations,
#             .gitmodules, credentials);
#             recipe: <recipe>:<path> for the ones a mechanical recipe resolves
#             (gitlink: a member pointer one side's commit contains;
#             migration-number: both sides added a numbered migration at one
#             path) — never also sensitive.
#             result: clean (merges clean; against the base, it also contains
#             it), behind (against the base only: merges clean, lacks it),
#             conflict (the files named), gitlink (the only conflicted paths
#             are member pointers, one side's commit containing the other's:
#             git fast-forwards them, GitHub calls it a conflict), error (git
#             older than 2.38, a fetch failure, a branch missing from the root's
#             origin, a member not checked out — never clean). A member whose
#             origin lacks --branch takes no part (no rows), and an --against
#             branch a member's origin lacks is no row either. --against may be
#             repeated, or list several (space- or comma-separated).
#   land      the lander (JSW-88, machine/land.sh): `land <KEY> --role <role>`, once every member PR of
#             KEY's set has merged (next: state=landing), moves the workspace's member pointers to their
#             merge commits in plumbing (no worktree, no checkout), as one commit on the root's issue
#             branch, the head of its landing PR (opened when there is none), posts jsw/land on it; that
#             PR merges last. Re-lands when the branch moved; one landing at a time per project. A single
#             repo: nothing to land. contracts/repos-land.txt is the format. `land --check --commit
#             <sha>` instead: is <sha> a lander commit, by the rule (covers= the commit a review covers).
#   provision put each member whose issue branch (--branch) is on its origin
#             onto that branch, with branch.<b>.parentbranch set to the
#             member's base inside the member's own git directory (a worktree's
#             members have their own); the rest stay pinned at their gitlinks.
#             --add <paths> (space- or comma-separated) first creates the issue
#             branch in each of those members from origin/<base> and pushes it
#             (a hotfix's: origin/<the member's production branch>):
#             the assigner's in-scope members, or the executor's scope growth.
#             Every listed path must be a member. A feature's member whose
#             origin lacks the story's branch gets it first, from the member's
#             own base (the story grows into that member). Idempotent.
#   sync      merge origin/<base> into each member on the issue branch. Stops
#             at a conflict (conflict=, files=; exit 1) and leaves it for the
#             user. The root's own merge is the skill's (its .jst/ recovery).
#   push      push every repo on the issue branch with work its origin lacks:
#             members first, the root last, under push.recurseSubmodules=check.
#   open-prs  open one PR per repo that needs one — a single repo: the root,
#             into --base; with members: each member with commits ahead of its
#             base, and the root when it has commits of its own (its PR merges
#             last, after the lander: JSW-88) — and when no member takes part
#             (no commits ahead, no PR on the branch), the root's PR alone.
#             --title and
#             --body-file are the model's; with members, a PR-set section is
#             appended and kept current in every open PR of the set.
#   cut       bring a story node to what the machine says is due (JSW-72; next's answer, JSW-93), from any
#             checkout of the project. <KEY> a feature (a sub-task; a Story, Task or Bug under an Epic is no feature, JSW-75): cut its branch from
#             origin/<story branch> (pushed), set its parentbranch, add its
#             worktree (<WORKTREES_DIR>/worktree-<KEY>) and provision it with
#             the members the story's branch is on; refused while next reads it
#             blocked, stopped, unknown or merged. <KEY> a story without a branch: cut and
#             push it from origin/<--base, default the root's base> in the
#             root, and in each --add member from that member's own base (no
#             checkout needed). <KEY> a story whose features have all merged
#             (qa, landing): add its worktree, the final QA's and the landing's.
#             key=value lines cut, branch, base, worktree (empty when none is
#             due) and members; error=<reason> and exit 1 when refused.
#   next      the story machine (stories-spec.md §5, §6, §12; machine/): one issue's state and next
#             action, for every kind of issue (a single issue, a story's feature, a story), read in full
#             every time — one Jira search, one fetch and one GraphQL query per repo, an Actions read per
#             open head a declared CI gate rules on. key=value lines (key, kind, story, branch, base,
#             state, action, who, code, from, refresh, behind, blocked_by, notice, reason), then the repos
#             as TSV (repo slug pr state base head review ci). Exit 0 a complete read, 3 blocked (the
#             executor's guard: don't start), 5 stopped, 4 unknown (no write on it), 1 refused (error=).
#             contracts/repos-next.txt is the format.
#   story     a story, its features (TSV, dependency order), what it waits for (waiting=) and its open
#             findings (finding=): contracts/repos-story.txt. Exit 0, 4 unknown, 1 not a story.
#   advance   collect, decide, then under the story's lock (refs/jsw/lock/<STORY> on origin) every due
#             who=script action this step of the build has: cut the story's branch, cut a ready feature
#             (branch, worktree, members), cut the story's worktree for QA (from origin's story branch),
#             correct a feature's parentbranch cache from Jira. did= / remains= / state= lines
#             (machine/act.sh), and runs the lander for an issue (or a feature) in state landing, and refresh
#             where the rules ask the script for it (R1 before a cut, R2 a feature behind its story's branch,
#             R4 the story, before QA; R5, before it lands, is land's). Never in a worktree a run has leased.
#   refresh   merge a branch's parent into it (stories-spec.md §7, §8; machine/refresh.sh): a feature's from its
#             story's branch, a single issue's and a story's from development (each member from the commit
#             development's workspace records for it), members first, in plumbing (no worktree), each push
#             leased (a branch with nothing of its own moved, never merged); the verdict re-posted on the new
#             head ("kept over a clean refresh of <sha12>", an approval or changes requested). A real
#             conflict pushes nothing anywhere (result=conflict, files=, sensitive=); on a story it creates its
#             refresh feature (result=refresh-feature, feature=), once. <KEY> defaults to the root's branch's key;
#             --at the point that asks (R6, by hand, by default; the executor's first step passes R3, which a
#             single issue or a story skips: they are refreshed at gates). Never under a run's lease
#             (result=held, exit 1). result=, refreshed=, kept=, reason=; exit 0, 1 held or refused, 4 unknown.
#   lease     a run's lease on the worktree it works in: take (refused while another run holds a
#             fresh one), clear, show. advance honours it (machine/lock.sh).
#   record    record review approved|changes-requested [<KEY>]: the reviewer's verdict as the jsw/review
#             commit status (stories-spec.md §10, contracts/record-review.txt), posted on every open PR head
#             of KEY's set (default: the key of the root's current branch), each the HEAD checked out here,
#             under the story's lock. Its description names the run: JSW_RUN (the web app's run) → app:<id>,
#             else CLAUDE_CODE_SESSION_ID → session:<id>. recorded=<repo>#<pr> <sha12> <state> <createdAt>
#             per status, record=<description>; the lock's release keeps what it posted
#             (refs/jsw/posted/<STORY>), so a read that doesn't show it yet is unknown. Exit 0; 1 error=
#             (refused, or a post failed); 4 unknown read (nothing posted).
#             record qa <passed|failed|incomplete> [<STORY>] [--plan <KEY>|findings] (JSW-90, stories-spec.md
#             §9, §10, contracts/record-qa.txt): a story's QA round as the jsw/qa commit status on each head of its
#             set (the root's story branch, each member's that has commits development lacks), each the HEAD
#             checked out here (the story's worktree). With --plan, one run's result for its plan (a feature's
#             docs/qa/<KEY>.md on the story's branch, or the open findings), kept in the machine's record of the
#             round (refs/jsw/qa/<STORY>, keyed on the heads); the status is posted once every plan of the round has
#             one (failed, else incomplete, else passed), and `waits=` names the plans left until then. Without it,
#             the whole round at once. Under the story's lock; a re-run records nothing twice (the same result on
#             the same heads: `exists`). story=, round=, plan=, waits=, recorded=<repo> <sha12> <state>
#             <createdAt|exists> per head, record=<description>.
#             record qa override [<STORY>] --reason <text>: the QA override, the user's ("Land without passing QA":
#             user.sh override calls it, nothing else may): a jsw/qa success naming the reason on the exact heads,
#             and the reason on the story as a comment (comment=), each once.
#             record finding [<KEY>] --text <text>: a problem a run noticed outside its own feature, as a comment on
#             the story (its first line `Finding: <text>`; KEY a feature names its story), once (finding=<id>
#             created|exists). It never fixes, reopens or creates anything (contracts/story-findings.txt).
#   dismiss   dismiss <STORY> --finding <id> --reason <text>: the user's (user.sh dismiss calls it): an open finding
#             dismissed, recorded on the story (`Finding dismissed: <id> · <reason>`), never checked again; once
#             (dismissed=, comment=).
#   fixes     fixes <STORY> [--findings <ids>] [--leave-out <ids>] [--part <n>]: the user's confirm-fixes (user.sh
#             confirm-fixes calls it): a failed QA round's fixes feature, a sub-task "Fixes: round <n>" (part <n>
#             when the user splits the round's findings), created once (keyed on the story, the round and the
#             part, recorded as refresh features are), with the open findings in it (all of them, or --findings,
#             less --leave-out), taken on the story (`Findings taken: <ids> · into <KEY>`). Only from state failed;
#             under JST_QA=required, past JST_STORY_QA_ROUNDS the story is stopped and nothing is automatic
#             (under reported a failure never holds, so neither does the limit). A part after the first (--part
#             <n>) is confirmed while the round's first part is open. A re-run takes only what the feature's
#             description lists (`Findings: <ids>`). story=, round=, fixes=<KEY> created|exists, findings=, comment=.
#   release-hold  release-hold <STORY> --reason <text>: the user's (a stopped or abandoned story, user.sh calls
#             it): the story's hold on the landing lock (JST_STORY_QA_ON_REFRESH=hold) released, the reason on the
#             story first (`Releasing the landing hold (user): <reason>`), then `Landing hold released (user):
#             <reason>` only once it is (a refused release leaves none), each once. story=, released=, comment=
#             (the released line's), or hold=none when nothing is held. A hold also ends when its story lands or closes, or after
#             JST_QA_HOLD_TTL.
#   merge     merge <KEY> [--land]: the user's merge (user.sh merge, user.sh land; machine/merge.sh, JSW-91): KEY's PR
#             set merged in the machine's order (members, the lander, the root's last), each pinned to a head a
#             jsw/review success covers, on a complete read, under the landing lock; --land, a story's Land: R5 first
#             (JST_STORY_QA_ON_REFRESH's hold in every layout), its QA gate, then as merge. Refused unless user.sh runs
#             it (JSW_USER_SH: no skill pre-approves user.sh) or the app's confirmed entry does (JSW_ENTRY, below).
#             contracts/user-commands.txt is the format.
#   relink    relink <B> --drop <A> | --add <A>: the user's (user.sh relink): B's dependency on A (Jira's "Blocks").
#   remove-check  is this worktree safe to delete? One row per repo (the root
#             and every checked-out member): ok, dirty (uncommitted or
#             untracked work), unpushed (commits on no remote, on a branch
#             the removal would lose: the worktree's own, or every branch of
#             a member checked out only here), or unknown;
#             then safe=yes|no (exit 0|1). A commit on no remote is still ok
#             when it is the head of a merged PR, or an ancestor of it: a
#             squash merge leaves exactly that behind. It deletes nothing —
#             `git worktree remove` (with --force, when members are checked
#             out) is the human's.
#   playground  playground <name> (JSW-120; _playground.sh): a worktree with no issue, from the main checkout:
#             <WORKTREES_DIR>/worktree-playground-<name> on playground/<name> cut from origin/<base> (--base, default
#             the root's base), and in every member playground/<name> from origin/<its own base>. With a ./stack that
#             follows the stack contract 4, its `./stack clone <name> --base <base>` makes all that and records its
#             instance (STACK_WORKTREES_DIR=WORKTREES_DIR), its last line read; a project with no ./stack, git here, with
#             no instance; one whose ./stack is under an older contract is refused (regenerate it: /stack:build). Then
#             jira-sdlc's part: each repo's parentbranch its base, the project's local env, and the instance: with a
#             stack, `./stack start --instance N` (JSW-133: no hook for a stack project); without one, the project's
#             .jst/bootstrap.sh (JST_ISSUE_KEY empty; its output on stderr). Nothing
#             pushed, no PR, no Jira. playground=, branch=, base=, worktree=, members=, instance= (- when none),
#             bootstrap= (ok, failed, absent, skipped: the clone failed), urls= (the start's {"instance": N, "urls": …}
#             line, or the bootstrap's {"urls": …}, - when none). Exit 0; 3 made, but not ready (reason=: the clone,
#             the start or the bootstrap failed); 1 refused
#             (error=, nothing made): an invalid name, the worktree already there, an older stack, the clone refused (its reason: the
#             branch already in a repo or on an origin, no free instance), not the main checkout. Removing it: the
#             stack's ./stack discard (the app's Discard runs it).
#   diff      diff [--fetch] [--base <b>]: what this worktree changed, per repo (the root, then each checked-out
#             member), against origin/<its base> (--base, else its branch's parentbranch, else the set's base).
#             One block per repo, key=value: repo=, branch=, base=, changed=yes|no, ahead=, behind=, then
#             commit=<sha> <subject> per commit ahead (newest first), file=<status>\t<path> per file changed since the
#             merge base, uncommitted=<XY> <path> per `git status --porcelain` line (the root's member pointers and
#             untracked .jst/ left out). --fetch fetches each base first. Read-only. A repo it can't read is
#             repo= then error= (exit 4), never "no changes".
#   to-issue  to-issue <KEY> <slug> [--push]: a playground becomes an issue's worktree: playground/<name> renamed in
#             place to feature/<KEY>-<slug> in every repo (branch -m keeps its parentbranch, the base), members
#             first; --push then pushes each with -u, members first, the root last. Refused (error=, exit 1, nothing
#             renamed) unless the root and every member are on the same playground/* branch, each clean, and the
#             target exists nowhere (locally or on any origin; exit 4 when an origin can't be read). Never merges or
#             rebases; the instance's claim stays (it is the checkout's path). from=, branch=, base=, renamed=,
#             pushed=; a failed push: those, then error= (exit 1).
#   deliver   deliver --branch <b> --title <t> --body-file <f> [--base <b>] [--draft] (JSW-132): the stack plugin's
#             local branch (stack/survey, stack/build or stack/release, JSW-143; no other: it never pushes, its host
#             delivers), pushed and given a PR, with jira-sdlc's credentials (gh.sh), from the main checkout. Per repo, members first: each submodule
#             whose pointer the branch moved (since it left origin/<base>: their merge base) to a commit its own <b>
#             holds and its base lacks (that <b>, into its own base; a commit its origin holds moves the pointer alone;
#             one neither holds, or a submodule outside MEMBERS whose commit its origin lacks, is refused before
#             anything is pushed), then the root (into --base, default the root's base; pushed under
#             push.recurseSubmodules=check). A repo whose checkout records no base yet (a first survey, JSW-148) goes
#             into the base its <b>'s own stack.d/stack.conf records (and with the members it records); neither → refused. A <b> with no commit origin/<base> lacks is refused (nothing to deliver).
#             Origin's <b>, when the local one contains it, is fast-forwarded; when they diverged it is replaced
#             (--force-with-lease) only when no PR from it is open and its tip is a merged or closed PR's head (a past
#             delivery), else refused: an open PR's commits come first, and a branch pushed any other way is someone's.
#             An open PR into the base is kept (the push updated it); otherwise one is opened, a draft with --draft.
#             A stack/build whose ./stack is under contract 4 first gets a commit removing the .jst hooks it tracks
#             (bootstrap/teardown .sh/.ps1, JSW-137: deliver_hooks), so the root's PR carries it; none tracked → none.
#             branch=, base=, removed=<paths> (only when that commit was made), then TSV repo slug pr action url
#             (action created|exists), members first, the root last.
#             Exit 0; 1 refused or failed (error=, after the rows of the repos already delivered: the failing one and
#             the rest untouched); 4 a repo's PRs unknown (error=, nothing of it pushed); 2 a usage error (any other
#             branch: an issue's is push and open-prs').
#
# The strategy comes from MEMBERS in the project's stack.d/stack.conf (the stack
# plugin's, stack contract 4; JSW-151): the submodule paths that take part in
# issues. none → single, whether or not the project has submodules (unlisted ones
# stay pinned); a list → submodules; no valid stack.conf → refused (exit 2).
#
# Exit 0 — ok.
# Exit 1 — land refused (result=refused), or land --check found no lander commit.
# Exit 2 — usage error (message on stderr, nothing on stdout), or MEMBERS
#          is invalid or unreadable: stdout then ends with an `error=<reason>` line, which
#          statuscheck's repo_strategy row relays.
# Exit 1 — also: cut refused (error=).
# Exit 3 — playground made the worktree, but it isn't ready (reason=); next's blocked has its own.
# Exit 4 — prs couldn't look up at least one repo, conflicts or
#          resolutions couldn't read at least one row (an `error` row),
#          or since couldn't read the branch (verdict=error): unknown, never
#          none.
#
# POSIX only (stories-spec.md §13): its win/ twin was retired with the old plan and gate (JSW-93); statuscheck on
# Windows says the story machine isn't supported there yet (backlog item 160).
#
# contract: repos-conflicts (contracts/repos-conflicts.txt): conflicts: read by jira-sdlc-web core/conflicts.py (parse_conflicts, read_conflicts, check_project, refresh).
# contract: repos-next (contracts/repos-next.txt): next: read by jira-sdlc-web core/machine.py (parse_next, read_next: kept per issue, JSW-92).
# contract: repos-story (contracts/repos-story.txt): story: read by jira-sdlc-web core/machine.py (parse_story, read_story: the story page and its steps, JSW-92).
# contract: record-review (contracts/record-review.txt): record review posts it; read back by the machine (machine/facts.jq review_of) and by jira-sdlc-web core/records.py (core/machine.py parse_record).
# contract: repos-land (contracts/repos-land.txt): land, land --check: run by repos.sh merge, never parsed by the app (JSW-92).
# contract: repos-merge (contracts/repos-merge.txt): merge through the app's landing (its entry): read by jira-sdlc-web core/landing.py (parse_merge, land).
# contract: user-entry (contracts/user-entry.txt): every user command through the app's confirmed entry (JSW_ENTRY, the guard's user_entry): read by jira-sdlc-web core/entries.py (parse_command), core/landing.py (parse_merge).
# contract: record-land (contracts/record-land.txt): land posts it on its commit; read by jira-sdlc-web core/machine.py (parse_record).
# contract: record-qa (contracts/record-qa.txt): record qa posts it (machine/qa.sh); read back by the machine (machine/facts.jq qa_of) and by jira-sdlc-web core/machine.py (parse_record).
# contract: story-findings (contracts/story-findings.txt): record finding, dismiss and fixes write its lines on the story (machine/qa.sh); read by the machine (machine/facts.jq findings_of) and by jira-sdlc-web core/machine.py (parse_finding, through parse_story's finding=).
# contract: repos-remove-check (contracts/repos-remove-check.txt): remove-check: read by jira-sdlc-web core/instance_ops.py (wipe, unsafe_rows).
# contract: repos-resolutions (contracts/repos-resolutions.txt): resolutions, since: not run by the app; the reviewer reads them (skills/_shared/resolution-review.md, jira-task-reviewer step 3a).
# contract: repos-sync (contracts/repos-sync.txt): sync, push: read by jira-sdlc-web core/merge_screen.py (parse_values, _sync, save).
# contract: repos-playground (contracts/repos-playground.txt): playground: read by jira-sdlc-web core/playgrounds.py (parse_playground; New playground's make, core/instance_ops.py make_playground, JSW-122).
# contract: repos-diff (contracts/repos-diff.txt): diff: read by jira-sdlc-web core/playgrounds.py (parse_diff, changes: a playground's page and its Discard's confirm, JSW-122).
# contract: repos-deliver (contracts/repos-deliver.txt): deliver: read by jira-sdlc-web core/setup_runs.py (parse_deliver, deliver: a stack skill's branch at its run's end, JSW-132).
# contract: repos-to-issue (contracts/repos-to-issue.txt): to-issue: the assigner's playground mode runs it (JSW-121), and the web app's Convert to issue does, through that mode (JSW-123).
# A change to a contract's output is a change to both members (this plugin and jira-sdlc-web), made in one issue, with its file.

set -u
SC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$SC_DIR/_jst_root.sh"

die_usage() { printf '%s\n' "repos: $1" >&2; exit 2; }

VERBS="strategy, list, prs, conflicts, resolutions, since, land, provision, sync, push, open-prs, remove-check, cut, next, story, advance, lease, record, refresh, dismiss, fixes, release-hold, merge, relink, playground, diff, to-issue, deliver"
VERB="${1:-}"
case "$VERB" in
  strategy|list|prs|conflicts|resolutions|since|land|provision|sync|push|open-prs|remove-check|cut|next|story|advance|lease|record|refresh|dismiss|fixes|release-hold|merge|relink|playground|diff|to-issue|deliver) shift ;;
  "") die_usage "a verb is required — one of: $VERBS" ;;
  *)  die_usage "unknown verb '$VERB' — one of: $VERBS" ;;
esac
OPT_BRANCH="" OPT_STATE=all OPT_BASE="" OPT_CHECK="" OPT_ADD="" OPT_TITLE="" OPT_BODY="" OPT_AGAINST="" OPT_REPO="" OPT_COMMIT=""
OPT_ROLE="" OPT_KEY="" OPT_HOLDER="" OPT_RECORD="" OPT_VERDICT="" OPT_AT=""
OPT_PLAN="" OPT_REASON="" OPT_TEXT="" OPT_FINDING="" OPT_FINDINGS="" OPT_LEAVE="" OPT_PART="" OPT_QA="" OPT_SEEN=" "
OPT_DROP="" OPT_LANDFLAG="" OPT_SLUG="" OPT_FETCH="" OPT_PUSH="" OPT_DRAFT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --fetch)     [ "$VERB" = diff ] || die_usage "--fetch is for diff only"; OPT_FETCH=1; shift ;;
    --push)      [ "$VERB" = to-issue ] || die_usage "--push is for to-issue only"; OPT_PUSH=1; shift ;;
    --draft)     [ "$VERB" = deliver ] || die_usage "--draft is for deliver only"; OPT_DRAFT=1; shift ;;
    --branch)    OPT_BRANCH="${2:-}"; shift 2 ;;
    --branch=*)  OPT_BRANCH="${1#--branch=}"; shift ;;
    --against)   OPT_AGAINST="$OPT_AGAINST ${2:-}"; shift 2 ;;
    --against=*) OPT_AGAINST="$OPT_AGAINST ${1#--against=}"; shift ;;
    --state)     OPT_STATE="${2:-}"; shift 2 ;;
    --state=*)   OPT_STATE="${1#--state=}"; shift ;;
    --base)      OPT_BASE="${2:-}"; shift 2 ;;
    --base=*)    OPT_BASE="${1#--base=}"; shift ;;
    --check)     OPT_CHECK=1; shift ;;
    --role)      OPT_ROLE="${2:-}"; shift 2 ;;
    --role=*)    OPT_ROLE="${1#--role=}"; shift ;;
    --repo)      OPT_REPO="${2:-}"; shift 2 ;;
    --repo=*)    OPT_REPO="${1#--repo=}"; shift ;;
    --commit)    OPT_COMMIT="${2:-}"; shift 2 ;;
    --commit=*)  OPT_COMMIT="${1#--commit=}"; shift ;;
    --add)       OPT_ADD="${2:-}"; shift 2 ;;
    --add=*)     OPT_ADD="${1#--add=}"; shift ;;
    --title)     OPT_TITLE="${2:-}"; shift 2 ;;
    --title=*)   OPT_TITLE="${1#--title=}"; shift ;;
    --body-file) OPT_BODY="${2:-}"; shift 2 ;;
    --body-file=*) OPT_BODY="${1#--body-file=}"; shift ;;
    --holder)    OPT_HOLDER="${2:-}"; shift 2 ;;
    --at)        OPT_AT="${2:-}"; shift 2 ;;
    --at=*)      OPT_AT="${1#--at=}"; shift ;;
    --holder=*)  OPT_HOLDER="${1#--holder=}"; shift ;;
    --drop)      [ $# -ge 2 ] || die_usage "--drop needs a value"; OPT_DROP="$2"; shift 2 ;;
    --land)      OPT_LANDFLAG=1; shift ;;
    --plan|--reason|--text|--finding|--findings|--leave-out|--part|--qa)
                 [ $# -ge 2 ] || die_usage "$1 needs a value"
                 OPT_SEEN="$OPT_SEEN$1 "
                 case "$1" in --plan) OPT_PLAN="$2" ;; --reason) OPT_REASON="$2" ;; --text) OPT_TEXT="$2" ;;
                   --finding) OPT_FINDING="$2" ;; --findings) OPT_FINDINGS="$2" ;; --leave-out) OPT_LEAVE="$2" ;;
                   --part) OPT_PART="$2" ;; --qa) OPT_QA="$2" ;; esac
                 shift 2 ;;
    -*) die_usage "unknown argument '$1'" ;;
    *) case "$VERB" in
         cut|next|story|advance|lease|land|refresh|dismiss|fixes|release-hold|merge|relink|playground) [ -z "$OPT_KEY" ] && { OPT_KEY="$1"; shift; continue; } ;;
         to-issue) if [ -z "$OPT_KEY" ]; then OPT_KEY="$1"; shift; continue
                   elif [ -z "$OPT_SLUG" ]; then OPT_SLUG="$1"; shift; continue; fi ;;
         record) if [ -z "$OPT_RECORD" ]; then OPT_RECORD="$1"; shift; continue
                 elif [ -z "$OPT_VERDICT" ] && [ "$OPT_RECORD" != finding ]; then OPT_VERDICT="$1"; shift; continue
                 elif [ -z "$OPT_KEY" ]; then OPT_KEY="$1"; shift; continue; fi ;;
       esac
       die_usage "unknown argument '$1'" ;;
  esac
done
case "$VERB" in
  cut|next|story|advance|merge|relink)
    printf '%s' "$OPT_KEY" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "$VERB needs an issue key (got '$OPT_KEY')"
    if [ "$VERB" = relink ]; then
      { [ -n "$OPT_DROP" ] && [ -z "$OPT_ADD" ]; } || { [ -z "$OPT_DROP" ] && [ -n "$OPT_ADD" ]; } || die_usage "relink needs one of --drop <A> or --add <A>"
      printf '%s' "$OPT_DROP$OPT_ADD" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "relink's --drop or --add names an issue key (got '$OPT_DROP$OPT_ADD')"
    fi
    [ -n "$OPT_ROLE" ] || die_usage "$VERB needs --role <assigner|executor|reviewer>: Jira has no default credential" ;;
  lease)
    case "$OPT_KEY" in take|clear|show) ;; *) die_usage "lease needs take, clear or show (got '$OPT_KEY')" ;; esac ;;
  land)
    if [ -n "$OPT_CHECK" ]; then
      [ -z "$OPT_KEY" ] || die_usage "land --check takes --commit <sha>, not a key"
      [ -n "$OPT_COMMIT" ] || die_usage "land --check needs --commit <sha>: the commit to check"
    else
      printf '%s' "$OPT_KEY" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "land needs an issue key (got '$OPT_KEY')"
      [ -n "$OPT_ROLE" ] || die_usage "land needs --role <assigner|executor|reviewer>: Jira has no default credential"
      [ -z "$OPT_COMMIT" ] || die_usage "--commit is for land --check"
    fi ;;
  refresh)
    [ -z "$OPT_KEY" ] || printf '%s' "$OPT_KEY" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "refresh's key isn't an issue key (got '$OPT_KEY')"
    case "$OPT_AT" in ''|R[1-6]) ;; *) die_usage "--at names the point that asks: R1 to R6 (got '$OPT_AT')" ;; esac
    [ -n "$OPT_ROLE" ] || die_usage "refresh needs --role <assigner|executor|reviewer>: Jira has no default credential" ;;
  record)
    case "$OPT_RECORD" in
      review) case "$OPT_VERDICT" in approved|changes-requested) ;; *) die_usage "record review needs approved or changes-requested (got '$OPT_VERDICT')" ;; esac ;;
      qa)     case "$OPT_VERDICT" in passed|failed|incomplete) [ -z "$OPT_REASON" ] || die_usage "--reason is for record qa override" ;;
                override) [ -n "$OPT_REASON" ] || die_usage "record qa override needs --reason <text>: the user's reason"
                          [ -z "$OPT_PLAN" ] || die_usage "--plan is for a QA run's result, not the override" ;;
                *) die_usage "record qa needs passed, failed, incomplete or override (got '$OPT_VERDICT')" ;; esac
              [ -z "$OPT_PLAN" ] || [ "$OPT_PLAN" = findings ] || printf '%s' "$OPT_PLAN" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' \
                || die_usage "--plan names a feature's key, or findings (got '$OPT_PLAN')" ;;
      finding) [ -n "$OPT_TEXT" ] || die_usage "record finding needs --text <the finding, one line>" ;;
      *) die_usage "record needs what it records: review, qa or finding (got '$OPT_RECORD')" ;;
    esac
    [ -z "$OPT_KEY" ] || printf '%s' "$OPT_KEY" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "record $OPT_RECORD's key isn't an issue key (got '$OPT_KEY')"
    [ -n "$OPT_ROLE" ] || die_usage "record needs --role <assigner|executor|reviewer>: Jira has no default credential" ;;
  dismiss|fixes|release-hold)
    printf '%s' "$OPT_KEY" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "$VERB needs the story's key (got '$OPT_KEY')"
    [ -n "$OPT_ROLE" ] || die_usage "$VERB needs --role <assigner|executor|reviewer>: Jira has no default credential"
    if [ "$VERB" = release-hold ]; then
      [ -n "$OPT_REASON" ] || die_usage "release-hold needs --reason <text>: why the hold is released, recorded on the story"
    elif [ "$VERB" = dismiss ]; then
      printf '%s' "$OPT_FINDING" | grep -Eqx '[0-9]+' || die_usage "dismiss needs --finding <the finding's comment id> (got '$OPT_FINDING')"
      [ -n "$OPT_REASON" ] || die_usage "dismiss needs --reason <text>: why it is dismissed, recorded on the story"
    else
      [ -z "$OPT_PART" ] || printf '%s' "$OPT_PART" | grep -Eqx '[1-9][0-9]?' || die_usage "--part is a number from 1 (got '$OPT_PART')"
      for x in $(printf '%s %s' "$OPT_FINDINGS" "$OPT_LEAVE" | tr ',' ' '); do
        printf '%s' "$x" | grep -Eqx '[0-9]+' || die_usage "--findings and --leave-out list comment ids (got '$x')"
      done
    fi ;;
  *) [ -z "$OPT_ROLE" ] || die_usage "--role is for cut, next, story, advance, record, refresh, dismiss, fixes, release-hold, merge, relink and land only" ;;
esac
[ -z "$OPT_AT" ] || [ "$VERB" = refresh ] || die_usage "--at is for refresh only"
case "$OPT_QA" in '') ;; keep|again) [ "$VERB" = refresh ] || die_usage "--qa is for refresh only" ;; *) die_usage "--qa takes keep or again (got '$OPT_QA')" ;; esac
for x in $OPT_SEEN; do   # each of the new options belongs to one verb (JSW-90)
  case "$x:$VERB:$OPT_RECORD" in
    --plan:record:qa|--reason:record:qa|--reason:dismiss:*|--reason:release-hold:*|--text:record:finding|--finding:dismiss:*|--findings:fixes:*|--leave-out:fixes:*|--part:fixes:*|--qa:refresh:*) ;;
    *) die_usage "$x isn't an option of $VERB${OPT_RECORD:+ $OPT_RECORD}" ;;
  esac
done
[ -z "$OPT_HOLDER" ] || [ "$VERB" = lease ] || die_usage "--holder is for lease only"
[ -z "$OPT_ADD" ] || case "$VERB" in provision|cut|relink) ;; *) die_usage "--add is for provision, cut and relink only" ;; esac
[ -z "$OPT_DROP" ] || [ "$VERB" = relink ] || die_usage "--drop is for relink only"
[ -z "$OPT_LANDFLAG" ] || [ "$VERB" = merge ] || die_usage "--land is for merge only (a story's Land: user.sh land)"
case "$OPT_STATE" in all|open) ;; *) die_usage "--state must be all or open (got '$OPT_STATE')" ;; esac
OPT_AGAINST=$(printf '%s' "$OPT_AGAINST" | tr ',' ' ' | xargs 2>/dev/null || true)
[ -z "$OPT_AGAINST" ] || [ "$VERB" = conflicts ] || die_usage "--against is for conflicts only"
[ -z "$OPT_REPO" ] || [ "$VERB" = since ] || die_usage "--repo is for since only"
[ -z "$OPT_COMMIT" ] || [ "$VERB" = since ] || [ "$VERB" = land ] || die_usage "--commit is for since and land --check only"
# The user's decisions (JSW-91, JSW-92; D16): two entries, one rule. user.sh (JSW_USER_SH: the skills pre-approve
# repos.sh, never user.sh, so each call is a permission the user grants), or the app's confirmed entry (JSW_ENTRY=<id>,
# JSW_ENTRY_SECRET, JSW_URL; contracts/user-entry.txt): the user's click on the story page, the issue's Merge, or a merge
# by policy under the user's away box made an entry row in the app with a secret, handed to the one repos.sh call the
# app's job makes for it. Before anything is read, user_entry asks the app (jsw.sh entry check) to confirm that entry is
# this command's, for this key, unused, and its job's; anything else is refused, nothing done. The check asks the app at
# the caller's JSW_URL: it trusts whoever set the environment (the app's job), as it trusts JSW_ENTRY. The secret is
# unset once confirmed, so nothing this call runs (gh, git, the lander) sees it. Never inside an app run (JSW_RUN):
# neither entry. The verb's name is user.sh's (merge --land is land).
case "$VERB:$OPT_RECORD:$OPT_VERDICT" in
  record:qa:override) UVERB=override ;; dismiss:*) UVERB=dismiss ;; fixes:*) UVERB=confirm-fixes ;;
  release-hold:*) UVERB=release-hold ;; merge:*) UVERB=merge ;; relink:*) UVERB=relink ;; *) UVERB="" ;;
esac
[ "$UVERB" != merge ] || [ -z "$OPT_LANDFLAG" ] || UVERB=land
# user_entry <command> <key> — the app's entry, confirmed: prints entry=<id> <user|policy> (the output's first line);
# refused (error=, exit 1) when the app doesn't confirm it, unknown (exit 4) when the app can't be asked.
user_entry() {
  local out rc started errf why
  printf '%s' "$JSW_ENTRY" | grep -Eqx '[0-9]+' || { printf 'error=JSW_ENTRY is an entry id (got %s): nothing done\n' "$JSW_ENTRY"; exit 1; }
  errf=$(mktemp "${TMPDIR:-/tmp}/repos-entry.XXXXXX")
  out=$(bash "$SC_DIR/jsw.sh" entry check "$JSW_ENTRY" --key "$2" --command "$1" 2>"$errf"); rc=$?
  why=$(head -1 "$errf" | tr -d '\r'); rm -f "$errf"
  case "$rc" in
    0) started=$(printf '%s' "$out" | jq -r --arg k "$2" --arg c "$1" \
         'select(.confirmed == true and .key == $k and .command == $c) | .started // empty' 2>/dev/null)
       case "$started" in user|policy) printf 'entry=%s %s\n' "$JSW_ENTRY" "$started" ;;
         *) printf 'error=the app'"'"'s answer for entry %s doesn'"'"'t confirm %s %s: nothing done\n' "$JSW_ENTRY" "$1" "$2"; exit 1 ;; esac ;;
    4) printf 'error=entry %s is unknown to the app: nothing done\n' "$JSW_ENTRY"; exit 1 ;;
    3|5) printf 'error=the app doesn'"'"'t confirm entry %s for %s %s (%s): nothing done\n' "$JSW_ENTRY" "$1" "$2" "$why"; exit 1 ;;
    *) printf 'error=the app can'"'"'t confirm entry %s now (%s): nothing done, run it again\n' "$JSW_ENTRY" "$why"; exit 4 ;;
  esac
}
if [ -n "$UVERB" ]; then
  if [ -z "${JSW_USER_SH:-}" ] && [ -z "${JSW_ENTRY:-}" ]; then case "$UVERB" in
    merge) die_usage "merge is the user's: user.sh merge ${OPT_KEY:-<KEY>}" ;;
    land) die_usage "a story's Land is the user's: user.sh land ${OPT_KEY:-<STORY>}" ;;
    *) die_usage "$VERB${OPT_RECORD:+ $OPT_RECORD $OPT_VERDICT} is the user's: user.sh $UVERB ${OPT_KEY:-<STORY>}" ;; esac
  fi
  if [ -n "${JSW_RUN:-}" ]; then
    printf 'error=inside an app run: %s is the user'"'"'s (user.sh %s, never in a run)\n' "$VERB${OPT_RECORD:+ $OPT_RECORD $OPT_VERDICT}" "$UVERB"; exit 1
  fi
  [ -n "${JSW_USER_SH:-}" ] || user_entry "$UVERB" "$OPT_KEY"
  unset JSW_ENTRY_SECRET   # confirmed (or user.sh's): single use, never handed on
fi

ROOT=$(jst_root) || die_usage "not inside a git repository"
CFG_DIR="$ROOT/.jst"

# Config through _jst_config.sh, the one reader (local overrides team, parsed,
# never sourced).
. "$SC_DIR/_jst_config.sh"
jst_config_init "$ROOT"
cfg() { jst_cfg "$@"; }

# --- helpers the strategies share ---------------------------------------------

# gh_slug <remote-url> -> OWNER/REPO; non-zero when not github.com (statuscheck's rule).
gh_slug() {
  local u="$1" s
  case "$u" in *github.com*) ;; *) return 1 ;; esac
  s=${u#*github.com}
  s=${s#:}; s=${s#/}; s=${s%/}; s=${s%.git}
  printf '%s' "$s" | grep -qE '^[^/]+/[^/]+$' || return 1
  printf '%s' "$s"
}

# resolve_url <base-url> <url> — a .gitmodules URL, with git's relative form
# (./x, ../x) resolved against the root's origin. Absolute URLs pass through.
resolve_url() {
  local base="$2" rel
  case "$2" in ./*|../*) ;; *) printf '%s' "$2"; return 0 ;; esac
  base="$1"; rel="$2"
  base=${base%/}
  while :; do
    case "$rel" in
      ./*)  rel=${rel#./} ;;
      ../*) rel=${rel#../}
            case "$base" in */*) base=${base%/*} ;; *:*) base=${base%%:*}: ;; esac ;;
      *) break ;;
    esac
  done
  case "$base" in *:) printf '%s%s' "$base" "$rel" ;; *) printf '%s/%s' "$base" "$rel" ;; esac
}

# submodules — "<name>\t<path>" per top-level submodule, in .gitmodules order.
# Names may contain dots, hence the greedy match.
# 1 when git can't read .gitmodules (git's 1 is "none"): no answer, never "no submodules" (JSW-104).
submodules() {
  local out
  [ -f "$ROOT/.gitmodules" ] || return 0
  out=$(git config -f "$ROOT/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null)
  case $? in 0) ;; 1) return 0 ;; *) return 1 ;; esac
  printf '%s\n' "$out" | sed -E 's/^submodule\.(.*)\.path (.*)$/\1\t\2/'
}

# repo_row <path> <role> <base> <dirty-flags> — one `list` row for a checked-out repo.
repo_row() {
  local p="$1" dir branch dirty ahead slug url
  dir="$ROOT"; [ "$p" = . ] || dir="$ROOT/$p"
  # The configured URL, not `remote get-url`'s: that one applies url.*.insteadOf
  # rewrites, and the slug names the GitHub repo, not where fetches go.
  url=$(git -C "$dir" config --get remote.origin.url 2>/dev/null || true)
  slug=$(gh_slug "$url" 2>/dev/null) || slug=-
  branch=$(git -C "$dir" branch --show-current 2>/dev/null || true)
  [ -n "$branch" ] || branch="(detached)"
  # shellcheck disable=SC2086  # $4 is a deliberate list of flags
  if [ -n "$(git -C "$dir" status --porcelain $4 2>/dev/null)" ]; then dirty=yes; else dirty=no; fi
  ahead=$(git -C "$dir" rev-list --count '@{u}..HEAD' 2>/dev/null) || ahead=-
  printf '%s\t%s\tyes\t%s\t%s\t%s\t%s\t%s\n' "$p" "$2" "$slug" "$3" "$branch" "$dirty" "$ahead"
}

LIST_HEADER=$(printf 'repo\trole\tinitialized\tslug\tbase\tbranch\tdirty\tahead')
# The root's base and production branch: its stack.d/stack.conf's (JSW-148, JSW-151), never .jst/ config. Unreadable leaves both
# empty and BASE_ERR the reason, which every verb that needs a base reports (no fallback).
BASE_BRANCH="" PROD_BRANCH="" BASE_ERR=""
if jst_branches "$ROOT"; then BASE_BRANCH=$JST_BASE PROD_BRANCH=$JST_PROD; else BASE_ERR=$JST_BR_ERR; fi
# The members: the root's stack.d/stack.conf's MEMBERS (JSW-151), never .jst/ config. Unreadable: the submodules
# strategy, whose members_check reports MEMBERS_ERR (exit 2 on every verb that needs the repo set), never a single repo
# assumed (no fallback).
MEMBERS_CFG="" MEMBERS_ERR=""
if jst_members "$ROOT"; then MEMBERS_CFG=$JST_MEMBER_LIST; else MEMBERS_ERR=$JST_MEMBERS_ERR; fi

if [ -n "$MEMBERS_CFG" ] || [ -n "$MEMBERS_ERR" ]; then STRATEGY=submodules; else STRATEGY=single; fi
. "$SC_DIR/strategies/$STRATEGY.sh"

# --- the PR verbs (prs, land) -------------------------------------------
# They work on the repo set — the root, plus members when the strategy has
# them — so a single repo is just a set without members, not another branch of
# code. Network calls go through gh.sh: gh with the project's GITHUB_PAT_TOKEN
# for that one call, never a stored gh login (JST-331).

PRS_HEADER=$(printf 'repo\tslug\tpr\tstate\tbase\turl')
TMOUT_CMD=""; command -v timeout >/dev/null 2>&1 && TMOUT_CMD="timeout 30"
GH_SH="$SC_DIR/gh.sh"

# fetch_again <a git fetch…> — every fetch of this command and its machine/ files goes through here. Two fetches of one
# checkout whose remote moved read the same old ref, and the second to write it loses its lock ("cannot lock ref …: is at
# X but expected Y", though X is what it wanted): another try reads the ref as it is now. Only that is tried again, up to
# FETCH_TRIES in all; any other failure, and a lock still lost at the last try, is the caller's, with git's own words.
FETCH_TRIES=4
fetch_again() {
  local said rc n=1
  while :; do
    said=$("$@" 2>&1 >/dev/null); rc=$?
    if [ "$rc" -eq 0 ] || [ "$n" -ge "$FETCH_TRIES" ] || ! fetch_lost_lock "$said"; then break; fi
    n=$((n + 1)); sleep 1
  done
  [ -z "$said" ] || printf '%s\n' "$said" >&2
  return "$rc"
}
# fetch_lost_lock <stderr> — it says a ref's lock was lost, and names no other error. A name in the way ("'x' exists;
# cannot create"), a lock that can't be made (Permission denied) or a broken ref is no lost lock.
fetch_lost_lock() {
  printf '%s\n' "$1" | awk '
    /cannot lock ref .*: (is at [0-9a-f]+ but expected [0-9a-f]+|reference already exists)$/ { lost = 1; next }
    /cannot lock ref .*: Unable to create .*\.lock.: File exists/ { lost = 1; next }
    /^(error|fatal):/ { other = 1 }
    END { exit !(lost && !other) }'
}
ERRF=$(mktemp "${TMPDIR:-/tmp}/repos-err.XXXXXX")
MC_DIR=""
# A lock this run took is released however it ends (machine/lock.sh); scratch files go too.
trap 'command -v mlock_release >/dev/null && mlock_release; rm -rf "$ERRF" ${MC_DIR:+"$MC_DIR"}' EXIT
ROOT_BASE="${OPT_BASE:-$BASE_BRANCH}"

# is_issue_branch <b> — <prefix>/<KEY>-<slug> (jira-api-reference §12): an issue's branch, a story's included.
is_issue_branch() { printf '%s' "$1" | grep -Eq '^(feature|hotfix)/[A-Za-z][A-Za-z0-9]*-[0-9]+(-|$)'; }

# set_bases — the story base rule (the header): STORY_BASE, the base of every repo in the set, from
# --base when it names an issue branch, else from the root's parentbranch for --branch when that does.
# The hotfix rule (JSW-149): --branch a hotfix/ branch → HOTFIX, every repo's base its own production branch (the
# root's, unless --base names another; each member's, its own stack.d/stack.conf's).
STORY_BASE="" HOTFIX=""
set_bases() {
  local pb
  case "$OPT_BRANCH" in hotfix/*) HOTFIX=1; [ -n "$OPT_BASE" ] || ROOT_BASE=$PROD_BRANCH ;; esac
  if [ -n "$OPT_BASE" ]; then is_issue_branch "$OPT_BASE" && STORY_BASE=$OPT_BASE; return 0; fi
  pb=$(git -C "$ROOT" config "branch.$OPT_BRANCH.parentbranch" 2>/dev/null)
  case $? in 0|1) ;; *) die_usage "git can't read branch.$OPT_BRANCH.parentbranch, so its base can't be told (JSW-104)" ;; esac
  if is_issue_branch "$pb"; then STORY_BASE=$pb; ROOT_BASE=$pb; fi
  return 0
}

need_branch() {
  [ -n "$OPT_BRANCH" ] || OPT_BRANCH=$(git -C "$ROOT" branch --show-current 2>/dev/null || true)
  [ -n "$OPT_BRANCH" ] || die_usage "no branch: the root is on a detached HEAD — pass --branch <b>"
  set_bases
}

# repo_set — "repo\tslug\tbase\trole" per repo, root first (from s_list). An
# invalid or unreadable MEMBERS ends the run here with s_list's error= line, exit 2.
repo_set() {
  local out repo slug base role
  out=$(s_list) || { printf '%s\n' "$out"; exit 2; }
  out=$(printf '%s\n' "$out" | tail -n +2 | awk -F'\t' -v rb="$ROOT_BASE" -v sb="$STORY_BASE" \
    '{ b = (sb != "") ? sb : (($2 == "root" && rb != "") ? rb : $5); print $1 "\t" $4 "\t" b "\t" $2 }')
  [ -n "$HOTFIX" ] || { printf '%s\n' "$out"; return 0; }
  # A hotfix: each checked-out member's base is its production branch (`error` when its document names none)
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    [ "$role" != member ] || [ "$base" = - ] || base=$(member_prod "$repo")
    printf '%s\t%s\t%s\t%s\n' "$repo" "$slug" "$base" "$role"
  done <<EOF
$out
EOF
}

urlenc() { printf '%s' "$1" | sed 's#/#%2F#g'; }   # a branch name inside an API path

# pr_rows <slug> <branch> — "pr\tstate\tbase\turl" per PR. Exit 1 on a gh error
# (message in $ERRF). An empty answer is asked once more before it stands.
pr_rows() {
  local out i
  for i in 1 2; do
    out=$($TMOUT_CMD bash "$GH_SH" pr list -R "$1" --head "$2" --state all --json number,state,baseRefName,url \
          --jq '.[] | [.number, .state, .baseRefName, .url] | @tsv' 2>"$ERRF") || return 1
    [ -n "$out" ] && break
  done
  [ -z "$out" ] || printf '%s\n' "$out"
}

v_prs() {
  local set rc=0 repo slug base role rows
  need_branch
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  printf '%s\n' "$PRS_HEADER"
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    if [ "$slug" = - ]; then
      printf '%s\t-\t-\terror\t-\t-\n' "$repo"
      printf '%s\n' "repos: $repo: origin isn't a github.com remote, so its PRs can't be looked up" >&2
      rc=4; continue
    fi
    if ! rows=$(pr_rows "$slug" "$OPT_BRANCH"); then
      printf '%s\t%s\t-\terror\t-\t-\n' "$repo" "$slug"
      printf '%s\n' "repos: $slug: $(awk 'NF{print; exit}' "$ERRF")" >&2
      rc=4; continue
    fi
    [ "$OPT_STATE" = open ] && rows=$(printf '%s\n' "$rows" | awk -F'\t' '$2 == "OPEN"')
    if [ -z "$rows" ]; then
      printf '%s\t%s\t-\tnone\t-\t-\n' "$repo" "$slug"
    else
      printf '%s\n' "$rows" | awk -F'\t' -v r="$repo" -v s="$slug" '{ print r "\t" s "\t" $1 "\t" $2 "\t" $3 "\t" $4 }'
    fi
  done <<EOF
$set
EOF
  exit "$rc"
}

# effective <prs-rows-for-one-repo> <expected-base> — one word for a repo's PRs:
# none | OPEN <n> | MERGED <n> | stop <reason>. Several PRs → the OPEN one;
# several OPEN, an OPEN one off its base, or only CLOSED ones → stop.
effective() {
  local rows="$1" want="$2" opens n b
  [ -n "$rows" ] || { echo none; return; }
  opens=$(printf '%s\n' "$rows" | awk -F'\t' '$4 == "OPEN"' | wc -l | tr -d ' ')
  if [ "$opens" -gt 1 ]; then echo "stop several OPEN PRs in $(printf '%s' "$rows" | head -1 | cut -f1)"; return; fi
  if [ "$opens" -eq 1 ]; then
    n=$(printf '%s\n' "$rows" | awk -F'\t' '$4 == "OPEN" { print $3 }')
    b=$(printf '%s\n' "$rows" | awk -F'\t' '$4 == "OPEN" { print $5 }')
    if [ -n "$want" ] && [ "$b" != "$want" ]; then
      echo "stop $(printf '%s' "$rows" | head -1 | cut -f2)#$n targets '$b', but its base is '$want'"; return
    fi
    echo "OPEN $n"; return
  fi
  n=$(printf '%s\n' "$rows" | awk -F'\t' '$4 == "MERGED" { print $3; exit }')
  [ -n "$n" ] && { echo "MERGED $n"; return; }
  n=$(printf '%s\n' "$rows" | awk -F'\t' '$4 == "CLOSED" { print $3; exit }')
  echo "stop $(printf '%s' "$rows" | head -1 | cut -f2)#$n was closed without merging — abandoned on purpose? Ask before reviewing or replacing it"
}

# --- conflicts -------------------------------------------------------------------
# Dry-run merges with git merge-tree --write-tree (git ≥ 2.38): nothing in a
# worktree or an index moves. Only git runs here, no GitHub API.

CONFLICTS_HEADER=$(printf 'repo\tagainst\tresult\tfiles\tsensitive\trecipe')
ZERO_SHA=0000000000000000000000000000000000000000

# merge_tree_ok — 0 when git has merge-tree --write-tree (2.38); 1 an older git (GIT_V its version); 2 when `git version`
# fails (ERRF): unknown, never an old git (JSW-105).
GIT_V=""
git_version() { git version 2>/dev/null | awk '{ print $3 }'; }
merge_tree_ok() {
  local v maj min
  v=$(git version 2>"$ERRF") || { GIT_V=""; return 2; }
  GIT_V=$(printf '%s\n' "$v" | awk '{ print $3; exit }')
  v=$GIT_V; maj=${v%%.*}; min=${v#*.}; min=${min%%.*}
  case "$maj" in ''|*[!0-9]*) return 1 ;; esac
  case "$min" in ''|*[!0-9]*) return 1 ;; esac
  [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 38 ]; }
}

# gitlinks_moved <dir> <from> <to> — "path\tsha" per member pointer <to> changed since <from>. Every one, whatever
# submodule.<name>.ignore or diff.ignoreSubmodules say: with `all`, git diff drops a pointer's move (JSW-104).
# 1 when git diff fails (ERRF): its empty output is no answer, never "nothing moved".
gitlinks_moved() {
  local out
  out=$(git -C "$1" diff --raw --no-abbrev --no-renames --ignore-submodules=none "$2" "$3" 2>"$ERRF") || return 1
  printf '%s\n' "$out" | awk -F'\t' 'NF { split($1, m, " "); if (m[1] == ":160000" || m[2] == "160000") print $2 "\t" m[4] }'
}

# missing_of <dir> <a> <b> — how many of the two commits <dir> lacks (0, 1 or 2); 1 when git fails.
missing_of() {
  local out
  out=$(printf '%s\n%s\n' "$2" "$3" | git -C "$1" cat-file --batch-check='%(objecttype)' 2>/dev/null) || return 1
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ] || return 1
  printf '%s\n' "$out" | awk '$1 != "commit" { n++ } END { print n + 0 }'
}

# contains_other <member-dir> <a> <b> — one commit contains the other (a fast-forward), read in the member. 0 yes; 1 no:
# git's own no, a pointer removed, the member not checked out here, or a commit its origin hasn't (after a fetch that
# worked); 2 when a git read or the fetch fails: classify's error, never a conflict it didn't read (JSW-104).
contains_other() {
  local top rc miss a b
  [ -d "$1" ] || return 1
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 2
  [ "$top" = "$1" ] || return 1
  [ "$2" != "$ZERO_SHA" ] && [ "$3" != "$ZERO_SHA" ] || return 1   # a pointer removed is a real conflict
  miss=$(missing_of "$1" "$2" "$3") || return 2
  if [ "$miss" != 0 ]; then
    fetch_again git -C "$1" fetch -q origin 2>/dev/null || return 2
    miss=$(missing_of "$1" "$2" "$3") || return 2
    [ "$miss" = 0 ] || return 1
  fi
  for a in "$2" "$3"; do
    b=$3; [ "$a" = "$2" ] || b=$2
    git -C "$1" merge-base --is-ancestor "$a" "$b" 2>/dev/null; rc=$?
    case "$rc" in 0) return 0 ;; 1) ;; *) return 2 ;; esac
  done
  return 1
}

# sensitive_path <path> — a path a human resolves, grant or not (JSW-33): the project's own
# machinery (.jst/, stack, stack.d/, CI workflows, .gitmodules), database migrations, and credentials (a file named
# for them, a key file). The one list (stories-spec.md §8): refresh flags its conflicts from it too (JSW-89).
sensitive_path() {
  case "$1" in
    stack|.jst/*|stack.d/*|.github/workflows/*|migrations/*|*/migrations/*) return 0 ;;
    .gitmodules|*credential*|*.pem) return 0 ;;
  esac
  return 1
}

# file_marks <dir> <merge-base> <path> — "sensitive", "recipe <name>" or nothing, for a conflicted
# file. The migration-number recipe: both sides added a numbered migration at the same path
# (absent at the merge base), so renumbering one onto the other's leaf resolves it; any other
# migration conflict is sensitive. The same number under two names merges clean: migration_clashes.
# 1 when git can't read the merge base (ERRF): a failed read is never "absent", which is the recipe (JSW-104).
file_marks() {
  local at
  case "$3" in
    migrations/[0-9][0-9][0-9][0-9]_*.py|*/migrations/[0-9][0-9][0-9][0-9]_*.py)
      at=$(git -C "$1" ls-tree "$2" -- "$3" 2>"$ERRF") || return 1
      [ -n "$at" ] || { echo "recipe migration-number"; return 0; } ;;
  esac
  sensitive_path "$3" && echo sensitive
  return 0
}

# added_migrations <dir> <merge-base> <side> — the numbered migrations <side> added since the merge base; 1 when
# git diff-tree fails (ERRF).
added_migrations() {
  local out
  out=$(git -C "$1" diff-tree -r --name-only --no-renames --diff-filter=A "$2" "$3" 2>"$ERRF") || return 1
  printf '%s\n' "$out" | grep -E '(^|/)migrations/[0-9]{4}_[^/]*\.py$'
  return 0
}

# migration_clashes <dir> <merge-base> <ours> <theirs> — "ours\ttheirs" per pair of numbered migrations,
# one added by each side since the merge base, in one folder under one number with two names (JSW-36).
# Git merges them clean; Django's migrate then finds two leaves. The recipe renumbers ours, never theirs.
# 1 when a side's migrations can't be read (ERRF).
migration_clashes() {
  local o t
  { o=$(added_migrations "$1" "$2" "$3") && t=$(added_migrations "$1" "$2" "$4"); } || return 1
  [ -n "$o" ] && [ -n "$t" ] || return 0
  awk 'FILENAME == ARGV[1] { t[++n] = $0; next }
       { k = $0; sub(/_[^\/]*$/, "", k)
         for (i = 1; i <= n; i++) { j = t[i]; sub(/_[^\/]*$/, "", j); if (j == k && t[i] != $0) print $0 "\t" t[i] } }' \
    <(printf '%s\n' "$t") <(printf '%s\n' "$o")
}

# classify <dir> <ours> <theirs> <base|other> — "result\tfiles\tsensitive\trecipe" for merging <theirs>
# into <ours> (`-` for an empty column). GitHub doesn't look inside submodules: a pointer both sides
# moved to different commits is a conflict there even when git fast-forwards it, so those are judged
# here, not by merge-tree. sensitive: the conflicted files a human resolves; recipe: <recipe>:<path>
# for the ones a mechanical recipe resolves (gitlink, migration-number). One migration number
# under two names, one per side, is a conflict too (both in files, ours the recipe's), though git merges it.
# Every git read's exit status is checked: one that fails is an `error` row, never a clean or behind (JSW-104).
classify() {
  local d="$1" ours="$2" theirs="$3" mb out mrc names moved p a b real="" links="" sens="" recipe="" m o t clashes rc
  mb=$(git -C "$d" merge-base "$ours" "$theirs" 2>/dev/null) \
    || { printf 'error\t%s and %s have no common history\t-\t-\n' "${ours#refs/remotes/}" "${theirs#refs/remotes/}"; return; }
  out=$(git -C "$d" merge-tree --write-tree --name-only --no-messages "$ours" "$theirs" 2>"$ERRF"); mrc=$?
  case "$mrc" in
    0) names="" ;;
    1) names=$(printf '%s\n' "$out" | tail -n +2 | awk 'NF') ;;
    *) printf 'error\tgit merge-tree failed: %s\t-\t-\n' "$(awk 'NF{print; exit}' "$ERRF")"; return ;;
  esac
  { o=$(gitlinks_moved "$d" "$mb" "$ours") && t=$(gitlinks_moved "$d" "$mb" "$theirs"); } \
    || { printf 'error\tgit diff failed: %s\t-\t-\n' "$(awk 'NF{print; exit}' "$ERRF")"; return; }
  moved=$(awk -F'\t' 'NR == FNR { if (NF) o[$1] = $2; next } NF && ($1 in o) && o[$1] != $2 { print $1 "\t" o[$1] "\t" $2 }' \
            <(printf '%s\n' "$o") <(printf '%s\n' "$t"))
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s\n' "$moved" | cut -f1 | grep -qxF -- "$p" && continue   # a pointer: judged below
    real="${real:+$real }$p"
  done <<EOF
$names
EOF
  while IFS=$'\t' read -r p a b; do
    [ -n "$p" ] || continue
    contains_other "$d/$p" "$a" "$b"; rc=$?
    case "$rc" in
      0) links="${links:+$links }$p" ;;
      1) real="${real:+$real }$p" ;;
      *) printf 'error\t%s: git can'"'"'t tell whether one of its pointers contains the other\t-\t-\n' "$p"; return ;;
    esac
  done <<EOF
$moved
EOF
  for p in $real; do
    m=$(file_marks "$d" "$mb" "$p") || { printf 'error\tgit ls-tree failed: %s\t-\t-\n' "$(awk 'NF{print; exit}' "$ERRF")"; return; }
    case "$m" in
      sensitive) sens="${sens:+$sens }$p" ;;
      recipe*)   recipe="${recipe:+$recipe }${m#recipe }:$p" ;;
    esac
  done
  clashes=$(migration_clashes "$d" "$mb" "$ours" "$theirs") \
    || { printf 'error\tgit diff-tree failed: %s\t-\t-\n' "$(awk 'NF{print; exit}' "$ERRF")"; return; }
  while IFS=$'\t' read -r a b; do   # the same number under two names: a conflict git doesn't see
    [ -n "$a" ] || continue
    for p in "$a" "$b"; do case " $real " in *" $p "*) ;; *) real="${real:+$real }$p" ;; esac; done
    case " $recipe " in *" migration-number:$a "*) ;; *) recipe="${recipe:+$recipe }migration-number:$a" ;; esac
  done <<EOF
$clashes
EOF
  for p in $links; do recipe="${recipe:+$recipe }gitlink:$p"; done
  if [ -n "$real" ]; then printf 'conflict\t%s\t%s\t%s\n' "$real${links:+ $links}" "${sens:--}" "${recipe:--}"
  elif [ -n "$links" ]; then printf 'gitlink\t%s\t-\t%s\n' "$links" "$recipe"
  elif [ "$4" = base ]; then
    git -C "$d" merge-base --is-ancestor "$theirs" "$ours" 2>"$ERRF"; rc=$?
    case "$rc" in
      0) printf 'clean\t-\t-\t-\n' ;;
      1) printf 'behind\t-\t-\t-\n' ;;
      *) printf 'error\tgit merge-base failed: %s\t-\t-\n' "$(awk 'NF{print; exit}' "$ERRF")" ;;
    esac
  else printf 'clean\t-\t-\t-\n'; fi
}

# conflict_rows <repos, space-separated; empty = every repo> <against…> — the conflicts
# table's rows (no header) into CROWS; returns 4 when a row is an `error`. CF_OLD_GIT is set
# when git can't dry-run a merge at all; CF_GIT_ERR when `git version` failed (every row an error, JSW-105).
CROWS="" CF_OLD_GIT="" CF_GIT_ERR=""
conflict_rows() {
  local only="$1" against="$2" set repo slug base role dir heads a res rc=0 lsr
  CROWS="" CF_OLD_GIT="" CF_GIT_ERR=""
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  merge_tree_ok
  case $? in 0) ;; 1) CF_OLD_GIT=${GIT_V:-unknown} ;; *) CF_GIT_ERR="git version failed: $(awk 'NF{print; exit}' "$ERRF")" ;; esac
  # row <repo> <against> <result> <files…> — <files…> is classify's three columns, or an error's reason.
  row() { case "$4" in *"	"*) CROWS="$CROWS$1	$2	$3	$4
" ;; *) CROWS="$CROWS$1	$2	$3	$4	-	-
" ;; esac; }
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    if [ -n "$only" ]; then case " $only " in *" $repo "*) ;; *) continue ;; esac; fi
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    if [ -n "$CF_OLD_GIT" ]; then
      row "$repo" "origin/$base" error "git ${CF_OLD_GIT:-unknown} has no merge-tree --write-tree (needs 2.38 or later)"; rc=4; continue
    fi
    if [ -n "$CF_GIT_ERR" ]; then row "$repo" "origin/$base" error "$CF_GIT_ERR"; rc=4; continue; fi
    if [ "$repo" != . ] && [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" != "$dir" ]; then
      row "$repo" "origin/$base" error "not checked out here, so it can't be read"; rc=4; continue
    fi
    # One look at origin's branches, then one fetch of those that exist.
    if ! lsr=$($TMOUT_CMD git -C "$dir" ls-remote --heads origin 2>"$ERRF"); then
      row "$repo" "origin/$base" error "can't read origin's branches: $(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
    fi
    heads=" $(printf '%s\n' "$lsr" | awk -F'\t' '{ sub("^refs/heads/", "", $2); print $2 }' | paste -sd' ' -) "
    has() { case "$heads" in *" $1 "*) return 0 ;; esac; return 1; }
    if ! has "$OPT_BRANCH"; then
      [ "$repo" = . ] || continue   # a member without the issue branch takes no part
      row "$repo" "origin/$base" error "origin has no $OPT_BRANCH"; rc=4; continue
    fi
    local refspecs="+refs/heads/$OPT_BRANCH:refs/remotes/origin/$OPT_BRANCH"
    has "$base" && refspecs="$refspecs +refs/heads/$base:refs/remotes/origin/$base"
    for a in $against; do has "$a" && refspecs="$refspecs +refs/heads/$a:refs/remotes/origin/$a"; done
    # shellcheck disable=SC2086  # a deliberate list of refspecs
    if ! fetch_again $TMOUT_CMD git -C "$dir" fetch -q origin $refspecs 2>"$ERRF"; then
      row "$repo" "origin/$base" error "fetch failed: $(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
    fi
    if has "$base"; then
      res=$(classify "$dir" "refs/remotes/origin/$OPT_BRANCH" "refs/remotes/origin/$base" base)
      row "$repo" "origin/$base" "${res%%	*}" "${res#*	}"; [ "${res%%	*}" = error ] && rc=4
    else
      row "$repo" "origin/$base" error "origin has no $base"; rc=4
    fi
    for a in $against; do
      [ "$a" != "$OPT_BRANCH" ] || continue
      if ! has "$a"; then
        [ "$repo" = . ] || continue   # the other issue doesn't touch this member
        row "$repo" "$a" error "origin has no $a"; rc=4; continue
      fi
      res=$(classify "$dir" "refs/remotes/origin/$OPT_BRANCH" "refs/remotes/origin/$a" other)
      row "$repo" "$a" "${res%%	*}" "${res#*	}"; [ "${res%%	*}" = error ] && rc=4
    done
  done <<EOF
$set
EOF
  return "$rc"
}

v_conflicts() {
  local rc
  need_branch
  conflict_rows "" "$OPT_AGAINST"; rc=$?
  printf '%s\n%s' "$CONFLICTS_HEADER" "$CROWS"
  exit "$rc"
}

RESOLUTIONS_HEADER=$(printf 'repo\tcommit\tby\tfiles')

# v_resolutions — the conflict-resolving merges on origin/--branch that its base lacks, per repo of the
# set, newest first (JSW-33): a merge whose parents, merged again, conflict — the resolve mode's
# (its Conflict-Resolved: trailer, by=agent) or one made by hand (by=hand). files: what it resolved.
# The reviewer's resolution review keys on them; `git show --remerge-diff <commit>` shows each.
# Every git read's exit status is checked: one that fails is an error row (exit 4), never a shorter clean list (JSW-105).
v_resolutions() {
  local set repo slug base role dir lsr m p1 p res by rc=0 parents merges body top
  need_branch
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  printf '%s\n' "$RESOLUTIONS_HEADER"
  merge_tree_ok
  case $? in
    0) ;;
    1) printf '.\t-\terror\tgit %s has no merge-tree --write-tree (needs 2.38 or later)\n' "$GIT_V"; exit 4 ;;
    *) printf '.\t-\terror\tgit version failed: %s\n' "$(awk 'NF{print; exit}' "$ERRF")"; exit 4 ;;
  esac
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    if [ "$repo" != . ]; then   # a member not checked out here is pinned: it takes no part in this worktree
      [ -e "$dir/.git" ] || continue
      if ! top=$(git -C "$dir" rev-parse --show-toplevel 2>"$ERRF"); then
        printf '%s\t-\terror\tgit can'"'"'t read its checkout: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
      fi
      [ "$top" = "$dir" ] || continue
    fi
    if ! lsr=$($TMOUT_CMD git -C "$dir" ls-remote --heads origin 2>"$ERRF"); then
      printf '%s\t-\terror\tcannot read the branches of origin: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
    fi
    printf '%s\n' "$lsr" | awk -F'\t' -v r="refs/heads/$OPT_BRANCH" '$2 == r { f = 1 } END { exit !f }' || continue  # no part
    if ! printf '%s\n' "$lsr" | awk -F'\t' -v r="refs/heads/$base" '$2 == r { f = 1 } END { exit !f }'; then
      printf '%s\t-\terror\torigin has no %s\n' "$repo" "$base"; rc=4; continue
    fi
    if ! fetch_again $TMOUT_CMD git -C "$dir" fetch -q origin "+refs/heads/$OPT_BRANCH:refs/remotes/origin/$OPT_BRANCH" \
         "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF"; then
      printf '%s\t-\terror\tfetch failed: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
    fi
    # The merges to look at: a rev-list that fails lists none, which must never read as "no resolution" (JSW-105).
    if ! merges=$(git -C "$dir" rev-list --merges "refs/remotes/origin/$OPT_BRANCH" "^refs/remotes/origin/$base" 2>"$ERRF"); then
      printf '%s\t-\terror\tgit rev-list failed: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
    fi
    for m in $merges; do
      if ! parents=$(git -C "$dir" rev-list --parents -n 1 "$m" 2>"$ERRF") || [ -z "$parents" ]; then
        printf '%s\t%s\terror\tgit rev-list can'"'"'t read its parents: %s\n' "$repo" "$m" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; continue
      fi
      parents=${parents#* }; p1=${parents%% *}
      for p in ${parents#* }; do
        res=$(classify "$dir" "$p1" "$p" other)
        case "${res%%	*}" in
          conflict|gitlink)
            if ! body=$(git -C "$dir" log -1 --format=%B "$m" 2>"$ERRF"); then   # never by=hand for a body not read
              printf '%s\t%s\terror\tgit log can'"'"'t read its message: %s\n' "$repo" "$m" "$(awk 'NF{print; exit}' "$ERRF")"; rc=4; break
            fi
            if printf '%s\n' "$body" | grep -q '^Conflict-Resolved:'; then by=agent; else by=hand; fi
            printf '%s\t%s\t%s\t%s\n' "$repo" "$m" "$by" "$(printf '%s' "$res" | cut -f2)"
            break ;;
          error) printf '%s\t%s\terror\t%s\n' "$repo" "$m" "$(printf '%s' "$res" | cut -f2)"; rc=4; break ;;
        esac
      done
    done
  done <<EOF
$set
EOF
  exit "$rc"
}

SINCE_HEADER=$(printf 'commit\tkind')

since_out() {   # since_out <verdict> <reason> [exit] — the since verb's answer, its rows from SROWS
  printf 'verdict=%s\nreason=%s\n%s\n' "$1" "$2" "$SINCE_HEADER"
  [ -z "$SROWS" ] || printf '%s' "$SROWS"
  exit "${3:-0}"
}
# since_err <what> — verdict=error (exit 4): a git read failed, its first stderr line (ERRF) said (JSW-105).
since_err() { since_out error "$1: $(awk 'NF{print; exit}' "$ERRF")" 4; }

# v_since — does an approval at --commit still cover origin/--branch in --repo (JSW-33)? Every commit
# on the branch since --commit that its base lacks, by kind: a resolution (a merge whose parents,
# merged again, conflict — a resolutions row), a base-merge (only origin/<base> commits merged in, and
# its tree is the clean merge's: nothing to review), or anything else, a merge or a commit, which no
# review read. A branch that doesn't contain --commit (a rebase, a force push) is a full re-review too.
# Every git read's exit status is checked: one that fails is verdict=error, never approved (JSW-105). A yes/no read
# (merge-base --is-ancestor) is "no" only on git's own 1; any other exit is unknown.
v_since() {
  local set line slug base role dir head c parents p1 p k res others=0 resol=0 n rc list mt tree why
  SROWS=""
  need_branch
  [ -n "$OPT_REPO" ] || die_usage "since needs --repo <path> (. for the root)"
  printf '%s' "$OPT_COMMIT" | grep -Eqx '[0-9a-f]{7,40}' || die_usage "since needs --commit <sha> (got '$OPT_COMMIT')"
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  line=$(printf '%s\n' "$set" | awk -F'\t' -v r="$OPT_REPO" '$1 == r')
  [ -n "$line" ] || die_usage "--repo '$OPT_REPO' is not one of this project's repos"
  IFS=$'\t' read -r _ slug base role <<EOF
$line
EOF
  dir="$ROOT"; [ "$OPT_REPO" = . ] || dir="$ROOT/$OPT_REPO"
  merge_tree_ok
  case $? in
    0) ;;
    1) since_out error "git $GIT_V has no merge-tree --write-tree (needs 2.38 or later)" 4 ;;
    *) since_err "git version failed" ;;
  esac
  if ! fetch_again $TMOUT_CMD git -C "$dir" fetch -q origin "+refs/heads/$OPT_BRANCH:refs/remotes/origin/$OPT_BRANCH" \
       "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF"; then
    since_out error "fetch failed: $(awk 'NF{print; exit}' "$ERRF")" 4
  fi
  head=$(git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$OPT_BRANCH^{commit}" 2>"$ERRF") && [ -n "$head" ] \
    || since_err "git rev-parse can't read origin/$OPT_BRANCH"
  git -C "$dir" merge-base --is-ancestor "$OPT_COMMIT" "$head" 2>"$ERRF"; rc=$?
  case "$rc" in
    0) ;;
    1) since_out full "origin/$OPT_BRANCH doesn't contain the approved $OPT_COMMIT (a rebase or a force push)" ;;
    *) # git's failure, or a commit this clone hasn't (a force push that dropped it, before this clone fetched it)
       why=$(awk 'NF{print; exit}' "$ERRF")
       git -C "$dir" rev-parse -q --verify "$OPT_COMMIT^{commit}" >/dev/null 2>"$ERRF"; rc=$?
       case "$rc" in
         1) since_out full "origin/$OPT_BRANCH doesn't contain the approved $OPT_COMMIT (a rebase or a force push)" ;;
         0) since_out error "git merge-base can't tell whether origin/$OPT_BRANCH contains $OPT_COMMIT: $why" 4 ;;
         *) since_err "git rev-parse can't tell whether $OPT_COMMIT is here" ;;
       esac ;;
  esac
  list=$(git -C "$dir" rev-list --reverse "$head" "^$OPT_COMMIT" "^refs/remotes/origin/$base" 2>"$ERRF") \
    || since_err "git rev-list failed"
  for c in $list; do
    parents=$(git -C "$dir" rev-list --parents -n 1 "$c" 2>"$ERRF") && [ -n "$parents" ] \
      || since_err "$c: git rev-list can't read its parents"
    parents=$(printf '%s\n' "$parents" | cut -d' ' -f2-)
    if [ "$parents" = "${parents#* }" ]; then SROWS="$SROWS$c	commit
"; others=$((others + 1)); continue; fi
    p1=${parents%% *}; k=""
    for p in ${parents#* }; do
      res=$(classify "$dir" "$p1" "$p" other)
      case "${res%%	*}" in
        conflict|gitlink) k=resolution; break ;;
        error) since_out error "$c: $(printf '%s' "$res" | cut -f2)" 4 ;;
      esac
    done
    if [ -z "$k" ]; then
      k=base-merge; n=0
      for p in ${parents#* }; do
        n=$((n + 1))
        git -C "$dir" merge-base --is-ancestor "$p" "refs/remotes/origin/$base" 2>"$ERRF"; rc=$?
        case "$rc" in 0) ;; 1) k=merge ;; *) since_err "$c: git merge-base can't tell whether ${p:0:12} is on origin/$base" ;; esac
      done
      [ "$n" -eq 1 ] || k=merge   # an octopus
      if [ "$k" = base-merge ]; then   # its tree is the clean merge's (merge-tree: 0 clean, 1 conflicts; else a failure)
        mt=$(git -C "$dir" merge-tree --write-tree "$p1" "${parents#* }" 2>"$ERRF"); rc=$?
        [ "$rc" -le 1 ] || since_err "$c: git merge-tree failed"
        tree=$(git -C "$dir" rev-parse --verify -q "$c^{tree}" 2>"$ERRF") && [ -n "$tree" ] \
          || since_err "$c: git rev-parse can't read its tree"
        [ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$mt" | head -1)" = "$tree" ] || k=merge
      fi
    fi
    SROWS="$SROWS$c	$k
"
    case "$k" in resolution) resol=$((resol + 1)) ;; merge) others=$((others + 1)) ;; esac
  done
  [ "$others" -eq 0 ] || since_out full "$others commit(s) since the approval no review read (a commit, or a merge that isn't a clean one of origin/$base)"
  [ "$resol" -eq 0 ] || since_out resolution-review "$resol conflict-resolving merge(s) since the approval, the rest clean merges of origin/$base"
  case "$head" in "$OPT_COMMIT"*) since_out approved "origin/$OPT_BRANCH is the approved commit" ;; esac
  since_out approved "only clean merges of origin/$base since the approval"
}

# --- the executor's verbs (provision, sync, push, open-prs) --------------------

fail() { printf 'error=%s\n' "$1"; exit 1; }

# on_branch <dir> — the repo at <dir> has the issue branch checked out.
on_branch() { [ "$(git -C "$1" branch --show-current 2>/dev/null)" = "$OPT_BRANCH" ]; }

members_of() { printf '%s\n' "$1" | awk -F'\t' '$4 == "member"'; }   # members_of <repo_set>

# own_base <member> — the member's own base (list's base column), whatever the story rule says.
own_base() { s_list | awk -F'\t' -v r="$1" 'NR > 1 && $1 == r { print $5; exit }'; }

# story_into_member <member> <story-branch> — push the story's branch to the member's origin, cut from the
# member's own base: no checkout moves.
story_into_member() {
  local own; own=$(own_base "$1")
  case "$own" in error|-|"") jst_branches "$ROOT/$1"; fail "$1: its base can't be read: ${JST_BR_ERR:-not checked out}" ;; esac
  fetch_again git -C "$ROOT/$1" fetch -q origin "$own" 2>"$ERRF" || fail "$1: can't fetch origin/$own: $(awk 'NF{print; exit}' "$ERRF")"
  git -C "$ROOT/$1" push -q origin "refs/remotes/origin/$own:refs/heads/$2" 2>"$ERRF" \
    || fail "$1: can't push the story's branch $2: $(awk 'NF{print; exit}' "$ERRF")"
}

v_provision() {

  local set mem repo slug base role on pinned="" provisioned="" name a
  need_branch
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  if [ -z "$mem" ]; then printf 'provisioned=\npinned=\n'; exit 0; fi
  on_branch "$ROOT" || fail "run provision from the issue worktree, on $OPT_BRANCH (the root is on '$(git -C "$ROOT" branch --show-current 2>/dev/null)')"
  OPT_ADD=$(printf '%s' "$OPT_ADD" | tr ',' ' ')
  for a in $OPT_ADD; do
    printf '%s\n' "$mem" | awk -F'\t' -v p="$a" '$1 == p { f = 1 } END { exit !f }' \
      || fail "--add $a: not a member (stack.d/stack.conf's MEMBERS lists the members)"
  done
  git -C "$ROOT" submodule update -q --init --recursive 2>"$ERRF" || fail "submodule update failed: $(awk 'NF{print; exit}' "$ERRF")"
  # Read again now that every member is checked out: a member's base is its own stack.d/stack.conf's (JSW-148).
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    case "$base" in error|-|"") jst_branches "$ROOT/$repo"
      fail "$repo: its $(if [ -n "$HOTFIX" ]; then echo "production branch (a hotfix's base)"; else echo base; fi) can't be read: ${JST_BR_ERR:-not checked out}" ;; esac
    if case " $OPT_ADD " in *" $repo "*) true ;; *) false ;; esac \
       && ! git -C "$ROOT/$repo" ls-remote --exit-code --heads origin "$OPT_BRANCH" >/dev/null 2>&1; then
      if [ -n "$STORY_BASE" ] && ! git -C "$ROOT/$repo" ls-remote --exit-code --heads origin "$base" >/dev/null 2>&1; then
        story_into_member "$repo" "$base"   # the story grows into this member: its branch, from the member's own base
      fi
      fetch_again git -C "$ROOT/$repo" fetch -q origin "$base" 2>"$ERRF" || fail "$repo: can't fetch origin/$base: $(awk 'NF{print; exit}' "$ERRF")"
      git -C "$ROOT/$repo" switch -q -c "$OPT_BRANCH" "origin/$base" 2>"$ERRF" || fail "$repo: can't create $OPT_BRANCH: $(awk 'NF{print; exit}' "$ERRF")"
      git -C "$ROOT/$repo" push -q -u origin "$OPT_BRANCH" 2>"$ERRF" || fail "$repo: created $OPT_BRANCH, but the push failed: $(awk 'NF{print; exit}' "$ERRF")"
    fi
    if git -C "$ROOT/$repo" ls-remote --exit-code --heads origin "$OPT_BRANCH" >/dev/null 2>&1; then
      if ! on_branch "$ROOT/$repo"; then
        fetch_again git -C "$ROOT/$repo" fetch -q origin "$OPT_BRANCH" 2>/dev/null
        if git -C "$ROOT/$repo" rev-parse -q --verify "refs/heads/$OPT_BRANCH" >/dev/null; then
          git -C "$ROOT/$repo" switch -q "$OPT_BRANCH" 2>"$ERRF"
        else
          git -C "$ROOT/$repo" switch -q -c "$OPT_BRANCH" --track "origin/$OPT_BRANCH" 2>"$ERRF"
        fi || fail "$repo: can't switch to $OPT_BRANCH: $(awk 'NF{print; exit}' "$ERRF")"
      fi
      git -C "$ROOT/$repo" config "branch.$OPT_BRANCH.parentbranch" "$base"
      git -C "$ROOT/$repo" submodule update -q --init --recursive 2>/dev/null
      provisioned="${provisioned:+$provisioned }$repo"
    else
      pinned="${pinned:+$pinned }$repo"
    fi
  done <<EOF
$mem
EOF
  git -C "$ROOT" config push.recurseSubmodules check
  printf 'provisioned=%s\npinned=%s\n' "$provisioned" "$pinned"
  exit 0
}

v_sync() {
  local set mem repo slug base role synced="" files
  need_branch
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    on_branch "$ROOT/$repo" || continue
    fetch_again git -C "$ROOT/$repo" fetch -q origin "$base" 2>"$ERRF" || fail "$repo: can't fetch origin/$base: $(awk 'NF{print; exit}' "$ERRF")"
    if ! git -C "$ROOT/$repo" merge -q --no-edit "origin/$base" >/dev/null 2>"$ERRF"; then
      files=$(git -C "$ROOT/$repo" diff --name-only --diff-filter=U | paste -sd' ' -)
      printf 'conflict=%s\nfiles=%s\nsynced=%s\n' "$repo" "${files:-$(awk 'NF{print; exit}' "$ERRF")}" "$synced"
      exit 1
    fi
    synced="${synced:+$synced }$repo"
  done <<EOF
$mem
EOF
  printf 'synced=%s\n' "$synced"
  exit 0
}

# needs_push <dir> — the issue branch there has commits its upstream lacks, or no upstream.
needs_push() {
  local n
  n=$(git -C "$1" rev-list --count '@{u}..HEAD' 2>/dev/null) || return 0
  [ "${n:-0}" -gt 0 ]
}

v_push() {
  local set mem repo slug base role pushed=""
  need_branch
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  while IFS=$'\t' read -r repo slug base role; do   # members first: the root may point at their commits
    [ -n "$repo" ] || continue
    on_branch "$ROOT/$repo" && needs_push "$ROOT/$repo" || continue
    git -C "$ROOT/$repo" push -q -u origin "$OPT_BRANCH" 2>"$ERRF" || fail "$repo: push failed: $(awk 'NF{print; exit}' "$ERRF")"
    pushed="${pushed:+$pushed }$repo"
  done <<EOF
$mem
EOF
  on_branch "$ROOT" || fail "the root isn't on $OPT_BRANCH"
  # A single repo always pushes, as the executor always did; with members, only when it has work.
  if [ -z "$mem" ] || needs_push "$ROOT"; then
    git -C "$ROOT" -c push.recurseSubmodules=check push -q -u origin "$OPT_BRANCH" 2>"$ERRF" \
      || fail "root: push failed: $(awk 'NF{print; exit}' "$ERRF")"
    pushed="${pushed:+$pushed }."
  fi
  printf 'pushed=%s\n' "$pushed"
  exit 0
}

PRSET_OPEN='<!-- jst:pr-set -->'; PRSET_CLOSE='<!-- /jst:pr-set -->'

# with_set <body-file> <section> — the body without any old PR-set section, then the new one.
with_set() {
  awk -v o="$PRSET_OPEN" -v c="$PRSET_CLOSE" '$0 == o { skip = 1 } !skip { print } $0 == c { skip = 0 }' "$1" \
    | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'
  printf '\n%s\n%s\n%s\n' "$PRSET_OPEN" "$2" "$PRSET_CLOSE"
}

v_open_prs() {
  local set mem repo slug base role prsout rc eff ahead url targets="" rows="" key section part="" root_row
  need_branch
  [ -n "$OPT_TITLE" ] || die_usage "open-prs needs --title"
  [ -f "$OPT_BODY" ] || die_usage "open-prs needs --body-file <an existing file>"
  # A hotfix's PRs go into production, the root's included (SDLC §4): a --base that isn't is a hotfix provisioned off
  # the wrong base, or a planned base passed by mistake (JSW-149). Nothing opened; the members' are their own production.
  [ -z "$HOTFIX" ] || [ "$ROOT_BASE" = "$PROD_BRANCH" ] \
    || fail "$OPT_BRANCH is a hotfix: its PRs go into each repo's production branch, the root's $PROD_BRANCH, not '$ROOT_BASE' — nothing opened"
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  key=$(printf '%s' "${OPT_BRANCH#*/}" | grep -oE '^[A-Za-z][A-Za-z0-9]*-[0-9]+' || true)
  prsout=$(v_prs); rc=$?
  [ "$rc" -eq 0 ] || fail "PRs unknown (prs exit $rc) — nothing opened"
  if [ -z "$mem" ]; then
    targets=$(printf '%s\n' "$set" | awk -F'\t' '$4 == "root"')
  else
    while IFS=$'\t' read -r repo slug base role; do
      [ -n "$repo" ] || continue
      # A member takes part when it has commits ahead of its base (it
      # gets a PR), or any PR already on the branch (merged ones land later).
      [ "$(git -C "$ROOT/$repo" rev-parse --show-toplevel 2>/dev/null)" = "$ROOT/$repo" ] || continue
      fetch_again git -C "$ROOT/$repo" fetch -q origin "$base" 2>/dev/null
      ahead=$(git -C "$ROOT/$repo" rev-list --count "origin/$base..refs/heads/$OPT_BRANCH" 2>/dev/null || echo 0)
      if [ "${ahead:-0}" -gt 0 ]; then
        part=1; targets="$targets$repo	$slug	$base	$role
"
      elif printf '%s\n' "$prsout" | awk -F'\t' -v r="$repo" 'NR > 1 && $1 == r && $4 != "none" { f = 1 } END { exit !f }'; then
        part=1
      fi
    done <<EOF
$mem
EOF
    # The root's own commits get their own PR too, into --base (JSW-88): it is
    # part of the set, reviewed with it, and merges last, after the lander has
    # put the members' pointers on its branch. No member taking part
    # (workspace-only, or members in scope that stayed empty): the root's PR
    # is the only one, as a single repo's.
    root_row=$(printf '%s\n' "$set" | awk -F'\t' '$4 == "root"')
    if [ -z "$part" ]; then targets=$root_row
    else
      fetch_again git -C "$ROOT" fetch -q origin "$ROOT_BASE" 2>/dev/null
      ahead=$(git -C "$ROOT" rev-list --count "origin/$ROOT_BASE..refs/heads/$OPT_BRANCH" 2>/dev/null || echo 0)
      if [ "${ahead:-0}" -gt 0 ] || printf '%s\n' "$prsout" | awk -F'\t' 'NR > 1 && $1 == "." && $4 == "OPEN" { f = 1 } END { exit !f }'; then
        targets="$targets$root_row
"
      fi
    fi
  fi
  printf 'repo\tslug\tpr\taction\turl\n'
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    eff=$(effective "$(printf '%s\n' "$prsout" | awk -F'\t' -v r="$repo" 'NR > 1 && $1 == r && $4 != "none"')" "$base")
    case "$eff" in
      stop*) fail "${eff#stop }" ;;
      OPEN*) url=$(printf '%s\n' "$prsout" | awk -F'\t' -v r="$repo" -v n="${eff#OPEN }" 'NR > 1 && $1 == r && $3 == n { print $6 }')
             printf '%s\t%s\t%s\texists\t%s\n' "$repo" "$slug" "${eff#OPEN }" "$url" ;;
      *)     url=$($TMOUT_CMD bash "$GH_SH" pr create -R "$slug" --base "$base" --head "$OPT_BRANCH" --title "$OPT_TITLE" \
                   --body-file "$OPT_BODY" 2>"$ERRF" | tail -1)
             [ -n "$url" ] || fail "$slug: gh pr create failed: $(awk 'NF{print; exit}' "$ERRF")"
             printf '%s\t%s\t%s\tcreated\t%s\n' "$repo" "$slug" "${url##*/}" "$url" ;;
    esac
  done <<EOF
$targets
EOF
  [ -n "$mem" ] && [ -n "$part" ] || exit 0   # a set of one has no PR-set section
  # Every open PR of the set lists the whole set, so a reviewer on any one sees the rest.
  prsout=$(v_prs) || exit 0
  section="**PR set** for $key (kept current by jira-sdlc):"$'\n'$(printf '%s\n' "$prsout" \
    | awk -F'\t' 'NR > 1 && $3 != "-" { print "- " $2 "#" $3 " — " $4 }')
  printf '%s\n' "$prsout" | awk -F'\t' 'NR > 1 && $4 == "OPEN" { print $2 "\t" $3 }' | while IFS=$'\t' read -r slug n; do
    $TMOUT_CMD bash "$GH_SH" pr view "$n" -R "$slug" --json body --jq .body > "$ERRF.cur" 2>/dev/null || continue
    with_set "$ERRF.cur" "$section" > "$ERRF.new"
    cmp -s "$ERRF.cur" "$ERRF.new" || $TMOUT_CMD bash "$GH_SH" pr edit "$n" -R "$slug" --body-file "$ERRF.new" >/dev/null 2>&1
  done
  rm -f "$ERRF.cur" "$ERRF.new"
  exit 0
}

# --- deliver (JSW-132) ----------------------------------------------------------------

# deliver_one <dir> <repo> <slug> <base> — push the branch in <dir> and see to its PR: its row on stdout. Refused or
# failed: error= (exit 1; 4 when its PRs are unknown), nothing of this repo pushed or opened but what it says.
deliver_one() {
  local dir="$1" repo="$2" slug="$3" base="$4" lsha rsha rows open nopen url how="" pr heads
  local -a cfg=()
  [ "$repo" = . ] && cfg=(-c push.recurseSubmodules=check)
  [ "$slug" != - ] || fail "$repo: origin isn't a github.com remote, so its PR can't be opened: nothing of it pushed"
  lsha=$(git -C "$dir" rev-parse -q --verify "refs/heads/$OPT_BRANCH^{commit}") || fail "$repo: no local $OPT_BRANCH here"
  rsha=$(git -C "$dir" ls-remote origin "refs/heads/$OPT_BRANCH" 2>"$ERRF") \
    || fail "$repo: can't read origin's $OPT_BRANCH: $(awk 'NF{print; exit}' "$ERRF")"
  rsha=$(printf '%s\n' "$rsha" | awk 'NR == 1 { print $1 }')
  if ! rows=$(pr_rows "$slug" "$OPT_BRANCH"); then
    printf 'error=%s: its PRs are unknown (%s): nothing of it pushed\n' "$slug" "$(awk 'NF{print; exit}' "$ERRF")"; exit 4
  fi
  open=$(printf '%s\n' "$rows" | awk -F'\t' '$2 == "OPEN"')
  nopen=$(printf '%s' "$open" | grep -c . || true)
  [ "$nopen" -le 1 ] || fail "$slug: $nopen open PRs from $OPT_BRANCH: close all but one, nothing of it pushed"
  pr=$(printf '%s\n' "$open" | cut -f1)
  if [ -n "$open" ] && [ "$(printf '%s\n' "$open" | cut -f3)" != "$base" ]; then
    fail "$slug: the open PR #$pr from $OPT_BRANCH targets $(printf '%s\n' "$open" | cut -f3), not $base: retarget or close it, nothing of it pushed"
  fi
  if [ -n "$rsha" ] && [ "$rsha" != "$lsha" ]; then
    fetch_again git -C "$dir" fetch -q origin "+refs/heads/$OPT_BRANCH:refs/remotes/origin/$OPT_BRANCH" 2>"$ERRF" \
      || fail "$repo: can't fetch origin's $OPT_BRANCH: $(awk 'NF{print; exit}' "$ERRF")"
    if git -C "$dir" merge-base --is-ancestor "$rsha" "$lsha" 2>/dev/null; then how=""
    elif [ -n "$open" ]; then
      fail "$repo: origin's $OPT_BRANCH has commits the local one lacks, on its open PR #$pr: bring them in first (git merge origin/$OPT_BRANCH on $OPT_BRANCH), nothing of it pushed"
    else
      # Replaced only when origin's tip is a past delivery's (the head of a PR from it, merged or closed, none open):
      # a branch pushed some other way, or moved after its PR ended, is someone's work, never overwritten.
      heads=$($TMOUT_CMD bash "$GH_SH" pr list -R "$slug" --head "$OPT_BRANCH" --state all --json headRefOid \
              --jq '.[].headRefOid' 2>"$ERRF") \
        || { printf 'error=%s: its PRs are unknown (%s): nothing of it pushed\n' "$slug" "$(awk 'NF{print; exit}' "$ERRF")"; exit 4; }
      printf '%s\n' "$heads" | grep -qxF "$rsha" \
        || fail "$repo: origin's $OPT_BRANCH has commits the local one lacks, and isn't a merged or closed PR's head: replace or delete it by hand, nothing of it pushed"
      how="--force-with-lease=refs/heads/$OPT_BRANCH:$rsha"
    fi
  fi
  if [ "$rsha" != "$lsha" ]; then
    git -C "$dir" "${cfg[@]}" push -q ${how:+"$how"} -u origin "refs/heads/$OPT_BRANCH:refs/heads/$OPT_BRANCH" 2>"$ERRF" \
      || fail "$repo: push failed: $(awk 'NF{print; exit}' "$ERRF")"
  fi
  if [ -n "$open" ]; then
    printf '%s\t%s\t%s\texists\t%s\n' "$repo" "$slug" "$pr" "$(printf '%s\n' "$open" | cut -f4)"; return 0
  fi
  url=$($TMOUT_CMD bash "$GH_SH" pr create -R "$slug" --base "$base" --head "$OPT_BRANCH" --title "$OPT_TITLE" \
        --body-file "$OPT_BODY" ${OPT_DRAFT:+--draft} 2>"$ERRF" | tail -1)
  [ -n "$url" ] || fail "$slug: pushed, but gh pr create failed: $(awk 'NF{print; exit}' "$ERRF")"
  printf '%s\t%s\t%s\tcreated\t%s\n' "$repo" "$slug" "${url##*/}" "$url"
}

# deliver_hooks — a stack/build whose ./stack is under contract 4 (its line 2, `# stack-contract: 4`) ends jira-sdlc's
# per-checkout hooks (JSW-137): the executor, the reviewer, QA and the app run ./stack itself then, so a commit on the
# branch removes whichever of DELIVER_HOOKS it tracks, before anything is pushed. They are jira-sdlc's to remove: the
# stack plugin never writes or deletes a host's files, and its survey never asks about them. None tracked (deleted on
# the survey's PR already), a stack/survey, or a stack under another contract or none: nothing, no commit. The commit
# is made in plumbing (no hook runs, no checkout touched); a worktree with the branch checked out (the build's) follows
# it (git read-tree -m -u), refused when it holds changes to those files. REMOVED= the paths removed, or empty.
DELIVER_HOOKS=".jst/bootstrap.sh .jst/bootstrap.ps1 .jst/teardown.sh .jst/teardown.ps1"
deliver_hooks() {
  local tip st blob f files="" list wt idx="$ERRF.idx" tree new
  REMOVED=""
  [ "$OPT_BRANCH" = stack/build ] || return 0
  tip=$(git -C "$ROOT" rev-parse -q --verify "refs/heads/$OPT_BRANCH^{commit}") || fail "can't read $OPT_BRANCH: nothing delivered"
  st=$(git -C "$ROOT" ls-tree "$tip" -- stack 2>"$ERRF") \
    || fail "can't read $OPT_BRANCH's ./stack: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  [ -n "$st" ] || return 0
  blob=$(git -C "$ROOT" cat-file blob "$tip:stack" 2>"$ERRF") \
    || fail "can't read $OPT_BRANCH's ./stack: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  [ "$(printf '%s\n' "$blob" | sed -n 2p)" = "# stack-contract: 4" ] || return 0
  # shellcheck disable=SC2086 # DELIVER_HOOKS and files are space-separated paths without spaces
  for f in $DELIVER_HOOKS; do
    st=$(git -C "$ROOT" ls-tree "$tip" -- "$f" 2>"$ERRF") \
      || fail "can't read $OPT_BRANCH's $f: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
    [ -z "$st" ] || files="$files${files:+ }$f"
  done
  [ -n "$files" ] || return 0
  list=$(git -C "$ROOT" worktree list --porcelain 2>"$ERRF") \
    || fail "can't read the worktrees: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  wt=$(printf '%s\n' "$list" | awk -v b="branch refs/heads/$OPT_BRANCH" '/^worktree /{w=substr($0,10)} $0==b{print w; exit}')
  if [ -n "$wt" ]; then
    # shellcheck disable=SC2086
    st=$(git -C "$wt" status --porcelain -- $files 2>"$ERRF") \
      || fail "can't read $wt's status: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
    [ -z "$st" ] || fail "$wt (on $OPT_BRANCH) has changes to $files: commit or undo them, nothing delivered"
  fi
  rm -f "$idx"
  # shellcheck disable=SC2086
  if ! GIT_INDEX_FILE="$idx" git -C "$ROOT" read-tree "$tip" 2>"$ERRF" \
     || ! GIT_INDEX_FILE="$idx" git -C "$ROOT" update-index --force-remove -- $files 2>"$ERRF" \
     || ! tree=$(GIT_INDEX_FILE="$idx" git -C "$ROOT" write-tree 2>"$ERRF") \
     || ! new=$(git -C "$ROOT" commit-tree "$tree" -p "$tip" \
                -m "stack build: remove jira-sdlc's .jst hooks (./stack is under stack contract 4)" 2>"$ERRF"); then
    rm -f "$idx"; fail "can't commit the hooks' removal on $OPT_BRANCH: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  fi
  rm -f "$idx"
  if [ -n "$wt" ]; then
    git -C "$wt" read-tree -m -u "$tip" "$new" 2>"$ERRF" \
      || fail "can't remove $files from $wt: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  fi
  if ! git -C "$ROOT" update-ref -m "repos.sh deliver: remove the .jst hooks" "refs/heads/$OPT_BRANCH" "$new" "$tip" 2>"$ERRF"; then
    [ -z "$wt" ] || git -C "$wt" read-tree -m -u "$new" "$tip" >/dev/null 2>&1
    fail "can't move $OPT_BRANCH to the hooks' removal: $(awk 'NF{print; exit}' "$ERRF"), nothing delivered"
  fi
  REMOVED=$files
}

# branch_record <dir> <branch> — SC_* (stackconf_read) from the branch's own stack.d/stack.conf (JSW-148, JSW-151),
# for a repo whose checkout records none yet; 1 when the branch records none either.
branch_record() {
  local tmp rc=0
  tmp=$(mktemp "${TMPDIR:-/tmp}/repos-conf.XXXXXX") || return 1
  git -C "$1" show "refs/heads/$2:stack.d/stack.conf" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  stackconf_read "$tmp" "$2's stack.d/stack.conf" || rc=1
  rm -f "$tmp"
  return $rc
}
# branch_record_base <dir> <branch> — the base the branch's own stack.d/stack.conf records; 1 when it records none.
branch_record_base() { branch_record "$1" "$2" || return 1; printf '%s' "$SC_BASE"; }

v_deliver() {
  local set mem repo slug base role rec targets="" root_row held fork moved row
  [ -n "$OPT_BRANCH" ] || die_usage "deliver needs --branch <the local branch to deliver>"
  [ -n "$OPT_TITLE" ] || die_usage "deliver needs --title"
  [ -f "$OPT_BODY" ] || die_usage "deliver needs --body-file <an existing file>"
  # Only the stack plugin's branches: deliver may replace origin's copy of the branch, so it never takes any other
  # (an issue's is push and open-prs'; a base, or whatever a model's last line names, is nobody's to replace).
  case "$OPT_BRANCH" in
    stack/survey|stack/build|stack/release) ;;
    *) die_usage "deliver is for the stack plugin's branches (stack/survey, stack/build, stack/release), not $OPT_BRANCH" ;;
  esac
  git -C "$ROOT" rev-parse -q --verify "refs/heads/$OPT_BRANCH^{commit}" >/dev/null || fail "no local branch $OPT_BRANCH in the root: nothing to deliver"
  # No base recorded yet (JSW-148): a first survey's branch carries the record its base lacks, so its own BASE_BRANCH
  # is where it goes; and its own MEMBERS the repo set (JSW-151).
  if [ -z "$ROOT_BASE" ]; then
    ROOT_BASE=$(branch_record_base "$ROOT" "$OPT_BRANCH") || fail "no base: $BASE_ERR, nor does $OPT_BRANCH record one — or pass --base <b>"
  fi
  if [ -n "$MEMBERS_ERR" ]; then
    branch_record "$ROOT" "$OPT_BRANCH" || fail "no members: $MEMBERS_ERR, nor does $OPT_BRANCH record them"
    MEMBERS_CFG=$SC_MEMBERS MEMBERS_ERR=""
    [ -n "$MEMBERS_CFG" ] || . "$SC_DIR/strategies/single.sh"
  fi
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  fetch_again git -C "$ROOT" fetch -q origin "+refs/heads/$ROOT_BASE:refs/remotes/origin/$ROOT_BASE" 2>"$ERRF" \
    || fail "can't fetch origin/$ROOT_BASE: $(awk 'NF{print; exit}' "$ERRF")"
  # What the branch changed is measured from where it left the base (the merge base), not the base's tip: a pointer
  # the base moved meanwhile isn't the branch's.
  fork=$(git -C "$ROOT" merge-base "refs/heads/$OPT_BRANCH" "refs/remotes/origin/$ROOT_BASE" 2>"$ERRF") \
    || fail "$OPT_BRANCH and origin/$ROOT_BASE share no history: nothing delivered"
  [ "$fork" != "$(git -C "$ROOT" rev-parse "refs/heads/$OPT_BRANCH")" ] \
    || fail "$OPT_BRANCH has no commit origin/$ROOT_BASE lacks: nothing to deliver"
  # --ignore-submodules=none: a member set to ignore (submodule.<name>.ignore, diff.ignoreSubmodules) still moved.
  moved=$(git -C "$ROOT" diff-tree -r --no-commit-id --ignore-submodules=none "$fork" "refs/heads/$OPT_BRANCH" 2>"$ERRF") \
    || fail "can't read what $OPT_BRANCH changed: $(awk 'NF{print; exit}' "$ERRF")"
  # Every submodule the branch moved to a commit its origin lacks is delivered too, and first: a member's own <b>
  # must hold it; a submodule that isn't a member can't be delivered, so it is refused before anything is pushed.
  while IFS=$'\t' read -r rec repo; do
    [ -n "$repo" ] || continue
    set -- $rec; [ "$2" = 160000 ] || continue   # :oldmode newmode oldsha newsha status: a gitlink there now
    rec=$4
    row=$(printf '%s\n' "$mem" | awk -F'\t' -v p="$repo" '$1 == p')
    [ "$(git -C "$ROOT/$repo" rev-parse --show-toplevel 2>/dev/null)" = "$ROOT/$repo" ] \
      || fail "$repo: $OPT_BRANCH moves its pointer, but it isn't checked out here: nothing delivered"
    if [ -n "$row" ] && git -C "$ROOT/$repo" merge-base --is-ancestor "$rec" "refs/heads/$OPT_BRANCH" 2>/dev/null; then
      IFS=$'\t' read -r repo slug base role <<<"$row"
      case "$base" in error|-|"")   # the member records no base yet: its own branch's record, as the root's
        base=$(branch_record_base "$ROOT/$repo" "$OPT_BRANCH") || { jst_branches "$ROOT/$repo"; fail "$repo: no base: $JST_BR_ERR, nor does its $OPT_BRANCH record one"; }
        row=$(printf '%s\t%s\t%s\t%s' "$repo" "$slug" "$base" "$role") ;;
      esac
      fetch_again git -C "$ROOT/$repo" fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF" \
        || fail "$repo: can't fetch origin/$base: $(awk 'NF{print; exit}' "$ERRF")"
      # Its own <b> holds the commit: it takes part (pushed, its PR opened or kept), unless its base has it all.
      if ! git -C "$ROOT/$repo" merge-base --is-ancestor "refs/heads/$OPT_BRANCH" "refs/remotes/origin/$base" 2>/dev/null; then
        targets="$targets$row
"
        continue
      fi
    fi
    fetch_again git -C "$ROOT/$repo" fetch -q origin 2>"$ERRF" || fail "$repo: can't fetch its origin: $(awk 'NF{print; exit}' "$ERRF")"
    held=$(git -C "$ROOT/$repo" for-each-ref --contains "$rec" --format='%(refname)' refs/remotes/origin 2>"$ERRF") \
      || fail "$repo: $OPT_BRANCH records $rec, which isn't here: nothing delivered"
    if [ -z "$held" ] && [ -z "$row" ]; then
      fail "$repo: $OPT_BRANCH records $rec, which its origin lacks, and it isn't one of MEMBERS (stack.d/stack.conf), so it can't be delivered: add it to MEMBERS, or push it, nothing delivered"
    fi
    [ -n "$held" ] || fail "$repo: $OPT_BRANCH records $rec, which its own $OPT_BRANCH doesn't hold and its origin lacks: nothing delivered"
    # on its origin already: only the root's pointer moves
  done <<EOF
$(printf '%s\n' "$moved")
EOF
  root_row=$(printf '%s\n' "$set" | awk -F'\t' '$4 == "root"')
  deliver_hooks
  printf 'branch=%s\nbase=%s\n' "$OPT_BRANCH" "$ROOT_BASE"
  [ -z "$REMOVED" ] || printf 'removed=%s\n' "$REMOVED"
  printf 'repo\tslug\tpr\taction\turl\n'
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    if [ "$repo" = . ]; then deliver_one "$ROOT" . "$slug" "$base"; else deliver_one "$ROOT/$repo" "$repo" "$slug" "$base"; fi
  done <<EOF
$targets$root_row
EOF
  exit 0
}

# --- remove-check ---------------------------------------------------------------

# own_branches <dir> — the branches removing this worktree would lose: every
# one when no other worktree shares <dir>'s git dir (a member checked out only
# here), else just the one checked out (the root's branches live on in the main
# checkout, so an unrelated branch's commits are no reason to keep this one).
# 1 when a git read fails, its reason in ERRF: no list, never "no branches" (JSW-105).
own_branches() {
  local out what
  what="git worktree list"; out=$(git -C "$1" worktree list --porcelain 2>"$ERRF") || { ob_fail "$what"; return 1; }
  if [ "$(printf '%s\n' "$out" | grep -c '^worktree ')" -gt 1 ]; then
    what="git branch"; out=$(git -C "$1" branch --show-current 2>"$ERRF") || { ob_fail "$what"; return 1; }
  else
    what="git for-each-ref"; out=$(git -C "$1" for-each-ref --format='%(refname:short)' refs/heads 2>"$ERRF") || { ob_fail "$what"; return 1; }
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
}
ob_fail() { local r; r=$(awk 'NF{print; exit}' "$ERRF"); printf '%s failed: %s\n' "$1" "$r" > "$ERRF"; }

# unpushed_ok <dir> <slug> — exit 0 when every commit on no remote is covered by a merged PR's head (printing the ok
# row's detail), 1 when one isn't (printing the reason), 2 when it can't tell (the reason): a git read that fails is
# can't tell, never "nothing unpushed" (JSW-105).
unpushed_ok() {
  local dir="$1" slug="$2" b bs tip heads h covered cur out rc any=""
  git -C "$dir" rev-parse -q --verify HEAD >/dev/null 2>"$ERRF"; rc=$?
  case "$rc" in
    0) ;;
    1) echo "clean, everything pushed"; return 0 ;;   # no commit yet
    *) echo "git rev-parse can't read HEAD: $(awk 'NF{print; exit}' "$ERRF")"; return 2 ;;
  esac
  cur=$(git -C "$dir" branch --show-current 2>"$ERRF") || { echo "git branch failed: $(awk 'NF{print; exit}' "$ERRF")"; return 2; }
  if [ -z "$cur" ]; then
    out=$(git -C "$dir" log HEAD --not --remotes --branches --format=%h -1 2>"$ERRF") \
      || { echo "git log failed: $(awk 'NF{print; exit}' "$ERRF")"; return 2; }
    [ -z "$out" ] || { echo "a detached HEAD holds commits on no branch and no remote"; return 1; }
  fi
  bs=$(own_branches "$dir") || { awk 'NF{print; exit}' "$ERRF"; return 2; }
  for b in $bs; do
    out=$(git -C "$dir" log "$b" --not --remotes --format=%h 2>"$ERRF") \
      || { echo "git log failed: $(awk 'NF{print; exit}' "$ERRF")"; return 2; }
    [ -n "$out" ] || continue
    [ "$slug" != - ] || { echo "$b has commits on no remote, and origin isn't GitHub, so merged PRs can't be checked"; return 2; }
    tip=$(git -C "$dir" rev-parse -q --verify "$b^{commit}" 2>"$ERRF") && [ -n "$tip" ] \
      || { echo "git rev-parse can't read $b: $(awk 'NF{print; exit}' "$ERRF")"; return 2; }
    heads=$($TMOUT_CMD bash "$GH_SH" pr list -R "$slug" --head "$b" --state merged --json headRefOid --jq '.[].headRefOid' 2>"$ERRF") \
      || { echo "$b: merged PRs unknown: $(awk 'NF{print; exit}' "$ERRF")"; return 2; }
    covered=""
    for h in $heads; do
      [ "$h" = "$tip" ] && { covered=1; break; }
      git -C "$dir" merge-base --is-ancestor "$tip" "$h" 2>"$ERRF"; rc=$?
      case "$rc" in
        0) covered=1; break ;;
        1) ;;
        *) # a head this clone hasn't (its branch deleted, never fetched) covers nothing provable; else git failed
           git -C "$dir" rev-parse -q --verify "$h^{commit}" >/dev/null 2>/dev/null; [ $? -eq 1 ] \
             || { echo "$b: git merge-base can't tell whether ${h:0:12} contains it"; return 2; } ;;
      esac
    done
    [ -n "$covered" ] || { echo "$b has commits on no remote ($(printf '%s\n' "$out" | wc -l | tr -d ' ')), and no merged PR covers them"; return 1; }
    any=1
  done
  if [ -n "$any" ]; then echo "commits on no remote are the head of a merged PR"; else echo "clean, everything pushed"; fi
  return 0
}

v_remove_check() {
  local set repo slug base role dir st why rc res safe=yes top flags
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  printf 'repo\tresult\tdetail\n'
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    if [ "$repo" != . ]; then   # a member not checked out here holds no work here; a read that fails is unknown
      [ -e "$dir/.git" ] || { printf '%s\tok\tnot checked out here\n' "$repo"; continue; }
      if ! top=$(git -C "$dir" rev-parse --show-toplevel 2>"$ERRF"); then
        printf '%s\tunknown\tgit can'"'"'t read its checkout: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; safe=no; continue
      fi
      [ "$top" = "$dir" ] || { printf '%s\tok\tnot checked out here\n' "$repo"; continue; }
    fi
    # The root's gitlink drift isn't work: moving gitlinks is landing's job.
    flags=""; [ "$repo" = . ] && flags="--ignore-submodules=all"
    # shellcheck disable=SC2086  # $flags: one flag or none
    if ! st=$(git -C "$dir" status --porcelain $flags 2>"$ERRF"); then
      printf '%s\tunknown\tgit status failed: %s\n' "$repo" "$(awk 'NF{print; exit}' "$ERRF")"; safe=no; continue
    fi
    if [ -n "$st" ]; then
      printf '%s\tdirty\t%s uncommitted or untracked path(s)\n' "$repo" "$(printf '%s\n' "$st" | wc -l | tr -d ' ')"; safe=no; continue
    fi
    why=$(unpushed_ok "$dir" "$slug"); rc=$?
    case "$rc" in
      0) res=ok ;;
      1) res=unpushed; safe=no ;;
      *) res=unknown; safe=no ;;
    esac
    printf '%s\t%s\t%s\n' "$repo" "$res" "$why"
  done <<EOF
$set
EOF
  printf 'safe=%s\n' "$safe"
  [ "$safe" = yes ]; exit $?
}

# --- stories: cut (JSW-72) --------------------------------------------------
# A story is a Jira Story; its features are its Sub-tasks; "B depends on A" is a "Blocks" link,
# A blocks B. Jira is read through jira.sh with --role (it has no default credential); PRs with the
# one rule for reading them (pr_rows: --head, every state, an empty answer asked twice).
# An issue's story is its parent only when the issue is a sub-task (STORY_OF_JQ, jira-api-reference.md
# §10): a Story, Task or Bug under an Epic has the epic as its parent, its epic, never its story (JSW-75).

JIRA_SH="$SC_DIR/jira.sh"
STORY_OF_JQ='if .fields.issuetype.subtask == true then .fields.parent.key // empty else empty end'

jira_read() {   # jira_read <args…> — jira.sh as --role; its stderr's first line in $ERRF on failure
  bash "$JIRA_SH" --role "$OPT_ROLE" "$@" 2>"$ERRF"
}

# slugify <text> — jira-api-reference §12: lowercase, spaces → hyphens, punctuation stripped.
slugify() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 -]+//g; s/[ -]+/-/g; s/^-//; s/-$//'
}

# origin_branch <heads> <KEY> — the issue's branch among ls-remote's heads; empty when none, "several" when ambiguous.
origin_branch() {
  local m
  m=$(printf '%s\n' "$1" | awk -F'\t' -v k="$2" '{ b = $2; sub("^refs/heads/", "", b) }
       b ~ ("^(feature|hotfix)/" k "-") || b == "feature/" k || b == "hotfix/" k { print b }')
  case "$(printf '%s' "$m" | grep -c .)" in 0) ;; 1) printf '%s' "$m" ;; *) printf 'several' ;; esac
}

# cut_worktree <branch> <KEY> — the worktree holding <branch>, added at <WORKTREES_DIR>/worktree-<KEY> when none does.
cut_worktree() {
  local wt dir
  wt=$(git -C "$ROOT" worktree list --porcelain | awk -v b="refs/heads/$1" '/^worktree / { w = substr($0, 10) } $0 == "branch " b { print w; exit }')
  if [ -n "$wt" ]; then printf '%s' "$wt"; return; fi
  dir=$(cfg WORKTREES_DIR || true)
  case "$dir" in /*) ;; *) fail "WORKTREES_DIR is unset or not an absolute path (.jst/jira-sdlc-tools.env) — nowhere to add the worktree" ;; esac
  [ -d "$dir" ] || fail "WORKTREES_DIR ($dir) doesn't exist — create it, then cut again"
  git -C "$ROOT" worktree add -q "$dir/worktree-$2" "$1" 2>"$ERRF" || fail "git worktree add failed: $(awk 'NF{print; exit}' "$ERRF")"
  printf '%s' "$dir/worktree-$2"
}

# cut_provision <worktree> [<members>] — repos.sh provision there (with --add); prints its provisioned= value.
cut_provision() {
  local out
  # A fresh worktree has no .jst/ when the project keeps it untracked: provide it as the executor's first step does.
  out=$(cd "$1" && bash "$SC_DIR/ensure_local_env.sh" 2>&1) || fail "ensure_local_env in $1: $(printf '%s\n' "$out" | awk 'NF{print; exit}')"
  out=$(cd "$1" && bash "$SC_DIR/repos.sh" provision ${2:+--add "$2"} 2>&1) || fail "provision in $1: $(printf '%s\n' "$out" | sed -n 's/^error=//p' | head -1)"
  printf '%s\n' "$out" | sed -n 's/^provisioned=//p'
}

# cut_answer <KEY> — the machine's answer for KEY (repos.sh next's fields, machine/act.sh), into CUT_ANS: what cut
# may do is next's state, never a reading of its own (JSW-93: plan's readiness, deleted with it).
CUT_ANS=""
cut_answer() {
  mc_requires; mc_scratch; mc_read "$1" next
  CUT_ANS=$(jq -r -f "$MACHINE_JQ" --arg view next "$MC_DIR/facts.json") || fail "the machine's decide failed for $1 (a bug: JSW_MACHINE_FACTS=<file> keeps the facts)"
}
cut_field() { printf '%s\n' "$CUT_ANS" | sed -n "s/^$1=//p" | head -1; }

v_cut() {
  local js summary parent set mem repo slug base role line state reason b sb heads wt members="" added="" a fbase
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  js=$(jira_read issue view "$OPT_KEY" --fields summary,issuetype,parent) || { printf 'error=Jira can'"'"'t read %s: %s\n' "$OPT_KEY" "$(awk 'NF{print; exit}' "$ERRF")"; exit 4; }
  summary=$(printf '%s' "$js" | jq -r '.fields.summary // ""')
  parent=$(printf '%s' "$js" | jq -r "$STORY_OF_JQ")

  mem=$(members_of "$set")
  if [ -n "$parent" ]; then   # a feature
    [ -z "$OPT_ADD" ] || die_usage "--add is for a story's branch: a feature takes its story's members (provision --add grows them)"
    cut_answer "$OPT_KEY"
    state=$(cut_field state); reason=$(cut_field reason); sb=$(cut_field base)
    case "$state" in
      blocked) [ "$(cut_field blocked_by)" != "$parent" ] || fail "the story $parent has no branch on origin yet — repos.sh cut $parent cuts it"
               fail "$OPT_KEY is blocked by $(cut_field blocked_by | tr ',' ' ') — cut it once they merge" ;;
      merged)  fail "$OPT_KEY is merged into $sb — nothing to cut" ;;
      unknown) fail "the machine can't read $OPT_KEY: $reason" ;;
      stopped) fail "$OPT_KEY is stopped: $reason" ;;
      "")      fail "repos.sh next gave no state for $OPT_KEY" ;;
    esac
    [ "$(cut_field kind)" = feature ] || fail "$OPT_KEY isn't a feature of $parent in Jira"
    case "$sb" in ""|-|"$BASE_BRANCH") fail "the story $parent has no branch on origin yet — repos.sh cut $parent cuts it" ;; esac
    act_cut_feature "$OPT_KEY" "$sb"
    printf 'cut=%s\nbranch=%s\nbase=%s\nworktree=%s\nmembers=%s\n' "$OPT_KEY" "$ACT_CUT_BRANCH" "$sb" "$ACT_CUT_WT" "$ACT_CUT_MEMBERS"
    exit 0
  fi
  # a story
  heads=$($TMOUT_CMD git -C "$ROOT" ls-remote --heads origin 2>"$ERRF") || fail "can't read the branches on origin: $(awk 'NF{print; exit}' "$ERRF")"
  sb=$(origin_branch "$heads" "$OPT_KEY")
  [ "$sb" != several ] || fail "$OPT_KEY has several branches on origin — keep one"
  if [ -z "$sb" ]; then
    fbase=${OPT_BASE:-$BASE_BRANCH}
    [ -n "$fbase" ] || fail "no base: $BASE_ERR — or pass --base <b>"
    OPT_ADD=$(printf '%s' "$OPT_ADD" | tr ',' ' ')
    for a in $OPT_ADD; do
      printf '%s\n' "$mem" | awk -F'\t' -v p="$a" '$1 == p { f = 1 } END { exit !f }' || fail "--add $a: not a member (stack.d/stack.conf's MEMBERS lists the members)"
      [ "$(git -C "$ROOT/$a" rev-parse --show-toplevel 2>/dev/null)" = "$ROOT/$a" ] || fail "--add $a: not checked out here — cut the story from the main checkout"
    done
    sb="feature/$OPT_KEY-$(slugify "$summary")"
    fetch_again git -C "$ROOT" fetch -q origin "+refs/heads/$fbase:refs/remotes/origin/$fbase" 2>"$ERRF" || fail "can't fetch origin/$fbase: $(awk 'NF{print; exit}' "$ERRF")"
    git -C "$ROOT" rev-parse -q --verify "refs/heads/$sb" >/dev/null || git -C "$ROOT" branch -q --no-track "$sb" "refs/remotes/origin/$fbase" 2>"$ERRF" \
      || fail "can't create $sb: $(awk 'NF{print; exit}' "$ERRF")"
    git -C "$ROOT" push -q -u origin "$sb" 2>"$ERRF" || fail "created $sb, but the push failed: $(awk 'NF{print; exit}' "$ERRF")"
    git -C "$ROOT" config "branch.$sb.parentbranch" "$fbase"
    for a in $OPT_ADD; do story_into_member "$a" "$sb"; added="${added:+$added }$a"; done
    printf 'cut=%s\nbranch=%s\nbase=%s\nworktree=\nmembers=%s\n' "$OPT_KEY" "$sb" "$fbase" "$added"
    exit 0
  fi
  [ -z "$OPT_ADD" ] || fail "$OPT_KEY already has its branch ($sb) — a feature's executor grows the story into a member (provision --add)"
  cut_answer "$OPT_KEY"
  state=$(cut_field state); reason=$(cut_field reason)
  case "$state" in
    planned|collecting) fail "$OPT_KEY is $state ($reason) — its worktree comes once every feature has merged" ;;
    refresh) fail "$OPT_KEY is $state ($reason) — its worktree comes once that refresh is done" ;;
    merged)  fail "$OPT_KEY is merged — nothing to cut" ;;
    unknown) fail "the machine can't read $OPT_KEY: $reason" ;;
    stopped) fail "$OPT_KEY is stopped: $reason" ;;
    "")      fail "repos.sh next gave no state for $OPT_KEY" ;;
  esac
  act_story_worktree "$OPT_KEY" "$sb"
  fbase=$(git -C "$ROOT" config "branch.$sb.parentbranch" 2>/dev/null || true)
  printf 'cut=%s\nbranch=%s\nbase=%s\nworktree=%s\nmembers=%s\n' "$OPT_KEY" "$sb" "$fbase" "$ACT_CUT_WT" "$ACT_CUT_MEMBERS"
  exit 0
}

# --- the story machine (stories-spec.md): next, story, advance, lease ---------------------------------
. "$SC_DIR/machine/collect.sh"
. "$SC_DIR/machine/lock.sh"
. "$SC_DIR/machine/land.sh"
. "$SC_DIR/machine/refresh.sh"
. "$SC_DIR/machine/act.sh"
. "$SC_DIR/machine/qa.sh"
. "$SC_DIR/machine/merge.sh"
. "$SC_DIR/_playground.sh"

"s_${VERB//-/_}"
