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
# fly, flyctl, gh, curl, wget and git are stubs that must never be called.
#
#   W1  clean account: storage rows first, then both workers; 6 ledger lines, 14 calls
#   W2  the config wrangler saw holds the operator's ids; the locks schema was sent
#   W3  the tree is byte-identical after the run and the temp folder is gone
#   W4  rerun: 0 calls, no token needed, ledger byte-identical
#   W5  the copy is the worker folder as it is on disk
#   W6  an exported CLOUDFLARE_ACCOUNT_ID of another project is never used
#   W7  each deploy ran in its own copy, with the token and no stdin
#   W8  the tree has no .git, and git is never called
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
ACCT=0123456789abcdef0123456789abcdef

# ── the scratch tree: the script, its libs, the catalog and the two workers ──
TREE="$T/tree"
scratch_install_closure bin/selfhost-install.sh "$TREE" >/dev/null || exit 1
mkdir -p "$TREE/catalog" "$TREE/env-templates" "$TREE/worker"
cp -R "$REPO/catalog/selfhost" "$TREE/catalog/selfhost"
cp "$REPO/env-templates/selfhost.conf.example" "$TREE/env-templates/"
cp -R "$REPO/locks-worker" "$TREE/locks-worker"
cp -R "$REPO/worker/watchdog" "$TREE/worker/watchdog"
SH="$TREE/bin/selfhost-install.sh"

# ── the stubs ────────────────────────────────────────────────────────────────
mkdir -p "$T/stubs" "$T/npm" "$T/tmp"
export npm_config_cache="$T/npm" TMPDIR="$T/tmp"   # wrangler-run.sh and the copy stay inside the scratch dir
for t in wrangler fly flyctl gh curl wget git; do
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
has "RESOURCE cloudflare worker harness-jobs pending(C1b2) from=fixed" && ok || bad "W1 the jobs worker is not pending(C1b2): $(grep 'worker harness-jobs' <<< "$OUT")"
[ "$(ledger_n)" = 6 ] && ok || bad "W1 ledger has $(ledger_n) lines, want 6"
[ "$(calls_n)" = 14 ] && ok || bad "W1 the stub got $(calls_n) calls, want 14"
grep -qE $'^cloudflare\tworker\tharness-locks\tharness-locks\t[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ST/ledger.tsv" 2>/dev/null && ok || bad "W1 no ledger line for worker harness-locks with its name as the id"
grep -q $'^cloudflare\tworker\tharness-watchdog\tharness-watchdog\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "W1 no ledger line for worker harness-watchdog"
[ "$(cut -f5 "$ST/ledger.tsv" 2>/dev/null | sort -u | grep -c .)" = 1 ] && ok || bad "W1 the lines of one run do not share one time"
nres=$(grep -c '^RESOURCE ' <<< "$OUT")
grep -qxE "SUMMARY resources=$nres created=4 deployed=2 exists=0 recorded=0 skipped=[0-9]+ pending=[0-9]+ failed=0 live_calls=14 writes=6" <<< "$OUT" && ok || bad "W1 summary: $(grep '^SUMMARY' <<< "$OUT")"
[ "$(grep '^RESOURCE ' <<< "$OUT" | sed -n '1,4p' | awk '{print $3}' | tr '\n' ' ')" = "d1 d1 kv r2 " ] && ok || bad "W1 the 4 storage rows are not the first 4 RESOURCE lines: $(grep '^RESOURCE ' <<< "$OUT" | sed -n '1,4p' | awk '{print $3}' | tr '\n' ' ')"
[ "$(grep '^RESOURCE cloudflare worker ' <<< "$OUT" | awk '{print $4}' | tr '\n' ' ')" = "harness-jobs harness-locks harness-watchdog " ] && ok || bad "W1 the worker rows are not in catalog order"
[ "$(tail -3 "$STUB_LOG" | cut -d'|' -f1 | cut -c1-24 | tr '\n' ';')" = "d1 execute harness-locks;deploy;deploy;" ] && ok || bad "W1 the last 3 calls are not the locks schema, the locks deploy, the watchdog deploy: $(tail -3 "$STUB_LOG" | cut -d'|' -f1 | cut -c1-24 | tr '\n' ';')"

# ── W2: what wrangler saw ────────────────────────────────────────────────────
grep -q '"database_id": "d1-fixture-2"' "$STUB_CLOUD/worker/harness-locks.jsonc" 2>/dev/null && ok || bad "W2 the locks config does not hold the ledger's database id"
grep -q '"id": "kv-fixture-1"' "$STUB_CLOUD/worker/harness-watchdog.jsonc" 2>/dev/null && ok || bad "W2 the watchdog config does not hold the ledger's namespace id"
grep -q "\"account_id\": \"$ACCT\"" "$STUB_CLOUD/worker/harness-watchdog.jsonc" 2>/dev/null && ok || bad "W2 the watchdog config does not hold the operator's account id"
if ls "$STUB_CLOUD"/worker/*.jsonc >/dev/null 2>&1 && ! grep -hvE '^[[:space:]]*//' "$STUB_CLOUD"/worker/*.jsonc | grep -qE '"(account_id|database_id|id)": "0{8}'; then ok; else bad "W2 a deployed config holds a placeholder id, or no config was deployed"; fi
[ "$(grep -c 'CREATE TABLE IF NOT EXISTS' "$STUB_CLOUD/sql/harness-locks.sql" 2>/dev/null)" = 3 ] && ok || bad "W2 the locks schema did not reach d1 execute with its 3 tables"
[ "$(grep -c 'CREATE INDEX IF NOT EXISTS' "$STUB_CLOUD/sql/harness-locks.sql" 2>/dev/null)" = 3 ] && ok || bad "W2 the locks schema did not reach d1 execute with its 3 indexes"

# ── W3: the tree is untouched and the temp folder is gone ────────────────────
[ "$before" = "$(tree_sum)" ] && ok || bad "W3 the apply changed the tree: $(diff <(echo "$before") <(tree_sum) | head -5)"
wdir=$(tail -1 "$STUB_LOG" | sed 's/.*|cwd=\([^|]*\)|.*/\1/')
[ "${wdir##*/}" = harness-watchdog ] && ok || bad "W3 the last deploy did not run in a folder named harness-watchdog: $wdir"
case "$wdir" in "$T/tmp/selfhost-install."*) ok ;; *) bad "W3 the copy is not under the temp dir: $wdir" ;; esac
[ ! -e "${wdir%/*}" ] && ok || bad "W3 the temp folder is still there: ${wdir%/*}"

# ── W7: how each deploy was made ─────────────────────────────────────────────
grep -qE "^deploy\|acct=$ACCT\|token=set\|cwd=.*/harness-locks\|stdin=/dev/null\$" "$STUB_LOG" && ok || bad "W7 the locks deploy: $(grep '^deploy|' "$STUB_LOG" | sed -n 1p)"
grep -qE "^deploy\|acct=$ACCT\|token=set\|cwd=.*/harness-watchdog\|stdin=/dev/null\$" "$STUB_LOG" && ok || bad "W7 the watchdog deploy: $(grep '^deploy|' "$STUB_LOG" | sed -n 2p)"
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
export CLOUDFLARE_ACCOUNT_ID=ffffffffffffffffffffffffffffffff
apply
unset CLOUDFLARE_ACCOUNT_ID
[ "$RC" = 0 ] && ok || bad "W6 rc=$RC ($ERR)"
[ "$(grep -c "|acct=$ACCT|" "$STUB_LOG")" = 14 ] && ok || bad "W6 $(grep -c "|acct=$ACCT|" "$STUB_LOG") of $(calls_n) calls carried the account id of the settings"
grep -q 'ffffffffffffffffffffffffffffffff' "$STUB_LOG" "$STUB_CLOUD"/worker/*.jsonc 2>/dev/null && bad "W6 the exported account id reached wrangler" || ok

# ── W8: no git ───────────────────────────────────────────────────────────────
[ ! -e "$TREE/.git" ] && ok || bad "W8 the scratch tree has a .git"

[ ! -s "$T/forbidden.log" ] && ok || bad "a tool other than npx was called: $(cat "$T/forbidden.log")"
echo "selfhost-install-apply-workers.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
