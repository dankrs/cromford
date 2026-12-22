#!/bin/bash
# tests/selfhost-install-apply-workers.bh-4081-test.sh — BH-4081 slice C1b:
# `bin/selfhost-install.sh --apply --state <dir>` makes the four Cloudflare
# storage rows first and then deploys the harness-locks and harness-watchdog
# workers, each from a temp copy of its folder that holds the operator's ids.
#
# Every case drives the real script in a scratch copy of the tree ($TREE), so a
# case can change a worker file and the repo stays as it is. The tree has no
# .git. `npx` is the shared wrangler stub (tests/lib/selfhost-wrangler-stub.sh)
# over a fake account in the scratch dir. No case reaches a network: wrangler,
# fly, flyctl, gh, curl, wget, git and npm are stubs that must never be called.
# The tree's catalog has no cf-worker-jobs row, so the suite tests its own 2
# workers; tests/selfhost-install-apply-jobs.bh-4081-test.sh owns the jobs worker.
# It also has no fly-hub-app, fly-hub-volume, fly-hub-image-base and
# fly-hub-image rows: the Fly hub suites own them.
#
#   W1  clean account: storage rows first, then both workers; 6 ledger lines, 14 calls
#   W2  the config wrangler saw holds the operator's ids; the locks schema was sent
#   W3  the tree is byte-identical after the run and the temp folder is gone
#   W4  rerun: 0 calls, no token needed, ledger byte-identical
#   W5  the copy is the worker folder as it is on disk
#   W6  an exported CLOUDFLARE_ACCOUNT_ID of another project is never used
#   W7  each deploy ran in its own copy and named that copy's config, with the token and no stdin
#   W8  the tree has no .git, and git is never called
#   X1  a deploy fails: rc 5, the rows before it stay, the token is masked, the same command resumes
#   X2  the schema call fails: no deploy for that worker
#   X3  a schema.sql that is absent or reads as 0 statements stops the row before any call
#   X4  a config that keeps an id that is not the operator's is never deployed
#       (a second binding, an id on a line of its own, a key and its value on 2 lines)
#   X5  the deploy works and the ledger append fails: the next run deploys again and records it
#   X6  spaces in the tree path, the state path and the temp path
#   X7  a worker whose namespace is not in the ledger stops before any call
#   X8  a hand-written ledger line for a worker gives `recorded`
#   DOC the operator guide names the 4th permission, the subdomain and the new action
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-install-apply-workers.bh-4081-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
. "$(dirname "$0")/lib/selfhost-wrangler-stub.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID
TOKEN=fixture-do-not-ship-cf-token
# The ids are made here and not written out: tests/no-client-identifiers-test.sh
# refuses a 32-hex literal that is not all zeros, and a fixture of all zeros
# is the placeholder of the tracked configs, so it would prove nothing.
ACCT=$(printf 'a1%.0s' $(seq 1 16))        # the account id of the settings
OTHER_ACCT=$(printf 'f%.0s' $(seq 1 32))   # an account id of another project
OTHER_KV=$(printf 'fe%.0s' $(seq 1 16))    # a namespace id that is not the operator's

# ── the scratch tree: the script, its libs, the catalog and the two workers ──
TREE="$T/tree"
scratch_install_closure bin/selfhost-install.sh "$TREE" >/dev/null || exit 1
mkdir -p "$TREE/catalog" "$TREE/env-templates" "$TREE/worker"
cp -R "$REPO/catalog/selfhost" "$TREE/catalog/selfhost"
grep -vE $'^(cf-worker-jobs|fly-hub-app|fly-hub-volume|fly-hub-image-base|fly-hub-image)\t' "$REPO/catalog/selfhost/resources.tsv" > "$TREE/catalog/selfhost/resources.tsv"
cp "$REPO/env-templates/selfhost.conf.example" "$TREE/env-templates/"
cp -R "$REPO/locks-worker" "$TREE/locks-worker"
cp -R "$REPO/worker/watchdog" "$TREE/worker/watchdog"
SH="$TREE/bin/selfhost-install.sh"

# ── the stubs ────────────────────────────────────────────────────────────────
mkdir -p "$T/stubs" "$T/npm" "$T/tmp"
export npm_config_cache="$T/npm" TMPDIR="$T/tmp"   # wrangler-run.sh and the copy stay inside the scratch dir
for t in wrangler fly flyctl gh curl wget git npm; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/forbidden.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/forbidden.log"
selfhost_wrangler_stub "$T/stubs"
export PATH="$T/stubs:$PATH"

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
# fresh <case> — an empty fake account, an empty call log and a state dir path.
fresh() {
  CASE="$1"; ST="$T/$1/state"
  export STUB_CLOUD="$T/$1/cloud" STUB_LOG="$T/$1/calls.log"
  mkdir -p "$STUB_CLOUD/d1" "$STUB_CLOUD/kv" "$STUB_CLOUD/r2"
  : > "$STUB_LOG"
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
conf "$T/full.conf"

# ── W1: a clean account ──────────────────────────────────────────────────────
before=$(tree_sum)
fresh w1; apply
[ "$RC" = 0 ] && ok || bad "W1 rc=$RC, want 0 ($ERR)"
[ -z "$ERR" ] && ok || bad "W1 stderr not empty: $ERR"
has "RESOURCE cloudflare worker harness-locks deployed from=fixed" && ok || bad "W1 no deployed row for harness-locks: $(grep 'worker harness-locks' <<< "$OUT")"
has "RESOURCE cloudflare worker harness-watchdog deployed from=fixed" && ok || bad "W1 no deployed row for harness-watchdog: $(grep 'worker harness-watchdog' <<< "$OUT")"
[ "$(ledger_n)" = 6 ] && ok || bad "W1 ledger has $(ledger_n) lines, want 6"
[ "$(calls_n)" = 14 ] && ok || bad "W1 the stub got $(calls_n) calls, want 14"
grep -qE $'^cloudflare\tworker\tharness-locks\tharness-locks\t[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ST/ledger.tsv" 2>/dev/null && ok || bad "W1 no ledger line for worker harness-locks with its name as the id"
grep -q $'^cloudflare\tworker\tharness-watchdog\tharness-watchdog\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "W1 no ledger line for worker harness-watchdog"
[ "$(cut -f5 "$ST/ledger.tsv" 2>/dev/null | sort -u | grep -c .)" = 1 ] && ok || bad "W1 the lines of one run do not share one time"
nres=$(grep -c '^RESOURCE ' <<< "$OUT")
grep -qxE "SUMMARY resources=$nres created=4 deployed=2 exists=0 recorded=0 skipped=[0-9]+ pending=[0-9]+ failed=0 live_calls=14 writes=6" <<< "$OUT" && ok || bad "W1 summary: $(grep '^SUMMARY' <<< "$OUT")"
[ "$(grep '^RESOURCE ' <<< "$OUT" | sed -n '1,4p' | awk '{print $3}' | tr '\n' ' ')" = "d1 d1 kv r2 " ] && ok || bad "W1 the 4 storage rows are not the first 4 RESOURCE lines: $(grep '^RESOURCE ' <<< "$OUT" | sed -n '1,4p' | awk '{print $3}' | tr '\n' ' ')"
[ "$(grep '^RESOURCE cloudflare worker ' <<< "$OUT" | awk '{print $4}' | tr '\n' ' ')" = "harness-locks harness-watchdog " ] && ok || bad "W1 the worker rows are not in catalog order"
[ "$(tail -3 "$STUB_LOG" | cut -d'|' -f1 | sed 's/ --.*//' | tr '\n' ';')" = "d1 execute harness-locks;deploy;deploy;" ] && ok || bad "W1 the last 3 calls are not the locks schema, the locks deploy, the watchdog deploy: $(tail -3 "$STUB_LOG" | cut -d'|' -f1 | cut -c1-24 | tr '\n' ';')"

# ── W2: what wrangler saw ────────────────────────────────────────────────────
grep -q '"database_id": "d1-fixture-2"' "$STUB_CLOUD/worker/harness-locks.jsonc" 2>/dev/null && ok || bad "W2 the locks config does not hold the ledger's database id"
grep -q '"id": "kv-fixture-1"' "$STUB_CLOUD/worker/harness-watchdog.jsonc" 2>/dev/null && ok || bad "W2 the watchdog config does not hold the ledger's namespace id"
grep -q "\"account_id\": \"$ACCT\"" "$STUB_CLOUD/worker/harness-watchdog.jsonc" 2>/dev/null && ok || bad "W2 the watchdog config does not hold the operator's account id"
seen=$(cat "$STUB_CLOUD"/worker/*.jsonc 2>/dev/null | grep -vE '^[[:space:]]*//')
[ -n "$seen" ] && ok || bad "W2 no config was deployed"
grep -qE '"(account_id|database_id|id)": "0{8}' <<< "$seen" && bad "W2 a deployed config holds a placeholder id" || ok
[ "$(grep -c 'CREATE TABLE IF NOT EXISTS' "$STUB_CLOUD/sql/harness-locks.sql" 2>/dev/null)" = 3 ] && ok || bad "W2 the locks schema did not reach d1 execute with its 3 tables"
[ "$(grep -c 'CREATE INDEX IF NOT EXISTS' "$STUB_CLOUD/sql/harness-locks.sql" 2>/dev/null)" = 3 ] && ok || bad "W2 the locks schema did not reach d1 execute with its 3 indexes"

# ── W3: the tree is untouched and the temp folder is gone ────────────────────
[ "$before" = "$(tree_sum)" ] && ok || bad "W3 the apply changed the tree: $(diff <(echo "$before") <(tree_sum) | head -5)"
wdir=$(tail -1 "$STUB_LOG" | sed 's/.*|cwd=\([^|]*\)|.*/\1/')
[ "${wdir##*/}" = harness-watchdog ] && ok || bad "W3 the last deploy did not run in a folder named harness-watchdog: $wdir"
case "$wdir" in "$T/tmp/selfhost-install."*) ok ;; *) bad "W3 the copy is not under the temp dir: $wdir" ;; esac
[ ! -e "${wdir%/*}" ] && ok || bad "W3 the temp folder is still there: ${wdir%/*}"

# ── W7: how each deploy was made ─────────────────────────────────────────────
grep -qE "^deploy [^|]*\|acct=$ACCT\|token=set\|cwd=[^|]*/harness-locks\|stdin=/dev/null\$" "$STUB_LOG" && ok || bad "W7 the locks deploy: $(grep '^deploy ' "$STUB_LOG" | sed -n 1p)"
grep -qE "^deploy [^|]*\|acct=$ACCT\|token=set\|cwd=[^|]*/harness-watchdog\|stdin=/dev/null\$" "$STUB_LOG" && ok || bad "W7 the watchdog deploy: $(grep '^deploy ' "$STUB_LOG" | sed -n 2p)"
# Each deploy names the config of its own copy. Wrangler's own search would
# take a wrangler.json, also one in a parent of the temp folder, before it.
named=$(awk -F'|' '$1 ~ /^deploy / { c = $4; sub(/^cwd=/, "", c); if ($1 == "deploy --config " c "/wrangler.jsonc") n++ } END { print n + 0 }' "$STUB_LOG")
[ "$named" = 2 ] && ok || bad "W7 $named of 2 deploys named the config of their own copy: $(grep '^deploy' "$STUB_LOG" | cut -d'|' -f1 | tr '\n' ';')"
grep -qE "^d1 execute harness-locks --remote --yes --command .*\|cwd=.*/harness-locks\|stdin=/dev/null\$" "$STUB_LOG" && ok || bad "W7 the schema call: $(grep '^d1 execute' "$STUB_LOG")"
grep -qF "$TOKEN" "$STUB_LOG" "$T/w1.out" "$T/w1.err" "$ST/ledger.tsv" && bad "W7 the token value was written somewhere" || ok

# ── W4: the rerun ────────────────────────────────────────────────────────────
cp "$ST/ledger.tsv" "$T/w1.ledger" 2>/dev/null; : > "$STUB_LOG"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/w4.err"); RC=$?
[ "$RC" = 0 ] && ok || bad "W4 rerun with no token: rc=$RC ($(cat "$T/w4.err"))"
[ "$(calls_n)" = 0 ] && ok || bad "W4 the rerun made $(calls_n) calls"
cmp -s "$ST/ledger.tsv" "$T/w1.ledger" && ok || bad "W4 the rerun changed the ledger"
has "RESOURCE cloudflare worker harness-locks recorded from=fixed" && ok || bad "W4 the locks worker is not recorded"
grep -q ' created=0 deployed=0 exists=0 recorded=6 .* failed=0 live_calls=0 writes=0$' <<< "$OUT" && ok || bad "W4 summary: $(grep '^SUMMARY' <<< "$OUT")"

# ── W5: the copy is the folder on disk ───────────────────────────────────────
echo '// w5-marker-on-disk' >> "$TREE/locks-worker/src/index.js"
fresh w5; apply
grep -q 'w5-marker-on-disk' "$STUB_CLOUD/worker/harness-locks.main" 2>/dev/null && ok || bad "W5 the deployed source is not the file on disk"
cp "$REPO/locks-worker/src/index.js" "$TREE/locks-worker/src/index.js"

# ── W6: an exported account id of another project ────────────────────────────
fresh w6
export CLOUDFLARE_ACCOUNT_ID="$OTHER_ACCT"
apply
unset CLOUDFLARE_ACCOUNT_ID
[ "$RC" = 0 ] && ok || bad "W6 rc=$RC ($ERR)"
[ "$(grep -c "|acct=$ACCT|" "$STUB_LOG")" = 14 ] && ok || bad "W6 $(grep -c "|acct=$ACCT|" "$STUB_LOG") of $(calls_n) calls carried the account id of the settings"
grep -q "$OTHER_ACCT" "$STUB_LOG" "$STUB_CLOUD"/worker/*.jsonc 2>/dev/null && bad "W6 the exported account id reached wrangler" || ok

# ── W8: no git ───────────────────────────────────────────────────────────────
[ ! -e "$TREE/.git" ] && ok || bad "W8 the scratch tree has a .git"

# The X cases change files of the tree; each puts the file back from this copy.
cp -R "$TREE" "$T/tree.orig"
no_temp() { ! ls -d "$T/tmp"/selfhost-install.* >/dev/null 2>&1; }

# ── X1: the watchdog deploy fails ────────────────────────────────────────────
fresh x1; printf 'deploy\nharness-watchdog\n' > "$STUB_CLOUD/fail"; apply
[ "$RC" = 5 ] && ok || bad "X1 rc=$RC, want 5"
[ "$(ledger_n)" = 5 ] && ok || bad "X1 ledger has $(ledger_n) lines, want the 4 storage rows and the locks worker"
has "RESOURCE cloudflare worker harness-locks deployed from=fixed" && ok || bad "X1 the locks worker is not deployed"
has "RESOURCE cloudflare worker harness-watchdog failed from=fixed" && ok || bad "X1 no failed row"
grep -q $'\tworker\tharness-watchdog\t' "$ST/ledger.tsv" && bad "X1 the failed worker is in the ledger" || ok
grep -qF 'selfhost-install: cloudflare worker harness-watchdog: deploy failed (rc 1); 5 row(s) of this run are in the ledger; fix the cause and run the same command again' <<< "$ERR" && ok || bad "X1 stderr: $ERR"
grep -qF '  ✘ [ERROR] stub failure token=***' "$T/x1.err" && ok || bad "X1 the wrangler output is not on stderr with the token masked: $ERR"
grep -rqF "$TOKEN" "$T/x1" "$T/x1.out" "$T/x1.err" && bad "X1 the token value was written somewhere" || ok
grep -qE ' created=4 deployed=1 .* failed=1 ' <<< "$OUT" && ok || bad "X1 summary: $(grep '^SUMMARY' <<< "$OUT")"
grep -q 'acme-console' <<< "$OUT" && bad "X1 a row after the failure was printed" || ok
no_temp && ok || bad "X1 the temp folder of the failed run is still there"
rm "$STUB_CLOUD/fail"; : > "$STUB_LOG"; apply
[ "$RC" = 0 ] && ok || bad "X1 resume rc=$RC ($ERR)"
[ "$(ledger_n)" = 6 ] && ok || bad "X1 resume: ledger has $(ledger_n) lines, want 6"
[ "$(calls_n)" = 1 ] && ok || bad "X1 resume made $(calls_n) calls, want the 1 deploy"
grep -q ' created=0 deployed=1 exists=0 recorded=5 ' <<< "$OUT" && ok || bad "X1 resume summary: $(grep '^SUMMARY' <<< "$OUT")"

# ── X2: the schema call fails ────────────────────────────────────────────────
fresh x2; echo 'd1 execute harness-locks' > "$STUB_CLOUD/fail"; apply
[ "$RC" = 5 ] && ok || bad "X2 rc=$RC, want 5"
[ "$(ledger_n)" = 4 ] && ok || bad "X2 ledger has $(ledger_n) lines, want 4"
grep -q '^deploy ' "$STUB_LOG" && bad "X2 a worker was deployed after its schema failed" || ok
grep -qF 'cloudflare worker harness-locks: schema failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "X2 stderr: $ERR"
no_temp && ok || bad "X2 the temp folder is still there"

# ── X3: a schema.sql that reads as 0 statements ──────────────────────────────
fresh x3; : > "$TREE/locks-worker/schema.sql"; apply
cp "$T/tree.orig/locks-worker/schema.sql" "$TREE/locks-worker/schema.sql"
[ "$RC" = 5 ] && ok || bad "X3 rc=$RC, want 5"
grep -qF 'cloudflare worker harness-locks: schema failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "X3 stderr: $ERR"
grep -qxF '  schema.sql of harness-locks reads as 0 statements' <<< "$ERR" && ok || bad "X3 no detail line: $ERR"
[ "$(calls_n)" = 11 ] && ok || bad "X3 the stub got $(calls_n) calls, want the 11 storage calls only"
# X3b: the worker binds a database and its folder has no schema.sql
fresh x3b; rm "$TREE/locks-worker/schema.sql"; apply
cp "$T/tree.orig/locks-worker/schema.sql" "$TREE/locks-worker/schema.sql"
[ "$RC" = 5 ] && ok || bad "X3b rc=$RC, want 5"
grep -qF 'cloudflare worker harness-locks: schema failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "X3b stderr: $ERR"
grep -qxF '  harness-locks binds the database harness-locks and its folder has no schema.sql' <<< "$ERR" && ok || bad "X3b no detail line: $ERR"
[ "$(calls_n)" = 11 ] && ok || bad "X3b the stub got $(calls_n) calls, want the 11 storage calls only"
grep -q $'\tworker\tharness-locks\t' "$ST/ledger.tsv" && bad "X3b a worker with no tables is in the ledger" || ok

# ── X4: a config that keeps an id that is not the operator's ─────────────────
fresh x4
sed 's|^\(  "kv_namespaces": \[\)$|\1\n    { "binding": "OLD", "id": "'"$OTHER_KV"'" },|' \
  "$T/tree.orig/worker/watchdog/wrangler.jsonc" > "$TREE/worker/watchdog/wrangler.jsonc"
grep -q "\"id\": \"$OTHER_KV\"" "$TREE/worker/watchdog/wrangler.jsonc" && ok || bad "X4 setup: the second binding line was not added"
apply
cp "$T/tree.orig/worker/watchdog/wrangler.jsonc" "$TREE/worker/watchdog/wrangler.jsonc"
[ "$RC" = 5 ] && ok || bad "X4 rc=$RC, want 5"
grep -qF 'cloudflare worker harness-watchdog: config failed (rc 1); 5 row(s)' <<< "$ERR" && ok || bad "X4 stderr: $ERR"
grep -qxF "  wrangler.jsonc of harness-watchdog holds an account, database or namespace id that is not the operator's" <<< "$ERR" && ok || bad "X4 no detail line: $ERR"
has "RESOURCE cloudflare worker harness-locks deployed from=fixed" && ok || bad "X4 the locks worker is not deployed"
grep -q '^deploy .*|cwd=[^|]*/harness-watchdog|' "$STUB_LOG" && bad "X4 a config with a foreign id was deployed" || ok
[ ! -e "$STUB_CLOUD/worker/harness-watchdog.jsonc" ] && ok || bad "X4 the fake account holds a watchdog worker"
# X4b: the database id is on a line of its own, so the write does not reach it
fresh x4b
sed 's|, "database_id": |,\n      "database_id": |' "$T/tree.orig/locks-worker/wrangler.jsonc" > "$TREE/locks-worker/wrangler.jsonc"
[ "$(grep -c '^      "database_id": ' "$TREE/locks-worker/wrangler.jsonc")" = 1 ] && ok || bad "X4b setup: the database id is not on its own line"
apply
cp "$T/tree.orig/locks-worker/wrangler.jsonc" "$TREE/locks-worker/wrangler.jsonc"
[ "$RC" = 5 ] && ok || bad "X4b rc=$RC, want 5"
grep -qF 'cloudflare worker harness-locks: config failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "X4b stderr: $ERR"
grep -qE '^(d1 execute|deploy)' "$STUB_LOG" && bad "X4b a call was made with a config that holds the placeholder id" || ok
# X4c: a key and its value are on 2 lines, so neither the write nor a check of 1 line sees the id
fresh x4c
sed 's|^  "account_id": \(".*\)$|  "account_id":\n    \1|' "$T/tree.orig/worker/watchdog/wrangler.jsonc" > "$TREE/worker/watchdog/wrangler.jsonc"
[ "$(grep -c '^  "account_id":$' "$TREE/worker/watchdog/wrangler.jsonc")" = 1 ] && ok || bad "X4c setup: the account id is not on a line of its own"
apply
cp "$T/tree.orig/worker/watchdog/wrangler.jsonc" "$TREE/worker/watchdog/wrangler.jsonc"
[ "$RC" = 5 ] && ok || bad "X4c rc=$RC, want 5"
grep -qF 'cloudflare worker harness-watchdog: config failed (rc 1); 5 row(s)' <<< "$ERR" && ok || bad "X4c stderr: $ERR"
grep -q '^deploy .*|cwd=[^|]*/harness-watchdog|' "$STUB_LOG" && bad "X4c a config that keeps the tracked account id was deployed" || ok

# ── X5: the deploy works and the ledger append fails ─────────────────────────
if [ "$(id -u)" = 0 ]; then
  echo "skip: X5 needs a file that root cannot write to"
else
  fresh x5; mkdir -p "$ST"
  echo d1-a > "$STUB_CLOUD/d1/harness-jobs"; echo d1-b > "$STUB_CLOUD/d1/harness-locks"
  echo kv-a > "$STUB_CLOUD/kv/harness-watchdog"; echo acme-backup > "$STUB_CLOUD/r2/acme-backup"
  printf 'cloudflare\td1\tharness-jobs\td1-a\tt\ncloudflare\td1\tharness-locks\td1-b\tt\ncloudflare\tkv\tharness-watchdog\tkv-a\tt\ncloudflare\tr2\tacme-backup\tacme-backup\tt\n' > "$ST/ledger.tsv"
  chmod a-w "$ST/ledger.tsv"; apply
  [ "$RC" = 5 ] && ok || bad "X5 rc=$RC, want 5"
  grep -qF 'cloudflare worker harness-locks: ledger write failed' <<< "$ERR" && ok || bad "X5 stderr: $ERR"
  [ "$(grep -c '^d1 execute ' "$STUB_LOG")" = 1 ] && [ "$(grep -c '^deploy ' "$STUB_LOG")" = 1 ] && ok || bad "X5 want 1 schema call and 1 deploy, got: $(cut -d'|' -f1 "$STUB_LOG" | cut -c1-24 | tr '\n' ';')"
  [ "$(ledger_n)" = 4 ] && ok || bad "X5 ledger has $(ledger_n) lines, want 4"
  grep -q '"database_id": "d1-b"' "$STUB_CLOUD/worker/harness-locks.jsonc" 2>/dev/null && ok || bad "X5 the deployed config does not hold the ledger's id"
  chmod u+w "$ST/ledger.tsv"; apply
  [ "$RC" = 0 ] && ok || bad "X5 second run rc=$RC ($ERR)"
  has "RESOURCE cloudflare worker harness-locks deployed from=fixed" && ok || bad "X5 the second run did not deploy the locks worker again"
  [ "$(grep -c $'\tworker\tharness-locks\t' "$ST/ledger.tsv")" = 1 ] && ok || bad "X5 want exactly 1 ledger line for the locks worker"
fi

# ── X6: spaces in every path ─────────────────────────────────────────────────
fresh x6; ST="$T/x6/my state"
cp -R "$T/tree.orig" "$T/my tree"; mkdir -p "$T/my tmp"
OUT=$(TMPDIR="$T/my tmp" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$T/my tree/bin/selfhost-install.sh" --config "$T/full.conf" --apply --state "$ST" 2>"$T/x6.err"); RC=$?
[ "$RC" = 0 ] && ok || bad "X6 rc=$RC ($(cat "$T/x6.err"))"
[ "$(ledger_n)" = 6 ] && ok || bad "X6 ledger has $(ledger_n) lines, want 6"
grep -q "^deploy .*|cwd=$T/my tmp/selfhost-install\.[^/]*/harness-watchdog|" "$STUB_LOG" && ok || bad "X6 the deploy did not run under the temp path with a space: $(grep '^deploy ' "$STUB_LOG" | tail -1)"
! ls -d "$T/my tmp"/selfhost-install.* >/dev/null 2>&1 && ok || bad "X6 the temp folder is still there"

# ── X7: the namespace of the watchdog is not in the ledger ───────────────────
fresh x7
grep -v '^cf-kv-watchdog'$'\t' "$TREE/catalog/selfhost/resources.tsv" > "$T/x7.catalog.tsv"
OUT=$(SELFHOST_CATALOG="$T/x7.catalog.tsv" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/x7.err"); RC=$?; ERR=$(cat "$T/x7.err")
[ "$RC" = 5 ] && ok || bad "X7 rc=$RC, want 5 ($ERR)"
grep -qF 'cloudflare worker harness-watchdog: ids failed (rc 1); 4 row(s)' <<< "$ERR" && ok || bad "X7 stderr: $ERR"
grep -qxF '  needs cloudflare kv harness-watchdog, which is not in the ledger' <<< "$ERR" && ok || bad "X7 no detail line: $ERR"
has "RESOURCE cloudflare worker harness-locks deployed from=fixed" && ok || bad "X7 the locks worker is not deployed"
[ "$(grep -c '^deploy ' "$STUB_LOG")" = 1 ] && ok || bad "X7 want 1 deploy (the locks worker), got $(grep -c '^deploy ' "$STUB_LOG")"

# ── X8: a hand-written ledger line for a worker ──────────────────────────────
fresh x8; mkdir -p "$ST"
printf 'cloudflare\tworker\tharness-locks\tharness-locks\t2026-10-04T00:00:00Z\n' > "$ST/ledger.tsv"; apply
[ "$RC" = 0 ] && ok || bad "X8 rc=$RC ($ERR)"
has "RESOURCE cloudflare worker harness-locks recorded from=fixed" && ok || bad "X8 the locks worker is not recorded"
grep -qE '^d1 execute|^deploy .*\|cwd=[^|]*/harness-locks\|' "$STUB_LOG" && bad "X8 a call was made for a recorded worker" || ok
[ "$(calls_n)" = 12 ] && ok || bad "X8 the stub got $(calls_n) calls, want 11 storage calls and 1 deploy"

# ── DOC: what the operator guide says ────────────────────────────────────────
G="$REPO/docs/SELF-HOST.md"
grep -qF 'Workers Scripts Edit' "$G" && ok || bad "DOC the guide does not name the Workers Scripts Edit permission"
grep -qF 'workers.dev subdomain' "$G" && ok || bad "DOC the guide does not name the workers.dev subdomain"
grep -qF '`deployed`' "$G" && ok || bad "DOC the guide does not name the deployed action"
grep -qF 'deployed `harness-jobs` with the same 4' "$G" && ok || bad "DOC the guide does not name the real run that deployed harness-jobs with the 4 permissions"
grep -qF 'authentication error' "$G" && ok || bad "DOC the guide has no line for a deploy that fails on the token's permissions"
grep -qF 'harness-locks' "$G" && grep -qF 'harness-watchdog' "$G" && ok || bad "DOC the guide does not name the 2 workers"
stale=$(grep -nE -- 'creates the Cloudflare storage only|pending\(C1b\)[^2]' "$REPO/env-templates/selfhost.conf.example" \
  "$REPO/catalog/selfhost/resources.tsv" "$G" "$REPO/docs/quickstart.md" "$REPO/docs/guide/01-quickstart.md" "$REPO/README.md")
[ -z "$stale" ] && ok || bad "DOC stale text about what apply builds: $stale"

[ ! -s "$T/forbidden.log" ] && ok || bad "a tool other than npx was called: $(cat "$T/forbidden.log")"
echo "selfhost-install-apply-workers.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
