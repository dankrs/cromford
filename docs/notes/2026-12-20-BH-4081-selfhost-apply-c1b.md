# Self-host install: `--apply` deploys the locks and watchdog workers (BH-4081 slice C1b)

Doc: SELF-HOST, OPERATOR-SETUP

## What changed

- `bin/selfhost-install.sh --config <file> --apply --state <dir>` now builds 6
  rows of `catalog/selfhost/resources.tsv`: the 4 storage rows of slice C1a,
  then the workers `harness-locks` and `harness-watchdog`.
- Apply works in 2 passes, each in catalog order. Pass 1 is the d1, kv and r2
  rows. Pass 2 is every other row. A worker binds a database or a namespace,
  so its id must be in the ledger first. The catalog rows did not move: the
  dry-run still prints them in catalog order, and its output is the same byte
  for byte.
- A worker row has these steps. A step that fails stops the run with exit 5
  and names the step.

  | Step | What it does |
  |---|---|
  | `ids` | Reads the D1 database id or the KV namespace id from the ledger. |
  | `copy` | Copies the worker's folder, as it is on disk, to `<temp>/<worker name>`. |
  | `config` | Writes the account id and the ledger's ids into the copy's `wrangler.jsonc`, then checks that every uncommented `account_id`, `database_id` and KV `id` is the operator's value. |
  | `schema` | When the folder has a `schema.sql`: splits it with `bin/lib/d1-schema.sh` and sends it with `wrangler d1 execute <db> --remote --yes --command <sql>`. |
  | `deploy` | Runs `wrangler deploy` in the copy, with a 300 s limit. |
  | `ledger write` | Appends the ledger line. The id of a worker is its name. |

- A worker row has no lookup before the deploy. The schema statements are
  `IF NOT EXISTS`, and a deploy of the same code gives the same worker.
- The new action is `deployed`. `SUMMARY` has a new field `deployed=<n>` after
  `created=<n>`. The `harness-jobs` worker prints `pending(C1b2)`.
- A clean account takes 14 calls and gives 6 ledger lines: 11 calls for the
  storage rows, 1 schema call, 2 deploys.
- The temp folder is made with `mktemp -d` under `TMPDIR` and removed when the
  script ends. No tracked file changes. The copy uses `cp -R`, not `git`, so
  apply works in a tree with no `.git`.
- Every call sets `CLOUDFLARE_ACCOUNT_ID` from `SELFHOST_CF_ACCOUNT_ID`. An
  account id that the operator's shell exports for another project is not used.
- Apply sets no worker secret.

## Tests

- New: `tests/selfhost-install-apply-workers.bh-4081-test.sh`. It drives the
  real script in a scratch copy of the tree that has no `.git`.
- New: `tests/lib/selfhost-wrangler-stub.sh`. The PATH stub of `npx` moved out
  of the C1a suite, so both suites use the same fake account. It now plays
  `deploy` and `d1 execute` too. No suite makes a network call.
- Changed, because a full apply now makes 14 calls and writes 6 lines:
  `tests/selfhost-install-apply-c1a.bh-4081-test.sh` and
  `tests/selfhost-apply-hint.bh-9473-test.sh`.

## Wrangler facts this rests on

Read from the wrangler 4.176.0 source on 2026-12-20. Not run against a real
account.

- `CLOUDFLARE_ACCOUNT_ID` in the environment is used before a config's
  `account_id`. The config is edited too, so both agree.
- With `workers_dev` on and no workers.dev subdomain registered,
  `wrangler deploy` asks a question, takes "no" with no terminal, and fails.
- `wrangler d1 execute <name> --remote --yes --command <sql>` is the form
  `bin/harness-sync.sh` uses on the hub.
- Cloudflare's token permission page names `Workers Scripts Edit` as write
  access to Workers scripts. Cloudflare's page for Wrangler in CI tells the
  reader to make the token from the template `Edit Cloudflare Workers`. Its
  Workers authorization page lists a role per command: `Editor` to deploy a
  Worker that exists, `Admin` at the Workers product scope to create one. No
  page read for this slice maps those roles to the 4 token permissions the
  guide names. The first real run, on an account that has neither worker, is
  the proof.
- Wrangler looks for `wrangler.json`, then `wrangler.jsonc`, then
  `wrangler.toml`, also in the parent folders. A `--config <file>` is used as
  given and skips that search. Apply passes `--config` on the schema call and
  on the deploy.

## Known limits

- A worker with the same name that the ledger does not list is replaced: its
  code and its bindings. Its secrets stay.
- On an account with no workers.dev subdomain the worker row fails. The script
  can already be uploaded. The next run deploys again.
- With no secret set, the locks worker accepts no token, and the watchdog's
  timer does nothing for a box that never pinged.
- The hub cannot redeploy these 2 workers yet. `bin/harness-sync.sh` deploys
  the tracked configs, which hold placeholder ids.
- Apply deploys the folder on disk, with uncommitted changes.
- A worker that the ledger lists is not deployed again. A change to its source
  needs a deploy by hand.
- The config edit needs each binding on 1 line, as the 2 files are today. A
  binding on several lines, or a key with its value on the next line, gives a
  failed row at step `config`. The check reads `//` comments only. It does not
  read `/* */` comments.
- A worker that binds a database and has no `schema.sql` is not deployed.
- The bash 3.2 lint covers the installer's text only, not `bin/lib/d1-schema.sh`
  or `bin/lib/wrangler-run.sh`.
- The wrangler version is not pinned.
- A real-account run of this slice is still owed.

## Next slices

- C1b2: the `harness-jobs` worker.
- Worker secrets, and the operator's ids for the hub's own deploy in
  `bin/harness-sync.sh`.
- C1c: the Pages console.
