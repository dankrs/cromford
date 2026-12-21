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
# stubs that must never be called.
#
#   J1  clean account: 3 workers deployed, harness-jobs first; 7 ledger lines, 15 + NCH calls
#   J2  the jobs config holds the operator's ids; the whole schema went to D1 before the deploy
#   J3  the temp tree at deploy time held the generated inputs, agent-core and node_modules
#   J4  the operator's tree is byte-identical after the run and the temp folder is gone
#   J5  npm ran once, in the temp worker folder, with no token and no stdin; no generator saw the token
#   J6  rerun: 0 calls, no token, and no npm, jq, npx, timeout or find on PATH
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
# npm: logs <args>|token=set/unset|cwd=<dir>|stdin=<target> to $NPM_LOG, then
# fails when $STUB_CLOUD/npmcifail exists, else makes node_modules/.stub-npm.
cat > "$T/stubs/npm" <<'STUB'
#!/bin/bash
tok=unset; [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && tok=set
printf '%s|token=%s|cwd=%s|stdin=%s\n' "$*" "$tok" "$PWD" "$(readlink "/proc/$$/fd/0")" >> "$NPM_LOG"
if [ -f "$STUB_CLOUD/npmcifail" ]; then echo "npm error code ECONNRESET"; exit 1; fi
mkdir -p node_modules && : > node_modules/.stub-npm
STUB
# jq: the real jq. 3 generators call it, so a call that has the token in its
# environment is logged.
printf '#!/bin/bash\n[ -z "${CLOUDFLARE_API_TOKEN:-}" ] || echo "jq $*" >> "%s/jq-token.log"\nexec %q "$@"\n' "$T" "$(command -v jq)" > "$T/stubs/jq"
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
  mkdir -p "$STUB_CLOUD/d1" "$STUB_CLOUD/kv" "$STUB_CLOUD/r2"
  : > "$STUB_LOG"; : > "$NPM_LOG"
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
grep -qE '^ci --omit=dev --no-audit --no-fund\|token=unset\|cwd=.*/selfhost-install\.[^/]*/harness-jobs/worker/jobs\|stdin=/dev/null$' "$NPM_LOG" && ok || bad "J5 the npm call: $(cat "$NPM_LOG")"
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

[ ! -s "$T/forbidden.log" ] && ok || bad "a tool other than npx and npm was called: $(cat "$T/forbidden.log")"
echo "selfhost-install-apply-jobs.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
