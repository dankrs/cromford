# Self-host install: `--apply` deploys the jobs worker (BH-4081 slice C1b2)

Doc: SELF-HOST, OPERATOR-SETUP

## What changed

- `bin/selfhost-install.sh --config <file> --apply --state <dir>` now deploys
  all 3 workers: `harness-jobs`, `harness-locks` and `harness-watchdog`, in
  that order, after the 4 storage rows. No row prints `pending(C1b2)` now.
  Another Cloudflare worker name prints `pending(later)`.
- `harness-jobs` owns the D1 database that every box reads and writes. No box
  can coordinate without it.
- The worker imports files from `agent-core/` and `catalog/` by relative
  paths, and 4 of its inputs are generated and git-ignored. So the installer
  builds it in a temp tree, `<temp>/harness-jobs`, that keeps the repo layout.
  The steps of the row:

  | Step | What it does |
  |---|---|
  | `ids` | Reads the D1 id of `harness-jobs` from the ledger. |
  | `copy` | Copies `worker/jobs`, `agent-core` and `catalog` into the tree, then removes a copied `worker/jobs/node_modules`. |
  | `config` | Writes and checks the ids in the tree's `worker/jobs/wrangler.jsonc`, as for the other workers. |
  | `compose` | Runs the 4 generators of the operator's tree, each with a 120 s limit, its output path in the tree: `bin/lanes-build.sh`, `bin/llm-sites-build.sh`, `bin/context-budgets-build.sh`, `bin/schema-build.sh`. An absent or empty output fails the step. |
  | `install` | `npm ci --omit=dev --no-audit --no-fund` in the tree's `worker/jobs`, 300 s. It counts as 1 live call. |
  | `schema` | Sends `schema.sql` to the `harness-jobs` database in chunks through `bin/lib/d1-schema.sh`. |
  | `deploy` | `wrangler deploy --config <tree>/worker/jobs/wrangler.jsonc`, 300 s. |
  | `ledger write` | Appends the ledger line. |

- The generators and `npm ci` run with no `CLOUDFLARE_API_TOKEN` in their
  environment and with stdin from `/dev/null`. No file of the operator's tree
  changes.
- They also run with none of these 11 variables, which wrangler 4.176.0 reads
  and which can carry a Cloudflare credential: `CF_API_TOKEN`,
  `CLOUDFLARE_API_KEY`, `CF_API_KEY`, `CLOUDFLARE_EMAIL`, `CF_EMAIL`,
  `CLOUDFLARE_ACCESS_CLIENT_ID`, `CLOUDFLARE_ACCESS_CLIENT_SECRET`,
  `WRANGLER_CF_AUTHORIZATION_TOKEN`, `CF_PAGES_UPLOAD_JWT`,
  `WRANGLER_BASIN_SQL_AUTH_TOKEN` and `CLOUDFLARE_API_HEADERS` (extra headers
  for wrangler's API requests; one can be a credential). The list is what the
  wrangler 4.176.0 source showed on 2026-12-21.
  `npm ci` runs the install scripts of the packages it installs. The lockfile
  has no such script today, but a later lockfile can add one.
- When the jobs row has work, the preflight also refuses, with exit 4 and
  before any call: no `npm`, no `jq`, a generator absent from `bin/`, or a
  `find` that does not know `-printf`. `bin/schema-build.sh` needs GNU `find`.
- A clean account takes `15 + NCH` wrangler calls and 1 `npm ci`, and gives 7
  ledger lines and `created=4 deployed=3`. `NCH` is the number of schema
  chunks: 34 today, from 1338 statements. It grows with the schema.
- One compose of the 4 generators took about 12 s on the build machine (WSL2,
  bash 5.3, node 22). The time of a whole apply on a clean account is not
  measured. The real run of the jobs row alone took about 82 s (see below).
- The docs say that apply deploys the 3 workers. `docs/SELF-HOST.md` gives
  the hand command for the worker secrets and the limits below.

## Tests

- New: `tests/selfhost-install-apply-jobs.bh-4081-test.sh`. It drives the
  real script and the real generators in a scratch tree with no `.git`. `npx`
  is the shared wrangler stub and `npm` is a stub, so no case reaches
  Cloudflare or the npm registry. The suite computes `NCH` and never pins it.
  It takes about 47 s alone on the build machine.
- Changed: the suites of slices C1a and C1b run with a catalog that has no
  jobs worker row (the C1a suite through `SELFHOST_CATALOG`, the C1b suite
  in its scratch tree), so they keep their counts and do not run the
  generators. `npm` is a forbidden stub in both.
- Changed: `tests/selfhost-apply-hint.bh-9473-test.sh` seeds the jobs worker
  line too, and a full ledger now reads `recorded=7`.

## Calls made in the design

Read from the tree or tried on 2026-12-20:

- The 4 generators and their flags (`--to`, `--root`, `--repo`, `--compose`).
- The hub's order in `deploy_workers` of `bin/harness-sync.sh`: compose,
  schema compose, schema apply, `npm ci`, deploy.
- The lockfile has 8 packages, and none has an install script.
- The worker's imports from outside its folder.

Choices of the builder, not of the operator:

- `npm ci` runs before the schema is sent, so an `npm` failure costs no
  Cloudflare call for the row. The hub sends the schema first.
- The token is removed from the environment of `npm` and of the generators.
- `npm ci` counts as a live call.
- The generators read the operator's tree and write into the temp tree. They
  are not copied.
- `catalog` and `agent-core` are copied whole, so a new tracked catalog import
  needs no installer change.
- No `--ignore-scripts` for `npm ci`, as in the hub's command.
- The older suites drop the jobs row: the C1a suite through the
  `SELFHOST_CATALOG` override, the workers suite in the catalog copy of its
  scratch tree.
- The archive database, `HARNESS_SHA`, `HARNESS_SELF_APPS` and the secrets
  stay out of this slice.
- The jobs row refuses a machine with no GNU `find` in the preflight. A change
  to `bin/schema-build.sh` belongs in its own ticket.
- The 4 preflight needs of the jobs row apply only when that row has work.

## The real run of the jobs row

On 2026-12-22 (UTC) an operator ran apply on a real account whose ledger held
the 4 storage lines and the 2 worker lines of slices C1a and C1b.

- Output: 6 rows `recorded`, `harness-jobs` `deployed`, and
  `created=0 deployed=1 failed=0 live_calls=36 writes=1`. That is 1 `npm ci`,
  34 schema chunks and 1 deploy. The ledger got its 7th line.
- The token had the 4 permissions that the guide names. Wrangler bundled the
  worker from the temp tree.
- After the run, Cloudflare's API listed the worker `harness-jobs` and
  reported 278 tables in the `harness-jobs` database. Nobody compared the
  tables with the schema one by one.
- A GET to the root of the worker's workers.dev URL answered 401. No secret
  was set.
- Time: the run's ledger stamp (taken at the start, by the operator's clock)
  and Cloudflare's creation time of the worker are 82 s apart. The 2 clocks
  were not compared, so this is an estimate.

## Not proven

- A whole apply on a clean account in 1 run. The real runs were 3: the
  storage (slice C1a), then on 2026-12-21 `harness-locks` and
  `harness-watchdog` (slice C1b), then the run above.
- The 4 generators under bash 3.2. The installer's own text stays bash 3.2
  safe.
- macOS. A stock macOS gets the GNU `find` refusal.

## Known limits

- The hub cannot redeploy the workers yet. `bin/harness-sync.sh` deploys the
  tracked configs, which hold placeholder ids. The ids must be the operator's
  before the first sync of a box.
- Apply sets no secret. Until `HARNESS_SECRET` is set, every route of
  `harness-jobs` behind the shared bearer answers 401
  (`worker/jobs/src/index.js`, the `bearerOk` line). The routes of
  `OPEN_ROUTES` run before that check. Most of their handlers make a check
  of their own.
  `GET /api/hosted-board/<project>/health` takes no credential. The CI
  duration and test-tier routes also accept `HARNESS_SECRET`. The worker also
  accepts a QA read token (`lib/qa-read.js`). Apply does not set that token.
  On a fresh install that path is closed.
- Apply sets no `HARNESS_SHA` and no `HARNESS_SELF_APPS`. A deploy by
  `bin/harness-sync.sh` sets `HARNESS_SHA`, and sets `HARNESS_SELF_APPS` only
  when the fleet's App list is not empty. The hub makes that deploy only after
  the redeploy limit above is solved.
- A rerun of the jobs row sends the whole schema again. There is no progress
  file.
- Apply needs the npm registry. With no network path to it, the row fails at
  step `install`, after the storage rows exist.
- A new import from outside the 3 copied folders, or a new generated input,
  needs an installer change. Until then the bundle fails and the row fails.
- `worker/jobs` and `catalog` are copied whole, about 22 MB today.
- The wrangler version is not pinned.
- `wrangler deploy` runs the `build.command` of `worker/jobs/wrangler.jsonc`
  in a shell, as its own child. In wrangler 4.176.0 that child gets the whole
  environment of wrangler, the token included. The command runs 3 scripts
  with `node`: `scripts/routes-build.mjs`, `scripts/core-registries-build.mjs`
  and `scripts/retention-build.mjs`. They are the temp tree's copies of files
  of the repo under `worker/jobs/scripts`. Their static imports are `node:`
  modules and files of `worker/jobs/src/lib`. Of the 3 worker configs
  (`worker/jobs`, `worker/watchdog`, `locks-worker`), only the jobs config
  has a build command.

## Next slices

- The operator's ids for the hub's own deploy, and the worker secrets.
- C1c: the Pages console.
