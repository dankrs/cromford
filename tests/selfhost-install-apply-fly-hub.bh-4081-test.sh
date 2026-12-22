#!/bin/bash
# tests/selfhost-install-apply-fly-hub.bh-4081-test.sh — BH-4081 slice C2a:
# the 3 Fly hub rows the plan adds (fly-hub-image-base, fly-hub-image,
# fly-hub-machine) and the 5 hub settings the installer reads
# (SELFHOST_HUB_REGION, _VM_SIZE, _VM_MEMORY_MB, _VOLUME_GB, _SSH_PUBKEY), and
# the Fly path of --apply: the preflight per provider and the hub app row.
# Every case drives the real script. `flyctl` is the PATH stub of
# tests/lib/selfhost-fly-stub.sh over a fake Fly account in the scratch dir.
# Each apply case starts with the 7 Cloudflare rows in the ledger. No case
# reaches a network: wrangler, gh, curl, wget, npx, npm and git are PATH stubs
# that must never be called. Only X1 puts a wrapper npx first on PATH, over the
# wrangler stub of tests/lib/selfhost-wrangler-stub.sh.
#
#   S1  the 5 new settings: blank is allowed, a bad form is refused, all
#       refusals come in 1 message, the key value is never printed
#   S2  the plan of a Fly hub: 5 hub rows in the order of work, the Tailscale key
#   S3  a VM hub skips the 5 Fly hub rows
#   H1  a clean Fly account: the app is created in the org and recorded; the
#       other Fly rows print pending(C2a), pending(C2b), pending(C2c), pending(pool)
#   H3  an app that exists is `exists`, with no create
#   H4  each call had the token as both variables, no stdin, under timeout 120;
#       the token is in no argument and no output; no wrangler call. The run
#       gets a stdin that is a file, so only the installer's redirect gives
#       flyctl /dev/null
#   O1  an app with the hub's name in another org is not adopted: the lookup
#       is scoped to FLY_ORG, the create fails, nothing is recorded
#   X1  both providers have work: wrangler (npx) sees no Fly token, flyctl does
#   P1  no Fly token: rc 4, 0 calls; no Cloudflare token is asked for
#   P2  no flyctl and no fly: rc 4 (P2b: `fly` alone is enough)
#   P3  no jq: rc 4
#   P5  both providers have work and no token is set: 1 refusal names both tokens
#   P6  only Cloudflare has work: the refusal does not ask for the Fly token
#   F1  a lookup that cannot read: rc 5, no create
#   F2  a rate limit: rc 5, the detail says so
#   F3  a create that fails: rc 5, the token is masked; the same command then works
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-install-apply-fly-hub.bh-4081-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
SH="$REPO/bin/selfhost-install.sh"
TPL="$REPO/env-templates/selfhost.conf.example"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID FLY_API_TOKEN FLY_ACCESS_TOKEN
FTOKEN=fixture-do-not-ship-fly-token
PUBKEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIfixtureDoNotShipExampleKeyOnly fixture@example'

# ── the stubs ────────────────────────────────────────────────────────────────
mkdir -p "$T/stubs" "$T/tmp"
export TMPDIR="$T/tmp"
for t in wrangler gh curl wget npx npm git; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/forbidden.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/forbidden.log"
. "$(dirname "$0")/lib/selfhost-fly-stub.sh" || exit 1
selfhost_fly_stub "$T/stubs"
export PATH="$T/stubs:$PATH"

# conf <file> [KEY=VAL ...] — the template with blanks filled by made-up values,
# then each KEY=VAL replacing that key's line (the fill of the C1a suite).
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
      -e 's|^SELFHOST_HUB_REGION=$|SELFHOST_HUB_REGION=iad|' \
      -e 's|^SELFHOST_HUB_VM_SIZE=$|SELFHOST_HUB_VM_SIZE=shared-cpu-4x|' \
      -e 's|^SELFHOST_HUB_VM_MEMORY_MB=$|SELFHOST_HUB_VM_MEMORY_MB=8192|' \
      -e 's|^SELFHOST_HUB_VOLUME_GB=$|SELFHOST_HUB_VOLUME_GB=50|' \
      -e "s|^SELFHOST_HUB_SSH_PUBKEY=\$|SELFHOST_HUB_SSH_PUBKEY=$PUBKEY|" \
      "$TPL" > "$f"
  local kv k v
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    awk -v k="$k" -v v="$v" 'BEGIN{FS="="} $1==k{print k "=" v; next} {print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}
# dry <conf> — the real script, a dry-run; OUT, ERR, RC.
dry() {
  OUT=$(bash "$SH" --config "$1" 2>"$T/dry.err"); RC=$?
  ERR=$(cat "$T/dry.err")
}
has() { grep -qxF -- "$1" <<< "$OUT"; }
# fresh <case> — an empty fake Fly account, an empty call log, and a state dir
# whose ledger holds the 7 Cloudflare rows.
fresh() {
  CASE="$1"; ST="$T/$1/state"
  export FLY_CLOUD="$T/$1/cloud" FLY_LOG="$T/$1/calls.log"
  mkdir -p "$FLY_CLOUD/apps" "$FLY_CLOUD/volumes" "$ST"
  : > "$FLY_LOG"
  for row in 'd1 harness-jobs' 'd1 harness-locks' 'kv harness-watchdog' 'r2 acme-backup' 'worker harness-jobs' 'worker harness-locks' 'worker harness-watchdog'; do
    printf 'cloudflare\t%s\t%s\tid-example\t2026-10-04T00:00:00Z\n' "${row% *}" "${row#* }"
  done > "$ST/ledger.tsv"
}
# apply [args...] — the real script with the fixture Fly token and the settings
# file $CONF (default $T/full.conf); OUT, ERR, RC.
apply() {
  OUT=$(FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "${CONF:-$T/full.conf}" --apply --state "$ST" "$@" 2>"$T/$CASE.err"); RC=$?
  ERR=$(cat "$T/$CASE.err")
}
calls_n() { grep -c . "$FLY_LOG"; }
ledger_n() { if [ -f "$ST/ledger.tsv" ]; then grep -c . "$ST/ledger.tsv"; else echo 0; fi; }

# ── S1: the 5 new settings in a dry-run ──────────────────────────────────────
conf "$T/full.conf"; dry "$T/full.conf"
[ "$RC" = 0 ] && ok || bad "S1 a full config is refused: $ERR"
conf "$T/s1b.conf" SELFHOST_HUB_REGION= SELFHOST_HUB_VM_SIZE= SELFHOST_HUB_VM_MEMORY_MB= SELFHOST_HUB_VOLUME_GB= SELFHOST_HUB_SSH_PUBKEY=
dry "$T/s1b.conf"; [ "$RC" = 0 ] && ok || bad "S1 blank new settings refuse a dry-run: $ERR"
for kv in 'SELFHOST_HUB_REGION=IAD' 'SELFHOST_HUB_REGION=iadx' 'SELFHOST_HUB_VM_SIZE=Shared_4x' \
          'SELFHOST_HUB_VM_MEMORY_MB=8g' 'SELFHOST_HUB_VM_MEMORY_MB=0' 'SELFHOST_HUB_VOLUME_GB=-5' \
          'SELFHOST_HUB_SSH_PUBKEY=not-a-key' 'SELFHOST_HUB_SSH_PUBKEY=ssh-ed25519'; do
  conf "$T/s1c.conf" "$kv"; dry "$T/s1c.conf"
  [ "$RC" = 1 ] && grep -qF "${kv%%=*}" <<< "$ERR" && [ -z "$OUT" ] && ok || bad "S1 $kv: rc=$RC ($ERR)"
done
conf "$T/s1g.conf" SELFHOST_HUB_SSH_PUBKEY=not-a-key; dry "$T/s1g.conf"
[ "$RC" = 1 ] && ! grep -qF not-a-key <<< "$ERR" && ok || bad "S1 the refusal prints the key value: $ERR"
conf "$T/s1d.conf" "SELFHOST_HUB_SSH_PUBKEY=\"ssh-rsa AAAAB3NzaC1yc2EfixtureExample== op at acme = laptop\""
sed 's/$/\r/' "$T/s1d.conf" > "$T/s1e.conf"; dry "$T/s1e.conf"
[ "$RC" = 0 ] && ok || bad "S1 a CRLF file with a quoted key and a comment with spaces is refused: $ERR"
conf "$T/s1f.conf" SELFHOST_HUB_REGION=IAD SELFHOST_HUB_VOLUME_GB=x; dry "$T/s1f.conf"
grep -qF SELFHOST_HUB_REGION <<< "$ERR" && grep -qF SELFHOST_HUB_VOLUME_GB <<< "$ERR" && ok || bad "S1 2 bad values are not in 1 refusal: $ERR"

# ── S2: the plan of a Fly hub ────────────────────────────────────────────────
dry "$T/full.conf"
has "RESOURCE fly image acme-hub/base create from=HARNESS_HUB_BOX" && ok || bad "S2 no base image row"
has "RESOURCE fly image acme-hub/hub create from=HARNESS_HUB_BOX" && ok || bad "S2 no hub image row"
has "RESOURCE fly machine acme-hub/hub create from=HARNESS_HUB_BOX" && ok || bad "S2 no machine row"
has "SECRET TS_AUTHKEY_HUB needed-by=fly-hub-machine" && ok || bad "S2 no Tailscale key line"
[ "$(grep '^RESOURCE fly ' <<< "$OUT" | head -5 | cut -d' ' -f3,4 | tr '\n' ',')" = "app acme-hub,volume acme-hub/hub_data,image acme-hub/base,image acme-hub/hub,machine acme-hub/hub," ] && ok || bad "S2 the 5 hub rows are not in the order of work"

# ── S3: a VM hub skips the 5 rows ────────────────────────────────────────────
conf "$T/vm.conf" SELFHOST_HUB=vm SELFHOST_HUB_HOST=hub.acme.example; dry "$T/vm.conf"
[ "$(grep -c '^RESOURCE fly .* skip(hub=fly) ' <<< "$OUT")" = 5 ] && ok || bad "S3 a VM hub does not skip the 5 Fly hub rows"

# ── H1: a clean Fly account, the app row ─────────────────────────────────────
fresh h1; apply
[ "$RC" = 0 ] && ok || bad "H1 rc=$RC, want 0 ($ERR)"
has "RESOURCE fly app acme-hub created from=HARNESS_HUB_BOX" && ok || bad "H1 no created row for the app"
grep -q $'^fly\tapp\tacme-hub\tacme-hub\t[0-9]\{4\}-' "$ST/ledger.tsv" && ok || bad "H1 no ledger line for the app"
grep -qF 'apps create acme-hub --org acme-fly|' "$FLY_LOG" && ok || bad "H1 the create did not carry the app and the org"
grep -qF 'apps list --json --org acme-fly|' "$FLY_LOG" && ok || bad "H1 the lookup is not scoped to the org: $(cat "$FLY_LOG")"
[ "$(cat "$FLY_CLOUD/apps/acme-hub" 2>/dev/null)" = acme-fly ] && ok || bad "H1 the fake account has no app in the org"
grep -q 'pending(C2)' <<< "$OUT" && bad "H1 a row still prints pending(C2)" || ok
[ "$(grep -c '^RESOURCE fly image .* pending(C2b) ' <<< "$OUT")" = 2 ] && ok || bad "H1 the 2 image rows are not pending(C2b)"
has "RESOURCE fly machine acme-hub/hub pending(C2c) from=HARNESS_HUB_BOX" && ok || bad "H1 the machine row is not pending(C2c)"
has "RESOURCE fly app builder-web pending(pool) from=SELFHOST_PROJECTS" && ok || bad "H1 a pool row is not pending(pool)"

# ── H3: an app that exists ───────────────────────────────────────────────────
fresh h3; echo acme-fly > "$FLY_CLOUD/apps/acme-hub"; apply
has "RESOURCE fly app acme-hub exists from=HARNESS_HUB_BOX" && ok || bad "H3 an app that exists is not exists"
grep -q '^apps create' "$FLY_LOG" && bad "H3 a create ran for an app that exists" || ok

# ── H4: what each call got, also with a stale FLY_ACCESS_TOKEN in the shell ──
fresh h4; OUT=$(FLY_ACCESS_TOKEN=fixture-do-not-ship-other FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" < "$T/full.conf" 2>"$T/h4.err"); RC=$?
[ "$(calls_n)" -ge 2 ] && ! grep -v '|token=set|access=same|stdin=/dev/null|under=timeout 120$' "$FLY_LOG" | grep -q . && ok || bad "H4 a call lacked the token, had another access token, had a stdin or ran outside timeout 120: $(cat "$FLY_LOG")"
printf '%s\n' "$OUT" > "$T/h4.out"
grep -qF "$FTOKEN" "$FLY_LOG" "$T/h4.err" "$T/h4.out" && bad "H4 the token is in an argument or in output" || ok
grep -q '^npx\|^wrangler' "$T/forbidden.log" && bad "H4 a run with only Fly work called wrangler" || ok

# ── O1: an app with the hub's name in another org ────────────────────────────
fresh o1; echo other-org > "$FLY_CLOUD/apps/acme-hub"; apply
[ "$RC" = 5 ] && ok || bad "O1 rc=$RC, want 5 ($OUT)"
grep -q '^apps list .*--org acme-fly|' "$FLY_LOG" && ok || bad "O1 the lookup is not scoped to the org: $(cat "$FLY_LOG")"
grep -qF 'fly app acme-hub: create failed (rc 2)' <<< "$ERR" && grep -qF 'Name has already been taken' <<< "$ERR" && ok || bad "O1 the failure does not show the create and Fly's answer: $ERR"
[ "$(ledger_n)" = 7 ] && ! grep -q '^fly' "$ST/ledger.tsv" && ok || bad "O1 an app of another org was recorded: $(grep '^fly' "$ST/ledger.tsv")"
[ "$(cat "$FLY_CLOUD/apps/acme-hub")" = other-org ] && ok || bad "O1 the app of the other org changed"

# ── X1: both providers have work; the Fly token reaches only flyctl ──────────
# npx is a wrapper, first on PATH for this case only: it logs whether the Fly
# token variables are in its environment, then runs the wrangler stub.
. "$(dirname "$0")/lib/selfhost-wrangler-stub.sh" || exit 1
selfhost_wrangler_stub "$T/wstub"
mkdir -p "$T/x1.bin" "$T/npm"
printf '#!/bin/bash\na=unset; [ -n "${FLY_API_TOKEN:-}" ] && a=set\nb=unset; [ -n "${FLY_ACCESS_TOKEN:-}" ] && b=set\necho "fly_api=$a fly_access=$b" >> "%s/x1.npx.log"\nexec %q "$@"\n' "$T" "$T/wstub/npx" > "$T/x1.bin/npx"
chmod +x "$T/x1.bin/npx"; : > "$T/x1.npx.log"
fresh x1; grep -v $'^cloudflare\tkv\t' "$ST/ledger.tsv" > "$T/x1.ledger" && mv "$T/x1.ledger" "$ST/ledger.tsv"
mkdir -p "$T/x1/wcloud/d1" "$T/x1/wcloud/kv" "$T/x1/wcloud/r2"
OUT=$(PATH="$T/x1.bin:$PATH" STUB_CLOUD="$T/x1/wcloud" STUB_LOG="$T/x1/wcalls.log" npm_config_cache="$T/npm" \
  FLY_ACCESS_TOKEN=fixture-do-not-ship-other FLY_API_TOKEN="$FTOKEN" CLOUDFLARE_API_TOKEN=fixture-do-not-ship-cf-token \
  bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/x1.err"); RC=$?; ERR=$(cat "$T/x1.err")
[ "$RC" = 0 ] && has "RESOURCE cloudflare kv harness-watchdog created from=fixed" && ok || bad "X1 rc=$RC, want 0 and the kv row created ($ERR)"
[ "$(grep -c . "$T/x1.npx.log")" -ge 1 ] && ! grep -qv '^fly_api=unset fly_access=unset$' "$T/x1.npx.log" && ok || bad "X1 a wrangler call saw a Fly token: $(cat "$T/x1.npx.log")"
[ "$(calls_n)" -ge 1 ] && ! grep -v '|token=set|access=same|' "$FLY_LOG" | grep -q . && ok || bad "X1 a flyctl call lacked the token: $(cat "$FLY_LOG")"

# ── P1: no Fly token ─────────────────────────────────────────────────────────
fresh p1; OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/p1.err"); RC=$?; ERR=$(cat "$T/p1.err")
[ "$RC" = 4 ] && [ -z "$OUT" ] && [ "$(calls_n)" = 0 ] && [ "$(ledger_n)" = 7 ] && ok || bad "P1 rc=$RC out=$OUT calls=$(calls_n)"
grep -qxF '  FLY_API_TOKEN is not set in the environment' <<< "$ERR" && ok || bad "P1 the refusal does not name the token: $ERR"
grep -qF CLOUDFLARE_API_TOKEN <<< "$ERR" && bad "P1 a run with no Cloudflare work asks for the Cloudflare token" || ok

# ── P2, P3: a PATH with no flyctl, or with no jq ─────────────────────────────
# pathrun <case> <PATH> — the real script with the Fly token and that PATH.
pathrun() {
  OUT=$(PATH="$2" FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/$1.err"); RC=$?
  ERR=$(cat "$T/$1.err")
}
mkdir -p "$T/p2.bin" "$T/p2b.bin" "$T/p3.bin"
for t in bash dirname sed awk date cat mkdir tr tail grep head jq timeout rm mktemp env; do
  ln -s "$(command -v "$t")" "$T/p2.bin/$t"; ln -s "$(command -v "$t")" "$T/p2b.bin/$t"
  [ "$t" = jq ] || ln -s "$(command -v "$t")" "$T/p3.bin/$t"
done
ln -s "$T/stubs/flyctl" "$T/p2b.bin/fly"; ln -s "$T/stubs/flyctl" "$T/p3.bin/flyctl"
fresh p2; pathrun p2 "$T/p2.bin"
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "P2 no flyctl: rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF '  flyctl is not on PATH (the Fly rows run through it)' <<< "$ERR" && ok || bad "P2 the refusal does not name flyctl: $ERR"
fresh p2b; pathrun p2b "$T/p2b.bin"
[ "$RC" = 0 ] && has "RESOURCE fly app acme-hub created from=HARNESS_HUB_BOX" && ok || bad "P2b fly with no flyctl: rc=$RC, want 0 and a created app ($ERR)"
fresh p3; pathrun p3 "$T/p3.bin"
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "P3 no jq: rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF '  jq is not on PATH (the Fly lookups read JSON with it)' <<< "$ERR" && ok || bad "P3 the refusal does not name jq: $ERR"

# ── P5, P6: the preflight per provider ───────────────────────────────────────
fresh p5; grep -v $'^cloudflare\tkv\t' "$ST/ledger.tsv" > "$T/p5.ledger" && mv "$T/p5.ledger" "$ST/ledger.tsv"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/p5.err"); RC=$?; ERR=$(cat "$T/p5.err")
[ "$RC" = 4 ] && [ "$(grep -c 'refused' <<< "$ERR")" = 1 ] && ok || bad "P5 rc=$RC, want 4 and 1 refusal ($ERR)"
grep -qF CLOUDFLARE_API_TOKEN <<< "$ERR" && grep -qF FLY_API_TOKEN <<< "$ERR" && ok || bad "P5 the refusal does not name both tokens: $ERR"
fresh p6; grep -v $'^cloudflare\tkv\t' "$ST/ledger.tsv" > "$T/p6.ledger" && mv "$T/p6.ledger" "$ST/ledger.tsv"
printf 'fly\tapp\tacme-hub\tacme-hub\t2026-10-04T00:00:00Z\nfly\tvolume\tacme-hub/hub_data\tvol_example\t2026-10-04T00:00:00Z\n' >> "$ST/ledger.tsv"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/p6.err"); RC=$?; ERR=$(cat "$T/p6.err")
[ "$RC" = 4 ] && grep -qF CLOUDFLARE_API_TOKEN <<< "$ERR" && ok || bad "P6 rc=$RC, want 4 naming the Cloudflare token ($ERR)"
grep -qF FLY_API_TOKEN <<< "$ERR" && bad "P6 a run with no Fly work asks for the Fly token" || ok

# ── F1 to F3: a Fly call fails ───────────────────────────────────────────────
fresh f1; echo 'apps list' > "$FLY_CLOUD/garbage"; apply
[ "$RC" = 5 ] && ok || bad "F1 rc=$RC, want 5 ($ERR)"
grep -qF 'fly app acme-hub: lookup failed (rc 2)' <<< "$ERR" && ok || bad "F1 the failure does not name the lookup: $ERR"
grep -q '^apps create' "$FLY_LOG" && bad "F1 a lookup that cannot read tried a create" || ok
[ "$(ledger_n)" = 7 ] && grep -q '^SUMMARY .* failed=1 ' <<< "$OUT" && ok || bad "F1 ledger has $(ledger_n) lines, summary: $(grep '^SUMMARY' <<< "$OUT")"
fresh f2; echo 'apps list' > "$FLY_CLOUD/ratelimit"; apply
[ "$RC" = 5 ] && grep -qF 'lookup failed (rc 75)' <<< "$ERR" && ok || bad "F2 rc=$RC, want 5 and rc 75 ($ERR)"
grep -qxF '  Fly answered: rate limited' <<< "$ERR" && ok || bad "F2 the detail does not say rate limited: $ERR"
fresh f3; echo 'apps create' > "$FLY_CLOUD/fail"; apply
[ "$RC" = 5 ] && grep -qF 'fly app acme-hub: create failed (rc 2)' <<< "$ERR" && ok || bad "F3 rc=$RC, want 5 at create ($ERR)"
grep -qF 'token=***' <<< "$ERR" && ok || bad "F3 the tool output is not shown with the token masked: $ERR"
grep -qF "$FTOKEN" <<< "$OUT$ERR" && bad "F3 the token value is in the output" || ok
[ "$(ledger_n)" = 7 ] && ok || bad "F3 ledger has $(ledger_n) lines, want 7"
rm "$FLY_CLOUD/fail"; apply
[ "$RC" = 0 ] && has "RESOURCE fly app acme-hub created from=HARNESS_HUB_BOX" && [ "$(ledger_n)" = 8 ] && ok || bad "F3 resume: rc=$RC, ledger has $(ledger_n) lines ($ERR)"

[ -s "$T/forbidden.log" ] && bad "a forbidden command ran: $(head -3 "$T/forbidden.log")" || ok
echo "selfhost-install-apply-fly-hub.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
