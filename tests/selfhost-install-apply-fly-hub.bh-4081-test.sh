#!/bin/bash
# tests/selfhost-install-apply-fly-hub.bh-4081-test.sh — BH-4081 slice C2a:
# the 3 Fly hub rows the plan adds (fly-hub-image-base, fly-hub-image,
# fly-hub-machine) and the 5 hub settings the installer reads
# (SELFHOST_HUB_REGION, _VM_SIZE, _VM_MEMORY_MB, _VOLUME_GB, _SSH_PUBKEY), and
# the Fly path of --apply: the preflight per provider, the hub app row and the
# hub volume row.
# Every case drives the real script. `flyctl` is the PATH stub of
# tests/lib/selfhost-fly-stub.sh over a fake Fly account in the scratch dir.
# Each apply case starts with the 7 Cloudflare rows in the ledger. The S cases
# are dry-runs with the full catalog. The apply cases run with a catalog that
# has no fly-hub-image-base and no fly-hub-image row (SELFHOST_CATALOG), because
# tests/selfhost-install-apply-fly-image.bh-4081-test.sh owns the 2 hub image
# rows; only V4 runs with the full catalog, so it still proves that a VM hub
# skips the 5 Fly hub rows. No case
# reaches a network: wrangler, gh, curl, wget, npx, npm and git are PATH stubs
# that must never be called. Only X1 puts a wrapper npx first on PATH, over the
# wrangler stub of tests/lib/selfhost-wrangler-stub.sh.
#
#   S1  the 5 new settings: blank is allowed, a bad form is refused, all
#       refusals come in 1 message, the key value is never printed
#   S2  the plan of a Fly hub: 5 hub rows in the order of work, the Tailscale key
#   S3  a VM hub skips the 5 Fly hub rows
#   S4  HARNESS_HUB_BOX that is the name of a pool app (builder-<project>) is
#       refused in a dry-run
#   S5  HARNESS_HUB_BOX that starts with - is refused in a dry-run
#   H1  a clean Fly account: the app is created in the org and recorded; the
#       other Fly rows print pending(C2c), pending(pool); no row prints
#       pending(C2a) or pending(C2b)
#   H3  an app that exists is `exists`, with no create
#   V1  a clean Fly account: the app and the volume are created; the volume
#       create carries the size, the region, the machine size and the memory
#   V2  the same command again: 0 calls, the ledger is the same, no token
#   V3  2 volumes named hub_data exist: the row is `exists` with the first id
#   V4  a VM hub with no Fly token: the 5 rows are skip(hub=fly), 0 calls
#   H4  rc 0 and 5 calls with the volume create; each call had the token as
#       both variables, no stdin, under timeout 120;
#       the token is in no argument and no output; no wrangler call. The run
#       gets a stdin that is a file, so only the installer's redirect gives
#       flyctl /dev/null
#   O1  an app with the hub's name in another org is not adopted: the lookup
#       is scoped to FLY_ORG, the create fails, nothing is recorded
#   X1  both providers have work: wrangler (npx) sees no Fly token, also not a
#       FLY_TOKEN the shell exported; flyctl does
#   P1  no Fly token: rc 4, 0 calls; no Cloudflare token is asked for
#   P2  no flyctl and no fly: rc 4 (P2b: `fly` alone is enough)
#   P3  no jq: rc 4 (P3b: the Fly rows and the jobs worker need jq, and the
#       refusal names jq once)
#   P4  the volume row has work and 4 settings are blank: rc 4, 0 calls, 1
#       refusal names the 4 (P4b: no refusal when the volume is recorded)
#   P5  both providers have work and no token is set: 1 refusal names both tokens
#   P6  only Cloudflare has work: the refusal does not ask for the Fly token
#   F1  a lookup that cannot read: rc 5, no create; the failure says that
#       flyctl printed no error text
#   F2  a rate limit: rc 5, the detail says so
#   F3  a create that fails: rc 5, the token is masked; the same command then works
#       (F3b: a create with no error text is not called an unreadable list)
#   F4  a volume create that fails: rc 5, the app is recorded; the same command
#       then creates the volume (F4b: a create that ends at the time limit,
#       rc 124, says to look at the volume list and not to run the command again)
#   F5  the id lookup after the volume create fails: rc 5, nothing recorded for
#       the volume; the failure says to check `fly volumes list` before a rerun
#       and not to run the same command again; the same command then finds it
#       as `exists` (F5b: the list is read and does not show the volume, rc 1)
#   F6  a volume lookup that cannot read: rc 5, no create
#   D1  the guide, the template and --help say what apply builds now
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

# ── S4, S5: 2 hub names that are refused ─────────────────────────────────────
conf "$T/s4.conf" HARNESS_HUB_BOX=builder-web; dry "$T/s4.conf"
[ "$RC" = 1 ] && [ -z "$OUT" ] && grep -qxF '  HARNESS_HUB_BOX=builder-web is also the name of the build-pool app of project web; pick another name' <<< "$ERR" && ok || bad "S4 a hub named after a pool app: rc=$RC ($ERR)"
conf "$T/s5.conf" HARNESS_HUB_BOX=-acme-hub; dry "$T/s5.conf"
[ "$RC" = 1 ] && [ -z "$OUT" ] && grep -qxF '  HARNESS_HUB_BOX=-acme-hub must not start with -' <<< "$ERR" && ok || bad "S5 a hub name that starts with -: rc=$RC ($ERR)"

# The apply cases run with a catalog that has no fly-hub-image-base and no
# fly-hub-image row: tests/selfhost-install-apply-fly-image.bh-4081-test.sh
# owns the 2 hub image rows and their pins file. V4 runs with the full catalog.
grep -vE $'^(fly-hub-image-base|fly-hub-image)\t' "$REPO/catalog/selfhost/resources.tsv" > "$T/catalog.tsv"
export SELFHOST_CATALOG="$T/catalog.tsv"

# ── H1: a clean Fly account, the app row ─────────────────────────────────────
fresh h1; apply
[ "$RC" = 0 ] && ok || bad "H1 rc=$RC, want 0 ($ERR)"
has "RESOURCE fly app acme-hub created from=HARNESS_HUB_BOX" && ok || bad "H1 no created row for the app"
grep -q $'^fly\tapp\tacme-hub\tacme-hub\t[0-9]\{4\}-' "$ST/ledger.tsv" && ok || bad "H1 no ledger line for the app"
grep -qF 'apps create acme-hub --org acme-fly|' "$FLY_LOG" && ok || bad "H1 the create did not carry the app and the org"
grep -qF 'apps list --json --org acme-fly|' "$FLY_LOG" && ok || bad "H1 the lookup is not scoped to the org: $(cat "$FLY_LOG")"
[ "$(cat "$FLY_CLOUD/apps/acme-hub" 2>/dev/null)" = acme-fly ] && ok || bad "H1 the fake account has no app in the org"
grep -q 'pending(C2)' <<< "$OUT" && bad "H1 a row still prints pending(C2)" || ok
grep -q 'pending(C2a)' <<< "$OUT" && bad "H1 a row still prints pending(C2a)" || ok
grep -q 'pending(C2b)' <<< "$OUT" && bad "H1 a row prints pending(C2b)" || ok
has "RESOURCE fly machine acme-hub/hub pending(C2c) from=HARNESS_HUB_BOX" && ok || bad "H1 the machine row is not pending(C2c)"
has "RESOURCE fly app builder-web pending(pool) from=SELFHOST_PROJECTS" && ok || bad "H1 a pool row is not pending(pool)"

# ── H3: an app that exists ───────────────────────────────────────────────────
fresh h3; echo acme-fly > "$FLY_CLOUD/apps/acme-hub"; apply
[ "$RC" = 0 ] && ok || bad "H3 rc=$RC, want 0 ($ERR)"
has "RESOURCE fly app acme-hub exists from=HARNESS_HUB_BOX" && ok || bad "H3 an app that exists is not exists"
grep -q $'^fly\tapp\tacme-hub\tacme-hub\t[0-9]\{4\}-' "$ST/ledger.tsv" && ok || bad "H3 no ledger line for the app"
grep -q '^apps create' "$FLY_LOG" && bad "H3 a create ran for an app that exists" || ok

# ── V1: a clean Fly account, both rows ───────────────────────────────────────
fresh v1; apply
[ "$RC" = 0 ] && [ -z "$ERR" ] && ok || bad "V1 rc=$RC ($ERR)"
has "RESOURCE fly volume acme-hub/hub_data created from=HARNESS_HUB_BOX" && ok || bad "V1 no created row for the volume"
grep -q $'^fly\tvolume\tacme-hub/hub_data\tvol_fixture_1\t' "$ST/ledger.tsv" && ok || bad "V1 no ledger line with the volume id"
grep -qF 'volumes create hub_data -a acme-hub --size 50 -r iad --vm-size shared-cpu-4x --vm-memory 8192 -y|' "$FLY_LOG" && ok || bad "V1 the create did not carry the size, the region, the machine size and the memory: $(grep '^volumes create' "$FLY_LOG")"
grep -q '^volumes create.*|under=timeout 120$' "$FLY_LOG" && ok || bad "V1 the volume create ran outside timeout 120"
nres=$(grep -c '^RESOURCE ' <<< "$OUT")
has "SUMMARY resources=$nres created=2 deployed=0 exists=0 recorded=7 skipped=5 pending=8 failed=0 live_calls=5 writes=2" && ok || bad "V1 summary: $(grep '^SUMMARY' <<< "$OUT")"
[ "$(grep $'^fly\t' "$ST/ledger.tsv" | cut -f5 | sort -u | grep -c .)" = 1 ] && ok || bad "V1 the 2 lines of the run do not share 1 time"

# ── V2: the same command again ───────────────────────────────────────────────
cp "$ST/ledger.tsv" "$T/v1.ledger"; : > "$FLY_LOG"
OUT=$(bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/v2.err"); RC=$?
[ "$RC" = 0 ] && [ "$(calls_n)" = 0 ] && cmp -s "$ST/ledger.tsv" "$T/v1.ledger" && ok || bad "V2 a rerun made $(calls_n) calls or changed the ledger (rc=$RC, $(cat "$T/v2.err"))"
grep -q ' recorded=9 ' <<< "$OUT" && ok || bad "V2 the 2 Fly rows are not recorded"

# ── V3: 2 volumes named hub_data exist ───────────────────────────────────────
fresh v3; echo acme-fly > "$FLY_CLOUD/apps/acme-hub"; mkdir -p "$FLY_CLOUD/volumes/acme-hub"
printf 'hub_data\nfixture\n' > "$FLY_CLOUD/volumes/acme-hub/1"; printf 'hub_data\nfixture\n' > "$FLY_CLOUD/volumes/acme-hub/2"
apply
[ "$RC" = 0 ] && has "RESOURCE fly volume acme-hub/hub_data exists from=HARNESS_HUB_BOX" && ok || bad "V3 rc=$RC, a volume that exists is not exists ($ERR)"
grep -q $'^fly\tvolume\tacme-hub/hub_data\tvol_fixture_1\t' "$ST/ledger.tsv" && ok || bad "V3 the ledger id is not the first volume's: $(grep '^fly' "$ST/ledger.tsv")"
grep -q '^volumes create' "$FLY_LOG" && bad "V3 a create ran for a volume that exists" || ok

# ── V4: a VM hub with no Fly token ───────────────────────────────────────────
# FTOKEN= for this call only: apply passes an empty FLY_API_TOKEN, which the
# installer reads as no token.
fresh v4; CONF="$T/vm.conf"; SELFHOST_CATALOG= FTOKEN= apply; CONF=""
[ "$RC" = 0 ] && [ "$(calls_n)" = 0 ] && ok || bad "V4 rc=$RC calls=$(calls_n), want 0 and 0 ($ERR)"
[ "$(grep -c '^RESOURCE fly .* skip(hub=fly) ' <<< "$OUT")" = 5 ] && ok || bad "V4 a VM hub does not skip the 5 Fly hub rows"
has "RESOURCE vm host hub.acme.example pending(vm) from=SELFHOST_HUB_HOST" && ok || bad "V4 the VM row is not pending(vm): $(grep '^RESOURCE vm' <<< "$OUT")"

# ── H4: what each call got, also with a stale FLY_ACCESS_TOKEN in the shell ──
fresh h4; OUT=$(FLY_ACCESS_TOKEN=fixture-do-not-ship-other FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$T/full.conf" --apply --state "$ST" < "$T/full.conf" 2>"$T/h4.err"); RC=$?
[ "$RC" = 0 ] && [ "$(calls_n)" = 5 ] && grep -q '^volumes create ' "$FLY_LOG" && ok || bad "H4 rc=$RC calls=$(calls_n), want 0 and 5 with a volume create ($(cat "$T/h4.err"))"
[ "$(grep -vc '|token=set|access=same|stdin=/dev/null|under=timeout 120$' "$FLY_LOG")" = 0 ] && ok || bad "H4 a call lacked the token, had another access token, had a stdin or ran outside timeout 120: $(cat "$FLY_LOG")"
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

# ── X1: both providers have work; the Fly token is set only on the flyctl command ──────────
# npx is a wrapper, first on PATH for this case only: it logs whether the Fly
# token variables are in its environment, then runs the wrangler stub. The
# shell exports a stale FLY_TOKEN, which the installer must unset.
. "$(dirname "$0")/lib/selfhost-wrangler-stub.sh" || exit 1
selfhost_wrangler_stub "$T/wstub"
mkdir -p "$T/x1.bin" "$T/npm"
printf '#!/bin/bash\na=unset; [ -n "${FLY_API_TOKEN:-}" ] && a=set\nb=unset; [ -n "${FLY_ACCESS_TOKEN:-}" ] && b=set\nc=unset; [ -n "${FLY_TOKEN:-}" ] && c=set\necho "fly_api=$a fly_access=$b fly_token=$c" >> "%s/x1.npx.log"\nexec %q "$@"\n' "$T" "$T/wstub/npx" > "$T/x1.bin/npx"
chmod +x "$T/x1.bin/npx"; : > "$T/x1.npx.log"
fresh x1; grep -v $'^cloudflare\tkv\t' "$ST/ledger.tsv" > "$T/x1.ledger" && mv "$T/x1.ledger" "$ST/ledger.tsv"
mkdir -p "$T/x1/wcloud/d1" "$T/x1/wcloud/kv" "$T/x1/wcloud/r2"
OUT=$(PATH="$T/x1.bin:$PATH" STUB_CLOUD="$T/x1/wcloud" STUB_LOG="$T/x1/wcalls.log" npm_config_cache="$T/npm" \
  FLY_ACCESS_TOKEN=fixture-do-not-ship-other FLY_API_TOKEN="$FTOKEN" CLOUDFLARE_API_TOKEN=fixture-do-not-ship-cf-token \
  FLY_TOKEN=fixture-do-not-ship-stale bash "$SH" --config "$T/full.conf" --apply --state "$ST" 2>"$T/x1.err"); RC=$?; ERR=$(cat "$T/x1.err")
[ "$RC" = 0 ] && has "RESOURCE cloudflare kv harness-watchdog created from=fixed" && ok || bad "X1 rc=$RC, want 0 and the kv row created ($ERR)"
[ "$(grep -c . "$T/x1.npx.log")" -ge 1 ] && ! grep -qv '^fly_api=unset fly_access=unset fly_token=unset$' "$T/x1.npx.log" && ok || bad "X1 a wrangler call saw a Fly token: $(cat "$T/x1.npx.log")"
[ "$(calls_n)" -ge 1 ] && [ "$(grep -vc '|token=set|access=same|' "$FLY_LOG")" = 0 ] && ok || bad "X1 a flyctl call lacked the token: $(cat "$FLY_LOG")"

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
fresh p3b; grep -v $'^cloudflare\tworker\tharness-jobs\t' "$ST/ledger.tsv" > "$T/p3b.ledger" && mv "$T/p3b.ledger" "$ST/ledger.tsv"
pathrun p3b "$T/p3.bin"
[ "$RC" = 4 ] && [ "$(grep -c 'jq is not on PATH' <<< "$ERR")" = 1 ] && ok || bad "P3b the refusal does not name jq once: rc=$RC ($ERR)"

# ── P4: the volume row has work and its 4 settings are blank ─────────────────
conf "$T/p4.conf" SELFHOST_HUB_REGION= SELFHOST_HUB_VOLUME_GB= SELFHOST_HUB_VM_SIZE= SELFHOST_HUB_VM_MEMORY_MB=
fresh p4; CONF="$T/p4.conf"; apply; CONF=""
[ "$RC" = 4 ] && [ -z "$OUT" ] && [ "$(calls_n)" = 0 ] && [ ! -e "$FLY_CLOUD/apps/acme-hub" ] && ok || bad "P4 rc=$RC out=$OUT calls=$(calls_n), want 4, no output, 0 calls and no app ($ERR)"
want=""
for k in SELFHOST_HUB_REGION SELFHOST_HUB_VOLUME_GB SELFHOST_HUB_VM_SIZE SELFHOST_HUB_VM_MEMORY_MB; do
  want+="  $k is blank (the hub volume needs it)"$'\n'
done
[ "$(grep -c 'refused' <<< "$ERR")" = 1 ] && [ "$(grep '^  ' <<< "$ERR")"$'\n' = "$want" ] && ok || bad "P4 the refusal is not 1 message with the 4 blank settings in order: $ERR"
# P4b: the volume is recorded, so the 4 settings are not needed.
fresh p4b; printf 'fly\tvolume\tacme-hub/hub_data\tvol_example\t2026-10-04T00:00:00Z\n' >> "$ST/ledger.tsv"
CONF="$T/p4.conf"; apply; CONF=""
[ "$RC" = 0 ] && ok || bad "P4b a recorded volume still needs the 4 settings: rc=$RC ($ERR)"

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
grep -qxF '  flyctl printed no error text; the call ran into its time limit, or its answer was not a JSON list' <<< "$ERR" && ok || bad "F1 a failure with no error text names no cause: $ERR"
[ "$(ledger_n)" = 7 ] && grep -q '^SUMMARY .* failed=1 ' <<< "$OUT" && ok || bad "F1 ledger has $(ledger_n) lines, summary: $(grep '^SUMMARY' <<< "$OUT")"
fresh f2; echo 'apps list' > "$FLY_CLOUD/ratelimit"; apply
[ "$RC" = 5 ] && grep -qF 'lookup failed (rc 75)' <<< "$ERR" && ok || bad "F2 rc=$RC, want 5 and rc 75 ($ERR)"
grep -qxF '  Fly answered: rate limited' <<< "$ERR" && ok || bad "F2 the detail does not say rate limited: $ERR"
grep -q '^apps create' "$FLY_LOG" && bad "F2 a rate-limited lookup tried a create" || ok
[ "$(ledger_n)" = 7 ] && ok || bad "F2 ledger has $(ledger_n) lines, want 7"
fresh f3; echo 'apps create' > "$FLY_CLOUD/fail"; apply
[ "$RC" = 5 ] && grep -qF 'fly app acme-hub: create failed (rc 2)' <<< "$ERR" && ok || bad "F3 rc=$RC, want 5 at create ($ERR)"
grep -qF 'token=***' <<< "$ERR" && ok || bad "F3 the tool output is not shown with the token masked: $ERR"
grep -qF "$FTOKEN" <<< "$OUT$ERR" && bad "F3 the token value is in the output" || ok
[ "$(ledger_n)" = 7 ] && ok || bad "F3 ledger has $(ledger_n) lines, want 7"
rm "$FLY_CLOUD/fail"; apply
[ "$RC" = 0 ] && has "RESOURCE fly app acme-hub created from=HARNESS_HUB_BOX" && [ "$(ledger_n)" = 9 ] && ok || bad "F3 resume: rc=$RC, ledger has $(ledger_n) lines ($ERR)"
fresh f3b; printf 'apps create\n1\n' > "$FLY_CLOUD/silent"; apply
grep -qxF '  flyctl printed no error text; the call may have run into its time limit' <<< "$ERR" && ok || bad "F3b a create with no error text gets the wrong cause: $ERR"

# ── F4 to F6: a volume call fails ────────────────────────────────────────────
fresh f4; echo 'volumes create' > "$FLY_CLOUD/fail"; apply
[ "$RC" = 5 ] && grep -qF 'fly volume acme-hub/hub_data: create failed' <<< "$ERR" && ok || bad "F4 rc=$RC, want 5 at the volume create ($ERR)"
grep -q $'^fly\tapp\tacme-hub\tacme-hub\t' "$ST/ledger.tsv" && [ "$(ledger_n)" = 8 ] && ok || bad "F4 the app is not recorded alone: ledger has $(ledger_n) lines"
grep -q '^SUMMARY .* created=1 .* failed=1 ' <<< "$OUT" && ok || bad "F4 summary: $(grep '^SUMMARY' <<< "$OUT")"
rm "$FLY_CLOUD/fail"; apply
[ "$RC" = 0 ] && has "RESOURCE fly app acme-hub recorded from=HARNESS_HUB_BOX" && has "RESOURCE fly volume acme-hub/hub_data created from=HARNESS_HUB_BOX" && [ "$(ledger_n)" = 9 ] && ok || bad "F4 resume: rc=$RC, ledger has $(ledger_n) lines ($ERR)"
fresh f4b; printf 'volumes create\n124\n' > "$FLY_CLOUD/silent"; apply
[ "$RC" = 5 ] && grep -qF 'hub_data: create failed (rc 124)' <<< "$ERR" && grep -qF 'Look at `fly volumes list -a acme-hub` before you run apply again' <<< "$ERR" && ok || bad "F4b rc=$RC, a create at the time limit does not say what to check ($ERR)"
grep -qF 'run the same command again' <<< "$ERR" && bad "F4b the failure says to run the same command again: $ERR" || ok
fresh f5; printf 'volumes list\n2\n' > "$FLY_CLOUD/failnth"; apply
[ "$RC" = 5 ] && grep -qF 'fly volume acme-hub/hub_data: id lookup failed' <<< "$ERR" && ok || bad "F5 rc=$RC, want 5 at the id lookup ($ERR)"
grep -q $'^fly\tvolume\t' "$ST/ledger.tsv" && bad "F5 a volume with no id lookup was recorded" || ok
grep -qF '`fly volumes list -a acme-hub` must show hub_data' <<< "$ERR" && grep -qF 'creates a second billed volume' <<< "$ERR" && ok || bad "F5 the failure does not say what to check before a rerun: $ERR"
grep -qF 'run the same command again' <<< "$ERR" && bad "F5 the failure says to run the same command again: $ERR" || ok
rm "$FLY_CLOUD/failnth"; apply
[ "$RC" = 0 ] && has "RESOURCE fly volume acme-hub/hub_data exists from=HARNESS_HUB_BOX" && grep -q $'^fly\tvolume\tacme-hub/hub_data\tvol_fixture_1\t' "$ST/ledger.tsv" && ok || bad "F5 resume: rc=$RC, the volume is not exists with its id ($ERR)"
fresh f5b; printf 'volumes list\n2\n' > "$FLY_CLOUD/emptynth"; apply
[ "$RC" = 5 ] && grep -qF 'fly volume acme-hub/hub_data: id lookup failed (rc 1)' <<< "$ERR" && ok || bad "F5b rc=$RC, want 5 at the id lookup with rc 1 ($ERR)"
grep -qF '`fly volumes list -a acme-hub` must show hub_data' <<< "$ERR" && grep -qF 'creates a second billed volume' <<< "$ERR" && ok || bad "F5b the failure does not say what to check before a rerun: $ERR"
grep -qF 'flyctl printed no error text' <<< "$ERR" && bad "F5b a list that was read is called unreadable: $ERR" || ok
grep -q $'^fly\tvolume\t' "$ST/ledger.tsv" && bad "F5b a volume with no id was recorded" || ok
fresh f6; echo 'volumes list' > "$FLY_CLOUD/garbage"; apply
[ "$RC" = 5 ] && grep -qF 'fly volume acme-hub/hub_data: lookup failed (rc 2)' <<< "$ERR" && ok || bad "F6 rc=$RC, want 5 and lookup failed (rc 2) ($ERR)"
grep -q '^volumes create' "$FLY_LOG" && bad "F6 a lookup that cannot read tried a create" || ok

# ── D1: the guide, the template and the script say what apply builds now ─────
G="$REPO/docs/SELF-HOST.md"
grep -qF 'FLY_API_TOKEN' "$G" && grep -qF 'flyctl' "$G" && ok || bad "D1 the guide does not name the Fly token and flyctl"
for k in SELFHOST_HUB_REGION SELFHOST_HUB_VM_SIZE SELFHOST_HUB_VM_MEMORY_MB SELFHOST_HUB_VOLUME_GB SELFHOST_HUB_SSH_PUBKEY; do
  grep -qF "$k" "$G" && ok || bad "D1 the guide does not name $k"
done
grep -qF 'pending(C2b)' "$G" && grep -qF 'pending(C2c)' "$G" && ok || bad "D1 the guide does not say which hub rows are not built"
grep -qF 'catalog/fly-prices.json' "$G" && ok || bad "D1 the guide does not say where the price of a size comes from"
bash "$SH" --help | grep -qF 'FLY_API_TOKEN' && ok || bad "D1 --help does not name the Fly token"
bash "$SH" --help | tail -1 | grep -q '^Exit: ' && ok || bad "D1 --help does not end at the Exit line"
grep -qF 'FLY_API_TOKEN' "$TPL" && ok || bad "D1 the template header does not name the Fly token"
[ -s "$T/forbidden.log" ] && bad "a forbidden command ran: $(head -3 "$T/forbidden.log")" || ok
echo "selfhost-install-apply-fly-hub.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
