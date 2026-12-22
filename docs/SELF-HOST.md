# Run Cromford on your own accounts

This guide takes you from a fork of this repo to a checked install plan for
your own Cloudflare, GitHub, Fly (or VM) and model accounts. Every command here
is checked against the code by `tests/selfhost-guide-commands.bh-4686-test.sh`,
so if a script or flag changes, that suite goes red until this page catches up.

## 1. What this guide does today

Read this first, because it sets what you can and can't do yet.

`bin/selfhost-install.sh` plans an install. It reads your settings, checks
them, and prints every resource, env line, spend cap and secret name the
install needs. The dry-run makes no network call and writes nothing.

The step that creates resources (`--apply`) is built for the Cloudflare
storage and the 3 workers: the 2 D1 databases, the watchdog KV namespace,
the R2 bucket, and the `harness-jobs`, `harness-locks` and `harness-watchdog`
workers. With `SELFHOST_HUB=fly` it also creates the hub's Fly app and the
hub's Fly volume, and builds the 2 hub images. It does not create the hub
machine yet, so there is no hub to log in to after this stage. It does not create the console,
the build pool, or the GitHub, model and chat connections. It sets no worker
secret.

So the dry-run is how you prove your settings are complete. Creating the
other resources is still done by hand, and
[docs/OPERATOR-SETUP.md](OPERATOR-SETUP.md) walks through that. This page links
to it and doesn't repeat it.
The hub machine is the exception. A later version of the installer creates
it, so do not create it by hand.

## 2. What you need

Accounts:

- A GitHub account that owns your fork, plus a GitHub App or a personal access token.
- A Cloudflare account (D1, Workers, KV, R2, Pages).
- A Fly account, or a VM you already run for the hub.
- A model credential: a Claude Code subscription token or an Anthropic API key.
- Optional: a Telegram bot or a Slack bot for alerts.

Here is every resource the plan can list. It comes straight from
[catalog/selfhost/resources.tsv](../catalog/selfhost/resources.tsv). `When` says
which settings turn a row on, `per-project` rows repeat once per project, and
`<KEY>` in a name is the value of that setting.

| Provider | Kind | Name | When | Secret names it needs |
|---|---|---|---|---|
| cloudflare | d1 | `harness-jobs` | always | `CLOUDFLARE_API_TOKEN` |
| cloudflare | d1 | `harness-locks` | always | `CLOUDFLARE_API_TOKEN` |
| cloudflare | worker | `harness-jobs` | always | `CLOUDFLARE_API_TOKEN`, `HARNESS_SECRET`, `GITHUB_WEBHOOK_SECRET` |
| cloudflare | worker | `harness-locks` | always | `CLOUDFLARE_API_TOKEN`, `HARNESS_TOKENS`, `ADMIN_TOKEN` |
| cloudflare | worker | `harness-watchdog` | always | `CLOUDFLARE_API_TOKEN`, `HARNESS_SECRET`, `STAMP_SECRET` |
| cloudflare | kv | `harness-watchdog` | always | `CLOUDFLARE_API_TOKEN` |
| cloudflare | r2 | `<BACKUP_S3_BUCKET>` | always | `CLOUDFLARE_API_TOKEN`, `BACKUP_S3_ACCESS_KEY_ID`, `BACKUP_S3_SECRET_ACCESS_KEY` |
| cloudflare | pages | `<CONSOLE_PAGES_PROJECT>` | always | `CLOUDFLARE_API_TOKEN` |
| fly | app | `<HARNESS_HUB_BOX>` | hub=fly | `FLY_API_TOKEN` |
| fly | volume | `<HARNESS_HUB_BOX>/hub_data` | hub=fly | `FLY_API_TOKEN` |
| fly | image | `<HARNESS_HUB_BOX>/base` | hub=fly | `FLY_API_TOKEN` |
| fly | image | `<HARNESS_HUB_BOX>/hub` | hub=fly | `FLY_API_TOKEN` |
| fly | machine | `<HARNESS_HUB_BOX>/hub` | hub=fly | `FLY_API_TOKEN`, `TS_AUTHKEY_HUB` |
| vm | host | `<SELFHOST_HUB_HOST>` | hub=vm | none |
| fly | app | `builder-<project>` | pool=fly, per-project | `FLY_API_TOKEN` |
| fly | volume | `builder-<project>/builder_data` | pool=fly, per-project | `FLY_API_TOKEN` |
| github | app-installation | `<HARNESS_GH_OWNER>` | gh=app | `GH_APP_ID`, `GH_APP_PRIVATE_KEY_FILE` |
| github | pat | `<HARNESS_GH_OWNER>` | gh=pat | `GH_TOKEN` |
| model | oauth-token | `claude-code` | model=oauth | `CLAUDE_CODE_OAUTH_TOKEN` |
| model | api-key | `anthropic` | model=api-key | `ANTHROPIC_API_KEY` |
| chat | telegram-bot | `telegram` | chat=telegram | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` |
| chat | slack-bot | `slack` | chat=slack | `SLACK_BOT_TOKEN` |

**Cost.** The catalog has no price column, so this page gives no dollar
figures. Here's what your bill scales with:

- The hub: one Fly app, one volume and one machine, or the VM you already pay
  for. Section 3 says how to price the size you pick.
- The build pool: one Fly app and one volume per project when `SELFHOST_POOL=fly`.
- Model spend, which is per call. This is the part the caps in section 8 hold down.
- The Cloudflare resources above. They're small, but they're on your account.

**The pins file (a Fly hub only).** Apply builds the 2 hub images with the
tool versions of a file that you write: `hub-image.pins`, in the folder of
your settings file. Apply reads it only when a hub image row is not in your
ledger. Make it in the root of your clone, next to `selfhost.conf` (section 3):

```bash
cp env-templates/selfhost-hub-image.pins.example hub-image.pins
```

Then write a version after each `=`. Each line is `name=x.y.z`: 3 numbers
with dots and no leading `v`. Each of the 12 names of the template needs 1
line. A line that starts with `#` and a blank line are ignored. The comment
above each name says where the releases of that tool are published. The
installer looks no version up, and it checks only the form of a value. You
choose each version. A version that nobody built into these images before can
fail the build.

## 3. Fork, clone, configure

Fork and clone in one step with the GitHub CLI:

```bash
gh repo fork <upstream-owner>/<repo> --clone
```

Or clone a fork you already made:

```bash
git clone https://github.com/<you>/<repo>.git
```

Run everything below from the root of your clone. Copy the settings template:

```bash
cp env-templates/selfhost.conf.example selfhost.conf
```

Now fill in `selfhost.conf`, one `KEY=value` per line. The file is read as
data, never sourced. An unknown key or a key set twice is refused, so a typo
can't quietly fall back to a default. Blank values are blank on purpose:
nothing defaults to someone else's account.

| Key | What it is | Where to get it |
|---|---|---|
| `SELFHOST_CF_ACCOUNT_ID` | Your Cloudflare account id, 32 hex characters | The Cloudflare dashboard sidebar |
| `HARNESS_WORKERS_SUBDOMAIN` | Your workers.dev subdomain. The jobs worker is served at `harness-jobs.<subdomain>.workers.dev` | Cloudflare dashboard, Workers overview |
| `CONSOLE_PAGES_PROJECT` | The Pages project name the console deploys to | Pick a name that's free in your account |
| `BACKUP_S3_BUCKET` | The R2 bucket the state backup writes to | Pick a name that's free in your account |
| `HARNESS_REPO` | Your fork, as `owner/repo` | Your fork's GitHub URL |
| `HARNESS_GH_OWNER` | The GitHub owner the App or token acts on. Leave it blank to use the owner half of `HARNESS_REPO` | Your GitHub user or org name |
| `HARNESS_OPERATOR_LOGIN` | Your GitHub login, used to filter PR authors | Your GitHub profile |
| `HARNESS_GIT_NAME` | The commit name the boxes use. Merge and bot commits use it too | Your choice |
| `HARNESS_GIT_EMAIL` | The commit email the boxes use | Your choice. A GitHub noreply address works |
| `SELFHOST_GH_AUTH` | `app` for a GitHub App installation (recommended) or `pat` for a personal access token | Your choice. Install the App, or scope the token, only on the repos the harness watches |
| `HARNESS_BOX_PREFIX` | The box name prefix. A project with no box set is owned by `<prefix><project>` | Your choice, for example a short tag and a hyphen |
| `HARNESS_HUB_BOX` | The hub's name (and its Fly app name when the hub is on Fly) | Your choice |
| `SELFHOST_HUB` | `fly` to run the hub as a Fly app, `vm` for a VM you already have | Your choice |
| `SELFHOST_HUB_HOST` | The VM's hostname or address. Needed only when `SELFHOST_HUB=vm` | Your VM provider |
| `FLY_ORG` | Your Fly org. Needed when the hub or the pool is on Fly | The Fly dashboard |
| `SELFHOST_HUB_REGION` | The Fly region of the volume and the machine, a 3-letter code such as `iad`. Ships blank | The Fly regions list |
| `SELFHOST_HUB_VM_SIZE` | The hub machine size, a Fly machine size name. Ships blank because the size sets the bill | Your choice. See "Price a size" below |
| `SELFHOST_HUB_VM_MEMORY_MB` | The hub machine memory in MB, a whole number. Ships blank because the memory sets the bill | Your choice. See "Price a size" below |
| `SELFHOST_HUB_VOLUME_GB` | The hub volume size in GB, a whole number. Ships blank because the size sets the bill | Your choice. See "Price a size" below |
| `SELFHOST_HUB_SSH_PUBKEY` | The ssh public key that the hub lets in: the whole line of your `.pub` file. A public key is not a secret | Your `.pub` file, for example under `~/.ssh/` |
| `SELFHOST_POOL` | `fly` for one build app per project, `local` to build on the hub | Your choice |
| `SELFHOST_PROJECTS` | The repos to watch, space-separated `name=owner/repo`, where `name` is lowercase letters, digits and hyphens | The repos you want built |
| `SELFHOST_MODEL_AUTH` | `oauth` for a Claude Code subscription token, `api-key` for an Anthropic API key | Your choice |
| `SELFHOST_RUNNER_LOCK` | `claude` to keep every project on Claude, with no fallback to a non-Claude runner. Blank means no lock | Your choice. Ships blank |
| `SELFHOST_CHAT` | `none`, `telegram` or `slack` | Your choice. Ships as `none` |
| `SELFHOST_CAP_USD_PER_CALL` | The dollar cap on one agent call. Ships as `5` | See section 8 |
| `SELFHOST_CAP_USD_DAY` | The dollar cap per lane per day. Ships as `20` | See section 8 |
| `SELFHOST_CAPS_OFF` | Set to `1` to turn the caps off. Blank or `0` keeps them on | See section 8 |

The 4 settings `SELFHOST_HUB_REGION`, `SELFHOST_HUB_VM_SIZE`,
`SELFHOST_HUB_VM_MEMORY_MB` and `SELFHOST_HUB_VOLUME_GB` have no default. The
dry-run accepts them blank. When `SELFHOST_HUB=fly`, the hub volume has no line in
your ledger and any of the 4 is blank, `--apply` refuses with exit 4 before any call. That
includes the Cloudflare rows (section 11). The installer checks the form of
each one that you fill in: a 3-letter region code, a size name of lower-case
letters, digits and `-`, and a whole number above 0 for the memory and the
volume size. It does not ask Fly whether the region or the size exists. The
installer checks that `SELFHOST_HUB_SSH_PUBKEY` is one OpenSSH public key
line. No part of `--apply` uses the key yet.

**Price a size.** The installer prints no price. Two sources give one:

- [catalog/fly-prices.json](../catalog/fly-prices.json) holds the list rates
  that this repo uses to estimate Fly spend, as of 2026-09-14. These are list
  rates read by hand, not a quote, and they are dated. The file has
  `cpu_usd_per_core_month` (one rate for `shared` and one for `performance`),
  `memory_usd_per_gb_month` and `volume_usd_per_gb_month`.
- Fly's pricing page, <https://fly.io/docs/about/pricing/>, has the current
  rates.

An estimate of the price per month of your hub is the sum of 3 amounts:

- The cores of your size, times the rate per core.
- `SELFHOST_HUB_VM_MEMORY_MB` divided by 1024, times the rate per GB of memory.
  The setting is the memory of the hub machine. Apply does not create the
  machine yet. The volume create passes the value as a placement hint. The
  default memory of the size does not count.
- `SELFHOST_HUB_VOLUME_GB`, times the rate per GB of volume.

Take the number of cores of a size, and the kind of CPU it has, from Fly's own
documentation of machine sizes. This page gives no total for any size.

**Secrets never go in this file.** No tokens, keys or passwords. The installer
refuses any key whose name ends in `TOKEN`, `SECRET`, `API_KEY`, `PASSWORD` or
`PRIVATE_KEY`. Secrets live only under `/etc/harness/env/` on the box. The dry-run
prints the names of the ones your settings need, from this list:
`CLOUDFLARE_API_TOKEN`, `HARNESS_SECRET`, `GITHUB_WEBHOOK_SECRET`,
`HARNESS_TOKENS`, `ADMIN_TOKEN`, `STAMP_SECRET`, `BACKUP_S3_ACCESS_KEY_ID`,
`BACKUP_S3_SECRET_ACCESS_KEY`, `FLY_API_TOKEN`, `GH_APP_ID`,
`GH_APP_PRIVATE_KEY_FILE`, `GH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`,
`ANTHROPIC_API_KEY`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `SLACK_BOT_TOKEN`.
With `SELFHOST_MODEL_AUTH=api-key` the dry-run also names one
`ANTHROPIC_API_KEY_<PROJECT>` per project (the project name in upper case, `-`
as `_`). It is a Fly secret on that project's app. It never goes in this file.
How an API key project is billed, routed and locked:
[API key projects](ACCOUNT-ROUTING.md#api-key-projects).

Least privilege for each credential:

- Cloudflare: an API token limited to your one account, with edit rights only on D1, Workers, KV, R2 and Pages.
- Fly: a token for your `FLY_ORG` only. See "The Fly token" in section 5.
- GitHub: an App installed only on the repos the harness watches, or a token limited to the same repos.
- R2 backup keys: read and write on your `BACKUP_S3_BUCKET` only.

## 4. Dry-run

```bash
bin/selfhost-install.sh --config selfhost.conf --dry-run
```

`--dry-run` is the default. A good run exits 0 and
prints, in this order:

- `RESOURCE <provider> <kind> <name> <action> from=<setting>`. Each row is one
  resource. The action is `create`, `recorded` (already in your ledger, see
  below), or `skip(<term>)` when a setting turns that row off.
- `ENV <KEY>=<value>`. Each line is one the box's `env/global.env` needs.
- `CAP ...`. The spend caps, see section 8.
- `SETTING <key>=<value>`. The per-project settings rows `claude_auth.<project>`,
  `runner_lock.<project>` and `cost_ceiling.<project>` (`SELFHOST_CAP_USD_DAY`,
  or `skip(caps off)`). They print only with `SELFHOST_MODEL_AUTH=api-key` or
  `SELFHOST_RUNNER_LOCK=claude`. `--apply` does not write these rows yet, so write them
  with `bin/load-project.sh --claude-auth <mode> [--runner-lock claude]`, or on
  the console screen Settings > hub > PROJECT ACCOUNTS.
- `SECRET <NAME> needed-by=<row ids>`. Each secret your settings need, and which rows need it.
- `SUMMARY resources=<n> create=<n> recorded=<n> skipped=<n> live_calls=0 writes=0`.
  `live_calls=0 writes=0` is the promise that nothing was touched.

If you've already built some resources by hand, list them in a ledger so the
plan shows them as `recorded`. The ledger is `<state-dir>/ledger.tsv`, one
tab-separated line per resource: provider, kind, name, id, created_at. The
dry-run reads it and never writes it. `--apply` appends to it (section 5).

```bash
bin/selfhost-install.sh --config selfhost.conf --dry-run --state <state-dir>
```

Exit codes: 0 means the plan printed, 1 means your settings were refused (every
problem is named in one message), 2 means bad usage, 3 means the catalog file
is malformed.

## 5. Install

`--apply` creates the Cloudflare storage rows of your plan, deploys the 3
workers, and, when `SELFHOST_HUB=fly`, creates the hub's Fly app and volume
and builds the 2 hub images. Every other row is still built by hand from your
dry-run plan, following [docs/OPERATOR-SETUP.md](OPERATOR-SETUP.md), except
the hub's Fly machine row (see below). The plan gives you the
exact names, env lines and secret names to use.

Put a Cloudflare API token in the environment variable `CLOUDFLARE_API_TOKEN`.
The token needs 4 account permissions: `D1 Edit`, `Workers KV Storage Edit`,
`Workers R2 Storage Edit` and `Workers Scripts Edit`. Do not put it in
`selfhost.conf` or in any other file. The installer reads it from the
environment and never prints it. The machine needs `npx` (Node.js) and GNU
`timeout`. R2 must be turned on for your account.

The `harness-jobs` row also needs `npm`, `jq` and GNU `find`, and it needs a
network path to the npm registry. So run apply on Linux or WSL2. A machine
with no GNU `find`, such as a stock macOS, gets a refusal before the first
call.

A real run created the storage with the first 3 permissions. A real run on
2026-12-21 deployed `harness-locks` and `harness-watchdog` with all 4. A real
run on 2026-12-22 deployed `harness-jobs` with the same 4. If a deploy fails on the token, see section 11.

Your account needs a registered workers.dev subdomain before the first apply.
Register it in the Cloudflare dashboard, under Workers and Pages. With no
subdomain, the deploy of a worker fails.

```bash
bin/selfhost-install.sh --config selfhost.conf --apply --state <state-dir>
```

Apply works in 2 steps. First it creates the storage: the D1 databases
`harness-jobs` and `harness-locks`, the KV namespace `harness-watchdog` and
your R2 backup bucket. Then it deploys the workers `harness-jobs`,
`harness-locks` and `harness-watchdog`, in that order. For each worker it
copies the worker's folder, as it is on your disk, to a temp folder. It writes
your account id and the ids from the ledger into the copy's `wrangler.jsonc`.
It sends the worker's `schema.sql` to its D1 database when the worker has one.
Then it deploys from the copy. It changes no file of your clone, and it
deletes the temp folder when it ends.

The `harness-jobs` worker imports files from `agent-core/` and `catalog/`, and
4 of its inputs are generated files that git does not track. So apply builds
it in a temp tree with the layout of the repo:

- It copies `worker/jobs`, `agent-core` and `catalog` into the temp tree.
- It runs the 4 generators of your clone: `bin/lanes-build.sh`,
  `bin/llm-sites-build.sh`, `bin/context-budgets-build.sh` and
  `bin/schema-build.sh`. Each one writes its file into the temp tree:
  `lanes.json`, `llm-sites.json` and `context-budgets.json` in its
  `catalog/`, and `schema.sql` in its `worker/jobs/`.
- It runs `npm ci` in the temp copy of `worker/jobs`.
- It sends the schema to the `harness-jobs` database in chunks, about 34
  calls today. The number grows with the schema.
- It deploys the worker.

The generators and `npm ci` get no Cloudflare token in their environment.
They also get none of these 11 variables, which wrangler 4.176.0 reads and
which can carry a Cloudflare credential: `CF_API_TOKEN`, `CLOUDFLARE_API_KEY`,
`CF_API_KEY`, `CLOUDFLARE_EMAIL`, `CF_EMAIL`, `CLOUDFLARE_ACCESS_CLIENT_ID`,
`CLOUDFLARE_ACCESS_CLIENT_SECRET`, `WRANGLER_CF_AUTHORIZATION_TOKEN`,
`CF_PAGES_UPLOAD_JWT`, `WRANGLER_BASIN_SQL_AUTH_TOKEN` and
`CLOUDFLARE_API_HEADERS`. `CLOUDFLARE_API_HEADERS` holds extra headers for
wrangler's API requests, and one of them can be a credential.

A full apply on a clean account makes about 50 calls through `npx` today,
plus 1 `npm ci`. Building the 4 generated files took about 12 s on a test
machine. Expect the whole apply to take minutes. A real run that built only
the `harness-jobs` row made 36 calls: 1 `npm ci`, 34 for the schema and 1
deploy. It took about 1.5 minutes. That time comes from 2 clocks, so it is an
estimate. The time of a whole apply on a clean account is not measured yet.

**The hub's Fly app and volume.** These 2 rows run only when `SELFHOST_HUB=fly`.
A Fly row needs `flyctl` (or `fly`), `jq` and GNU `timeout` on the `PATH` of
the shell that runs apply, and your Fly token in the environment variable
`FLY_API_TOKEN`. Do not put the token in `selfhost.conf` or in any other file.
The installer never prints it, and it masks it in any Fly output that it
shows. Apply moves the token out of its own environment when it starts, so
wrangler, the 4 generators and `npm ci` do not get it. The installer gives it
to 1 command line only, `timeout ... flyctl`, so `timeout` and `flyctl` have
it. The only tool that starts before the move is `dirname`, which finds the
script's folder. Each row has these steps:

| Row | Step | What it does |
|---|---|---|
| app `<HARNESS_HUB_BOX>` | `lookup` | Lists the apps of your `FLY_ORG` with `flyctl apps list --json --org <FLY_ORG>` and looks for the name. |
| app `<HARNESS_HUB_BOX>` | `create` | Runs `flyctl apps create <name> --org <FLY_ORG>` when the name is absent. |
| volume `<HARNESS_HUB_BOX>/hub_data` | `lookup` | Lists the volumes of the app with `flyctl volumes list -a <app> --json` and looks for the name `hub_data`. |
| volume `<HARNESS_HUB_BOX>/hub_data` | `create` | Runs `flyctl volumes create hub_data -a <app>` with the size, the region, the machine size and the machine memory of your 4 settings, when the name is absent. |
| volume `<HARNESS_HUB_BOX>/hub_data` | `id lookup` | Lists the volumes again to read the id of the new volume. |
| both | `ledger write` | Appends the ledger line. |

What to know about these rows:

- Each Fly call has a 120 s limit.
- The volume create carries the machine size and memory because a volume
  lives on 1 host and the machine must run on that host. With the size and the
  memory, Fly can place the volume on a host that has room for the machine.
  No real run has checked that placement.
- The volume is billed from the day it exists. Fly bills a volume on its
  provisioned size, as the comment in `catalog/fly-prices.json` says. So the
  volume costs money after this step, before any machine runs.
- The app lookup is limited to your `FLY_ORG`. An app with the same name in
  another org of yours is not adopted. The lookup is limited to your org, so it
  says the name is absent. Then the create fails with Fly's own message,
  because a Fly app name is global. Section 11 has the fix.
- An app or a volume that already has the name is recorded as it is, and the
  row prints `exists`. Apply does not check the size or the region of that
  volume. For the app, apply trusts the `--org` filter of the list call. It
  does not read the org from the answer. If 2 volumes have the name
  `hub_data`, apply records the first one that Fly lists.
- A rerun makes no call for a row that the ledger lists.
- The ledger id of the app row is the app name. The ledger id of the volume
  row is the id that Fly gave the volume.
- The machine row prints `pending(C2c)`. The next version of the installer
  creates it. This guide has no procedure to create it by hand, so do not
  create it by hand. The `fly` rows of the build pool print `pending(pool)`.
  Build them by hand.

**The 2 hub images.** These 2 rows run only when `SELFHOST_HUB=fly`, after the
app and the volume. They need the pins file of section 2 and the Fly tools
above.

- The base image, `<HARNESS_HUB_BOX>/base`, is the pool builder image of
  `fly/Dockerfile`. Its build cuts the project blocks and the `bake-flyctl`
  block from that file, so the base image of this hub has no `flyctl` in
  `/root/.fly/bin`. The hub image installs its own `flyctl`.
- The hub image, `<HARNESS_HUB_BOX>/hub`, is `fly/hub/Dockerfile`, built FROM
  the base image that your ledger names. It gets the `flyctl` and `pnpm` pins.

Each build copies its files to a temp folder: `fly/` for the base image, and
only `fly/hub/Dockerfile` and `fly/hub/entrypoint.sh` for the hub image. Apply
changes no file of your clone. Each build is 1 call to Fly's remote builder:

```text
flyctl deploy --app <app> --config <file> --dockerfile <file> --build-only --push --remote-only --image-label <label> --build-arg <name>=<version> ... <folder>
```

The label is `base-<stamp>` or `hub-<stamp>`, where the stamp is the UTC
time at the start of the run, for example `20261222T101500Z`. The build output
(stdout or stderr) must have the line `image: registry.fly.io/<app>:<label>`.
Apply then appends that image ref to the ledger as the row's id.

A build can take a long time. Before each build, apply prints 1 line on
stderr, `selfhost-install: fly image <name>: the build runs on Fly's remote builder (limit <n> s); apply prints nothing until it ends`.
Then it prints nothing until the build ends. The limit is 3600 s for the base
image and 1800 s for the hub image. No real run has built the images, so the
build time and the cost of the 2 builds are not known.
Ctrl-C stops `flyctl` and apply. A stopped run records nothing for that row,
so the next run starts a new build. It is not known whether Fly's builder goes
on with a build after `flyctl` stopped.

A changed pins file does nothing for an image row that your ledger lists. The
row prints `recorded`, and apply builds nothing for it.

**The Fly token.** Fly's page on tokens, <https://docs.fly.io/security/tokens>,
says this:

- The auth token is created each time you log in with `fly auth login`. It is
  used by `flyctl` "to create, manage, configure, and deploy all the apps in
  any organization in your account".
- Org-scoped tokens are "limited to managing a single org and its resources,
  including apps".
- App-scoped tokens are "limited to managing a single app and its resources".

That page names no volume. It does not say in so many words that an org token
can create an app. Fly's reference for `fly tokens create org` says that the
token can manage one organization and all of its apps and resources. No real
run of this installer has proved which kind is enough. An operator can start
with the org token from this command, and put it in `FLY_API_TOKEN`:

```text
fly tokens create org -o <org>
```

The token starts with `FlyV1`, then 1 space. Fly's docs say that both are part
of the token. So copy the whole string, and quote it when you set it in a
shell.

Apply prints one `RESOURCE` line per row, then a `SUMMARY`. The storage rows
print first. The action says what happened to the row:

- `created`: this run created it (a storage row, the hub's Fly app, the hub's Fly volume or a hub image).
- `deployed`: this run deployed the worker. If your account already had a
  worker with the same name, the deploy replaced its code and bindings.
- `exists`: your account already had it. Apply did not change it.
- `recorded`: your ledger already had it. Apply made no call for it.
- `skip(<term>)`: a setting turns the row off.
- `pending(<slice>)`: a later version of the installer creates it. Do not
  create a `pending(C2c)` row by hand. Build every other
  `pending` row by hand today.
- `failed`: a Cloudflare call or the ledger write failed, or a Fly call
  failed, or a local step of a worker row failed: `ids`, `copy`, `config`, `compose` (a generator),
  `install` (`npm ci`), or the local check of `schema` (no `schema.sql`, or
  0 statements). An image row can also fail at `ids`, `copy` or
  `push check`. Apply stops at this row and prints the cause.

Apply appends one line to `<state-dir>/ledger.tsv` for each `created`,
`deployed` and `exists` row, as soon as the provider confirms it. It never
changes or removes a line. Keep the state dir. Its ledger holds the D1
database ids and the KV namespace id that the workers' wrangler configs need.
The id of a worker's line is the worker's name.

A second run with the same command makes 0 calls and needs no token. If a run
fails, fix the cause and run the same command again. It continues from the
failed row. The exception is a Fly volume row that fails at `id lookup`, or at
`create` with rc 124: read its entry in section 11 before you run apply again.
When the `harness-jobs` row runs again, it sends the whole schema
again. Every statement of the schema can run again. A worker that the ledger
lists is not deployed again, so a later change to its source needs a deploy
by hand. If you ran apply with an older version of the installer, run the same
command again: the rows in your ledger print `recorded`, and apply builds the
rest. When the older run finished all its rows, the rest is `harness-jobs` if
the older version did not deploy it. With `SELFHOST_HUB=fly`, the rest also
holds each hub row that the older version did not build: the Fly app, the Fly
volume and the 2 hub images. An image row needs what "The 2 hub images" above
says.

Apply sets no worker secret. Until `HARNESS_SECRET` is set, every route of
`harness-jobs` behind its shared bearer answers 401. The worker dispatches
some webhook, CI, suite ledger and hosted board routes before that check.
`OPEN_ROUTES` in [worker/jobs/src/index.js](../worker/jobs/src/index.js) is the list. Most of their
handlers make a check of their own. The health route of the hosted board
takes no credential.
The worker also accepts a QA read token. Apply does not set that token, so on
a fresh install that path is closed. Until you set the other secrets, the locks
worker accepts no token, and the watchdog's timer does nothing for a box that
never pinged. Set each secret by hand from
the root of your clone, with the same `CLOUDFLARE_API_TOKEN` in the
environment and `CLOUDFLARE_ACCOUNT_ID` set to your account id. The root has
no wrangler config, so the command names the worker with `--name`:

```text
npx wrangler secret put <NAME> --name <worker>
```

This form was read from the wrangler 4.176.0 source. Nobody ran the command
to check the form. `npx` does not pin the wrangler version. For
another version, check `wrangler secret put --help`. In a terminal, wrangler
asks for the value. With no terminal, it reads the value from stdin.
`HARNESS_SECRET` goes on `harness-jobs` and on `harness-watchdog`.
`harness-locks` reads `ADMIN_TOKEN` and `HARNESS_TOKENS`. The `SECRET` lines
of your dry-run plan name every other secret and the rows that need it.

Limits that you meet after apply:

- The hub cannot redeploy the workers yet. On a box, `bin/harness-sync.sh`
  deploys the workers from the tracked configs, which hold placeholder ids.
  The ids in those configs must be yours before the first sync of a box.
  Either a later version of the installer does this, or a commit in your
  fork puts your ids in the configs.
- Apply sets no `HARNESS_SHA` and no `HARNESS_SELF_APPS` on `harness-jobs`.
  A deploy by the hub sets `HARNESS_SHA`, and sets `HARNESS_SELF_APPS` only
  when the fleet's GitHub App list is not empty. So the hub sets them only
  after the redeploy limit above is solved.
- No real run built a clean account in 1 run. The real runs were 3: the
  storage, then `harness-locks` and `harness-watchdog`, then `harness-jobs`.

Apply does not write the `ENV`, `CAP` or `SETTING` lines of your plan yet.

Exit codes of `--apply`: 0 means every row that apply builds is done, 4 means it refused
before any call (no token, no `npx`, no `timeout`, or the state path is a
file; for the `harness-jobs` row also no `npm`, no `jq`, a generator absent,
or no GNU `find`; for a Fly row also no `FLY_API_TOKEN`, no `flyctl` and no
`fly`, no `jq`, or a blank size, region or volume setting; for a hub image
row also a pins file that is absent or bad, or a source file that is absent
or has CRLF line ends), 5 means a row
failed. Codes 1, 2 and 3 mean the same as in section 4. The preflight asks
for a token only for a provider that has a row to build, so a rerun over a
full ledger needs no token.

## 6. Onboard your first repo

Once your hub is up, enroll a repo:

```bash
bin/load-project.sh <owner/repo> --project <name> --box <box>
```

This needs a running, bootstrapped box. It adds the project to `fleet.conf`,
renders its prompt, commits and pushes to your fork, creates the `ai-build`
label on the repo, then runs the bootstrap on the box over ssh. Run it from a
checkout with push access, an authed `gh`, and ssh to the box. Always pass
`--box`: the built-in default box name belongs to another deployment. Other
flags it takes include `--prod <url>`, `--base <branch>`, `--no-bootstrap` and
`--fly`; its header comment explains each one.

Loading a project builds nothing on its own. The watcher only acts on issues
labeled `ai-build`.

## 7. First ticket, first PR

Open an issue with the label:

```bash
gh issue create -R <owner/repo> --label ai-build --title "<title>" --body "<what you want built>"
```

What happens next: triage reads the whole thread and decides whether it's
ready. If the last word is an open question to you, it waits. A ready ticket
gets a written plan that ends in named acceptance tests, then a build, then a
review by a separate session, then a PR. The PR is the output. Merging only
happens through the harness's own gates, never from the build session. The
README's pipeline table lists what each stage refuses.

Once it is running, read [OPERATING.md](OPERATING.md): what goes wrong day to
day, what the factory does about it, and the defaults you start with.

## 8. Spend caps

The caps are on by default, because the bill is yours. The template ships with:

- `SELFHOST_CAP_USD_PER_CALL=5`, which the dry-run prints as `CAP AGENT_CALL_BUDGET_USD=5`: at most $5 on one agent call.
- `SELFHOST_CAP_USD_DAY=20`, which it prints as `CAP LLM_USD_CAP_DAY=20`: at most $20 per lane per day.

Both must be positive numbers. `0` does not mean unlimited. The only way to
turn the caps off is `SELFHOST_CAPS_OFF=1`, and then the dry-run prints
`CAP off (SELFHOST_CAPS_OFF=1)`.

Once the harness is running, change a lane's daily cap with:

```bash
bin/harness-ctl.sh set <lane> LLM_USD_CAP_DAY <n>
```

Two things to know:

- The hub's triage lanes carry a second, older daily cap in
  [catalog/lane-caps.conf](../catalog/lane-caps.conf). The lower of the two is
  what you actually get, so raising `LLM_USD_CAP_DAY` alone may change nothing.
- There is no call-count or token cap yet. The dry-run says so on its
  `CAP calls/tokens` line. Dollars are the cap.

## 9. Upgrade

Pull upstream changes into your fork:

```bash
git remote add upstream https://github.com/<upstream-owner>/<repo>.git
git fetch upstream
git merge upstream/main
```

Then run the dry-run again. A new catalog row that isn't in your ledger shows as
`create`, which is how you spot a resource the new version needs. A new
required setting shows up as a refusal that names it.

```bash
bin/selfhost-install.sh --config selfhost.conf --dry-run
```

## 10. Uninstall

The dry-run created nothing, so there's nothing to undo from it. `--apply`
created the Cloudflare storage rows, the workers `harness-jobs`,
`harness-locks` and `harness-watchdog`, and, for a Fly hub, the Fly app,
the Fly volume and the 2 hub images, and `<state-dir>/ledger.tsv` lists each one with its id. For resources you built by hand, the table in section 2 is
the list to delete, filtered by your settings (your dry-run's `RESOURCE` lines
show exactly which apply to you). Remove them in each provider's dashboard or
CLI, then delete the secrets under `/etc/harness/env/` on each box. This page
gives no delete commands because no uninstall step reads the ledger yet.

## 11. Troubleshooting

The failures you're most likely to hit, with the exact text the installer
prints.

**The template as shipped.** Running the dry-run on a fresh copy prints
`selfhost-install: refused selfhost.conf, nothing planned:` followed by one
line per required blank, starting with `SELFHOST_CF_ACCOUNT_ID is blank`.
Cause: the template is blank on purpose. Fix: fill in every key the message
names (section 3), then run it again.

**`SELFHOST_CF_ACCOUNT_ID is not 32 hex characters`.** Cause: you pasted
something other than the account id, often the zone id, the account name, or a
value with upper-case letters. Fix: copy the 32-character lower-case id from the
Cloudflare dashboard sidebar.

**`GH_TOKEN looks like a secret; secrets never go in this file`.** The key name
varies. Cause: a key ending in `TOKEN`, `SECRET`, `API_KEY`, `PASSWORD` or
`PRIVATE_KEY` is in `selfhost.conf`. Fix: delete that line. Secrets go under
`/etc/harness/env/` on the box, never in this file.

**`FLY_ORG is blank and the hub or the pool is on Fly`.** Cause:
`SELFHOST_HUB=fly` or `SELFHOST_POOL=fly` with no Fly org. Fix: set `FLY_ORG`,
or switch to `SELFHOST_HUB=vm` and `SELFHOST_POOL=local` if you're not using Fly.

**A worker row prints `failed` and the output has an authentication error.**
Cause: the token lacks a permission that `wrangler deploy` needs. The storage
rows of the run are already in the ledger, so nothing is lost. Fix: make a
token from Cloudflare's template `Edit Cloudflare Workers`, add `D1 Edit` to it
when the template does not hold it, and run the same command again. Cloudflare's
docs say that the first deploy of a Worker can need more access than a deploy
of one that exists.

**`--apply needs --state <dir>`, or `--config <file> is required`.** Both exit 2.
Cause: `--apply` was passed with no `--state`, or `--config` was left off. Fix:
add `--state <state-dir>` (see section 5), or run the exact command from
section 4.

**`--apply refused, nothing was created:` and a line about Fly.** Apply makes
no call in this case and exits 4. The lines that name Fly are:
`FLY_API_TOKEN is not set in the environment`,
`flyctl is not on PATH (the Fly rows run through it)`,
`jq is not on PATH (the Fly lookups read JSON with it)`,
`timeout is not on PATH (GNU coreutils)`, and
`<KEY> is blank (the hub volume needs it)`, where `<KEY>` is
`SELFHOST_HUB_REGION`, `SELFHOST_HUB_VOLUME_GB`, `SELFHOST_HUB_VM_SIZE` or
`SELFHOST_HUB_VM_MEMORY_MB`. Cause: the shell that runs apply lacks the tool or
the token, or a setting that the volume needs is blank. Fix: install `flyctl`
(or `fly`) and `jq` in that shell, export `FLY_API_TOKEN` there, or fill in the
blank setting, then run the same command again. One message names every
problem.

**A setting of the hub is refused in the dry-run.** The texts are
`SELFHOST_HUB_REGION=<value> is not a Fly region code (3 lower-case letters)`,
`SELFHOST_HUB_VM_SIZE=<value> is not a machine size name (lower-case letters, digits and -)`,
`SELFHOST_HUB_VM_MEMORY_MB=<value> is not a positive whole number`, the same
for `SELFHOST_HUB_VOLUME_GB`, and
`SELFHOST_HUB_SSH_PUBKEY is not an OpenSSH public key line`. Fix: correct the
value to the form the text names. The installer never prints the key.
2 more texts refuse a hub name:
`HARNESS_HUB_BOX=<value> is also the name of the build-pool app of project <project>; pick another name`
and `HARNESS_HUB_BOX=<value> must not start with -`. Fix: pick another name.

**A Fly row prints `failed`.** The line that follows on stderr names the row and
the step: `selfhost-install: fly app <name>: <step> failed (rc <n>)` or
`selfhost-install: fly volume <name>: <step> failed (rc <n>)`, then
Fly's own text under it with your token masked. Each fix below ends with the
same command again. It continues from the failed row.

- Step `lookup` (app or volume): the list call failed, or its answer was not
  a JSON list. Apply makes no create after a failed lookup. Cause: the text
  under the line names it, for example a token that Fly refuses or a network
  failure, or says that `flyctl` printed no error text (a call that ran into
  its time limit, or an answer that was not a JSON list). Fix: read that text
  and correct the cause. If the text says `Fly answered: rate limited`, wait
  and run the command again.
- Step `create` of the app: Fly refused the create. A Fly app name is global.
  A name that another account holds fails here with Fly's message. So does a
  name that an app of another org of yours holds, because the lookup only
  looks at `FLY_ORG`. Nothing is written to the ledger. Fix: correct
  `FLY_ORG`, or pick another value of `HARNESS_HUB_BOX`. Also read Fly's
  text, because it names the cause.
- Step `create` of the volume: Fly refused the volume create. The app is
  already in the ledger. This call goes to `flyctl` directly, so the `rc` is
  the one of `flyctl`, or 124 when the 120 s limit ends the call, and the text
  is Fly's own, or says that `flyctl` printed no error text. Fix: read the
  text, correct the cause, and run the command again. The app row prints
  `recorded`. With rc 124 it is not known whether Fly created the volume.
  List the volumes of the app first with `fly volumes list -a <app>`. If the
  list does not show `hub_data` after a few minutes, look at the app in the
  Fly dashboard before you run apply again.
- Step `id lookup`: Fly created the volume, and the list call after it did
  not give the volume id. Either the list call failed, or it worked and the
  volume is not in it (the row then fails with rc 1). Apply writes no ledger
  line for the volume. Do not run apply again at once: a rerun whose lookup
  still does not see the volume creates a second volume named `hub_data`, and
  Fly bills both. Fix: list the volumes of the app first with
  `fly volumes list -a <app>`. Run the same apply command again only when the
  list shows `hub_data`. Then apply finds the volume and records it as
  `exists`. If the list does not show it after a few minutes, look at the app
  in the Fly dashboard before you run apply again. It is not known whether
  Fly's list can lag behind a create. The 4th field of the volume's ledger
  line is the volume id that apply recorded. If 2 volumes named `hub_data`
  exist after a rerun has recorded one of them, destroy by hand the one whose
  id is not in the ledger. Nothing locks a state dir, so run 1 apply at a time.
- Step `ledger write`: Fly confirmed, and the append to `ledger.tsv` failed.
  Fix: make the state dir writable and run the command again. It finds the app
  or the volume by lookup and records it as `exists`.

**`--apply refused, nothing was created:` and a line about the pins file.**
Apply makes no call and exits 4. `<file>` is `hub-image.pins` in the folder
of your settings file. A line names a line number and a pin name, never a
value of the file. The lines are:

- `<file> is absent (the hub image rows need it; copy env-templates/selfhost-hub-image.pins.example)`.
  Fix: make the file as section 2 says.
- `<file> cannot be read`. The path is a folder, or you cannot read the file.
- `<file> line <n>: no name=x.y.z form`. The line has no `=`, or its name has
  a character that is not `a-z`, `0-9` or `_`.
- `<file> line <n>: <name> is not a pin name`. The template does not have
  that name.
- `<file> line <n>: <name> is set twice`. Delete 1 of the 2 lines.
- `<file> line <n>: the value of <name> is not x.y.z (3 numbers with dots, no leading v)`.
  A copy of the template that you did not fill in gives this line for each
  of the 12 names.
- `<file>: <name> has no line`. Add a line for that name.
- `<path> is absent (the hub image rows are built from it)`, where `<path>`
  is `bin/lib/bake-deps.sh`, `fly/Dockerfile`, `fly/hub/Dockerfile` or
  `fly/hub/entrypoint.sh`. Fix: restore the file with `git checkout -- <path>`.
- `bin/lib/bake-deps.sh gives no pin name (the hub image rows are built from it)`.
  Fix: restore the file with git.
- `<path> has CRLF line ends (build the hub image from a checkout with LF line ends)`.
  A checkout on Windows can have CRLF line ends. Fix: run apply from a clone
  with LF line ends, for example a clone in WSL2.

Correct every line of the message, then run the same command again.

**A hub image row prints `failed`.** The line on stderr is
`selfhost-install: fly image <name>: <step> failed (rc <n>)`, then the cause
or the last 20 lines of the build output, with your token masked. A failed
image row writes no ledger line. So the same command runs the row again, and
a build of that row runs again with a new label.

- Step `ids`: no call was made. The texts are
  `the ledger has no line for fly image <HARNESS_HUB_BOX>/base` and
  `apply has no build for the image row <name>`. The base row runs before the
  hub row, so the first text means that your catalog has no base row. The
  second means that the catalog has an image row of the hub that is not
  `base` or `hub`. Fix: restore `catalog/selfhost/resources.tsv` with git.
- Step `copy`: no call was made. The texts are
  `cannot copy fly/ to the temp folder`, `cannot copy fly/hub/ to the temp folder`,
  `fly/Dockerfile: the project blocks cannot be cut`,
  `fly/Dockerfile does not hold exactly 1 "# >>> bake-flyctl" line with 1 "# <<< bake-flyctl" line after it`
  and
  `fly/Dockerfile names /root/.fly/bin outside its bake-flyctl block, and fly/hub/Dockerfile refuses a base that has a flyctl there`.
  Fix: free disk space for the temp folder, or restore `fly/Dockerfile` with git.
- Step `build`: `flyctl deploy` ended with an rc that is not 0. Read the
  build output under the line, for example for a version of the pins file
  that does not exist, and correct the cause. With rc 124 the build ran into
  its limit, and the last line is
  `The build ran into its time limit of <n> s. A rerun starts a new build.`
  With rc 124 it is not known whether Fly finishes the build and pushes the
  image. Apply does not use an image of a failed build.
- Step `push check`: the build ended with rc 0, and its output has no
  `image: registry.fly.io/<app>:<label>` line. The last line is
  `the build ended with rc 0 and its output has no "image: <ref>" line; nothing was recorded`.
  The lines above it are the end of the build output, up to 19 lines. Look
  there for the `image:` line that `flyctl` printed. Read them before you run
  any command again: a rerun costs 1 more full build, and the same `flyctl`
  prints the line in the same form. From apply's side it is not known whether
  Fly holds the image. If the output shows that Fly pushed the image under
  another ref, you can add the ledger line of the row by hand, as section 4
  says: `fly`, `image`, `<name>`, that ref as the id, and a created_at time.
  Apply then prints the row as `recorded` and does not build it again. For the
  base row, the hub row then builds FROM that ref.
- Step `ledger write`: the build pushed the image, and the append to
  `ledger.tsv` failed. The text is
  `flyctl built and pushed <ref>, and the ledger has no line for it; the next run builds it again`.
  Fix: make the state dir writable and run the same command again. It builds
  the image again, with a new label. To skip that build, add the ledger line
  of the row by hand with `<ref>` as the id, as for step `push check`.

**`bad interpreter`, or `$'\r': command not found`.** The checkout has CRLF
line ends, and the installer stops before its preflight with no call. Fix:
use a checkout with LF line ends, for example a clone in WSL2.
