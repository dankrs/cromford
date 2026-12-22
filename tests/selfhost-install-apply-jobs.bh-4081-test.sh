#!/bin/bash
# tests/selfhost-install-apply-jobs.bh-4081-test.sh — BH-4081 slice C1b2:
# `bin/selfhost-install.sh --apply --state <dir>` deploys the harness-jobs
# worker from a small tree in the temp folder (worker/jobs, agent-core,
# catalog). The installer builds the 4 generated inputs with the operator's own
# generators, runs `npm ci`, sends the jobs schema in chunks and deploys.
#
# Every case drives the real script in a scratch copy of the tree ($TREE) that
# holds the installer, the 4 generators with their libs, catalog/, agent-core/
# and the 3 worker folders. The tree has no .git. `npx` is the shared wrangler
# stub (tests/lib/selfhost-wrangler-stub.sh) over a fake account in the scratch
# dir, and `npm` is a stub that logs its call and makes node_modules/. The
# generators are the real ones: they are local and make no network call. No
# case reaches a network: wrangler, fly, flyctl, gh, curl, wget and git are
# stubs that must never be called. The tree's catalog has no fly-hub-app,
# fly-hub-volume, fly-hub-image-base and fly-hub-image rows: the Fly hub suites
# own them.
#
#   J1  clean account: 3 workers deployed, harness-jobs first; 7 ledger lines, 15 + NCH calls
#   J2  the jobs config holds the operator's ids; the whole schema went to D1 before the deploy
#   J3  the temp tree at deploy time held the generated inputs, agent-core and node_modules
#   J4  the operator's tree is byte-identical after the run and the temp folder is gone
#   J5  npm ran once, in the temp worker folder, with no token, none of $OTHER_CREDS and no stdin;
#       no generator saw the token or one of $OTHER_CREDS
#   J6  rerun: 0 calls, no token, and no npm, jq, npx, timeout or find on PATH
#   J5g each generator ran once, in order, with its exact args, no token, none of $OTHER_CREDS and no stdin
#   J7  a step fails: rc 5, no jobs deploy, no ledger line for it; the same command resumes
#       (a: a generator fails, e: an empty output, f: no output over a stale copy,
#        b: npm fails, c: the 3rd schema chunk fails, d: the deploy fails)
#   J8  preflight: no npm, no jq, a generator absent, no GNU find: rc 4, 0 calls, no ledger
#       (e: when only other rows have work, no npm is not a refusal)
#   J9  stale generated files and node_modules in the tree do not reach the deploy
#   J10 spaces in the tree, state and temp paths; an exported account id of another project
#   J11 the jobs database is not in the ledger: the row stops at ids, before a generator or npm
#   DOC the operator guide names the jobs row, its needs, the secrets and the hub's limit
#
# J7 to J11 use SMALL, a copy of the tree with 3 lanes, so the real generators
# are fast, or FAKE, a copy of SMALL whose 4 generators are a recorder.
#
# NCH is the number of schema chunks of the composed jobs schema. The suite
# computes it with the real generator and bin/lib/d1-schema.sh, and never pins it.
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-install-apply-jobs.bh-4081-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
. "$(dirname "$0")/lib/selfhost-wrangler-stub.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
. "$REPO/bin/lib/d1-schema.sh" || exit 1
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID
TOKEN=fixture-do-not-ship-cf-token
# 11 variables besides CLOUDFLARE_API_TOKEN that can carry a Cloudflare
# credential, found in the wrangler 4.176.0 source on 2026-12-21
# (CLOUDFLARE_API_HEADERS holds extra request headers). Every case runs with
# each one exported, as in the shell of an operator who uses another credential
# for another project. The stubs of npm, jq and the FAKE generators log the
# names they see.
export OTHER_CREDS="CF_API_TOKEN CLOUDFLARE_API_KEY CF_API_KEY CLOUDFLARE_EMAIL CF_EMAIL CLOUDFLARE_ACCESS_CLIENT_ID CLOUDFLARE_ACCESS_CLIENT_SECRET WRANGLER_CF_AUTHORIZATION_TOKEN CF_PAGES_UPLOAD_JWT WRANGLER_BASIN_SQL_AUTH_TOKEN CLOUDFLARE_API_HEADERS"
for v in $OTHER_CREDS; do export "$v=fixture-do-not-ship-$v"; done
[ "$(bash -c 'for v in $OTHER_CREDS; do [ -n "${!v:-}" ] && printf x; done')" = xxxxxxxxxxx ] && ok || bad "setup: a child does not see the 11 fixture credentials"
# Made here and not written out: tests/no-client-identifiers-test.sh refuses a
# 32-hex literal that is not all zeros.
ACCT=$(printf 'a1%.0s' $(seq 1 16))   # the account id of the settings

# ── the scratch tree: the installer, the 4 generators, their inputs, 3 workers ─
TREE="$T/tree"
for s in bin/selfhost-install.sh bin/lanes-build.sh bin/llm-sites-build.sh bin/context-budgets-build.sh bin/schema-build.sh; do
  scratch_install_closure "$s" "$TREE" >/dev/null || exit 1
done
mkdir -p "$TREE/env-templates" "$TREE/worker"
cp -R "$REPO/catalog" "$TREE/catalog"
grep -vE $'^(fly-hub-app|fly-hub-volume|fly-hub-image-base|fly-hub-image)\t' "$REPO/catalog/selfhost/resources.tsv" > "$TREE/catalog/selfhost/resources.tsv"
# tests/lib/scratch.sh composes catalog/context-budgets.json in the repo,
# tests/lib/jobs-schema.sh composes worker/jobs/schema.sql there, npm makes
# worker/jobs/node_modules, and a work tree can hold the other renders. The
# scratch tree starts with none of them.
rm -f "$TREE/catalog/lanes.json" "$TREE/catalog/llm-sites.json" "$TREE/catalog/context-budgets.json"
cp -R "$REPO/agent-core" "$TREE/agent-core"
cp -R "$REPO/worker/jobs" "$TREE/worker/jobs"
rm -f "$TREE/worker/jobs/schema.sql"
scratch_rm "$TREE/worker/jobs/node_modules" || exit 1
cp -R "$REPO/worker/watchdog" "$TREE/worker/watchdog"
cp -R "$REPO/locks-worker" "$TREE/locks-worker"
cp "$REPO/env-templates/selfhost.conf.example" "$TREE/env-templates/"

# ── the stubs ────────────────────────────────────────────────────────────────
mkdir -p "$T/stubs" "$T/npm" "$T/tmp"
export npm_config_cache="$T/npm" TMPDIR="$T/tmp"   # wrangler-run.sh and the temp tree stay inside the scratch dir
for t in wrangler fly flyctl gh curl wget git; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/forbidden.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/forbidden.log"
selfhost_wrangler_stub "$T/stubs"
# npm: logs <args>|token=set/unset|cwd=<dir>|stdin=<target>|creds=<names>
# to $NPM_LOG (<names>: the $OTHER_CREDS it sees, or none), then fails when
# $STUB_CLOUD/npmcifail exists, else makes node_modules/.stub-npm.
cat > "$T/stubs/npm" <<'STUB'
#!/bin/bash
tok=unset; [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && tok=set
cr=""; for v in $OTHER_CREDS; do [ -z "${!v:-}" ] || cr+="$v,"; done
printf '%s|token=%s|cwd=%s|stdin=%s|creds=%s\n' "$*" "$tok" "$PWD" "$(readlink "/proc/$$/fd/0")" "${cr:-none}" >> "$NPM_LOG"
if [ -f "$STUB_CLOUD/npmcifail" ]; then echo "npm error code ECONNRESET"; exit 1; fi
mkdir -p node_modules && : > node_modules/.stub-npm
STUB
# jq: the real jq. 3 generators call it, so a call that has the token in its
# environment is logged, and so is a call that has one of $OTHER_CREDS.
printf '#!/bin/bash\n[ -z "${CLOUDFLARE_API_TOKEN:-}" ] || echo "jq $*" >> "%s/jq-token.log"\nfor v in $OTHER_CREDS; do [ -z "${!v:-}" ] || echo "$v jq $*" >> "%s/jq-creds.log"; done\nexec %q "$@"\n' "$T" "$T" "$(command -v jq)" > "$T/stubs/jq"
chmod +x "$T/stubs/npm" "$T/stubs/jq"
export PATH="$T/stubs:$PATH"

# ── the reference schema, made with the real generator from the scratch tree ─
bash "$TREE/bin/schema-build.sh" --root "$TREE" --worker jobs --to "$T/ref.sql" >/dev/null 2>&1
NCH=$(d1_schema_statements "$T/ref.sql" | d1_chunk_bounds | grep -c .)
[ "$NCH" -gt 0 ] && ok || bad "setup: the reference jobs schema reads as $NCH chunks"

# use_tree <dir> — the tree the helpers act on.
use_tree() { TREE="$1"; SH="$1/bin/selfhost-install.sh"; }
use_tree "$TREE"
# conf <file> — the template with its blanks filled by made-up values.
conf() {
  sed -e "s|^SELFHOST_CF_ACCOUNT_ID=\$|SELFHOST_CF_ACCOUNT_ID=$ACCT|" \
      -e 's|^HARNESS_WORKERS_SUBDOMAIN=$|HARNESS_WORKERS_SUBDOMAIN=acme|' \
      -e 's|^CONSOLE_PAGES_PROJECT=$|CONSOLE_PAGES_PROJECT=acme-console|' \
      -e 's|^BACKUP_S3_BUCKET=$|BACKUP_S3_BUCKET=acme-backup|' \
      -e 's|^HARNESS_REPO=$|HARNESS_REPO=acme-org/acme-harness|' \
      -e 's|^HARNESS_OPERATOR_LOGIN=$|HARNESS_OPERATOR_LOGIN=acme-op|' \
      -e 's|^HARNESS_GIT_NAME=$|HARNESS_GIT_NAME=acme-op|' \
      -e 's|^HARNESS_GIT_EMAIL=$|HARNESS_GIT_EMAIL=op@acme.example|' \
      -e 's|^SELFHOST_GH_AUTH=$|SELFHOST_GH_AUTH=app|' \
      -e 's|^HARNESS_BOX_PREFIX=$|HARNESS_BOX_PREFIX=acme-|' \
      -e 's|^HARNESS_HUB_BOX=$|HARNESS_HUB_BOX=acme-hub|' \
      -e 's|^SELFHOST_HUB=$|SELFHOST_HUB=fly|' \
      -e 's|^FLY_ORG=$|FLY_ORG=acme-fly|' \
      -e 's|^SELFHOST_POOL=$|SELFHOST_POOL=fly|' \
      -e 's|^SELFHOST_PROJECTS=$|SELFHOST_PROJECTS=web=acme-org/web api=acme-org/api|' \
      -e 's|^SELFHOST_MODEL_AUTH=$|SELFHOST_MODEL_AUTH=oauth|' \
      "$TREE/env-templates/selfhost.conf.example" > "$1"
}
# fresh <case> — an empty fake account, empty call logs, the probe list and a
# state dir path.
fresh() {
  CASE="$1"; ST="$T/$1/state"
  export STUB_CLOUD="$T/$1/cloud" STUB_LOG="$T/$1/calls.log" NPM_LOG="$T/$1/npm.log"
  export GEN_LOG="$T/$1/gen.log" GEN_MODE="$T/$1/gen.mode"
  mkdir -p "$STUB_CLOUD/d1" "$STUB_CLOUD/kv" "$STUB_CLOUD/r2"
  : > "$STUB_LOG"; : > "$NPM_LOG"; : > "$GEN_LOG"; : > "$GEN_MODE"
  printf '%s\n' ../../catalog/lanes.json ../../catalog/llm-sites.json ../../catalog/context-budgets.json \
    ../../catalog/prompt-markers.json ../../agent-core/src/index.js schema.sql node_modules/.stub-npm \
    node_modules/stale-marker > "$STUB_CLOUD/probe"
}
# apply — the real script with the fixture token; OUT, ERR, RC, and
# $T/$CASE.out and $T/$CASE.err.
apply() {
  OUT=$(CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" "$@" 2>"$T/$CASE.err"); RC=$?
  ERR=$(cat "$T/$CASE.err"); printf '%s\n' "$OUT" > "$T/$CASE.out"
}
has() { grep -qxF -- "$1" <<< "$OUT"; }
ledger_n() { if [ -f "$ST/ledger.tsv" ]; then grep -c . "$ST/ledger.tsv"; else echo 0; fi; }
calls_n() { grep -c . "$STUB_LOG"; }
tree_sum() { (cd "$TREE" && find . -type f -exec cksum {} + | sort); }
no_temp() { ! ls -d "$T/tmp"/selfhost-install.* >/dev/null 2>&1; }
conf "$T/full.conf"

# ── J1: a clean account ──────────────────────────────────────────────────────
before=$(tree_sum)
fresh j1; apply
[ "$RC" = 0 ] && ok || bad "J1 rc=$RC, want 0 ($ERR)"
[ -z "$ERR" ] && ok || bad "J1 stderr not empty: $ERR"
has "RESOURCE cloudflare worker harness-jobs deployed from=fixed" && ok || bad "J1 no deployed row for harness-jobs: $(grep 'worker harness-jobs' <<< "$OUT")"
workers=$(grep '^RESOURCE cloudflare worker ' <<< "$OUT" | awk '{print $4 "=" $5}' | tr '\n' ' ')
[ "$workers" = "harness-jobs=deployed harness-locks=deployed harness-watchdog=deployed " ] && ok || bad "J1 the worker rows: $workers"
[ "$(ledger_n)" = 7 ] && ok || bad "J1 ledger has $(ledger_n) lines, want 7"
[ "$(calls_n)" = $((15 + NCH)) ] && ok || bad "J1 the stub got $(calls_n) calls, want $((15 + NCH))"
nres=$(grep -c '^RESOURCE ' <<< "$OUT")
grep -qxE "SUMMARY resources=$nres created=4 deployed=3 exists=0 recorded=0 skipped=[0-9]+ pending=[0-9]+ failed=0 live_calls=$((16 + NCH)) writes=7" <<< "$OUT" && ok || bad "J1 summary: $(grep '^SUMMARY' <<< "$OUT")"
grep -qE $'^cloudflare\tworker\tharness-jobs\tharness-jobs\t[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ST/ledger.tsv" 2>/dev/null && ok || bad "J1 no ledger line for worker harness-jobs with its name as the id"
grep -q 'pending(C1b2)' <<< "$OUT" && bad "J1 a row still prints pending(C1b2): $(grep 'pending(C1b2)' <<< "$OUT")" || ok

# ── J2: what the fake account got ────────────────────────────────────────────
JC="$STUB_CLOUD/worker/harness-jobs.jsonc"
grep -q '"database_id": "d1-fixture-1"' "$JC" 2>/dev/null && ok || bad "J2 the jobs config does not hold the ledger's database id"
grep -q "\"account_id\": \"$ACCT\"" "$JC" 2>/dev/null && ok || bad "J2 the jobs config does not hold the operator's account id"
seen=$(grep -vE '^[[:space:]]*//' "$JC" 2>/dev/null)
grep -qE '"(account_id|database_id)": "0{8}' <<< "$seen" && bad "J2 the deployed jobs config holds a placeholder id" || ok
# Counted over the statements, not the file: a comment line of the schema
# names CREATE TABLE IF NOT EXISTS too.
want=$(d1_schema_statements "$T/ref.sql" | tr '\0' '\n' | grep -c 'CREATE TABLE IF NOT EXISTS')
got=$(grep -c 'CREATE TABLE IF NOT EXISTS' "$STUB_CLOUD/sql/harness-jobs.sql" 2>/dev/null)
[ "$got" = "$want" ] && ok || bad "J2 d1 execute harness-jobs got $got CREATE TABLE statements, want $want"
[ "$(grep -c '^d1 execute harness-jobs ' "$STUB_LOG")" = "$NCH" ] && ok || bad "J2 $(grep -c '^d1 execute harness-jobs ' "$STUB_LOG") schema calls for harness-jobs, want $NCH"
last_x=$(grep -n '^d1 execute harness-jobs ' "$STUB_LOG" | tail -1 | cut -d: -f1)
dep=$(grep -n '^deploy .*|cwd=[^|]*/harness-jobs/worker/jobs|' "$STUB_LOG" | cut -d: -f1)
[ -n "$last_x" ] && [ -n "$dep" ] && [ "$last_x" -lt "$dep" ] && ok || bad "J2 the last jobs schema call (line ${last_x:-none}) is not before the jobs deploy (line ${dep:-none})"

# ── J3: the temp tree at deploy time ─────────────────────────────────────────
P="$STUB_CLOUD/worker/harness-jobs.probe"
absent=$(awk -F'\t' '$1 != "node_modules/stale-marker" && $2 == "absent" { print $1 }' "$P" 2>/dev/null)
[ "$(grep -c . "$P" 2>/dev/null)" = 8 ] && [ -z "$absent" ] && ok || bad "J3 the deployed tree lacked: ${absent:-the probe file}"
[ "$(awk -F'\t' '$1 == "schema.sql" { print $2 }' "$P" 2>/dev/null)" = "$(cksum < "$T/ref.sql" | cut -d' ' -f1)" ] && ok || bad "J3 the deployed schema.sql is not the composed schema: $(grep '^schema.sql' "$P" 2>/dev/null)"
grep -qxF $'node_modules/stale-marker\tabsent' "$P" 2>/dev/null && ok || bad "J3 node_modules/stale-marker: $(grep '^node_modules/stale-marker' "$P" 2>/dev/null)"

# ── J4: the operator's tree ──────────────────────────────────────────────────
[ "$before" = "$(tree_sum)" ] && ok || bad "J4 the apply changed the tree: $(diff <(echo "$before") <(tree_sum) | head -5)"
left=""
for p in catalog/lanes.json catalog/llm-sites.json catalog/context-budgets.json worker/jobs/schema.sql worker/jobs/node_modules; do
  [ -e "$TREE/$p" ] && left+="$p "
done
[ -z "$left" ] && ok || bad "J4 the apply left in the tree: $left"
no_temp && ok || bad "J4 the temp folder is still there"

# ── J5: npm and the token ────────────────────────────────────────────────────
[ "$(grep -c . "$NPM_LOG")" = 1 ] && ok || bad "J5 npm ran $(grep -c . "$NPM_LOG") times, want 1"
grep -qE '^ci --omit=dev --no-audit --no-fund\|token=unset\|cwd=.*/selfhost-install\.[^/]*/harness-jobs/worker/jobs\|stdin=/dev/null\|creds=none$' "$NPM_LOG" && ok || bad "J5 the npm call: $(cat "$NPM_LOG")"
[ ! -s "$T/jq-creds.log" ] && ok || bad "J5 a generator ran jq with one of \$OTHER_CREDS in its environment: $(head -1 "$T/jq-creds.log")"
[ "$(calls_n)" -gt 0 ] && [ "$(grep -c "|acct=$ACCT|token=set|cwd=[^|]*|stdin=/dev/null\$" "$STUB_LOG")" = "$(calls_n)" ] && ok || bad "J5 not every wrangler call had the account id, the token and no stdin"
grep -qF "$TOKEN" "$STUB_LOG" "$NPM_LOG" "$T/j1.out" "$T/j1.err" "$ST/ledger.tsv" && bad "J5 the token value was written somewhere" || ok
[ ! -s "$T/jq-token.log" ] && ok || bad "J5 a generator ran jq with the token in its environment: $(head -1 "$T/jq-token.log")"

# ── J6: the rerun needs no token and no tool of the jobs row ─────────────────
mkdir -p "$T/minbin"
for t in bash dirname sed awk date cat mkdir tr tail grep head; do ln -s "$(command -v "$t")" "$T/minbin/$t"; done
cp "$ST/ledger.tsv" "$T/j1.ledger" 2>/dev/null; : > "$STUB_LOG"
OUT=$(PATH="$T/minbin" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/j6.err"); RC=$?
[ "$RC" = 0 ] && ok || bad "J6 rerun rc=$RC ($(cat "$T/j6.err"))"
[ "$(calls_n)" = 0 ] && ok || bad "J6 the rerun made $(calls_n) calls"
[ "$(grep -c . "$NPM_LOG")" = 1 ] && ok || bad "J6 the rerun ran npm"
cmp -s "$ST/ledger.tsv" "$T/j1.ledger" && ok || bad "J6 the rerun changed the ledger"
[ "$(grep -c '^RESOURCE cloudflare worker .* recorded ' <<< "$OUT")" = 3 ] && ok || bad "J6 want 3 recorded worker rows: $(grep '^RESOURCE cloudflare worker ' <<< "$OUT")"

# ── SMALL and FAKE: the trees of the cases below ─────────────────────────────
# SMALL keeps _registry.json and the first 3 lanes of catalog/lanes.d, and no
# *.knobs.d folder, so the real generators are fast.
SMALL="$T/small"; cp -R "$T/tree" "$SMALL"
mkdir "$T/lanes.keep"
cp "$SMALL/catalog/lanes.d/_registry.json" "$T/lanes.keep/"
for f in $(cd "$SMALL/catalog/lanes.d" && ls | grep -v '^_' | grep '\.json$' | LC_ALL=C sort | head -3); do
  cp "$SMALL/catalog/lanes.d/$f" "$T/lanes.keep/"
done
scratch_rm "$SMALL/catalog/lanes.d" || exit 1
mv "$T/lanes.keep" "$SMALL/catalog/lanes.d"
[ "$(ls "$SMALL/catalog/lanes.d" | grep -c .)" = 4 ] && ok || bad "setup: SMALL has $(ls "$SMALL/catalog/lanes.d" | grep -c .) files in lanes.d, want 4"
# FAKE: the 4 generators are 1 recorder. It logs how it was called to $GEN_LOG
# and writes a small output; $GEN_MODE makes one generator fail, write an
# empty file or write nothing.
FAKE="$T/fake"; cp -R "$SMALL" "$FAKE"
cat > "$T/recorder.sh" <<'REC'
#!/bin/bash
# A fixture generator: it logs how it was called and writes a small output.
me=${0##*/}; to=""; prev=""
for a in "$@"; do [ "$prev" = --to ] && to="$a"; prev="$a"; done
tok=unset; [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && tok=set
cr=""; for v in $OTHER_CREDS; do [ -z "${!v:-}" ] || cr+="$v,"; done
printf '%s %s|token=%s|stdin=%s|creds=%s\n' "$me" "$*" "$tok" "$(readlink "/proc/$$/fd/0")" "${cr:-none}" >> "$GEN_LOG"
case "$(cat "$GEN_MODE" 2>/dev/null)" in
  "fail $me")  echo "$me: fixture failure"; exit 1 ;;
  "empty $me") : > "$to"; exit 0 ;;
  "none $me")  exit 0 ;;
esac
if [ "$me" = schema-build.sh ]; then echo 'CREATE TABLE IF NOT EXISTS t (a TEXT);' > "$to"; else echo '{}' > "$to"; fi
REC
for g in lanes-build.sh llm-sites-build.sh context-budgets-build.sh schema-build.sh; do
  cp "$T/recorder.sh" "$FAKE/bin/$g"
done
jobs_x() { grep -c '^d1 execute harness-jobs ' "$STUB_LOG"; }
deploys() { grep -c '^deploy ' "$STUB_LOG"; }
jobs_ledger() { if [ -f "$ST/ledger.tsv" ]; then grep -c $'^cloudflare\tworker\tharness-jobs\t' "$ST/ledger.tsv"; else echo 0; fi; }

# ── J5g: how each generator was called ───────────────────────────────────────
use_tree "$FAKE"; fresh j5g; apply
[ "$RC" = 0 ] && ok || bad "J5g rc=$RC, want 0 ($ERR)"
gt=$(sed -n 's/^lanes-build\.sh --root [^|]* --to \(.*\)\/catalog\/lanes\.json|.*/\1/p' "$GEN_LOG")
case "$gt" in "$T/tmp/selfhost-install."*/harness-jobs) ok ;; *) bad "J5g the lanes output is not in a temp harness-jobs tree: ${gt:-none}" ;; esac
want="lanes-build.sh --root $FAKE --to $gt/catalog/lanes.json|token=unset|stdin=/dev/null|creds=none
llm-sites-build.sh --compose --repo $FAKE --to $gt/catalog/llm-sites.json|token=unset|stdin=/dev/null|creds=none
context-budgets-build.sh --compose --repo $FAKE --to $gt/catalog/context-budgets.json|token=unset|stdin=/dev/null|creds=none
schema-build.sh --root $FAKE --worker jobs --to $gt/worker/jobs/schema.sql|token=unset|stdin=/dev/null|creds=none"
[ "$(cat "$GEN_LOG")" = "$want" ] && ok || bad "J5g the generator calls: $(cat "$GEN_LOG")"
[ "$(jobs_x)" = 1 ] && ok || bad "J5g $(jobs_x) schema calls for harness-jobs, want 1"

# ── J7a: a generator fails ───────────────────────────────────────────────────
fresh j7a; echo 'fail llm-sites-build.sh' > "$GEN_MODE"; apply
[ "$RC" = 5 ] && ok || bad "J7a rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: compose failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "J7a stderr: $ERR"
grep -qxF '  bin/llm-sites-build.sh did not build catalog/llm-sites.json' <<< "$ERR" && ok || bad "J7a no detail line: $ERR"
grep -qF 'llm-sites-build.sh: fixture failure' <<< "$ERR" && ok || bad "J7a the generator's output is not on stderr: $ERR"
[ "$(grep -c . "$GEN_LOG")" = 2 ] && ok || bad "J7a $(grep -c . "$GEN_LOG") generators ran, want 2"
[ ! -s "$NPM_LOG" ] && ok || bad "J7a npm ran after a failed compose"
[ "$(jobs_x)" = 0 ] && [ "$(deploys)" = 0 ] && ok || bad "J7a $(jobs_x) schema calls and $(deploys) deploys after a failed compose"
[ "$(ledger_n)" = 4 ] && ok || bad "J7a ledger has $(ledger_n) lines, want 4"
[ "$(grep '^RESOURCE ' <<< "$OUT" | tail -1)" = "RESOURCE cloudflare worker harness-jobs failed from=fixed" ] && ok || bad "J7a the last RESOURCE line: $(grep '^RESOURCE ' <<< "$OUT" | tail -1)"

# ── J7e: a generator exits 0 and writes an empty file ────────────────────────
fresh j7e; echo 'empty schema-build.sh' > "$GEN_MODE"; apply
[ "$RC" = 5 ] && ok || bad "J7e rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: compose failed (rc 1)' <<< "$ERR" && ok || bad "J7e stderr: $ERR"
grep -qxF '  bin/schema-build.sh did not build worker/jobs/schema.sql' <<< "$ERR" && ok || bad "J7e no detail line: $ERR"
[ ! -s "$NPM_LOG" ] && ok || bad "J7e npm ran after a failed compose"
[ "$(deploys)" = 0 ] && ok || bad "J7e $(deploys) deploys after an empty schema"

# ── J7f: a generator writes nothing over a stale copy in the tree ────────────
F7="$T/fake7f"; cp -R "$FAKE" "$F7"
printf '{"stale":true}\n' > "$F7/catalog/lanes.json"; cp "$F7/catalog/lanes.json" "$T/j7f.stale"
use_tree "$F7"; fresh j7f; echo 'none lanes-build.sh' > "$GEN_MODE"; apply
[ "$RC" = 5 ] && ok || bad "J7f rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: compose failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "J7f stderr: $ERR"
grep -qxF '  bin/lanes-build.sh did not build catalog/lanes.json' <<< "$ERR" && ok || bad "J7f no detail line: $ERR"
[ ! -s "$NPM_LOG" ] && ok || bad "J7f npm ran: the stale copy passed for a new one"
[ "$(deploys)" = 0 ] && ok || bad "J7f $(deploys) deploys with a stale catalog/lanes.json"
cmp -s "$F7/catalog/lanes.json" "$T/j7f.stale" && ok || bad "J7f the stale file in the tree changed"

# ── J7b: npm ci fails, then the same command resumes ─────────────────────────
use_tree "$SMALL"; fresh j7b; : > "$STUB_CLOUD/npmcifail"; apply
[ "$RC" = 5 ] && ok || bad "J7b rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: install failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "J7b stderr: $ERR"
grep -qxF '  npm error code ECONNRESET' <<< "$ERR" && ok || bad "J7b npm's output is not on stderr: $ERR"
[ "$(jobs_x)" = 0 ] && [ "$(deploys)" = 0 ] && ok || bad "J7b $(jobs_x) schema calls and $(deploys) deploys after a failed npm ci"
[ "$(ledger_n)" = 4 ] && ok || bad "J7b ledger has $(ledger_n) lines, want 4"
rm "$STUB_CLOUD/npmcifail"; apply
[ "$RC" = 0 ] && ok || bad "J7b resume rc=$RC ($ERR)"
[ "$(ledger_n)" = 7 ] && ok || bad "J7b resume: ledger has $(ledger_n) lines, want 7"
[ "$(grep -cE '^RESOURCE cloudflare (d1|kv|r2) .* recorded ' <<< "$OUT")" = 4 ] && ok || bad "J7b resume: want 4 recorded storage rows: $(grep -E '^RESOURCE cloudflare (d1|kv|r2) ' <<< "$OUT")"

# ── J7c: the 3rd schema chunk fails, then the same command resumes ───────────
fresh j7c; printf 'd1 execute harness-jobs\n3\n' > "$STUB_CLOUD/failnth"; apply
[ "$RC" = 5 ] && ok || bad "J7c rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: schema failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "J7c stderr: $ERR"
grep -qF '  ✘ [ERROR] stub failure token=***' "$T/j7c.err" && ok || bad "J7c the wrangler output is not on stderr with the token masked: $ERR"
grep -qF "$TOKEN" "$T/j7c.err" && bad "J7c stderr holds the token value" || ok
[ "$(jobs_x)" = 3 ] && ok || bad "J7c $(jobs_x) schema calls for harness-jobs, want 3"
[ "$(deploys)" = 0 ] && ok || bad "J7c $(deploys) deploys after a failed schema chunk"
[ "$(jobs_ledger)" = 0 ] && ok || bad "J7c the failed worker is in the ledger"
rm "$STUB_CLOUD/failnth"; : > "$STUB_LOG"; apply
[ "$RC" = 0 ] && ok || bad "J7c resume rc=$RC ($ERR)"
[ "$(jobs_x)" = "$NCH" ] && ok || bad "J7c resume made $(jobs_x) schema calls for harness-jobs, want $NCH"
[ "$(jobs_ledger)" = 1 ] && ok || bad "J7c resume: $(jobs_ledger) ledger lines for worker harness-jobs, want 1"

# ── J7d: the jobs deploy fails, then the same command resumes ────────────────
fresh j7d; printf 'deploy\nharness-jobs/worker/jobs\n' > "$STUB_CLOUD/fail"; apply
[ "$RC" = 5 ] && ok || bad "J7d rc=$RC, want 5"
grep -qF 'cloudflare worker harness-jobs: deploy failed (rc 1)' <<< "$ERR" && ok || bad "J7d stderr: $ERR"
[ "$(jobs_ledger)" = 0 ] && ok || bad "J7d the failed worker is in the ledger"
[ -z "$(ls -A "$STUB_CLOUD/worker" 2>/dev/null)" ] && ok || bad "J7d the fake account holds a deploy: $(ls "$STUB_CLOUD/worker")"
rm "$STUB_CLOUD/fail"; apply
[ "$RC" = 0 ] && ok || bad "J7d resume rc=$RC ($ERR)"
[ "$(jobs_ledger)" = 1 ] && ok || bad "J7d resume: $(jobs_ledger) ledger lines for worker harness-jobs, want 1"
[ "$(ledger_n)" = 7 ] && ok || bad "J7d resume: ledger has $(ledger_n) lines, want 7"

# ── J8: the preflight of the jobs row ────────────────────────────────────────
# refused <case> <line> — rc 4 before any output or call, and <line> is the
# only refusal.
refused() {
  [ "$RC" = 4 ] && ok || bad "$1 rc=$RC, want 4 ($ERR)"
  [ -z "$OUT" ] && ok || bad "$1 a refused apply printed: $OUT"
  [ "$(sed -n 1p <<< "$ERR")" = 'selfhost-install: --apply refused, nothing was created:' ] && ok || bad "$1 line 1: $(sed -n 1p <<< "$ERR")"
  grep -qxF -- "$2" <<< "$ERR" && [ "$(grep -c . <<< "$ERR")" = 2 ] && ok || bad "$1 want the 1 refusal '$2': $ERR"
  [ "$(calls_n)" = 0 ] && [ ! -s "$NPM_LOG" ] && ok || bad "$1 a refused apply made calls"
  [ ! -e "$ST/ledger.tsv" ] && ok || bad "$1 a refused apply wrote a ledger"
}
# pathrun <case> <PATH> — the real script with the token and that PATH.
pathrun() {
  OUT=$(PATH="$2" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/$1.err"); RC=$?
  ERR=$(cat "$T/$1.err")
}
mkdir -p "$T/j8a.bin" "$T/j8b.bin"
for t in bash dirname sed awk date cat mkdir tr tail grep head find timeout; do
  ln -s "$(command -v "$t")" "$T/j8a.bin/$t"; ln -s "$(command -v "$t")" "$T/j8b.bin/$t"
done
ln -s "$T/stubs/npx" "$T/j8a.bin/npx"; ln -s "$T/stubs/jq" "$T/j8a.bin/jq"
ln -s "$T/stubs/npx" "$T/j8b.bin/npx"; ln -s "$T/stubs/npm" "$T/j8b.bin/npm"
use_tree "$SMALL"; fresh j8a; pathrun j8a "$T/j8a.bin"
refused J8a '  npm is not on PATH (the harness-jobs worker needs npm ci)'
fresh j8b; pathrun j8b "$T/j8b.bin"
refused J8b '  jq is not on PATH (the generators of the harness-jobs worker call it)'
F8="$T/fake8c"; cp -R "$FAKE" "$F8"; rm "$F8/bin/llm-sites-build.sh"
use_tree "$F8"; fresh j8c; apply
refused J8c '  bin/llm-sites-build.sh is absent (the harness-jobs worker is built with it)'
[ ! -s "$GEN_LOG" ] && ok || bad "J8c a generator ran: $(cat "$GEN_LOG")"
mkdir -p "$T/badfind"
printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = -printf ] && exit 1; done\nexec %q "$@"\n' "$(command -v find)" > "$T/badfind/find"
chmod +x "$T/badfind/find"
use_tree "$SMALL"; fresh j8d; pathrun j8d "$T/badfind:$PATH"
refused J8d '  find does not know -printf (the harness-jobs worker needs GNU find: run apply on Linux or WSL2)'
# J8e: other rows have work and the jobs row has none: no npm is not refused.
# The missing token makes the run stop in the preflight, so it lists every refusal.
grep -v $'^cf-worker-jobs\t' "$SMALL/catalog/selfhost/resources.tsv" > "$T/j8e.catalog.tsv"
fresh j8e
OUT=$(PATH="$T/j8a.bin" SELFHOST_CATALOG="$T/j8e.catalog.tsv" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/j8e.err"); RC=$?; ERR=$(cat "$T/j8e.err")
refused J8e '  CLOUDFLARE_API_TOKEN is not set in the environment'

# ── J9: stale generated files and node_modules in the tree ───────────────────
S9="$T/stale"; cp -R "$SMALL" "$S9"
printf '{"stale":true}\n' > "$S9/catalog/lanes.json"
printf -- '-- stale\n' > "$S9/worker/jobs/schema.sql"
mkdir -p "$S9/worker/jobs/node_modules"; : > "$S9/worker/jobs/node_modules/stale-marker"
stale_sum() { (cd "$S9" && cksum catalog/lanes.json worker/jobs/schema.sql worker/jobs/node_modules/stale-marker); }
before=$(stale_sum)
use_tree "$S9"; fresh j9; apply
[ "$RC" = 0 ] && ok || bad "J9 rc=$RC, want 0 ($ERR)"
P="$STUB_CLOUD/worker/harness-jobs.probe"
pv() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$P" 2>/dev/null; }
v=$(pv ../../catalog/lanes.json)
[ -n "$v" ] && [ "$v" != absent ] && [ "$v" != "$(cksum < "$S9/catalog/lanes.json" | cut -d' ' -f1)" ] && ok || bad "J9 the deployed catalog/lanes.json is the stale one or none: ${v:-no probe}"
v=$(pv schema.sql)
[ -n "$v" ] && [ "$v" != absent ] && [ "$v" != "$(cksum < "$S9/worker/jobs/schema.sql" | cut -d' ' -f1)" ] && ok || bad "J9 the deployed schema.sql is the stale one or none: ${v:-no probe}"
[ "$(pv node_modules/stale-marker)" = absent ] && ok || bad "J9 the stale node_modules reached the deploy: $(pv node_modules/stale-marker)"
v=$(pv node_modules/.stub-npm)
[ -n "$v" ] && [ "$v" != absent ] && ok || bad "J9 the deployed tree lacks the node_modules npm made: ${v:-no probe}"
[ "$before" = "$(stale_sum)" ] && ok || bad "J9 the apply changed a stale file of the tree"

# ── J10: spaces in every path, and another project's account id ──────────────
OTHER_ACCT=$(printf 'f%.0s' $(seq 1 32))   # an account id of another project
cp -R "$SMALL" "$T/my tree"; mkdir -p "$T/my tmp"
use_tree "$T/my tree"; fresh j10; ST="$T/my state/s"
OUT=$(TMPDIR="$T/my tmp" CLOUDFLARE_ACCOUNT_ID="$OTHER_ACCT" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/j10.err"); RC=$?; ERR=$(cat "$T/j10.err")
[ "$RC" = 0 ] && ok || bad "J10 rc=$RC, want 0 ($ERR)"
[ "$(ledger_n)" = 7 ] && ok || bad "J10 ledger has $(ledger_n) lines, want 7"
[ "$(calls_n)" -gt 0 ] && [ "$(grep -cF "|acct=$ACCT|" "$STUB_LOG")" = "$(calls_n)" ] && ok || bad "J10 $(grep -cF "|acct=$ACCT|" "$STUB_LOG") of $(calls_n) calls carried the account id of the settings"
grep -rqF "$OTHER_ACCT" "$STUB_LOG" "$STUB_CLOUD/worker" && bad "J10 the exported account id reached wrangler" || ok
[ -s "$STUB_CLOUD/worker/harness-jobs.jsonc" ] && ok || bad "J10 the fake account holds no jobs worker"
awk -F'|' -v p="cwd=$T/my tmp/selfhost-install." '$1 ~ /^deploy / && index($4, p) == 1 && $4 ~ /\/harness-jobs\/worker\/jobs$/ { n++ } END { exit n != 1 }' "$STUB_LOG" && ok || bad "J10 the jobs deploy did not run under the temp path with a space: $(grep '^deploy ' "$STUB_LOG" | sed -n 1p)"
[ "$(grep -c . "$NPM_LOG")" = 1 ] && awk -F'|' -v p="cwd=$T/my tmp/selfhost-install." 'index($3, p) != 1 { exit 1 }' "$NPM_LOG" && ok || bad "J10 the npm call: $(cat "$NPM_LOG")"
! ls -d "$T/my tmp"/selfhost-install.* >/dev/null 2>&1 && ok || bad "J10 the temp folder is still there"

# ── J11: the jobs database is not in the ledger ──────────────────────────────
use_tree "$SMALL"; fresh j11
grep -v $'^cf-d1-jobs\t' "$SMALL/catalog/selfhost/resources.tsv" > "$T/j11.catalog.tsv"
[ "$(grep -c . "$T/j11.catalog.tsv")" = $(( $(grep -c . "$SMALL/catalog/selfhost/resources.tsv") - 1 )) ] && ok || bad "J11 setup: the catalog did not lose 1 line"
OUT=$(SELFHOST_CATALOG="$T/j11.catalog.tsv" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/j11.err"); RC=$?; ERR=$(cat "$T/j11.err")
[ "$RC" = 5 ] && ok || bad "J11 rc=$RC, want 5 ($ERR)"
grep -qF 'cloudflare worker harness-jobs: ids failed (rc 1); 3 row(s)' <<< "$ERR" && ok || bad "J11 stderr: $ERR"
grep -qxF '  needs cloudflare d1 harness-jobs, which is not in the ledger' <<< "$ERR" && ok || bad "J11 no detail line: $ERR"
[ ! -s "$NPM_LOG" ] && ok || bad "J11 npm ran"
[ "$(deploys)" = 0 ] && ok || bad "J11 $(deploys) deploys"

# ── DOC: what the operator guide says ────────────────────────────────────────
G="$REPO/docs/SELF-HOST.md"
grep -qF 'harness-jobs' "$G" && ok || bad "DOC the guide does not name the harness-jobs worker"
grep -qF '`npm`' "$G" && grep -qF '`jq`' "$G" && ok || bad "DOC the guide does not name npm and jq as needs of the jobs row"
grep -qF 'GNU `find`' "$G" && grep -qF 'WSL2' "$G" && ok || bad "DOC the guide does not say the jobs row needs GNU find, on Linux or WSL2"
grep -qF 'wrangler secret put' "$G" && grep -qF 'HARNESS_SECRET' "$G" && ok || bad "DOC the guide does not give the secret command and HARNESS_SECRET"
grep -qF 'harness-sync.sh' "$G" && ok || bad "DOC the guide does not name the hub's redeploy limit"
stale=$(grep -nE -- 'pending\(C1b2\)|2 of the 3 workers|deploys 2 workers' "$G" "$REPO/docs/quickstart.md" \
  "$REPO/docs/guide/01-quickstart.md" "$REPO/README.md" "$REPO/env-templates/selfhost.conf.example" \
  "$REPO/catalog/selfhost/resources.tsv" "$REPO/bin/selfhost-install.sh")
[ -z "$stale" ] && ok || bad "DOC stale text about what apply builds: $stale"

[ ! -s "$T/forbidden.log" ] && ok || bad "a tool other than npx and npm was called: $(cat "$T/forbidden.log")"
echo "selfhost-install-apply-jobs.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
