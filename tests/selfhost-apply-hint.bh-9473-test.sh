#!/bin/bash
# tests/selfhost-apply-hint.bh-9473-test.sh — BH-9473 T1: `--apply` does not
# write the SETTING rows, so an apply run whose plan has them names where they
# are written today. BH-4081 slice C1a made `--apply` real, so the hint moved
# from the old "not built" refusal to the end of an apply run.
#
#   A1  --config <file> --apply with no --state: rc 2, stdout empty, stderr is
#       the one usage line; the flag order does not matter
#   A2  an apply over a full ledger with SELFHOST_MODEL_AUTH=api-key: rc 0, and
#       stderr is one line that names bin/load-project.sh --claude-auth,
#       PROJECT ACCOUNTS and cost_ceiling.<project>
#   A2b the same with oauth and no runner lock: stderr is empty
#   A3  A1 creates nothing; A2 leaves the ledger as it was; no sk-ant- anywhere
#
# The ledger already holds the four storage rows, the three worker rows and the
# 4 Fly hub rows (app, volume and the 2 images), so no case makes a provider
# call, no token is set and no pins file is read.
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-apply-hint.bh-9473-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
SH="$REPO/bin/selfhost-install.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN

# PATH stubs for every tool that could reach a network; none may be called.
mkdir -p "$T/stubs" "$T/work" "$T/state"
for t in wrangler fly flyctl gh curl wget npx npm; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/calls.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/calls.log"
export PATH="$T/stubs:$PATH"

# fill <file> <model auth> — the template with its blanks filled by made-up values.
fill() {
  sed -e 's|^SELFHOST_CF_ACCOUNT_ID=$|SELFHOST_CF_ACCOUNT_ID=00000000000000000000000000000000|' \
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
      -e "s|^SELFHOST_MODEL_AUTH=\$|SELFHOST_MODEL_AUTH=$2|" \
      "$REPO/env-templates/selfhost.conf.example" > "$1"
}
fill "$T/work/full.conf" api-key
fill "$T/work/oauth.conf" oauth
for row in 'd1 harness-jobs' 'd1 harness-locks' 'kv harness-watchdog' 'r2 acme-backup' 'worker harness-jobs' 'worker harness-locks' 'worker harness-watchdog'; do
  printf 'cloudflare\t%s\t%s\tid-example\t2026-10-04T00:00:00Z\n' "${row% *}" "${row#* }"
done > "$T/state/ledger.tsv"
printf 'fly\tapp\tacme-hub\tacme-hub\t2026-10-04T00:00:00Z\nfly\tvolume\tacme-hub/hub_data\tvol_example\t2026-10-04T00:00:00Z\n' >> "$T/state/ledger.tsv"
printf 'fly\timage\tacme-hub/base\tregistry.fly.io/acme-hub:base-example\t2026-10-04T00:00:00Z\nfly\timage\tacme-hub/hub\tregistry.fly.io/acme-hub:hub-example\t2026-10-04T00:00:00Z\n' >> "$T/state/ledger.tsv"
cp "$T/state/ledger.tsv" "$T/ledger.before"
before=$(cd "$T/work" && ls -A | sort)

# A1
OUT=$(cd "$T/work" && bash "$SH" --config "$T/work/full.conf" --apply 2>"$T/err"); RC=$?
ERR=$(cat "$T/err")
[ "$RC" = 2 ] && ok || bad "A1 rc=$RC, want 2"
[ -z "$OUT" ] && ok || bad "A1 stdout not empty: $OUT"
[ "$ERR" = 'selfhost-install: --apply needs --state <dir>; nothing was created' ] && ok || bad "A1 stderr changed: $ERR"
OUT=$(bash "$SH" --apply --config "$T/work/full.conf" 2>"$T/err1b"); RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ] && cmp -s "$T/err" "$T/err1b" && ok || bad "A1b --apply first: rc=$RC $(cat "$T/err1b")"

# A2
OUT=$(cd "$T/work" && bash "$SH" --config "$T/work/full.conf" --apply --state "$T/state" 2>"$T/err2"); RC=$?
L=$(cat "$T/err2")
NL=$(grep -c . "$T/err2")
[ "$RC" = 0 ] && ok || bad "A2 rc=$RC, want 0: $L"
[ "$NL" = 1 ] && ok || bad "A2 want 1 stderr line, got $NL: $L"
grep -qF 'bin/load-project.sh --claude-auth' <<< "$L" && ok || bad "A2 the hint does not name bin/load-project.sh --claude-auth: $L"
grep -qF 'PROJECT ACCOUNTS' <<< "$L" && ok || bad "A2 the hint does not name PROJECT ACCOUNTS: $L"
grep -qF 'cost_ceiling.<project>' <<< "$L" && ok || bad "A2 the hint does not name cost_ceiling.<project>: $L"
grep -q '^SUMMARY .* recorded=11 .* live_calls=0 writes=0$' <<< "$OUT" && ok || bad "A2 the apply did not run over the full ledger: $OUT"

# A2b
OUT=$(bash "$SH" --config "$T/work/oauth.conf" --apply --state "$T/state" 2>"$T/err2b"); RC=$?
[ "$RC" = 0 ] && [ ! -s "$T/err2b" ] && ok || bad "A2b oauth and no lock: rc=$RC stderr=$(cat "$T/err2b")"

# A3
after=$(cd "$T/work" && ls -A | sort)
[ "$before" = "$after" ] && ok || bad "A3 --apply created files in the work dir: $after"
cmp -s "$T/state/ledger.tsv" "$T/ledger.before" && ok || bad "A3 an apply over a full ledger changed it"
grep -q 'sk-ant-' "$T/err" "$T/err2" "$T/err2b" && bad "A3 stderr holds sk-ant-" || ok
[ ! -s "$T/calls.log" ] && ok || bad "A3 a network tool was called: $(cat "$T/calls.log")"

echo "selfhost-apply-hint.bh-9473: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
