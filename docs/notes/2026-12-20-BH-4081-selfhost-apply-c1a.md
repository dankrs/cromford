# Self-host install: `--apply` creates the Cloudflare storage (BH-4081 slice C1a)

Doc: SELF-HOST, OPERATOR-SETUP

## What changed

- `bin/selfhost-install.sh --config <file> --apply --state <dir>` is built for
  4 rows of `catalog/selfhost/resources.tsv`: the D1 databases `harness-jobs`
  and `harness-locks`, the KV namespace `harness-watchdog` and the R2 bucket
  named by `BACKUP_S3_BUCKET`. They come first because the workers of the next
  slice bind to their ids.
- For each of those rows apply looks the name up, creates it when it is absent,
  reads the id from a second lookup (an R2 bucket's id is its name), and
  appends one line to `<dir>/ledger.tsv`. A clean account takes 11 calls.
- Every call goes through `wrangler_run 120` from `bin/lib/wrangler-run.sh`,
  with `CLOUDFLARE_ACCOUNT_ID` from `SELFHOST_CF_ACCOUNT_ID`, stdin from
  `/dev/null`, and the state dir as working directory. Wrangler then finds no
  project config and cannot patch a checked-in `wrangler.jsonc`.
- The token is read from the environment variable `CLOUDFLARE_API_TOKEN` only.
  No flag takes it, no file holds it and no output shows it. Failure output
  passes through a replace of the token value with `***`.
- Apply prints `RESOURCE` lines and one `SUMMARY`. It does not print or act on
  `ENV`, `CAP`, `SETTING` or `SECRET` lines.

  | Action | Meaning |
  |---|---|
  | `created` | This run created it. |
  | `exists` | The provider already had it. The ledger now holds its id. |
  | `recorded` | The ledger already had it. No call was made. |
  | `skip(<term>)` | A setting turns the row off. |
  | `pending(<slice>)` | A later slice creates it. Build it by hand until then. |
  | `failed` | A provider call or the ledger append failed. The run stops here. |

- Exit codes: 0 done, 1 settings refused, 2 usage, 3 catalog malformed, 4 apply
  preflight refused (no token, no `npx`, no `timeout`, or the state path is a
  file; 0 calls made), 5 a provider call failed.
- `--apply` with no `--state` exits 2. `--apply` with `--dry-run` exits 2.
- A second run over a full ledger makes 0 calls and needs no token. A run that
  failed is continued by the same command. A create that succeeded with a
  ledger append that failed is found by the next run's lookup and recorded as
  `exists`.
- The BH-9473 hint (where the `SETTING` rows are written today) moved from the
  old refusal to the end of an apply run whose plan has `SETTING` rows.
- The ledger reader now reads a last line that has no final newline. Before,
  a hand-written last line was skipped, and its row planned as `create`. This
  is the one input for which the dry-run output changed.

## Tests

- New: `tests/selfhost-install-apply-c1a.bh-4081-test.sh`. It drives the real
  script against a PATH stub of `npx` that keeps a fake account in the scratch
  dir. It makes no network call.
- Changed, because `--apply` no longer refuses outright:
  `tests/selfhost-apply-hint.bh-9473-test.sh` (the hint is now checked on an
  apply run), `tests/selfhost-install-dryrun.bh-4081-test.sh` case C13 and
  `tests/selfhost-guide-commands.bh-4686-test.sh` L7 (the usage line they
  quote).

## Wrangler facts this rests on

Read from the wrangler 4.176.0 source on 2026-12-20. Not run against a real
account.

- `d1 list --json` and `kv namespace list` print a JSON array with a 2-space
  indent and 1 key per line.
- `kv namespace create <name>` sets the title to `<name>` when no `--env` is
  given.
- `r2 bucket list` prints `name:` and `creation_date:` lines. It has no
  `--json`.
- Wrangler reads the token from `CLOUDFLARE_API_TOKEN` and the account from
  `CLOUDFLARE_ACCOUNT_ID`.

## Known limits

- `r2 bucket list` makes 1 request and wrangler does not page it. On an account
  with more buckets than 1 page holds, a bucket that exists can be missed. The
  create then fails and the row stops. The operator adds the ledger line by
  hand. The page size was not verified.
- Apply needs GNU `timeout`. A stock Mac has none, so apply refuses there with
  exit 4. The dry-run still runs on a Mac.
- 2 applies on 1 state dir at the same time are not locked out. The second
  create fails and that row stops.
- A real-account run is still owed. It is slice C5 of the BH-4081 note.

## Next slices

- C1b: per-install worker configs, schema apply, worker deploy, worker secrets.
- C1c: the Pages console.
