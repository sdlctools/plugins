<!-- Adapted from ControlFreak's stack-run guide and instances library (controlfreak@7af306f:
plugins/controlfreak/skills/space-init/stack.md, instances/README.md). Owned here. -->

# Writing a project's `./stack`

What `/stack:build` writes from a confirmed `stack.d/STACK.md`. The stack is the project's own
tool: the person runs it in the main checkout every day, and a host (or the person) runs it as
**instance N** in any other checkout: an issue's worktree, a job's environment, a playground. It
follows the [stack contract](contract.md), version 4: an instance's verbs with `--instance N|auto`
(`./stack` hands out its own numbers), and the main checkout's `clone`, `discard` and `update`.

## What you write

```text
./stack                    bash, executable, line 2: # stack-contract: 4
stack.d/resources.conf     the host resources, plain KEY=value (the contract's keys and the project's own)
stack.d/lib.sh             the helpers (take the example's: named steps, read_conf, the ranges, the owner record,
                           --instance auto's numbers, PID files, waits)
stack.d/main.sh            the main checkout's verbs, clone, discard and update, and the members (stack.conf's MEMBERS) (take the example's unchanged; ./stack supplies update's hooks)
stack.d/README.md          what you decided and why (readme-spec.md: every section)
stack.d/…                  anything else the stack needs (a compose file for an instance's services)
```

`stack.d/STACK.md` and `stack.d/stack.conf` are already there: the survey wrote them, and `./stack` reads the
members from `stack.conf`'s `MEMBERS` (`main.sh`'s `members`: the stack plugin's one reader, stack contract 4). No per-checkout hook: a host runs `./stack start --instance auto --kind issue`
itself (a host's own hook files: *What the repo already has*).

Start from the closest example and adapt it; don't write one from nothing:

| `stack.d/STACK.md`'s run pattern | Read | Start from |
| -- | -- | -- |
| `toolchain` | [`patterns/python-toolchain.md`](patterns/python-toolchain.md) | no `./stack`: only `stack.d/README.md` (`STACK SKIPPED`) |
| `vite-spa` | [`patterns/vite-spa.md`](patterns/vite-spa.md) | [`examples/vite-spa/`](examples/vite-spa/) |
| `spa-api` | [`patterns/spa-api.md`](patterns/spa-api.md) | the example, plus a second service on the next port |
| `compose-services` | [`patterns/compose-services.md`](patterns/compose-services.md) | the example's `lib.sh`, plus a compose project per instance |
| `submodule-workspace` | [`patterns/submodule-workspace.md`](patterns/submodule-workspace.md), and the pattern of each member's part | one root `./stack` looping over the members, or a thin root wrapper when one member is the whole app |
| `multi-repo-workers` | [`patterns/multi-repo-workers.md`](patterns/multi-repo-workers.md) | the workspace's root `./stack`, plus a worker per instance and the shared broker's per-instance names |

Most projects are a mix: take the closest page and add what the document says beyond it.

## What the repo already has

- **No `./stack`**: write one.
- **A `./stack` without the marker** (the project's own): read it for knowledge, then write the
  contract's stack. Keep the project's own verbs where they don't clash (`logs`, `restart`);
  never break what the person runs in the main checkout today, and say in the report what
  changed for them.
- **A `./stack` with an older marker** (contract 2's or before, under its old name): regenerate it
  as this contract's from scratch, keeping everything the project's own verbs do. Of its
  `resources.conf`, keep only `NAME_PREFIX` (it names what its instances already made: containers,
  homes) and the main checkout's own ports (`MAIN_*`, or the project's names for them, such as
  `API_PORT`, and `SHARED_PORTS`): the ranges, `PORTS_PER_INSTANCE`
  and the block come from the survey's decisions and `stack-resources.sh propose` (*The values*). A
  hook that computed N for it (from an issue key, `cksum`) is gone: `--instance auto` replaces it.
- **A `./stack` with this marker**: it is already this contract's. Change only what
  `stack.d/STACK.md`'s *Changes to the existing stack* lists, one row at a time, and nothing else;
  the person uses it today. Its `resources.conf` too: a document from before *Instances and ports*
  changes no range, so the file stays as it is.
- **A per-checkout setup script** (a host's hook, such as jira-sdlc's `.jst/bootstrap.sh` and
  `.jst/teardown.sh`): everything it did that the document keeps moves into `./stack`'s
  `bootstrap`/`start`/`teardown`, so nothing is lost; the stack has no hooks. Leave the script itself
  alone, never deleted, kept or wrapped: it is the host's, and the host stops calling it once the stack
  is this contract's (and removes it, if it chooses: jira-sdlc does when it delivers the build).
- **A hard-coded port or URL in the app** an instance can't run with: the smallest change that
  reads it from the environment and keeps the default, in the same commit; say so in the README
  and the report.

## The verbs and the steps

- `start`, `stop`, `teardown`, `status`, `bootstrap`, each with `--instance N|auto` (an instance) and
  without it (the main checkout; `teardown` refuses there). Every verb is idempotent.
- `--instance N` must be in one of the four ranges (`check_ranges`, `in_ranges`), or an N whose home
  still has an `owner` file (kept until its teardown).
- `--instance auto` resolves to the checkout's own N (`held_instance`); in one that holds none,
  `start` and `bootstrap` take the lowest free N of `--kind issue|job`'s range (`auto_instance`),
  never in the main checkout. Take the example's argument handling as it is: it covers every case
  the contract lists (no `--kind`, a full range, several held, `STACK_INSTANCE_HOME` set).
- `bootstrap` (and so `start`) records N first: `own_instance` creates the home's `owner` file
  exclusively, and exits 3, touching nothing, when another checkout holds N. `teardown` refuses
  (exit 2) another existing checkout's N and removes `owner` last, so N is free again.
- Each verb is a list of **named steps** (`step "<name>" <function>`), so a failure says where.
  The first step of `bootstrap` and `start` is **"Check the host"**: every prerequisite in
  [`host.md`](host.md) the stack needs, read-only, `NOT DONE: <what>: <recipe>` when one is
  missing.
- `start --instance N` waits until every service answers, then prints the **last stdout line**
  `{"instance": N, "urls": {"<label>": "<url>", …}}`. Progress goes to stderr only.
- `status` prints `instance: N` (or `instance: main`) as its first stdout line, then the services.
- `teardown --instance N` **refuses with exit 3** while a service of N runs, touching nothing;
  it removes everything N made except its logs.
- Exit codes: 0 done; 1 a step failed; 2 refused before touching anything (a full range too); 3
  teardown while running, or a bootstrap's N held by another checkout.

### The main checkout's verbs

`clone`, `discard` and `update` are the contract's for every project, generic: take the example's
[`stack.d/main.sh`](examples/vite-spa/stack.d/main.sh) unchanged, and dispatch them from `./stack`
(`main_verb "$VERB" "${ARGS[@]}"`, after the arguments are read and the ranges checked). They run in
the main checkout only, read the members from `stack.d/stack.conf` (and each member's base from its own
`stack.conf`), and end on one JSON line each
(the contract's table).

- `clone <name> [--base <b>]` and `discard <name> [--confirm]` need nothing from the project: git,
  the members (with `.gitmodules` for each one's submodule name and branch), the worktrees folder
  (`WORKTREES_DIR`, `STACK_WORKTREES_DIR`) and the instance verbs. Two of those the project's
  `./stack` must allow: `stop` and `teardown --instance N` in the main checkout, for an orphan's N
  (`discard` of a playground whose folder is gone ends there), refusing another existing checkout's;
  and a bootstrap step of its own may exit 3, which `clone` tells from "N held" by the `owner` file,
  so it is never read as a race.
- `update` asks `./stack` what only the project knows, as functions:

| Hook | The project's answer |
| -- | -- |
| `SERVICES` | its services, in start order |
| `update_needs <repo> <files>` | the services the changed files need restarted (a dependency file; code a running service keeps loaded, not what it hot-reloads) |
| `update_install <repo> <files>` | install what the change brings (`yarn install --frozen-lockfile`, `uv pip install -r …`) |
| `update_migrate` | migrate the main checkout's data (`manage.py migrate`), or `return 0` |
| `update_running <svc>` | whether `<svc>` runs from the main checkout (its PID file) |
| `update_busy <svc>` | what `<svc>` runs that a restart would kill: 0 idle, 3 busy (its line names it), 4 can't tell; a service that holds no work answers idle |
| `update_restart <svc>` | restart it, as the stack's own restart does |

`update` decides before it pulls: while a service it would restart is busy, it pulls nothing (exit 3,
or 4). A workspace's root `./stack` writes the members' hooks the same way. `logs`, `restart` and
`help` stay the project's own daily-use verbs.

## The values

`stack.d/resources.conf` holds every name and port; `./stack` reads it with `read_conf`. Its values
come from the merged survey: `stack.d/STACK.md`'s *Instances and ports* (the four ranges, the
long-running services and the ports per instance). `stack-resources.sh propose` writes them and finds
the port block (and subnet), checked against the host and every other project's `resources.conf` it
can find:

```bash
stack-resources.sh propose --prefix <prefix> --services <the long-running services' count> \
  [--range ISSUE=<a-b> …: each range the document sets apart from the defaults] [--subnet] \
  [--current <W>/stack.d/resources.conf [--keep-base]]
```

- **A new stack**: no `--current`.
- **A contract-3 stack whose document changed its ranges or services** (more services than its
  `PORTS_PER_INSTANCE` holds, a grown range): `--current … --keep-base`, which keeps `PORT_BASE` (and
  `SUBNET`) when the new block still fits there, else finds another. Keep the project's own keys.
  Within the headroom (a service added, `PORTS_PER_INSTANCE` unchanged) nothing in the file changes:
  the new service takes the next free offset.
- **A stack under an older contract**: `--current …` (its running instances' ports are its own, not a
  clash) without `--keep-base`; of the old file keep only `NAME_PREFIX` (pass it as `--prefix`) and
  the main checkout's own ports.

| Key | What |
| -- | -- |
| `NAME_PREFIX` | every name an instance makes: `<NAME_PREFIX>-i<N>` |
| `ISSUE_RANGE`, `PLAYGROUND_RANGE`, `JOB_RANGE`, `TRIAL_RANGE` | one aligned power-of-two block per kind, as the document decides (propose's defaults: `16-31`, `8-15`, `4-7`, `2-3`; 0 the main checkout, 1 spare): each kind's N is the lowest free of its range. A kind that needs more takes the next aligned block (`ISSUE_RANGE=32-63`); only the port block grows |
| `PORTS_PER_INSTANCE` | the long-running services (what an instance reaches by address: database, API, front ends) rounded up to a power of two: 1 → 1, 2 → 2, 3 → 4, 5 → 8. A test or check server isn't one: it takes a free port when it starts (port 0, passed on in the environment) |
| `PORT_BASE`, `PORT_COUNT` | instance N's ports: `PORT_BASE + (N - 1) × PORTS_PER_INSTANCE` onward; `PORT_COUNT` is `32 × PORTS_PER_INSTANCE` with the default ranges (the next power of two above the highest N, times it), so the highest N's fit |
| `WORKTREES_DIR` | optional: where `clone` puts a playground (absolute, or relative to the main checkout); unset, `<main checkout>-worktrees`. Leave it out when it differs from machine to machine: a host sets `STACK_WORKTREES_DIR` |
| `SUBNET` | a private `/16`: instance N gets `<a.b>.N.0/24` |
| `SHARED_PORTS` | the main checkout's ports of the services an instance can't start without (the README's *Shared services that must already run*), e.g. `29392,52790`; none → leave it out. The trial checks them before it starts anything |
| the project's own | the main checkout's ports, anything else the stack reads |

## Rules

- Never touch the main checkout's own services or data from an instance; copy what it needs.
- Never print a secret; generate an instance's secrets once and keep them until `teardown`.
- Kill by PID file (a process group), never by name: `pkill -f vite` kills every instance. A PID file's number may be
  another process's by now: start, find and stop services with `lib.sh`'s `launch`, `alive` and `stop_svc` only, and never
  read a `.pid` file yourself. `stop` calls `refuse_others` for every instance, and a verb without `--instance`
  `main_checkout_only`, as the example does.
- Never `git submodule deinit` or change git config in a checkout (`clone`'s branches and
  `discard`'s removals aside).
- Optional parts are switches in the environment (the contract's *The environment*); name
  them in `stack.d/README.md`.
- Find the main checkout with the contract's `main_worktree` (the git common dir's parent,
  or its `core.worktree` inside a submodule), never `git worktree list`'s first entry alone.
- The members only from `stack.d/stack.conf`'s `MEMBERS`, never from `.gitmodules` alone or a line of `STACK.md`.

## Checking it

Never run `./stack`, the app, Docker or an install while writing: the trial does that
(`stack-trial.sh`: an instance's whole lifecycle, then `clone`, `discard` and `update` in a
scratch main checkout). Check what you can without running it: `bash -n stack`, `bash -n` every
script under `stack.d/`, `shellcheck` if it exists, `chmod +x` on `./stack`, and
`stack-resources.sh check`.
