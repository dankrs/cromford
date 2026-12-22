# Self-host install: `--apply` creates the hub's Fly app and volume (BH-4081 slice C2a)

Doc: SELF-HOST, OPERATOR-SETUP

## What changed

- With `SELFHOST_HUB=fly`, `bin/selfhost-install.sh --config <file> --apply
  --state <dir>` now creates the hub's Fly app and the hub's Fly volume, after
  the Cloudflare rows. It does not build the hub image or the hub machine, so
  there is no hub to log in to after this stage. The 2 image rows print
  `pending(C2b)`, the machine row prints `pending(C2c)`, and the `fly` rows of
  the build pool print `pending(pool)`. No `fly` row prints `pending(C2)`.
- The plan has 3 new catalog rows: `fly-hub-image-base`, `fly-hub-image` and
  `fly-hub-machine`. The `TS_AUTHKEY_HUB` secret name is on the machine row.
- The installer reads 5 new settings: `SELFHOST_HUB_REGION`,
  `SELFHOST_HUB_VM_SIZE`, `SELFHOST_HUB_VM_MEMORY_MB`, `SELFHOST_HUB_VOLUME_GB`
  and `SELFHOST_HUB_SSH_PUBKEY`. The dry-run accepts each one blank and refuses
  a bad form. The first 4 have no default. The volume row needs those 4. Apply
  does not use the key yet.
- 2 security points:
  - The Fly token is set only on the `timeout ... flyctl` command line. At the start of apply the installer
    copies `FLY_API_TOKEN` to a shell variable that is not exported, and
    unsets `FLY_API_TOKEN` and `FLY_ACCESS_TOKEN` in its own process. So
    wrangler, the generators and `npm ci` do not inherit it. The installer sets
    both variables on 1 command line, `timeout ... flyctl`, so `timeout` and
    `flyctl` have them. The only tool that starts before the move is
    `dirname`, which finds the script's folder.
  - The app lookup is scoped to the org: it runs `apps list --json --org
    <FLY_ORG>`. An app with the hub's name in another org is not adopted. The
    lookup says the name is absent, the create then fails with Fly's own
    message (a Fly app name is global), the row fails at step `create`, and no
    ledger line is written. The operator corrects `FLY_ORG` or picks another
    `HARNESS_HUB_BOX`.

### The step tables

| Row | Step | What it does |
|---|---|---|
| app | `lookup` | `flyctl apps list --json --org <FLY_ORG>`, then a search for the name. |
| app | `create` | `flyctl apps create <name> --org <FLY_ORG>`, when the name is absent. |
| app | `ledger write` | Appends the ledger line. The id is the app name. |

| Row | Step | What it does |
|---|---|---|
| volume | `lookup` | `flyctl volumes list -a <app> --json`, then a search for `hub_data`. The first match gives the id. |
| volume | `create` | `flyctl volumes create hub_data -a <app>` with `--size`, `-r`, `--vm-size`, `--vm-memory` and `-y`, when the name is absent. |
| volume | `id lookup` | The same list call again, to read the id of the new volume. |
| volume | `ledger write` | Appends the ledger line with that id. |

- The volume create is a direct `flyctl` call, not a call through
  `bin/lib/hub-move-fly.sh`. That library function passes no machine size. So a
  rate limit on the volume create shows `flyctl`'s own exit code and Fly's own
  text, not exit code 75.
- The volume create carries the machine size and memory so that Fly can
  place the volume on a host with room for the machine.
- If the volume create works and the id lookup after it fails, apply writes no
  ledger line. A rerun records the volume as `exists` when its lookup sees the
  volume. When it does not, the rerun creates a second volume (see "Not proven"
  below).
- Every `flyctl` call runs under `timeout 120` with stdin from `/dev/null`.
  Fly's output on a failure is shown with the token replaced by `***`.

### The preflight per provider

The preflight runs before the first call, and only when a row needs a call.
It asks for the token and the tools of a provider that has a row to build.
Cloudflare needs `CLOUDFLARE_API_TOKEN`, `npx` and `timeout`. Fly needs
`FLY_API_TOKEN`, `flyctl` or `fly`, `jq` and `timeout`. A volume row with work
also needs the 4 sizing settings. One refusal (exit 4) names every problem. A
run over a full ledger needs no token.

### Docs

- `docs/SELF-HOST.md`: sections 1, 2, 3 (the 5 settings and how to price a
  size), 5 (the Fly rows, the Fly token), 10 and 11 (preflight, setting and
  step entries). `docs/OPERATOR-SETUP.md`, "The hub": 1 line.
- The headers of `bin/selfhost-install.sh` (and so `--help`),
  `catalog/selfhost/resources.tsv` and `env-templates/selfhost.conf.example`.
- The template and the guide name no example size, memory or volume size,
  because the operator picks them and they set the bill. The guide points to
  `catalog/fly-prices.json` (list rates of 2026-09-14) and to Fly's pricing page,
  and it states no total for any size.
- The guide names a kind of Fly token only as Fly's own docs
  (<https://docs.fly.io/security/tokens> and the page of `fly tokens create`)
  describe it, and says that no real run proved which kind is enough.

## Tests

- New: `tests/selfhost-install-apply-fly-hub.bh-4081-test.sh` and its helper
  `tests/lib/selfhost-fly-stub.sh`. `flyctl` is a PATH stub over a fake Fly
  account in a scratch dir. No case reaches a network. The suite's header lists
  the cases (S, H, V, O, X, P, F and D1).
- Changed, because the plan has 2 more Fly hub rows with work in apply:
  - `tests/selfhost-install-apply-c1a.bh-4081-test.sh` and
    `tests/selfhost-install-apply-workers.bh-4081-test.sh` drop the 2 Fly hub
    rows from their catalog, so they keep their counts and need no Fly stub. The
    c1a suite also reads `pending(pool)` where it read `pending(C2)`, because
    the pool rows are the Fly rows that stay pending in that catalog.
  - `tests/selfhost-install-apply-jobs.bh-4081-test.sh` drops the same 2 rows
    from the catalog copy in its scratch tree.
  - `tests/selfhost-apply-hint.bh-9473-test.sh` seeds the 2 Fly lines, and a
    full ledger now reads `recorded=9`.
  - `tests/selfhost-install-dryrun.bh-4081-test.sh` and the golden file
    `tests/fixtures/selfhost/oauth-plan.bh-9335.golden` name the 3 new rows in
    the plan.
- Lints run on the build machine (WSL2): `bin/ci-shellcheck.sh` on
  `bin/selfhost-install.sh`, `tests/lib/selfhost-fly-stub.sh` and
  `tests/selfhost-install-apply-fly-hub.bh-4081-test.sh`. It used ShellCheck
  0.11.0 from its cache, at severity `error`, and reported 0 findings. The
  CI run is the next check of that.

## Not proven

- A real run against Fly. No test or action of this slice called Fly. The suite
  drives a stub of `flyctl`.
- Which kind of Fly token is enough for the 2 rows. Fly's page on tokens says
  org-scoped tokens are "limited to managing a single org and its resources,
  including apps", and that the auth token is used by `flyctl` "to create,
  manage, configure, and deploy all the apps in any organization in your
  account". The page names no volume. It does not say in so many words that an
  org token can create an app.
- That `flyctl apps list --org <slug>` works with the operator's kind of token
  and with the `personal` org slug.
- That `--vm-size` and `--vm-memory` on `volumes create` place the volume on a
  host with room for the machine. Fly's page on volumes,
  <https://docs.fly.io/volumes/overview>, says the `--vm-XXX` options act as a
  hint, and gives `--vm-size` as the example. It does not name `--vm-memory`.
  No real run has proved the placement.
- Whether Fly's volume list shows a new volume at once. It is not known
  whether the list can lag behind a create. If the volume create works and the
  list after it does not show the volume, the row fails at `id lookup`, and a
  rerun whose lookup still does not see the volume creates a second volume
  named `hub_data`. The guide tells the operator to list the app's volumes
  (`fly volumes list -a <app>`) first, to run apply again only when the list
  shows `hub_data`, and to look at the app in the Fly dashboard when it does
  not.
- Whether Fly finishes a volume create after `flyctl` stops at the 120 s
  limit (rc 124). The failure text tells the operator to look at that list.
- Whether Fly accepts every `--vm-memory` value at a volume create. The
  installer checks only that `SELFHOST_HUB_VM_MEMORY_MB` is a positive whole
  number.
- That the suites pass with GNU `timeout`. They ran in WSL2, where
  `timeout --version` prints `timeout (uutils coreutils) 0.10.0`.


## Known limits

- An app or a volume with the same name that already exists is recorded as it
  is. The size and the region of the volume are not checked. For the app, apply
  trusts the `--org` filter of the list call and does not read the org from the
  answer.
- A Fly app name is global, so a name that another account holds fails the
  create with Fly's message.
- Apply needs `flyctl` where it runs.
- No update path: a changed size or region does nothing for a row that is in
  the ledger.
- The volume is billed from the day it exists, before any machine runs.
- Fly prices are the list rates of 2026-09-14 in the tree, not a quote.

## Next slices

- C2b: the hub image rows.
- C2c: the hub machine row.
