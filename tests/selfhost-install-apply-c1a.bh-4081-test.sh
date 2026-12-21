#!/bin/bash
# tests/selfhost-install-apply-c1a.bh-4081-test.sh — BH-4081 slice C1a:
# `bin/selfhost-install.sh --apply --state <dir>` creates or finds the four
# Cloudflare storage rows (two D1 databases, the watchdog KV namespace, the R2
# bucket) and appends one ledger line per row the provider confirmed.
#
# Every case drives the real script. `npx` is a PATH stub that plays wrangler
# over a fake account kept in the scratch dir ($STUB_CLOUD/{d1,kv,r2}/<name>,
# each file holds the id) and logs one line per call to $STUB_LOG. The list
# shapes it prints are the ones wrangler 4.176.0 prints. No case reaches a
# network: wrangler, fly, flyctl, gh, curl and wget are stubs that must never
# be called.
#
#   A1  clean account: 4 rows created, 4 ledger lines, 11 calls
#   A2  rerun: 0 calls, no token needed, ledger byte-identical
#   A3  a resource the provider already has is `exists`, with the provider's id
#   A4  no token, or no npx and no timeout: rc 4 before any output or call
#   A5  usage: --apply needs --state; --apply with --dry-run is refused
#   A6  each call had the account id, the token, the state dir as cwd, no stdin
#   A7  rows of later slices print pending(<slice>) and get no call
#   A8  the dry-run after an apply differs only in `recorded`; --help names rc 5
#   F1  a failed row: rc 5, the rows before it stay recorded, the same command resumes
#   F2  the token value is in no output and no file, also when wrangler prints it
#   F3  a failed lookup tries no create      F4  wrangler cannot start: rc 5
#   R1  a ledger with no final newline       R2  a state path with a space
#   R3  near-match names are not the resource
#   R4  a ledger append that fails after the create: rc 5, the next run heals
#   R5  --state names a file: rc 4 before any call
#   R6  a hand-written ledger line with no final newline is read, by apply and the dry-run
#   D1  the template, the catalog and the guides do not say apply is not built
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-install-apply-c1a.bh-4081-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
SH="$REPO/bin/selfhost-install.sh"
TPL="$REPO/env-templates/selfhost.conf.example"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID
TOKEN=fixture-do-not-ship-cf-token

# ── the stubs ────────────────────────────────────────────────────────────────
mkdir -p "$T/stubs" "$T/npm" "$T/tmp"
export npm_config_cache="$T/npm" TMPDIR="$T/tmp"   # wrangler-run.sh stays inside the scratch dir
for t in wrangler fly flyctl gh curl wget; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/forbidden.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/forbidden.log"
cat > "$T/stubs/npx" <<'STUB'
#!/bin/bash
# A fake `npx --yes <spec> <wrangler args...>` over the account in $STUB_CLOUD.
shift 2
args="$*"
tok=unset; [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && tok=set
printf '%s|acct=%s|token=%s|cwd=%s|stdin=%s\n' "$args" "${CLOUDFLARE_ACCOUNT_ID:-}" "$tok" "$PWD" "$(readlink "/proc/$$/fd/0")" >> "$STUB_LOG"
C="$STUB_CLOUD"
if [ -f "$C/npmfail" ]; then echo "npm error code ECONNRESET"; exit 1; fi
if [ -f "$C/fail" ]; then
  f=$(head -1 "$C/fail")
  case "$args" in
    "$f"*) echo "⛅️ wrangler 4.176.0"; echo "✘ [ERROR] stub failure token=${CLOUDFLARE_API_TOKEN:-}"; exit 1 ;;
  esac
fi
count() { local n=0 f; for f in "$C/$1"/*; do [ -f "$f" ] && n=$((n+1)); done; echo "$n"; }
json_list() {  # json_list <kind>: the array JSON.stringify(x, null, 2) prints
  local n i=0 f sep name id
  n=$(count "$1")
  if [ "$n" = 0 ]; then echo "[]"; return; fi
  echo "["
  for f in "$C/$1"/*; do
    [ -f "$f" ] || continue
    i=$((i+1)); sep=","; [ "$i" = "$n" ] && sep=""
    name="${f##*/}"; id=$(cat "$f")
    echo "  {"
    if [ "$1" = d1 ]; then
      printf '    "name": "%s",\n    "uuid": "%s",\n    "version": "production"\n' "$name" "$id"
    else
      printf '    "id": "%s",\n    "title": "%s",\n    "supports_url_encoding": true\n' "$id" "$name"
    fi
    echo "  }$sep"
  done
  echo "]"
}
mk() {  # mk <kind> <name>
  if [ -e "$C/$1/$2" ]; then echo "✘ [ERROR] already exists"; exit 1; fi
  : > "$C/$1/$2"
  if [ "$1" = r2 ]; then echo "$2" > "$C/$1/$2"; else echo "$1-fixture-$(count "$1")" > "$C/$1/$2"; fi
  echo "✅ created $2"; exit 0
}
case "$args" in
  "d1 list --json")
    echo "npm warn exec The following package was not found and will be installed: wrangler@4.176.0"
    json_list d1 ;;
  "kv namespace list") json_list kv ;;
  "r2 bucket list")
    echo "Listing buckets..."
    for f in "$C/r2"/*; do
      [ -f "$f" ] || continue
      printf 'name:           %s\ncreation_date:  2026-01-01T00:00:00.000Z\n\n' "${f##*/}"
    done ;;
  "d1 create "*)           mk d1 "${args#d1 create }" ;;
  "kv namespace create "*) mk kv "${args#kv namespace create }" ;;
  "r2 bucket create "*)    mk r2 "${args#r2 bucket create }" ;;
  *) echo "stub: unknown wrangler args: $args"; exit 2 ;;
esac
STUB
chmod +x "$T/stubs/npx"
export PATH="$T/stubs:$PATH"

# conf <file> [KEY=VAL ...] — the template with blanks filled by made-up values,
# then each KEY=VAL replacing that key's line (the fill of the dry-run suite).
conf() {
  local f="$1"; shift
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
      -e 's|^SELFHOST_MODEL_AUTH=$|SELFHOST_MODEL_AUTH=oauth|' \
      "$TPL" > "$f"
  local kv k v
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    awk -v k="$k" -v v="$v" 'BEGIN{FS="="} $1==k{print k "=" v; next} {print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}
# fresh <case> — an empty fake account, an empty call log and a state dir path.
fresh() {
  CASE="$1"; ST="$T/$1/state"
  export STUB_CLOUD="$T/$1/cloud" STUB_LOG="$T/$1/calls.log"
  mkdir -p "$STUB_CLOUD/d1" "$STUB_CLOUD/kv" "$STUB_CLOUD/r2"
  : > "$STUB_LOG"
}
# apply [args...] — the real script with the fixture token; OUT, ERR, RC, and
# $T/$CASE.out and $T/$CASE.err.
apply() {
  OUT=$(CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" "$@" 2>"$T/$CASE.err"); RC=$?
  ERR=$(cat "$T/$CASE.err"); printf '%s\n' "$OUT" > "$T/$CASE.out"
}
has() { grep -qxF -- "$1" <<< "$OUT"; }
ledger_n() { if [ -f "$ST/ledger.tsv" ]; then grep -c . "$ST/ledger.tsv"; else echo 0; fi; }
calls_n() { grep -c . "$STUB_LOG"; }
conf "$T/full.conf"

# ── A1: a clean account ──────────────────────────────────────────────────────
fresh a1; apply
[ "$RC" = 0 ] && ok || bad "A1 rc=$RC, want 0 ($ERR)"
[ -z "$ERR" ] && ok || bad "A1 stderr not empty: $ERR"
has "RESOURCE cloudflare d1 harness-jobs created from=fixed" && ok || bad "A1 no created row for d1 harness-jobs"
has "RESOURCE cloudflare d1 harness-locks created from=fixed" && ok || bad "A1 no created row for d1 harness-locks"
has "RESOURCE cloudflare kv harness-watchdog created from=fixed" && ok || bad "A1 no created row for kv harness-watchdog"
has "RESOURCE cloudflare r2 acme-backup created from=BACKUP_S3_BUCKET" && ok || bad "A1 no created row for r2 acme-backup"
[ "$(ledger_n)" = 4 ] && ok || bad "A1 ledger has $(ledger_n) lines, want 4"
grep -qE $'^cloudflare\td1\tharness-jobs\td1-fixture-1\t[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ST/ledger.tsv" 2>/dev/null && ok || bad "A1 no ledger line for d1 harness-jobs with the provider id and a UTC time"
grep -q $'^cloudflare\td1\tharness-locks\td1-fixture-2\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "A1 no ledger line for d1 harness-locks"
grep -q $'^cloudflare\tkv\tharness-watchdog\tkv-fixture-1\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "A1 no ledger line for kv harness-watchdog"
grep -q $'^cloudflare\tr2\tacme-backup\tacme-backup\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "A1 no ledger line for r2 acme-backup"
[ "$(cut -f5 "$ST/ledger.tsv" 2>/dev/null | sort -u | grep -c .)" = 1 ] && ok || bad "A1 the lines of one run do not share one time"
nres=$(grep -c '^RESOURCE ' <<< "$OUT")
grep -qxE "SUMMARY resources=$nres created=4 exists=0 recorded=0 skipped=[0-9]+ pending=[0-9]+ failed=0 live_calls=11 writes=4" <<< "$OUT" && ok || bad "A1 summary: $(grep '^SUMMARY' <<< "$OUT")"
[ "$(tail -1 <<< "$OUT" | cut -c1-8)" = "SUMMARY " ] && ok || bad "A1 SUMMARY is not the last line"
grep -qE '^(ENV|CAP|SETTING|SECRET) ' <<< "$OUT" && bad "A1 apply printed plan lines" || ok
[ "$(calls_n)" = 11 ] && ok || bad "A1 the stub got $(calls_n) calls, want 11"
cp "$STUB_LOG" "$T/a1.calls"

# ── A2: the rerun ────────────────────────────────────────────────────────────
cp "$ST/ledger.tsv" "$T/a1.ledger" 2>/dev/null; : > "$STUB_LOG"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/a2.err"); RC=$?
[ "$RC" = 0 ] && ok || bad "A2 rerun with no token: rc=$RC ($(cat "$T/a2.err"))"
[ "$(calls_n)" = 0 ] && ok || bad "A2 the rerun made $(calls_n) calls"
cmp -s "$ST/ledger.tsv" "$T/a1.ledger" && ok || bad "A2 the rerun changed the ledger"
[ "$(grep -c ' recorded from=' <<< "$OUT")" = 4 ] && ok || bad "A2 want 4 recorded rows"
grep -q ' created=0 exists=0 recorded=4 .* failed=0 live_calls=0 writes=0$' <<< "$OUT" && ok || bad "A2 summary: $(grep '^SUMMARY' <<< "$OUT")"

# ── A3: the provider already has one ─────────────────────────────────────────
fresh a3; echo provider-id-7 > "$STUB_CLOUD/d1/harness-locks"; apply
[ "$RC" = 0 ] && ok || bad "A3 rc=$RC ($ERR)"
has "RESOURCE cloudflare d1 harness-locks exists from=fixed" && ok || bad "A3 no exists row"
grep -q $'^cloudflare\td1\tharness-locks\tprovider-id-7\t' "$ST/ledger.tsv" 2>/dev/null && ok || bad "A3 the ledger does not hold the provider's id"
grep -q '^d1 create harness-locks|' "$STUB_LOG" && bad "A3 a create was tried for a resource that exists" || ok
grep -q ' created=3 exists=1 recorded=0 ' <<< "$OUT" && ok || bad "A3 summary: $(grep '^SUMMARY' <<< "$OUT")"

# ── A4: preflight ────────────────────────────────────────────────────────────
fresh a4
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/a4.err"); RC=$?
[ "$RC" = 4 ] && ok || bad "A4 no token: rc=$RC, want 4"
[ -z "$OUT" ] && ok || bad "A4 a refused apply printed: $OUT"
[ "$(calls_n)" = 0 ] && ok || bad "A4 a refused apply made calls"
[ ! -e "$ST/ledger.tsv" ] && ok || bad "A4 a refused apply wrote a ledger"
[ "$(sed -n 1p "$T/a4.err")" = 'selfhost-install: --apply refused, nothing was created:' ] && ok || bad "A4 line 1: $(sed -n 1p "$T/a4.err")"
grep -qx '  CLOUDFLARE_API_TOKEN is not set in the environment' "$T/a4.err" && ok || bad "A4 the refusal does not name the token variable"
mkdir -p "$T/minbin"
for t in bash dirname sed awk date cat mkdir tr tail grep head; do ln -s "$(command -v "$t")" "$T/minbin/$t"; done
OUT=$(PATH="$T/minbin" CLOUDFLARE_API_TOKEN="$TOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/a4b.err"); RC=$?
[ "$RC" = 4 ] && ok || bad "A4b no npx, no timeout: rc=$RC, want 4 ($(cat "$T/a4b.err"))"
grep -qx '  npx is not on PATH (wrangler runs through it)' "$T/a4b.err" && ok || bad "A4b the refusal does not name npx"
grep -qx '  timeout is not on PATH (GNU coreutils)' "$T/a4b.err" && ok || bad "A4b the refusal does not name timeout"
grep -q 'CLOUDFLARE_API_TOKEN' "$T/a4b.err" && bad "A4b a set token was reported missing" || ok

# ── A5: usage ────────────────────────────────────────────────────────────────
OUT=$(bash "$SH" --config "$T/full.conf" --apply 2>"$T/a5.err"); RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ] && ok || bad "A5 --apply with no --state: rc=$RC out=$OUT"
[ "$(cat "$T/a5.err")" = 'selfhost-install: --apply needs --state <dir>; nothing was created' ] && ok || bad "A5 no --state: $(cat "$T/a5.err")"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --dry-run --state "$T/a5" 2>"$T/a5b.err"); RC=$?
[ "$RC" = 2 ] && [ -z "$OUT" ] && ok || bad "A5 --apply --dry-run: rc=$RC out=$OUT"
[ "$(cat "$T/a5b.err")" = 'selfhost-install: --apply and --dry-run cannot be used together; nothing was created' ] && ok || bad "A5 --apply --dry-run: $(cat "$T/a5b.err")"
OUT=$(bash "$SH" --config "$T/full.conf" --dry-run --apply --state "$T/a5" 2>"$T/a5c.err"); RC=$?
[ "$RC" = 2 ] && cmp -s "$T/a5b.err" "$T/a5c.err" && ok || bad "A5 --dry-run --apply: rc=$RC $(cat "$T/a5c.err")"
[ ! -e "$T/a5" ] && ok || bad "A5 a usage refusal made the state dir"

# ── A6: how each call was made ───────────────────────────────────────────────
[ "$(grep -c '|acct=00000000000000000000000000000000|token=set|' "$T/a1.calls")" = 11 ] && ok || bad "A6 not every call had the account id and the token"
[ "$(grep -c "|cwd=$T/a1/state|stdin=/dev/null\$" "$T/a1.calls")" = 11 ] && ok || bad "A6 not every call ran in the state dir with no stdin: $(sed -n 1p "$T/a1.calls")"
[ "$(sed -n 1p "$T/a1.calls" | cut -d'|' -f1)" = 'd1 list --json' ] && ok || bad "A6 the first call is not the d1 lookup"
grep -qF "$TOKEN" "$T/a1.calls" "$T/a1.out" "$T/a1.err" "$T/a1/state/ledger.tsv" && bad "A6 the token value was written somewhere" || ok

# ── A7: later slices ─────────────────────────────────────────────────────────
grep -qx "RESOURCE cloudflare worker harness-jobs pending(C1b) from=fixed" "$T/a1.out" && ok || bad "A7 the jobs worker is not pending(C1b)"
grep -qx "RESOURCE cloudflare pages acme-console pending(C1c) from=CONSOLE_PAGES_PROJECT" "$T/a1.out" && ok || bad "A7 the console is not pending(C1c)"
grep -qE '^RESOURCE fly app .* pending\(C2\) ' "$T/a1.out" && ok || bad "A7 no fly row is pending(C2)"
grep -qE '^RESOURCE github .* pending\(C3\) ' "$T/a1.out" && ok || bad "A7 no github row is pending(C3)"
grep -qE '^RESOURCE .* skip\(' "$T/a1.out" && ok || bad "A7 no row is skipped"
grep -qvE '^(d1|kv|r2) ' "$T/a1.calls" && bad "A7 a call was made for a later slice" || ok

# ── A8: the dry-run after an apply; --help ───────────────────────────────────
bash "$SH" --config "$T/full.conf" --dry-run 2>/dev/null \
  | sed -E '/^RESOURCE cloudflare (d1|kv|r2) /s/ create / recorded /; /^SUMMARY /d' > "$T/a8.want"
bash "$SH" --config "$T/full.conf" --dry-run --state "$T/a1/state" 2>/dev/null | sed '/^SUMMARY /d' > "$T/a8.got"
[ -s "$T/a8.want" ] && cmp -s "$T/a8.want" "$T/a8.got" && ok || bad "A8 the dry-run after an apply differs in more than the 4 recorded rows"
OUT=$(bash "$SH" --help 2>/dev/null)
grep -q '5 a provider call failed' <<< "$OUT" && ok || bad "A8 --help does not name exit 5"

# ── F1: the third storage row fails ──────────────────────────────────────────
fresh f1; echo 'kv namespace create' > "$STUB_CLOUD/fail"; apply
[ "$RC" = 5 ] && ok || bad "F1 rc=$RC, want 5"
[ "$(ledger_n)" = 2 ] && ok || bad "F1 ledger has $(ledger_n) lines, want the 2 rows confirmed before the failure"
has "RESOURCE cloudflare kv harness-watchdog failed from=fixed" && ok || bad "F1 no failed row"
grep -q 'acme-backup' <<< "$OUT" && bad "F1 a row after the failure was tried or printed" || ok
grep -q $'\tkv\t' "$ST/ledger.tsv" && bad "F1 the failed row is in the ledger" || ok
grep -qE '^SUMMARY .* created=2 exists=0 recorded=0 .* failed=1 live_calls=[0-9]+ writes=2$' <<< "$OUT" && ok || bad "F1 summary: $(grep '^SUMMARY' <<< "$OUT")"
grep -qF 'selfhost-install: cloudflare kv harness-watchdog: create failed (rc 1); 2 row(s) of this run are in the ledger; fix the cause and run the same command again' <<< "$ERR" && ok || bad "F1 stderr: $ERR"

# ── F2: the token value is nowhere. The stub prints it when it fails, so the
# redaction is live. These run before the F1 resume writes f1.out and f1.err again.
grep -qF '  ✘ [ERROR] stub failure token=***' "$T/f1.err" && ok || bad "F2 the wrangler output is not on stderr, redacted: $ERR"
grep -rqF "$TOKEN" "$T/f1" && bad "F2 the token value is under the state or stub dir" || ok
grep -qF "$TOKEN" "$T/f1.out" "$T/f1.err" && bad "F2 the token value is in the output" || ok

# ── F1 resume: the same command finishes the run ─────────────────────────────
mv "$STUB_CLOUD/fail" "$STUB_CLOUD/fail.off"; apply
[ "$RC" = 0 ] && ok || bad "F1 resume rc=$RC ($ERR)"
[ "$(ledger_n)" = 4 ] && ok || bad "F1 resume: ledger has $(ledger_n) lines, want 4"
grep -q ' created=2 exists=0 recorded=2 ' <<< "$OUT" && ok || bad "F1 resume summary: $(grep '^SUMMARY' <<< "$OUT")"

# ── F3: a lookup that fails; no create is tried ──────────────────────────────
fresh f3; echo 'd1 list' > "$STUB_CLOUD/fail"; apply
[ "$RC" = 5 ] && ok || bad "F3 rc=$RC, want 5"
[ ! -s "$ST/ledger.tsv" ] && ok || bad "F3 a failed lookup wrote the ledger"
grep -q '^d1 create' "$STUB_LOG" && bad "F3 a create was tried after a failed lookup" || ok
grep -qF 'cloudflare d1 harness-jobs: lookup failed (rc 1); 0 row(s)' <<< "$ERR" && ok || bad "F3 stderr: $ERR"

# ── F4: wrangler cannot start ────────────────────────────────────────────────
fresh f4; : > "$STUB_CLOUD/npmfail"; apply
[ "$RC" = 5 ] && ok || bad "F4 rc=$RC, want 5"
[ ! -s "$ST/ledger.tsv" ] && ok || bad "F4 wrote the ledger"
grep -qF 'lookup failed (rc 87)' <<< "$ERR" && ok || bad "F4 stderr does not name rc 87: $ERR"

# ── R1: a ledger with no newline at its end ──────────────────────────────────
fresh r1; mkdir -p "$ST"; printf 'fly\tapp\told-app\tx\t2026-10-04T00:00:00Z' > "$ST/ledger.tsv"; apply
[ "$(ledger_n)" = 5 ] && ok || bad "R1 ledger has $(ledger_n) lines, want 5"
grep -qx $'fly\tapp\told-app\tx\t2026-10-04T00:00:00Z' "$ST/ledger.tsv" && ok || bad "R1 the hand-written line was glued to a new one"

# ── R2: a state path with a space ────────────────────────────────────────────
fresh r2; ST="$T/r2/my state"; apply
[ "$RC" = 0 ] && [ "$(ledger_n)" = 4 ] && ok || bad "R2 a state path with a space: rc=$RC, $(ledger_n) lines ($ERR)"

# ── R3: near-match names at the provider ─────────────────────────────────────
fresh r3
echo old-id > "$STUB_CLOUD/d1/harness-jobs-old"; echo x > "$STUB_CLOUD/r2/acme-backup-2"; echo k > "$STUB_CLOUD/kv/harness-watchdog_preview"
apply
grep -q ' created=4 exists=0 ' <<< "$OUT" && ok || bad "R3 a near-match name was taken for the resource: $(grep '^SUMMARY' <<< "$OUT")"
grep -q 'old-id' "$ST/ledger.tsv" 2>/dev/null && bad "R3 the ledger holds the id of another database" || ok

# ── R4: the create succeeds and the ledger append fails ──────────────────────
fresh r4; mkdir -p "$ST/ledger.tsv"; apply
[ "$RC" = 5 ] && ok || bad "R4 rc=$RC, want 5"
grep -qF 'cloudflare d1 harness-jobs: ledger write failed' <<< "$ERR" && ok || bad "R4 stderr: $ERR"
[ -f "$STUB_CLOUD/d1/harness-jobs" ] && ok || bad "R4 the resource was not created"
has "RESOURCE cloudflare d1 harness-jobs failed from=fixed" && ok || bad "R4 the row is not failed"
rmdir "$ST/ledger.tsv"; apply
[ "$RC" = 0 ] && ok || bad "R4 heal rc=$RC ($ERR)"
has "RESOURCE cloudflare d1 harness-jobs exists from=fixed" && ok || bad "R4 the next run did not record the resource as exists"

# ── R5: --state names a file ─────────────────────────────────────────────────
fresh r5; : > "$T/r5/afile"; ST="$T/r5/afile"; apply
[ "$RC" = 4 ] && ok || bad "R5 rc=$RC, want 4"
[ -z "$OUT" ] && ok || bad "R5 a refused apply printed: $OUT"
[ "$(calls_n)" = 0 ] && ok || bad "R5 a refused apply made calls"
grep -qxF "  $T/r5/afile exists and is not a directory" <<< "$ERR" && ok || bad "R5 stderr: $ERR"

# ── R6: a hand-written last ledger line with no final newline is still read ──
fresh r6; mkdir -p "$ST"; echo hand-id > "$STUB_CLOUD/d1/harness-jobs"
printf 'cloudflare\td1\tharness-jobs\thand-id\t2026-10-04T00:00:00Z' > "$ST/ledger.tsv"; apply
has "RESOURCE cloudflare d1 harness-jobs recorded from=fixed" && ok || bad "R6 a ledger line with no final newline was not read: $(grep 'harness-jobs' <<< "$OUT")"
[ "$(grep -c $'\td1\tharness-jobs\t' "$ST/ledger.tsv")" = 1 ] && ok || bad "R6 the ledger holds the same resource twice"
grep -q ' created=3 exists=0 recorded=1 ' <<< "$OUT" && ok || bad "R6 summary: $(grep '^SUMMARY' <<< "$OUT")"
fresh r6b; mkdir -p "$ST"
printf 'cloudflare\td1\tharness-jobs\ta\tt\ncloudflare\td1\tharness-locks\tb\tt\ncloudflare\tkv\tharness-watchdog\tc\tt\ncloudflare\tr2\tacme-backup\tacme-backup\tt' > "$ST/ledger.tsv"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/r6b.err"); RC=$?
[ "$RC" = 0 ] && [ "$(calls_n)" = 0 ] && ok || bad "R6b a full hand-written ledger still needed a call or a token: rc=$RC $(cat "$T/r6b.err")"
OUT=$(bash "$SH" --config "$T/full.conf" --dry-run --state "$ST" 2>/dev/null)
has "RESOURCE cloudflare r2 acme-backup recorded from=BACKUP_S3_BUCKET" && ok || bad "R6b the dry-run does not read the unterminated line"

# ── D1: no operator-facing file still says --apply does not exist ────────────
stale=$(grep -nE -- '--apply is not built|Apply is not built|asks for them at apply time|no install ledger' \
  "$REPO/env-templates/selfhost.conf.example" "$REPO/catalog/selfhost/resources.tsv" "$REPO/docs/SELF-HOST.md" \
  "$REPO/docs/quickstart.md" "$REPO/docs/guide/01-quickstart.md" "$REPO/README.md")
[ -z "$stale" ] && ok || bad "D1 a file an operator reads still says apply is not built: $stale"
grep -qF 'a Cloudflare call or the ledger write failed' "$REPO/docs/SELF-HOST.md" && ok || bad "D1 the guide does not name the ledger write as a cause of a failed row"

[ ! -s "$T/forbidden.log" ] && ok || bad "a network tool other than npx was called: $(cat "$T/forbidden.log")"
echo "selfhost-install-apply-c1a.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
