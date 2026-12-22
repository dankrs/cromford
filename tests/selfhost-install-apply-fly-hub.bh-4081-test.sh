#!/bin/bash
# tests/selfhost-install-apply-fly-hub.bh-4081-test.sh — BH-4081 slice C2a:
# the 3 Fly hub rows the plan adds (fly-hub-image-base, fly-hub-image,
# fly-hub-machine) and the 5 hub settings the installer reads
# (SELFHOST_HUB_REGION, _VM_SIZE, _VM_MEMORY_MB, _VOLUME_GB, _SSH_PUBKEY).
# Every case drives the real script. No case reaches a network: wrangler, gh,
# curl, wget, npx, npm, git, fly and flyctl are PATH stubs that must never be
# called.
#
#   S1  the 5 new settings: blank is allowed, a bad form is refused, all
#       refusals come in 1 message, the key value is never printed
#   S2  the plan of a Fly hub: 5 hub rows in the order of work, the Tailscale key
#   S3  a VM hub skips the 5 Fly hub rows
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
for t in wrangler gh curl wget npx npm git fly flyctl; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/forbidden.log"\nexit 0\n' "$t" "$T" > "$T/stubs/$t"
  chmod +x "$T/stubs/$t"
done
: > "$T/forbidden.log"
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

[ -s "$T/forbidden.log" ] && bad "a forbidden command ran: $(head -3 "$T/forbidden.log")" || ok
echo "selfhost-install-apply-fly-hub.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
