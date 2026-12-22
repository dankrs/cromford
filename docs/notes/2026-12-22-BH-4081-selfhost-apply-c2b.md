# Self-host install: `--apply` builds the 2 hub images (BH-4081 slice C2b)

Doc: SELF-HOST

## What changed

- With `SELFHOST_HUB=fly`, `bin/selfhost-install.sh --config <file> --apply
  --state <dir>` now builds the 2 hub image rows after the hub's Fly app and
  volume. The machine row prints `pending(C2c)`. No row prints `pending(C2b)`.
- The base image, `<HARNESS_HUB_BOX>/base`, is `fly/Dockerfile` with its
  project blocks and its `bake-flyctl` block cut, built from a temp copy of
  `fly/`. Label `base-<stamp>`, limit 3600 s, 1 build argument per pin but
  `flyctl` and `pnpm` (10 today).
- The hub image, `<HARNESS_HUB_BOX>/hub`, is `fly/hub/Dockerfile` FROM the base
  ref of the ledger, built from a temp folder that holds only
  `fly/hub/Dockerfile` and `fly/hub/entrypoint.sh`. Label `hub-<stamp>`, limit
  1800 s, 3 build arguments: the base ref and the `flyctl` and `pnpm` pins.
- Each build is 1 `flyctl deploy --build-only --push --remote-only
  --image-label <label>` on Fly's remote builder, with a temp 1-line
  `fly.toml`. The row is recorded only when the output (stdout or stderr) has
  the line `image: registry.fly.io/<app>:<label>`. The ledger id is that ref.
  The stamp is the UTC time at the start of the run.
- An image row name other than `<HARNESS_HUB_BOX>/base` and
  `<HARNESS_HUB_BOX>/hub` fails at step `ids` with
  `apply has no build for the image row <name>`, before any call.

### Decisions

- The pins file is `hub-image.pins` in the folder of the settings file, with
  no flag and no path setting. A path setting written on Windows would be
  wrong inside WSL2. The template is
  `env-templates/selfhost-hub-image.pins.example`. The 12 names are the names
  of `bin/lib/bake-deps.sh` plus `claude_code`, `codex` and `pnpm`. The path
  is computed with no `dirname`, so no further tool of the operator's `PATH`
  runs before the preflight moves the Fly token. The only tool that runs
  earlier is the `dirname` of the `ROOT=` line.
- A value must be strict `x.y.z`. The installer looks no version up.
- A refusal names a line number and a pin name, never a value of the file.
- The `bake-flyctl` block is cut in the temp copy, never in the tree, because
  `fly/hub/Dockerfile` installs its own `flyctl` and refuses a base that has
  one in `/root/.fly/bin`. A `fly/Dockerfile` with no single closed block, or
  with `/root/.fly/bin` outside it, fails at step `copy`.
- Before each build, 1 progress line on stderr names the row and the limit,
  because apply prints nothing until the build ends.
- The preflight refuses `fly/Dockerfile`, `fly/hub/Dockerfile` and
  `fly/hub/entrypoint.sh` with CRLF line ends. A checkout on Windows can have
  them, and the builds copy these files as they are.
- A failed build, push check or ledger write records nothing. The same
  command builds the row again with a new label.
- A failed push check prints the end of the build output above its cause,
  and the failure line says to read it before any rerun. A failed ledger
  write names the ref that was pushed.
- The build runs under `timeout --foreground`, so a Ctrl-C of the terminal
  reaches `flyctl`. The other Fly calls keep `timeout` with no flag.

### Docs

- `docs/SELF-HOST.md`: sections 1, 2 (the pins file), 5 (the 2 hub images),
  10 and 11 (the pins refusals and each failed step of an image row).
- The headers of `bin/selfhost-install.sh` (and so `--help`),
  `catalog/selfhost/resources.tsv` and `env-templates/selfhost.conf.example`.

## Tests

- New: `tests/selfhost-install-apply-fly-image.bh-4081-test.sh`. `flyctl` is
  the PATH stub of `tests/lib/selfhost-fly-stub.sh`, which now also knows
  `deploy`. The suite's header lists the cases (N, B, U and D1).
- Changed: the D1 line of `tests/selfhost-install-apply-fly-hub.bh-4081-test.sh`
  now asks for `pending(C2c)` only.
- Run in WSL2 from an LF export of the tree, with `HARNESS_TEST_SANDBOX=1`.
  The last line of each run, as printed. `passed 44, failed 0` is the line
  of `tests/selfhost-guide-commands.bh-4686-test.sh`. The 2 `ci-shellcheck`
  lines and the `test-determinism-lint` line are of the 3 changed shell files.

```text
selfhost-install-apply-fly-image.bh-4081: 142 passed, 0 failed
selfhost-install-apply-fly-hub.bh-4081: 123 passed, 0 failed
selfhost-install-bash32 (BH-5732): 26 passed, 0 failed
selfhost-install-dryrun.bh-4081: 149 passed, 0 failed
selfhost-apply-hint.bh-9473: 15 passed, 0 failed
selfhost-install-apply-c1a.bh-4081: 96 passed, 0 failed
selfhost-install-apply-workers.bh-4081: 112 passed, 0 failed
selfhost-install-apply-jobs.bh-4081: 142 passed, 0 failed
selfhost-install-api-key.bh-9335: 40 pass, 0 fail
passed 44, failed 0
cromford-guide: 26 passed, 0 failed
docs-api-key-links.bh-9473: 4 passed, 0 failed
PASS: no client, person, machine, account or credential identifiers.
operating-doc.bh-5289: PASS=58 FAIL=0
ci-shellcheck: 3 files, 0 from cache, 3 linted
test-determinism-lint: 2 files scanned, 0 findings, 0 warnings (rules: /tmp/cf-lf/catalog/determinism-lint.conf)
guide-check: 9 pages, 0 failures
```

- The bash32 suite printed `B1-live skipped: no bash 3.2 here (set SELFHOST_BASH32=<path>)`
  before its last line. The guide-commands and cromford-guide suites printed
  skip lines for `bin/share/` and `origin/main`, which the export does not hold.

## Not proven

- No real build ran. No test or action of this slice called Fly.
- That the pushed image carries the tag of `--image-label` when the build runs
  with `--build-only --push`. flyctl's source reads the flag
  (`internal/command/deploy/deploy_build.go`). Its effect on the pushed tag was
  not seen.
- The form of the `image: registry.fly.io/<app>:<label>` line, and whether
  `flyctl` prints it on stdout or on stderr.
- That the second remote build can pull the base image from the app's
  registry.
- That the 12 versions of a real pins file build together. How long the 2
  builds take and what they cost.
- Whether Fly finishes and pushes a build after the client ran into its time
  limit (rc 124).
- That the script runs on a real bash 3.2. The bash32 suite is a static check.
- The cut `fly/Dockerfile` was never built with no warm store.
  `fly/hub/Dockerfile` was never built on that base image.
- What an interrupt does with a real `flyctl` and Fly's builder. A probe of
  the review ran with uutils `timeout` 0.10.0 and a fake `flyctl`: with
  `--foreground`, the fake `flyctl` got the SIGINT at once, and the installer
  exited in 1.5 s with the temp folder removed. GNU `timeout` was not run.
  With `--foreground`, a time limit stops `flyctl` itself and not a child
  process that `flyctl` started.
- Which kind of Fly token is enough for a remote build and a push.
- Whether `flyctl` makes a builder app in the org on the first
  `--remote-only` build. If it does, that is a resource that the ledger and
  section 10 of the guide do not list.

## Known limits

- No update path: a changed pins file does nothing for an image row that is in
  the ledger.
- A build that failed after Fly pushed an image leaves that image unused in
  the registry of the app. Apply does not delete it.
- Apply needs `flyctl` and a checkout with LF line ends where it runs.

## Next slices

- C2c: the hub machine row, the 2 secrets, the reach check and the `HUB` line.
