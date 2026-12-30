# AGENTS.md

This repo is a private Claude Code plugin **marketplace** that ships one
plugin, `jira-sdlc` — three coupled skills (`jira-task-assigner`,
`jira-task-executor`, `jira-task-reviewer`) that plan a feature into Jira
issues + git worktrees, implement each piece in parallel, and then
review the set, plus `jira-task-qa`, an optional QA run between the executor
and the reviewer that follows the executor's QA plan in Chrome (the contract
the three share is `skills/_shared/qa-plan.md`), and `jst-install`, which
sets a project up for them and is not part of that lifecycle. `lead` (JSW-55)
is for a project managed by the jira-sdlc web app: it starts the lead
conversation with the Lead view's start code, through `jsw.sh`, which binds
the lead to that Claude Code conversation; `handover` (JSW-56) writes the
outgoing lead's brief into the app for the next one. Full explanation, architecture diagram, and
usage walkthrough live in [README.md](plugins/jira-sdlc/README.md) — this file
is deliberately shorter and only covers what's easy to get wrong.

A second plugin, **`stack`** (`plugins/stack/`, JSW-131), sits beside it, for running and shipping a project:
`/stack:survey` and `/stack:build` give any project a `./stack` (stack contract 4,
`plugins/stack/skills/_shared/contract.md`), with or without jira-sdlc, and `/stack:release` (JSW-143) its release
workflows (the generic pair and their logic, `plugins/stack/skills/_shared/release/`; a workspace's `release-all.yml`). It is self-contained (everything it reads is under `plugins/stack/`, since an
install copies only the plugin's root), bash only (Windows through WSL), needs no `.jst/`, and never
pushes: each skill commits on a local branch (`stack/survey`, `stack/build`, `stack/release`) and names it in its marker.
Its README is [plugins/stack/README.md](plugins/stack/README.md). jira-sdlc's own survey and stack skills are gone
(JSW-132): jst-install, the web app's Stack tab and the docs call `/stack:survey`, `/stack:build` and `/stack:release` directly, and a
stack skill's branch is delivered by jira-sdlc, `repos.sh deliver` (pushed, its PRs opened with jira-sdlc's
credentials; `contracts/repos-deliver.txt`). Their markers are `contracts/setup-markers.txt`, whose sources are the
stack plugin's skills (a source under `plugins/` is the repo's: `check-contracts.sh` finds it there). The instances
are `./stack`'s too (JSW-133): jira-sdlc has no instance tooling of its own (its instance helper, its copies of the stack
library and the hooks for a stack project are gone). When `./stack`'s line 2 is `# stack-contract: 4`, the executor
(step 1a), the reviewer's cleanup (its report's *Next step*), the QA skill and the web app call
`./stack start --instance auto --kind issue|job`, `./stack status --instance auto` and `./stack teardown --instance N|auto`
directly, and `repos.sh playground` runs `./stack clone`, then `./stack start --instance N`; `.jst/bootstrap.sh` stays
only for a project with no stack. A stack under an older contract is refused (no compatibility). The contracts on
those lines (`stack-verbs`, `stack-main-verbs`, `stack-resources`) name the stack plugin's files as their sources.

## The one rule that matters most

Every project-specific value (Jira project key, worktrees path, test
commands, workflow status names) is a `<TOKEN>`
resolved from `.jst/jira-sdlc-tools.env` in the project root
(see `plugins/jira-sdlc/skills/_shared/project-config.md` for a description of
each variable) — never a literal.
**Never hardcode a real project's value into a skill file.** If you're
about to type an actual Jira key, a real path, or a specific framework
name into a `SKILL.md` body, it belongs in `.jst/jira-sdlc-tools.env`'s example
table instead, referenced through a token. This repo's entire value is
being reusable across projects; a hardcoded literal quietly breaks that
for the next person who installs it.

## Editing a skill — keep it small but effective

The three `SKILL.md` files under `plugins/jira-sdlc/skills/` are prompts
an LLM re-reads on every run, so every line costs context and adds a
place to misread. The guidelines below are working hypotheses — each
helps in a specific way and has a known failure mode; the full
reasoning, caveats, and how we plan to test them live in
[docs/skill-development-considerations.md](docs/skill-development-considerations.md).

- **If it fits in one line, prefer one line.** The payoff is
  reliability, not tokens: instructions buried mid-file get skipped or
  half-applied. Caveat: over-terse is worse than over-long — cut
  redundancy and hedging, keep the "why" on load-bearing rules. If a
  rule won't compress, it's probably not crisp yet; fix the rule first.
- **If it can be scripted, consider scripting it.** Deterministic
  sequences belong in `skills/_shared/scripts/posix/`, with the SKILL.md
  reduced to "run X, act on its output" — a script collapses N model
  round trips into one bash call and runs identically every time,
  where prose re-derivation is slower and each run is a fresh chance
  to glitch. `statuscheck.sh` is the pattern to copy. Caveat: scripts
  fail differently, not less — a script bug is wrong 100% of the time
  and rots silently in a repo with no tests. Script the stable
  deterministic parts; leave judgment and error recovery to the model.
- **Pseudo-code over prose — for closed decision spaces.** When every
  case the model will meet is one of the enumerated branches, a
  decision table or numbered if/else misparses less than paragraphs.
  Caveat: when reality can land outside the listed branches, rigid
  structure makes the model force-fit the nearest branch instead of
  reasoning — there, a sentence of "prefer X because Y" generalizes
  better.
- **Explain why over stacking MUSTs.** ALL-CAPS ALWAYS/NEVER is a
  yellow flag; one clause of reasoning generalizes better than a bare
  imperative.
- **No fixed word budget for SKILL.md, for now.** The user lifted it on
  2026-12-04 (JSW-110): "I don't want to be tied to a specific amount of
  words. It's better we do it as we want, and later we will narrow it
  after it works as expected." Write what the skill needs. Move detail
  that isn't needed on every run to `skills/_shared/*.md` (loaded only
  when the skill says to) when the skill reads better for it, not to meet
  a number. `bash scripts/check-skill-size.sh` still prints each skill's
  words and lines, so the sizes stay visible for when a limit comes back;
  it judges nothing. It counts **words, not lines**, because a line count
  isn't stable under reformatting: JST-230's rewrap took
  `jira-task-reviewer` 415 → 714 lines while its word count moved by
  *five*.

**Every command a skill's blocks run must be one its `allowed-tools` pre-approves** (JSW-91, D16): no
skill lists bare `Bash`, so anything else stops for a prompt, and the lead runs unattended. Claude Code
(probed on 2.1.339) matches a rule against the command's literal text, every part of a compound command
separately, and never pre-approves a variable in the script path (`bash "$S/x.sh"`), a variable set in the
same command, a heredoc, a redirection into a file, a subshell or a loop. So: call scripts by their literal
`bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/<X>.sh" …` path (the loader substitutes it in both
the body and `allowed-tools`), write files with the Write tool, and give each script one anchored rule,
`Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/<X>.sh" *)`: a `Bash(bash *X.sh*)` would also
approve a `user.sh` call whose arguments name X.sh. `scripts/lib/skill_allow_check.py` models this, and
`check-machine.sh`'s section 14 fails on anything it prints, for jira-sdlc's skills and the stack plugin's (JSW-137:
`/stack:build`'s routine steps are `stack-build.sh` calls, its Monitor watch pre-approved).

For any non-trivial skill change (new skill, restructure, description
rewrite), use the **skill-creator** skill
(https://claude.com/plugins/skill-creator; github copy of its guide:
[https://github.com/anthropics/skills/blob/main/skills/skill-creator/SKILL.md](https://github.com/anthropics/skills/blob/main/skills/skill-creator/SKILL.md)) instead of
freehanding — it covers drafting, eval loops, and when to bundle
scripts. One caveat: skip its description-optimization advice ("make
descriptions pushy" for auto-triggering) — all three skills set
`disable-model-invocation: true`, so descriptions here are
documentation for humans browsing `/plugin`, not trigger bait.

## Structural constraints — easy to break while "tidying up"

This repo is a **marketplace**, so there are *two* `.claude-plugin/`
directories — one at the marketplace root, one inside the plugin — and
each holds a single manifest. Don't merge them into one.

- **Marketplace root** (this repo's root) ships
  `.claude-plugin/marketplace.json`. Its plugin entry's `source` is a
  path relative to the marketplace root (here `"./plugins/jira-sdlc"`),
  *not* relative to `.claude-plugin/` itself — Claude Code resolves it
  against the directory that contains `.claude-plugin/`.
- **Plugin root** (`plugins/jira-sdlc/`) ships
  `.claude-plugin/plugin.json`, and that's the only file allowed in it.
  `skills/` lives at the plugin root, as a sibling of `.claude-plugin/`,
  never nested inside it.
- **`docs/` is at the *repo* root, not inside the plugin** (JST-287), because
  it is the source of a Docusaurus site whose versioning snapshots the docs
  root and nothing else. The consequence bites in one specific place: a
  marketplace install copies only `plugins/jira-sdlc/` into Claude Code's
  cache, so **an installed user has no `docs/` at all**. Anything inside the
  plugin that names a doc is therefore a dangling pointer if you write it as a
  path — see *The published docs URL scheme* below for which form to use where.
- `skills/_shared/` must stay **inside** `skills/` (which is inside the
  plugin root). A marketplace install only copies the plugin's own root
  directory into its cache — anything reached by a relative path that
  climbs above the plugin root (e.g. splitting this into three separate
  plugins that each reach for an external `_shared/` across a `../`
  boundary) silently stops resolving after install. Don't move it up a
  level.
- Each `SKILL.md`'s `name:` frontmatter should match its folder name.
- `skills/_shared/templates/jira-sdlc-tools.local.env.example` is a **copy** of
  the repo-root `.jst/jira-sdlc-tools.local.env.example`, and the two must stay
  identical — `jst-install` copies the plugin-side one into a new project, and
  a path climbing to the repo root wouldn't survive either install mode. Edit
  one, `diff` the other. (`.jst/…` is also this repo's own live config
  template, which is why the duplication exists rather than a move.)

## The published docs URL scheme

`docs/**` is published to
`https://sdlctools.github.io/plugins/docs/<slug>`, and
`scripts/docs-url-map.json` is the single source of truth for every slug. Two
things about it are load-bearing:

- **Slugs are flat and decoupled from the directory tree.** `docs/github/GH-PAT-SESSION-LOGIN.md`
  is `/gh-pat-session-login`, not `/github/gh-pat-session-login`; the run
  reports keep their UUID filenames but publish as `/examples/executor-run-report`.
  The cost is one `slug:` line per page. The payoff is that the sidebar grouping
  stays an editorial decision you can revise later without breaking a URL — and
  some of these URLs ship *inside the plugin*, into caches nobody can correct
  retroactively. **Never change a slug that has shipped.**
- **`site_docs_base` in that file is a contract with `website/docusaurus.config.js`**
  (`url` + `baseUrl` + the docs plugin's `routeBasePath`). Change one of the
  three and every baked-in URL 404s, silently.

Which form a reference takes depends on who reads it, not on where it lives:

| where the reference is | form | why |
| -- | -- | -- |
| between two files under `docs/` | relative (`../SDLC.md`) | works on the site *and* when read on GitHub, and survives `docs:version` |
| a published doc → anything outside `docs/` | absolute `github.com/.../blob/main/…` | there is no site route; Docusaurus emits it unchanged and warns nobody |
| `README.md`, `INTEGRATIONS.md` | absolute | rendered by GitHub against its own domain, and fed to the site from outside the docs root |
| anything under `plugins/jira-sdlc/` a user reads without a checkout — the plugin README, `SKILL.md` bodies, script *header* comments, strings printed to a terminal, the `.env.example` templates | published site URL | after a marketplace install the path simply isn't there |
| code comments read while *editing* a script in a checkout | repo-relative (`docs/SDLC.md`) | the reader has the repo in front of them; a URL is noise |
| any asset a published doc references relatively | must live under `docs/` | `docs:version` snapshots the docs root and nothing else, so a path reaching outside it means something different inside the snapshot |

The root README's three GIFs (8.4 MB) are the deliberate exception to that last
row: they stay in the repo-root `assets/` and the README names them by absolute
`raw.githubusercontent.com` URL, because README is not under the docs root and
copying 8.4 MB into every future version snapshot is a permanent cost for
nothing. `docs/assets/` (the four phase diagrams, one `.mmd` source, one PNG, ~500 KB) does
move with the docs and is referenced relatively.

Files under `docs/` whose name starts with `_` are **not published** —
Docusaurus treats them as partials, so `docs/STEP-BY-STEP-INSTALLATION/coding-assistant/non-claude-clients/_TEMPLATE.md` is a
contributor template and links to it are absolute like any other unpublished
file. `scripts/docs-url-map.json` lists them under `unpublished`.

`scripts/repair-doc-links.py` applies all of the above mechanically and is
idempotent; run it after moving or renaming a doc rather than hand-editing
links, then verify with `scripts/check-doc-links.sh` (below).

The linked setup trees (step-by-step overview and site front page) are
generated from the sidebar's own labels and positions, between
`<!-- doc-tree: <dir> -->` markers. After adding, renaming or re-ordering a page
under that section, run `python3 scripts/gen-doc-tree.py` (`--check` to verify)
— never hand-edit between the markers.

## If you rename a skill or the plugin

Renames aren't self-contained here — grep for the old name before
assuming you're done:

- Renaming the **plugin** (`name` in
  `plugins/jira-sdlc/.claude-plugin/plugin.json`, which is also the
  skill namespace in `/jira-sdlc:...`) → rename the directory under
  `plugins/`, update that entry's `name` and `source` in
  `.claude-plugin/marketplace.json`, *and* update every hardcoded
  self-referential slash-command mention. **Enumerate those with
  `grep -rn '/jira-sdlc:' . --exclude-dir=.git --exclude-dir=website --exclude-dir=node_modules`
  rather than working from the list below** — they move between files as the
  skills are refactored, and a hand-maintained list is exactly what goes
  stale (this one did: the reviewer's re-run wording left its SKILL.md steps
  for the shared template in JST-293). That grep reaches ~138 occurrences
  across the plugin, `docs/` (including the example `demo-*.yml` runners in
  `docs/github-automations/example-workflows/`), the root prose and the one
  demo `.github/workflows/` also runs — all of which break on a rename.
  It excludes `website/`, whose `versioned_docs/` are published snapshots of
  older releases: those name the plugin as it *was* and must keep doing so.
  It does **not** exclude `docs/examples/reports/`, so four of those hits are
  transcripts of runs that really happened under the old name — leave them
  alone for the same reason, and don't read them as work the rename missed.
  Inside the plugin itself, at the time of
  writing, they are: `jira-task-assigner` (its
  step 1 Discovery & healthcheck `STATUSCHECK_RERUN` override, and step 8),
  `jira-task-executor` (step 11), `jira-task-reviewer` (its Discovery &
  healthcheck `STATUSCHECK_RERUN` override — and *only* that),
  `skills/_shared/templates/review-report.md` (four, in the outcome
  catalogue's `Next step` blocks, which is where the reviewer's re-run
  instructions actually live), `jst-install` (its `STATUSCHECK_RERUN`
  overrides in the *Verification* section and step 4a, the remedy-default
  note, the three hand-off commands in 4c, and the retroactive-assignment
  example), and the healthcheck script's rerun remedies in **both** ports —
  `skills/_shared/scripts/posix/statuscheck.sh` *and*
  `skills/_shared/scripts/win/statuscheck.ps1`.
- Renaming a **skill** → `jira-task-assigner` step 8 currently refers to
  `jira-task-executor` by name; check the other two skills and the
  README for any new cross-references before assuming a rename is
  isolated to one file.

## Validating a change

There's no build — this repo is prompt files for an LLM agent, the
scripts they run, and two JSON manifests (one per `.claude-plugin/`
directory). The scripts' checks below run by hand; `check-contracts.sh`
also runs in CI (`validator.yml`). Instead of a test suite:

```bash
# canonical structural validation — checks marketplace.json schema,
# source path traversal, and each plugin's plugin.json in one pass. Its only
# expected warning is the plugins' missing version (by design, see Releasing)
claude plugin validate .

# skill sizes — words and lines, reported only (see "No fixed word budget"
# above); exits 0 whatever the sizes, 2 only for a usage error
bash scripts/check-skill-size.sh

# ensure_local_env's safety contract — the one script here with a security
# property to protect (a worktree must never hold an unignored
# jira-sdlc-tools.local.env). Run it after touching either ensure_local_env
# port, statuscheck's env_* rows, or jira-task-executor step 2's merge
# recovery. It also covers runs from inside a member submodule, which must
# provision the project, never the member. --ports adds a posix/win diff and
# needs pwsh.
bash scripts/check-ensure-local-env.sh [--ports]

# credential profiles (JSW-37): where the credential group comes from (the
# project's own .jst/, a named profile, the machine default), that a partial
# set, an owner mismatch or an open (0644) profile is refused with no fallback,
# that a worktree gets no token with a profile, and the migration (dry run
# writes nothing; --apply changes only a matching project), and gh's
# pr merge refusal without JSW_LANDING (JSW-44). Scratch
# XDG_CONFIG_HOME, dummy values, a fake gh. Run it after touching
# _jst_config, gh, jira, ensure_local_env, statuscheck's env_* / credentials
# rows, or jst-credentials.sh. --ports adds the win/ ports (needs pwsh).
bash scripts/check-credentials.sh [--ports]

# how every script finds the project root (_jst_root), from submodules and
# worktrees; the single-repo regression (statuscheck's table must match the
# base commit's for a project without members, plus exactly one INFO
# repo_strategy row); repos.sh against golden output (prs, land's refusals,
# provision, sync, push, open-prs, remove-check, conflicts, resolutions, since,
# the story base, the playground verbs: playground, diff, to-issue, and deliver); and the repo_strategy / member_repo rows, driven by a fake
# gh, with the story_machine row statuscheck prints on Windows. Run it after
# touching _jst_root, repos.sh or its strategies/, or statuscheck. --ports adds
# the win/ ports: Get-JstRoot and statuscheck.ps1 (repos.sh has none, JSW-93).
bash scripts/check-repos.sh [--ports]

# repos.sh's verdict sweeps (JSW-104, JSW-105): each git call of a verb fails in turn,
# and the answer must show it (unknown, error), never approved, safe=yes or another
# result: since, resolutions, remove-check and conflicts (gate's and plan's went with the
# old plan and gate, JSW-93; cut's is check-machine.sh's cut sweep, below). A new git call without its exit checked fails it.
# --sweep runs the sweeps alone, not the default run, building only the named verbs'
# fixtures; SWEEP_SHARD=k/n runs every nth call. Measured locally (JSW-108): conflicts
# 1 min 23 s, the rest under a minute each; every verb in one run (--sweep alone)
# 2 min 34 s (JSW-93). So not in the default run (1 min 16 s): CI's repos-sweep matrix runs one job
# per verb, in parallel, when a change touches the sweep's paths (validator.yml's changes job: its diff lists both
# names of a renamed file; a push or an unreadable diff runs every sweep). Each verb's cases
# are declared in one list, SWEEP_CASES at the top of the script (`<verb>: <label>`; the verbs
# are its own): a declared case of a verb asked for (named, or every one) that the run didn't
# reach fails it, naming the case (JSW-109 caught only a verb with no case run,
# JSW-112 each case), so a vsweep or csweep placed in a block `runs` doesn't take for its verb
# can't pass unrun; a case reached but not declared, or reached twice, fails too. A new sweep
# line is a new line in SWEEP_CASES, with a label of its own. A sweep whose healthy run
# counted no git call (a fixture that broke before the verb ran, a counter that didn't
# record) fails, naming it. The default run checks validator.yml's repos-sweep matrix lists
# exactly the declared verbs. The rule for a run (an executor's, a reviewer's): sweep only the verbs your change
# touched, `--sweep <verb>…`, and leave the full sweep to CI. Changed something every verb
# reads (s_list, gh.sh, the strategies)? Name them all, or let CI run them.
bash scripts/check-repos.sh --sweep [<verb>…]

# the stack plugin (JSW-131): ./stack's own instance numbers on the example's stack (--instance auto: the lowest
# free N per kind, idempotent, atomic under concurrency, a full range refused, teardown freeing N, status naming
# it), the example's clone and discard, stack-worktree.sh, stack-build.sh (JSW-137: the build's copy of lib.sh and
# main.sh, its member worktrees), stack-survey.sh move (JSW-151: a contract-3 stack moved to 4), stack-resources.sh
# (propose's default layout, ranges 2-31 and a block of 32 x the services rounded up to a power of two; check, another
# project's unreadable block), the example's whole trial (TRIAL PASSED), with Node and Yarn faked, and stack.d/stack.conf
# (stack contract 4): the stack plugin's contracts/stack-conf.txt cases through _stack.sh's and main.sh's reader, the
# stackconf_read block byte-identical in every copy (scripts/lib/stack-conf-cases.sh). Its last section is
# check-stack-processes.sh (backlog item 978): which processes and owner files a stack.d/lib.sh takes for its own (a
# number given out again, a first process killed, an older lib.sh's files), on processes it starts itself; run alone it
# takes any lib.sh (the web app's), and --bash32 reruns it under Docker's bash:3.2. Scratch HOME, ~1 min; CI's stack job runs it. Run it
# after touching anything under plugins/stack/.
bash scripts/check-stack.sh

# the contracts with the jira-sdlc web app (JSW-60): every script and skill
# marker the app parses has a file in skills/_shared/contracts/ (its README is
# the format), and this checks the real output against each case: the stack plugin's
# stack-resources.sh, jira.sh (a fake curl), gh.sh (a fake gh), jsw.sh's
# versions, the credential profile and the env template here; repos.sh's verbs
# through check-repos.sh and statuscheck's credentials row through
# check-credentials.sh, which it runs; the stack plugin's stack-conf cases through jira-sdlc's readers (_jst_config.sh's
# block, and _jst_config.ps1 when pwsh is installed). Also: each source carries its
# `contract: <name> (contracts/<name>.txt)` line, each marker's literals are in
# its skill. Run it after touching anything a contract names (validator.yml runs
# it on every PR); a change on purpose edits the contract file in the same PR,
# since the web app's tests read it. CONTRACT_DUMP=<dir> writes what each script
# prints now. --no-delegate skips the three checks it runs (a few seconds).
bash scripts/check-contracts.sh [--no-delegate]

# the story machine (JSW-86): repos.sh next, story, advance and lease, and jira.sh's paged reads. The machine's decide
# (machine/answer.jq: facts.jq's named facts, the ordered rules in machine/rules/*.json, eval.jq; JSW-103) on its
# fixtures (scripts/fixtures/machine/decide.json: one per row of both state tables, every stopped code and partial
# read, every rule chosen by one, and each adjacent pair of rules pinned by one or listed order-free with its reason;
# no fact null past the read.complete gate; the spec's state tables are the rules', scripts/gen-machine-tables.sh), the
# repos-next and repos-story contract cases from the real script, and scenarios on real git with stateful fakes of
# GitHub and Jira (scripts/lib/machine_fakes.py), in a single repo and a workspace. --bash32 runs it all again under
# Docker's bash:3.2 (macOS's bash). check-contracts.sh runs it (in CI, its parts' logs). Also record review (JSW-87) on both layouts: the
# stale read right after the write (unknown, then approved), a look-alike (record-invalid), a push since the review
# (refused), and every case of contracts/record-review.txt read back. And story QA (JSW-90, its section 13): record qa per
# plan (posted once the round's plans are in), JST_QA off, reported and required, findings recorded and dismissed, a
# failed round's fixes feature and a second round, the round limit, the override, R5 under each
# JST_STORY_QA_ON_REFRESH (the hold letting its story's own work land, ending with the story, release-hold), every case of
# contracts/record-qa.txt read back; each step re-run creates nothing new. And what GitHub's checks read before a merge
# (JSW-178, its sections 15 to 15d, part checks): JST_CI_AFTER_LAND, a run only the plain list shows, not started, can't
# tell yet. Its land --check sweep (JSW-104) fails each git
# call one at a time (the fake git's FAKE_GIT_NTH): never lander on a failure, so a new git call without its exit
# checked fails it. Run it after touching repos.sh, machine/
# (rules/*.json too: a changed rule regenerates the spec's tables, bash scripts/gen-machine-tables.sh), jira.sh's
# search or comment list, or the fakes. Its default run is cut into parts, declared in one list (MACHINE_PARTS at the
# top of the script, `<part>: <section>…`; JSW-91 round 3): CHECK_MACHINE_ONLY=<part> runs one, CI's machine-part job
# runs each in its own job (whole, the run had passed the contracts job's 20 minutes), and the contracts job checks
# their contract cases' coverage from the parts' logs (check-contracts.sh --machine-logs <dir>). A declared section a
# run didn't reach fails it, naming it, and so does a gated section no part declares; section 1 checks validator.yml's
# machine-part matrix lists exactly the declared parts. A new section is a gate (`if section <id>; then … fi`) and a
# place in a part; a helper two sections use goes in the block before section 3.
bash scripts/check-machine.sh [--bash32]
CHECK_MACHINE_ONLY=<part> bash scripts/check-machine.sh

# the story machine's failure sweep (JSW-89, the JSW-104 rule: a failed read is unknown, never an answer; unknown never
# writes): each git, GitHub and Jira call of next, story, refresh, land, advance and the refresh-feature create fails
# in turn, and the command must answer as healthy or unknown (never another verdict), and never leave a world a
# healthy rerun doesn't reach; with members, the healthy run with git told to hide pointer moves (submodule.<m>.ignore,
# diff.ignoreSubmodules) must answer and write the same. Minutes per sweep, so not in the default run: CI's machine-sweep job runs each one,
# when a change touches the machine's paths (validator.yml's changes job, its machine output, JSW-109: repos.sh, machine/,
# strategies/, the helpers they run, check-machine.sh, scripts/lib/, the machine's fixtures, validator.yml; a push or
# an unreadable diff runs it, and a skipped job still leaves the run green).
# Run it after touching machine/ or the reads under it (name one: feature-next, feature-refresh, feature-advance,
# story-next, story-refresh, land, land-reland, create, land-hold, qa, findings, fixes: the last four story QA's, JSW-90;
# ci: a head's checks read from both of GitHub's lists, JSW-178; hold-end, advance-jira, user-merge, user-land: JSW-91's, a hold ended by the next landing, advance's Jira reconcile,
# user.sh's merge, relink and Land; cut: repos.sh cut on the machine's answer, JSW-93). Its cases are declared in one list, SWEEP_CASES at the top of
# the script (`<name>: <label>`; the names are its own, which --sweep and sw_on read), as check-repos.sh's (JSW-112): a
# name nobody declared exits 2, naming it; a declared case of a name asked for that the run didn't reach fails it,
# naming the case, and so does one reached but not declared, or twice; a sweep whose healthy run counted no call (no git
# and no GitHub/Jira call, or a counter holding no number) fails, naming it, and so does land --check's sweep (the
# default run's) with no git call counted. The default run checks validator.yml's machine-sweep matrix lists exactly the
# declared names.
bash scripts/check-machine.sh --sweep [<name>…]

# a fetch that lost only a ref's lock to another fetch of the checkout is tried again (fetch_again, defined once, in
# machine/fetch.sh, which each machine/ file that fetches sources: every fetch of repos.sh, _playground.sh and machine/
# goes through it, and a new one outside it, or a file that lacks it sourced alone, fails this), and repos.sh merge's
# endings (backlog item 1018): merged once its set has merged, whatever fails after it (after=), and which PRs merged
# when only some did, never "nothing done". Real git for the fetches (a hook moves the ref mid-fetch), the real v_merge
# with its reads, locks, lander and GitHub played. Scratch repositories, about 15 s. Run it after touching a fetch or
# machine/merge.sh. No CI job runs it yet.
bash scripts/check-landing-ends.sh

# the generic release workflows (JSW-141; the stack plugin's since JSW-143): release.sh
# (plugins/stack/skills/_shared/release/) on scratch repos: the next version, the branch-name parser (release/X.Y.Z,
# the old release/sprint-X.Y.Z, hotfix/*), latest-tag, a workspace's members pinned at their releases (a tag that
# contains the pin, one that doesn't, none), member-versions and member-states, the back-merge keeping development's
# gitlinks, a workspace's release-all (release-config, release-members with a fake gh: each unreleased member cut
# here, no member workflow started, its PR merged, its tag awaited, a released one skipped, a failure stopping it, a
# failed release.yml named), cut-body, the usage's Environment lines; the branches (JSW-147: a repo's base and
# production read from its own stack.d/stack.conf, JSW-151, other names than development/main, a missing or bad file
# refused, a member's read from its own file (its folder, or at its pin in release-all), the templates naming no
# branch; the stack-conf cases through release.sh's reader, its block byte-identical to _stack.sh's); this repo's .github/ copies byte-identical to the templates, none left under plugins/jira-sdlc/; actionlint on the templates.
# A few seconds; CI's release job runs it. Run it after touching plugins/stack/skills/_shared/release/ or this repo's
# release workflows. --copies <repo>… checks another repo's copies (the web app's, the workspace's).
bash scripts/check-release.sh [--copies <repo>…]

# jsw.sh, the web app's command (JSW-43): every verb, its exit codes, the token
# file (0600, keyed by the URL and the Claude Code conversation, never printed),
# the conversation id on every call and a bound token refused from another
# (JSW-55), the version handshake and wait's wake rule, against a stub server
# (python3); no app, a scratch XDG_CONFIG_HOME. Run it after touching jsw.sh.
bash plugins/jira-sdlc/skills/_shared/scripts/posix/jsw.test.sh

# a run posts only what it wrote (backlog item 435): no skill names a posted file every run shares (each is in
# <RUN_DIR>, the conversation's own folder); jira.sh comment add and gh.sh pr … refuse an older run's file under an old
# shared name, and post a resumed run's own or one the user hands over (_jst_body); jira.sh issue comment delete takes
# back the role's own comment only. A fake curl and gh, a few seconds. --ports runs the win/ ports beside them (needs
# pwsh). Run it after touching _jst_body, a comment verb or a file name in a skill. CI's contracts job runs it.
bash scripts/check-own-files.sh [--ports]

# a person's text arrives undamaged (backlog item 1088): jq's raw input (-R, alone or among other letters) damages a letter
# of more than one byte that falls across 4,095 bytes of a line, so every text a person or an agent wrote goes through
# jst_json_text (_jst_text.sh), and a new raw input in any script fails this, unless a comment there says why what it
# reads is safe ("raw input: <reason>": ids, names, short machine lines); what it can't see, raw_input.py says. Then the helper and jira.sh's descriptions and
# comments across the edge, with a fake curl; jsw.sh's texts are in jsw.test.sh. --old reads as before the helper: it
# must fail. A few seconds. Run it after touching _jst_text.sh, a text jira.sh or jsw.sh sends, or a jq call. CI's
# contracts job runs it.
bash scripts/check-person-text.sh [--old]

# manifests are well-formed JSON (fallback if the claude CLI is unavailable)
python3 -m json.tool .claude-plugin/marketplace.json > /dev/null
python3 -m json.tool plugins/jira-sdlc/.claude-plugin/plugin.json > /dev/null
python3 -m json.tool plugins/stack/.claude-plugin/plugin.json > /dev/null

# markdown canonicalization — exit 1 if any tracked .md is non-canonical
cedit md canonicalize --check <file>.md  # .md files only

# workflows/other .yml files — exit 1 on lint failure
actionlint path/to/<file>.yml         # .yml files only

# every doc reference still resolves — the four link categories, checked
# against this checkout, no network (see "Touched a doc reference?" below)
bash scripts/check-doc-links.sh
```

### Touched a mermaid diagram? Render it — don't eyeball it

The lifecycle diagrams (`docs/TASK-LIFECYCLE-PHASE-*.md`,
plus the plugin README) are the one thing here a machine can actually check,
and they fail in a way that is **invisible in review**: a broken block still
looks like a perfectly reasonable diagram in the diff, and only turns into an
error box once GitHub renders it. So parse it with a real parser:

````bash
bash scripts/check-mermaid.sh                      # every ```mermaid block in the repo
bash scripts/check-mermaid.sh path/to/changed.md   # or just the file you touched
````

It parses each block with the real mermaid parser (`npx @mermaid-js/mermaid-cli`
— needs Node, and network on first run), exits non-zero, and names the offending
file and block.

**No Node / offline?** It falls back automatically — or force it with
`--lint`:

```bash
bash scripts/check-mermaid.sh --lint               # pure bash/grep, no deps, ~0.2s
```

Lint mode catches the three things that actually break these diagrams (the
semicolon below, an `alt`/`loop`/`opt`/`par` with no matching `end`, and a
missing `sequenceDiagram`/`flowchart` line) — but it **cannot prove a diagram is
valid**, only that it has no *known* trap. So when you lint, also look at the
thing: paste the block into <https://mermaid.live>, or open the file on GitHub,
which renders it. The script says so on every run rather than letting a green
line imply more than it means.

⚠️ **The trap that bites: `;` is a statement separator in mermaid.** A
semicolon anywhere in message text silently truncates the line and breaks the
whole diagram — and the parser's complaint points at the token *after* the
semicolon, so the error message actively misdirects you. Write `—` or `·`
instead:

```
A->>B: resolve the email (executor identity; none configured → stop)   # BREAKS
A->>B: resolve the email (executor identity — none configured → stop)  # fine
```

Everything else you might suspect is **fine** inside message text — angle-bracket
tokens (`<KEY>`), em-dashes, `→`, colons, commas, `#`, backticks, pipes, braces,
unmatched parens, and participants used without being declared (mermaid
auto-creates those). All confirmed against the parser. Don't rewrite them chasing
an error; the semicolon is the one that bites, and the checker will point at it.

**Then re-render the SVGs.** The lifecycle table and the root README show
`docs/assets/task-lifecycle-phase-*.svg`, not the blocks, so a block edit
without a render leaves the picture people actually see stale:

```bash
bash scripts/render-diagrams.sh           # rewrite every SVG whose source moved
bash scripts/render-diagrams.sh --check   # exit 1 naming each stale SVG, writes nothing
```

It pins mermaid-cli (11.17.0, `-b white`) — the pipeline that reproduced every
committed SVG byte-for-byte — so an unchanged source renders to an unchanged
file, and the diff shows only diagrams that really moved. Its `DIAGRAMS` list
maps each source to its SVG: a phase page contributes its one mermaid block,
and the Phase 3 single-step preview, which no page carries as a block, has its
own source in `docs/assets/task-lifecycle-phase-3-single-step.mmd`. Add a new
diagram there rather than rendering by hand. It isn't a CI gate: headless
Chromium measures text with the fonts it finds, so a runner with different
fonts could flag SVGs whose source never changed.

### Touched a `_shared/scripts/posix/*.sh`? Its `win/*.ps1` twin must stay in sync

The seven skill-invoked scripts (`statuscheck`, `ensure_local_env`,
`get_assignee_email`, `check_assignee`, `jira`, `gh`, `pr_base`), and `ask_rule` (JSW-91:
jst-install writes the user's commands' "always ask" rule with it, statuscheck's `user_ask`
row checks it), ship **twice**: the
bash original in `_shared/scripts/posix/` (the POSIX path) and a PowerShell 5.1+ port in
`_shared/scripts/win/` (the Windows path). They're a contract pair — same
arguments, same markdown-table / stdout, same exit codes and stderr — so the
skills need only one dispatch rule (`bash …/X.sh` on POSIX,
`pwsh`/`powershell …/win/X.ps1` on Windows). Each skill picks the branch up
front from its own runtime, *before* the first script runs — statuscheck is
itself one of the dispatched scripts, so it can't be what decides how to run
it. Edit one port and
you must edit the other, or Windows silently drifts. They share one sourced
helper, `posix/_jst_root.sh` / `win/_jst_root.ps1`, which finds the project
root (the outermost repo in the submodule chain that has `.jst/`). It has no
output of its own to diff: `check-repos.sh --ports` compares the two directly, and
statuscheck's repo rows in both ports with them.
A second shared pair, `posix/_jst_config.sh` / `win/_jst_config.ps1`, is the one
config reader (JSW-37): plain keys local over team, and the credential group from
one source, the project's own `.jst/` or a credential profile. No script parses
an env file itself; `check-credentials.sh --ports` covers the pair. A third, `posix/_jst_body.sh` /
`win/_jst_body.ps1`, is how `jira` and `gh` refuse a body file an older run left
(`check-own-files.sh --ports`). `posix/_jst_text.sh`, a person's text into JSON through jq, needs no twin: the
win/ ports have no jq. `statuscheck`'s `platform`
row then *confirms* the OS and the Windows runtime/ports, and honors
`STATUSCHECK_FORCE_OS` so the Windows branch is testable on Linux. Re-verify parity after any change — pwsh 7 runs on Linux, so
diff each port against its bash twin with the OS forced:

```bash
export STATUSCHECK_FORCE_OS=windows
for s in statuscheck ensure_local_env get_assignee_email check_assignee jira gh pr_base; do
  diff <(bash "plugins/jira-sdlc/skills/_shared/scripts/posix/$s.sh") \
       <(pwsh -NoProfile -File "plugins/jira-sdlc/skills/_shared/scripts/win/$s.ps1") \
    && echo "✓ $s identical"
done   # add the args each one needs: --role <role> to statuscheck; --role <role>
       # plus an issue key to check_assignee; --role <role> and a subcommand
       # (e.g. whoami) to jira; --role <role> plus --parent-key <KEY> to
       # pr_base; any gh arguments to gh (api user --jq .login, and a
       # failing one such as api repos/x/nope).
       # Those four REQUIRE --role — auth is role-scoped, with no default
       # credential; gh takes none (it has one shared PAT).
```

`pr_base` is the one whose *result* depends on where you run it — it resolves
from four sources in order, and a worktree with `parentbranch` set stops at the
first, so a single diff exercises one branch out of five. Drive the rest from a
throwaway worktree with no `parentbranch` (`git worktree add … -b probe/<KEY>-x`,
then run `ensure_local_env` in it or the Jira-comment source can't be reached),
varying `--parent-key` and the issue key to reach `jira-comment`,
`branch-search`, `stack-default` and `unresolved`. Compare stdout, stderr **and**
exit code (0 / 1 / 2) on each — the exit code is half this script's contract.
Cover `--branch <name>` too (both the spaced and `--branch=` forms): it swaps
the branch every source keys on, so a port that ignored it would still look
right on every other case.

**`statuscheck`'s table needs no filtering** (JST-331): with the `gh` login gone,
`gh_auth`, `gh_repo_access` and `current_pr` run the same `gh.sh`/`Invoke-JstGh`
calls in both ports, so the two print byte-identical tables against a live
GitHub, and nothing on your machine changes while they do. Only stderr differs:
under pwsh on Linux, `statuscheck.ps1` can't launch `$PSHOME\pwsh.exe` for its
`ensure_local_env` child, so compare stdout and the exit code, and confirm that
one launch on Windows. A fake `gh` on `PATH` (it must expect `GH_TOKEN` set and
reject any `gh auth …`, as `check-repos.sh`'s does) drives the branches a live
run can't reach: `gh_repo_access`'s 404 and non-404 errors, a missing or
non-GitHub `origin`.

⚠️ **The trap that bites in `win/`: a function isn't a native command.**
PowerShell passes an unquoted `--json number,state,url` to `& gh` as one
argument, but to a *function* as an array, which splatting then splits into
three. `Invoke-JstGh` joins arrays back, so call sites keep reading like `& gh`.
A fake `gh` that ignores its `--json` value can't see this. Check the value.

**POSIX only, on purpose:** the stack contract is bash (the stack plugin's `skills/_shared/contract.md`;
Windows through WSL), and jira-sdlc has no stack scripts of its own since JSW-133: statuscheck's `stack` row only reads
`./stack`'s marker and `stack.d/`, in both ports, so the parity diff still holds. `jst-credentials.sh` has no `win/` twin either (JSW-37): a one-time migration run by hand,
never by a skill.
Nor does `repos.sh` with its `strategies/` and `machine/` (JSW-93): its win/ twin was retired with the old plan and
gate, the story machine being POSIX only (stories-spec.md §13; full Windows support is backlog item 160). statuscheck
runs it for the `repo_strategy` and `member_repo` rows off Windows, in both ports; on Windows both print the
`story_machine` row (INFO: what isn't supported there yet) and judge `repo_strategy` from `stack.d/stack.conf`'s `MEMBERS`
alone (`single` for `none`, a WARN that the members aren't checked for a list, a FAIL when it can't be read), so the parity diff still holds.
Nor does `user.sh` (JSW-91): the user's commands sit on the story machine, which is POSIX only (stories-spec.md
§13); its contract cases are check-machine.sh's (section 14). Nor does `jsw.sh` (JSW-43): the web app's command, for a session that drives the app; the app runs where bash
does. Two skills call it, `lead` (JSW-55) and `handover` (JSW-56), which are therefore POSIX only too, and say so.

Residual Windows-only surface Linux+pwsh can't reproduce (small, and out of the
diff's reach): real backslash paths / drive letters and CRLF — confirm those on
a real Windows 11 box, but the port logic and
dispatch are verified here.

### Touched a Markdown file? Canonicalize it — the gate checks

This repo gates Markdown on change via the **markdown-canonicalize.yml**
workflow (added by JST-281 under `.github/workflows/`). It runs
`cedit md canonicalize --check` on every changed `**/*.md` and fails the job
if any file is non-canonical. Stateless only: `cedit md canonicalize`
operates on the file content alone, with no `.cedit/` snapshot/sync/state.

Before pushing Markdown changes, canonicalize locally:

```bash
cedit md canonicalize -i <file>         # rewrite in place
cedit md canonicalize --check <file>    # CI-equivalent gate (exit 1 = not canonical)
```

The workflow filename is `markdown-canonicalize.yml` — if it changes, update
this reference.

### Touched a doc reference? `check-doc-links.sh` is the only thing that sees it

Links are the one thing here with no test coverage and the worst failure mode:
they break silently and stay broken. The Docusaurus build catches exactly one
of the four categories in *The published docs URL scheme* above — relative
`.md` links between published docs — and is structurally blind to the other
three. An absolute `blob/main/` URL to a file you just moved is still absolute,
still parses, and now 404s.

```bash
bash scripts/check-doc-links.sh   # exit 1 naming every file:line that broke
```

It asserts each reference against **this checkout** rather than the network, so
it passes on a branch before the paths exist on `main`, and it needs no
credentials. `.github/workflows/` and `website/` are excluded — those are owned
elsewhere.

Moving or renaming a doc? Don't hand-edit the links. Add or change the entry in
`scripts/docs-url-map.json`, then:

```bash
python3 scripts/repair-doc-links.py           # rewrite every category, idempotent
python3 scripts/repair-doc-links.py --check   # exit 1 if anything is stale
bash scripts/check-doc-links.sh
```

⚠️ **The trap that bites here:** a relative link is written against the
directory the file was in *when someone typed it*. Move the file and every
`../../…` in it silently means something else — usually a path that walks off
the top of the repo, but sometimes a same-named file at the new depth
(`../README.md` meant the *plugin* README, and resolved to the root one). The
repair script handles this by resolving against the origin path; if you do it
by hand, resolve from where the link was written, not from where the file now
sits.

### Touched a `.github/workflows/*.yml` file? Lint it with actionlint

YAML that parses fine can still fail GitHub's own schema/expression check —
e.g. a `${{ }}` with nothing inside it, even sitting inside a shell comment
inside a `run:` block, fails the whole workflow with a cryptic "An expression
was expected" pointing at an unrelated line. `actionlint` catches this and
other expression/shell/schema mistakes before you push:

```bash
actionlint .github/workflows/<file>.yml   # one file
actionlint                                 # every workflow this repo runs
actionlint docs/github-automations/example-workflows/*.yml   # the examples
```

**Two directories, two jobs** (JST-319). `.github/workflows/` holds only what
this repo runs. The demo and Jira-transition workflows shipped for other
projects to copy live in `docs/github-automations/example-workflows/` and never
run here, which is why the bare `actionlint` doesn't reach them. Two examples
are also part of this repo's own flow — `jira_issue_transition_on_merge.yml`
and `demo-fcc-nvidia-nim-reviewer-workflow-dispatch.yml` — so each exists in
both directories, byte-identical. Edit one, `cp` it over the other, and
`cmp` the two. Docs that present them as examples link the `docs/` copy;
[docs/process/CI.md](docs/process/CI.md), which describes live CI, links the
`.github/workflows/` one.

`.jst/bootstrap.sh` installs `actionlint` into `venv/bin` (it's a Go binary,
not a PyPI package, so it's fetched as a pinned release tarball and checked
against a SHA-256 in the script rather than `pip install`ed) — it's on `PATH`
once you `source venv/bin/activate`. Bumping it means updating the version
*and* the four hashes, then copying the block into
`docs/parallel-instances/python.md`, which quotes the script verbatim.

Beyond that, "testing" a skill means tracing through which assignment
scenario (a single issue or a story; a story's feature or the story itself,
`skills/_shared/stories.md`), which review dimension, or which phase or re-run
scenario your change touches (see README → Core
concepts), and re-reading that skill's logic end to end for the scenario
you changed. These files *are* the behavior, not a description of it —
there's no separate implementation to run against them.

## Releasing (tagging + GitHub Releases)

There's no deploy pipeline — for a plugin marketplace, a *release* is just a
SemVer git tag plus the GitHub Release that the marketplace install command
consumes. The version lives only in git tags: no `package.json`/`VERSION` file,
and no `version` in either `plugin.json` or `marketplace.json` (JSW-141), so
Claude Code versions each plugin by its commit and every release reaches its
users. Don't add one back: a pinned `version` keeps users on the cached copy
until the string changes. `claude plugin validate .` warns about it; CI allows
that warning and no other. The branching and release policy is
[docs/SDLC.md](docs/SDLC.md), and [docs/CI.md](docs/CI.md) is the
workflow-by-workflow CI reference, including the tagging mechanics. The `lab`
pre-release channel is retired (JSW-142): its old `vX.Y.Z-lab.N` tags stay, and
the release pickers still ignore them.

**The two release workflows are the generic pair the stack plugin ships**
(`plugins/stack/skills/_shared/release/`, JSW-143: `cut-release.yml`, `release.yml`
and `release.sh`, the logic they call, plus `release-all.yml` for a workspace),
which `/stack:release` copies into any project (`jst-install`'s step 2f calls it);
jira-sdlc keeps no copy. They name no branch: `release.sh` reads this repo's base and production branch from
its `stack.d/stack.conf` (stack contract 4, JSW-151: `BASE_BRANCH=development`, `PRODUCTION_BRANCH=main`; its
`stack.d/STACK.md` is the stack plugin's short document, for people). This repo runs them unchanged: `.github/workflows/cut-release.yml`,
`.github/workflows/release.yml` and `.github/release/release.sh` are
byte-identical copies, so **edit the templates, then `cp` them over** (and
`chmod +x` the script); `bash scripts/check-release.sh` fails on a drift and
tests the logic on scratch repos (the next version, the branch-name parser, a
workspace's member pinning, the back-merge) and that `release.yml` runs no hooks.
There are no release hooks (JSW-142): this repo's own release step is a workflow
on its own trigger, `.github/workflows/docs-snapshot.yml`, which on a successful
Release run (or a dispatch with a tag) cuts the versioned docs snapshot onto
`main` right after the tag, brings `development` in step and dispatches the docs
site; `docs.yml` also publishes on every push to `main`. The user's guide to the pair:
[Create a release cycle](docs/STEP-BY-STEP-INSTALLATION/first-tasks/create-a-release-cycle.md).

- **`cut-release.yml`** — manual `workflow_dispatch` (and `workflow_call`, from a
  workspace's `release-all.yml`). Takes a bump level
  (`patch` / `minor` / `major`, default `minor`), computes the next SemVer
  from the latest plain `vX.Y.Z` tag + that level, cuts `release/<X.Y.Z>` from
  `development`, and opens a **draft** PR into `main`, with a
  `RELEASE_MEMBERS_TOKEN` secret when set (so the PR's checks run; without it,
  the body says its content passed CI on `development`). In a workspace it also
  pins each member at its latest release (or fails, naming the member to
  release first). SDLC Phase 2.
- **`release.yml`** — on a PR merge into `main` whose head is `release/*` or
  `hotfix/*`. In order: resolves the version (from the `release/*` branch
  name, or a patch on the latest tag for `hotfix/*`) →
  tags `vX.Y.Z` → publishes the GitHub Release → back-merges `main` into
  `development`, keeping `development`'s member pins (opens a sync PR instead
  if it conflicts, never force-pushing) → deletes the `release/*`/`hotfix/*`
  branch. It writes no files. SDLC Phase 4 + §4. `docs-snapshot.yml` follows
  it on success.

Order of operations, the short version:

1. Run `cut-release` → `release/<X.Y.Z>` and a draft PR appear
   (version computed from latest `v*` tag + chosen bump level, default `minor`,
   baked into the branch name).
2. QA on that branch; fix PRs land back into `release/<X.Y.Z>` (SDLC Phase 3).
3. Mark the draft PR ready and merge it into `main`.
4. `release.yml` tags, releases, syncs back to `development`, and deletes the
   branch automatically.
5. On its success, `docs-snapshot.yml` cuts the docs snapshot onto `main`,
   brings `development` in step, and publishes the docs site.

Bump resolution (SDLC §5): `release/*` takes its version from the branch name
(`release/<X.Y.Z>`; the older `release/sprint-<X.Y.Z>` still reads; malformed
names fail the release; rename or re-cut to change the version), and `hotfix/*`
is always a **patch** on the latest `v*` tag. No PR label is read for
versioning. Tags are pure SemVer, no sprint suffix. The first release (no `v*`
tag exists) is `v0.1.0`.

Auth: the default `GITHUB_TOKEN` suffices while `main`/`development` are
unprotected (the workflows push tags, delete branches, create releases, and
push the back-merge with it). A workspace whose members are private reads their
tags with a `RELEASE_MEMBERS_TOKEN` secret, which a workspace's `release-all.yml`
also needs to release its members (Contents and Pull requests: write, Actions:
read, on them and the workspace): it cuts each member itself, so it starts no
workflow there and needs no Actions write.
