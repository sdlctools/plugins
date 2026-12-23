# This app's stack (example: a Vite SPA)

The example of the [stack contract](../../../contract.md), version 4: a single-page app whose only
service is the Vite dev server. A real stack's README also names when `/stack:build` wrote it and
the human's answers. For Postgres in Docker and an instance network, see
[`compose-services.md`](../../../patterns/compose-services.md).

| File | What it holds |
| -- | -- |
| `../stack` | the verbs, each a list of named steps; the main checkout and instance N side by side |
| `resources.conf` | the host resources: the name prefix, the four instance ranges, the port block, the main checkout's port |
| `stack.conf` | the survey's machine-read values: `MEMBERS` (`none`: a single repo), the base and production branch, the release's bump and members |
| `STACK.md` | the survey's document, for people: what the app is, what each copy gets, and why each value in `stack.conf` is what it is |
| `lib.sh` | generic helpers: `step`, `read_conf`, the ranges' check, the owner record, `--instance auto`'s numbers, services by PID file (and when each started, so a number given out again is never signalled), ports, HTTP waits |
| `main.sh` | the main checkout's verbs, `clone`, `discard` and `update`, generic (with the members, `stack.conf`'s reader); `./stack` supplies update's hooks (the dev server: restarted only for a new `package.json` or `yarn.lock`, which `yarn install` follows; never busy; no data to migrate) |

## Services

| Service | Runs | Main checkout | Instance N | Ready when |
| -- | -- | -- | -- | -- |
| web | `yarn dev --host 127.0.0.1 --port <port> --strictPort` | `MAIN_WEB_PORT` (5173) | `PORT_BASE + (N - 1) × PORTS_PER_INSTANCE` | `GET /` → 200 |

## What an instance shares and what it gets

| Asset | Shared or isolated | Why | How |
| -- | -- | -- | -- |
| the port | isolated | two processes can't bind one port | the first of the instance's ports |
| `node_modules` | isolated | per checkout; a branch can change the lockfile | copied from the main checkout when `yarn.lock` is the same, else `yarn install --frozen-lockfile` |
| `.env.local` (git-ignored, a secret) | copied | the app reads it | copied once, `0600`, never printed |
| the APIs the app calls | shared | it only reads them | unchanged config |
| browser storage | isolated in practice | each port is its own origin | nothing to do |

## Seed data

none

## Ignored files the app needs

| Path (in the main checkout) | Secret? | How the instance gets it | Per-instance keys rewritten |
| -- | -- | -- | -- |
| `.env.local` | yes | copied once, `0600` | none |

## Shared services that must already run

none. The main checkout's PID files and logs are in `.stack/` (git-ignored); an instance's are
in its home (`STACK_INSTANCE_HOME`, else `~/.local/state/vitespa/iN`), and `teardown` removes all
of it but the logs, and frees N.

## Host prerequisites

The step "Check the host" (in `bootstrap` and `start`) says what's missing.

| What | Check |
| -- | -- |
| Node and Yarn through fnm (`NODE_BIN` overrides the path) | `$NODE_BIN/node`, `$NODE_BIN/yarn` are executable |
| curl, `ss` (iproute2), `setsid` (util-linux) | `command -v` each |

## Trial notes

none
