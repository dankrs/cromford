#!/bin/bash
# tests/selfhost-install-apply-fly-image.bh-4081-test.sh — BH-4081 slice C2b:
# the hub image rows (fly-hub-image-base, fly-hub-image). This file holds the
# cases of the pins file: its template, its reader and the preflight that
# refuses a bad pins file, or a tree that cannot build the images, before any
# call. The pins file is hub-image.pins in the folder of the settings file.
# Every case drives the real script. `flyctl` is the PATH stub of
# tests/lib/selfhost-fly-stub.sh over a fake Fly account in the scratch dir.
# Each apply case starts with the 7 Cloudflare rows in the ledger. No case
# reaches a network: wrangler, gh, curl, wget, npx, npm and git are PATH stubs
# that must never be called. No value of a pins file is ever printed.
#
#   N1  the template: its names are bake_dep_names + claude_code codex pnpm,
#       each once, in that order; every value is blank; no line has a digit
#       after `=`
#   N2  a pins file with 12 valid lines: rc 0, no line of stderr names the pins file
#   N3  a copy of the template, not filled in: rc 4, 0 flyctl calls, 12 lines
#       "the value of <name> is not x.y.z", 1 header line "--apply refused"
#   N4  1 file with 7 problems: rc 4, 0 calls, the ledger still has 7 lines,
#       each problem has its text with its line number, and no value is printed
#   N5  no pins file: rc 4, the text names the path and the template
#   N6  the valid file with CRLF, a byte order mark, trailing blanks, comment
#       lines and blank lines: rc 0
#   N7  the settings file and the pins file in a folder with a space: rc 0 with
#       an absolute --config, and rc 0 with `cd` there and `--config ./selfhost.conf`
#   N8  both image rows are in the ledger and there is no pins file: rc 0.
#       A VM hub and no pins file: rc 0
#   N9  a tree whose bin/lib/bake-deps.sh has 1 more manifest row: rc 4, that
#       name has no line
#   N10 a tree with no fly/hub/entrypoint.sh: rc 4 names it. A tree whose
#       fly/hub/entrypoint.sh has CRLF line ends: rc 4, "has CRLF line ends"
#   N11 a blank Fly token and a bad pins file: 1 message names both problems
#
# N2, N6 and N7 also seed the app and the volume, in the ledger and in the fake
# account, and assert rc 0 and the stderr text only, not a call count.
#
# Run: HARNESS_TEST_SANDBOX=1 bash tests/selfhost-install-apply-fly-image.bh-4081-test.sh
set -uo pipefail
. "$(dirname "$0")/lib/scratch.sh" || exit 1
REPO=$(cd "$(dirname "$0")/.." && pwd)
SH="$REPO/bin/selfhost-install.sh"
TPL="$REPO/env-templates/selfhost.conf.example"
PINS_TPL="$REPO/env-templates/selfhost-hub-image.pins.example"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
unset CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID FLY_API_TOKEN FLY_ACCESS_TOKEN
FTOKEN=fixture-do-not-ship-fly-token
PUBKEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIfixtureDoNotShipExampleKeyOnly fixture@example'
. "$REPO/bin/lib/bake-deps.sh" || exit 1
NAMES="$(bake_dep_names | tr '\n' ' ')claude_code codex pnpm"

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
# then each KEY=VAL replacing that key's line (the fill of the C2a suite).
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
has() { grep -qxF -- "$1" <<< "$OUT"; }
# fresh <case> — the folder $T/<case> with the settings file $D/selfhost.conf
# (the pins file goes next to it, as $P), an empty fake Fly account, an empty
# call log, and a state dir whose ledger holds the 7 Cloudflare rows.
fresh() {
  CASE="$1"; D="$T/$1"; ST="$D/state"; P="$D/hub-image.pins"
  export FLY_CLOUD="$D/cloud" FLY_LOG="$D/calls.log"
  mkdir -p "$FLY_CLOUD/apps" "$FLY_CLOUD/volumes" "$ST"
  : > "$FLY_LOG"
  conf "$D/selfhost.conf"
  for row in 'd1 harness-jobs' 'd1 harness-locks' 'kv harness-watchdog' 'r2 acme-backup' 'worker harness-jobs' 'worker harness-locks' 'worker harness-watchdog'; do
    printf 'cloudflare\t%s\t%s\tid-example\t2026-10-04T00:00:00Z\n' "${row% *}" "${row#* }"
  done > "$ST/ledger.tsv"
}
# hub_seeded — the app and the volume, in the ledger and in the fake account.
hub_seeded() {
  echo acme-fly > "$FLY_CLOUD/apps/acme-hub"; mkdir -p "$FLY_CLOUD/volumes/acme-hub"
  printf 'hub_data\nfixture\n' > "$FLY_CLOUD/volumes/acme-hub/1"
  printf 'fly\tapp\tacme-hub\tacme-hub\t2026-10-04T00:00:00Z\nfly\tvolume\tacme-hub/hub_data\tvol_fixture_1\t2026-10-04T00:00:00Z\n' >> "$ST/ledger.tsv"
}
# pins_valid <file> — 12 valid lines, 1 per pin name, made-up versions.
pins_valid() {
  local nm j=0
  for nm in $NAMES; do j=$((j+1)); echo "$nm=1.2.$j"; done > "$1"
}
# apply [args...] — the real script ($SH) with the fixture Fly token and the
# settings file $D/selfhost.conf; OUT, ERR, RC.
apply() {
  OUT=$(FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$D/selfhost.conf" --apply --state "$ST" "$@" 2>"$D/err"); RC=$?
  ERR=$(cat "$D/err")
}
calls_n() { grep -c . "$FLY_LOG"; }
ledger_n() { if [ -f "$ST/ledger.tsv" ]; then grep -c . "$ST/ledger.tsv"; else echo 0; fi; }

# ── N1: the template ─────────────────────────────────────────────────────────
if [ -f "$PINS_TPL" ]; then
  got=$(grep -v '^#' "$PINS_TPL" | grep . | sed 's/=.*//' | tr '\n' ' ')
  [ "$got" = "$NAMES " ] && ok || bad "N1 the template names are '$got', want '$NAMES '"
  [ "$(grep -v '^#' "$PINS_TPL" | grep . | grep -cv '^[a-z0-9_]*=$')" = 0 ] && ok || bad "N1 a template line has a value"
  grep -q '=.*[0-9]' "$PINS_TPL" && bad "N1 a template line has a digit after =: $(grep '=.*[0-9]' "$PINS_TPL")" || ok
  [ "$(grep -c '^#' "$PINS_TPL")" -gt 12 ] && ok || bad "N1 the template has no header and no comment per name"
else
  bad "N1 there is no template $PINS_TPL"
fi

# ── N2: a valid pins file ────────────────────────────────────────────────────
fresh n2; hub_seeded; pins_valid "$P"; apply
[ "$RC" = 0 ] && ok || bad "N2 rc=$RC, want 0 ($ERR)"
grep -qF "$P" <<< "$ERR" && bad "N2 stderr names the pins file: $ERR" || ok

# ── N3: the template, not filled in ──────────────────────────────────────────
fresh n3; cp "$PINS_TPL" "$P" 2>/dev/null; apply
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "N3 rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
[ "$(grep -c "^  $P line [0-9]*: the value of [a-z0-9_]* is not x.y.z (3 numbers with dots, no leading v)$" <<< "$ERR")" = 12 ] && ok || bad "N3 want 12 'is not x.y.z' lines: $ERR"
for nm in $NAMES; do
  grep -qF ": the value of $nm is not x.y.z" <<< "$ERR" && ok || bad "N3 no 'is not x.y.z' line for $nm"
done
[ "$(grep -c -- '--apply refused' <<< "$ERR")" = 1 ] && ok || bad "N3 want 1 header line: $ERR"

# ── N4: 1 file with 7 problems ───────────────────────────────────────────────
fresh n4; pins_valid "$P"
{
  grep -v '^pnpm=' "$P" | sed -e 's/^gh=.*/gh=v2.1.0/' -e 's/^bun=.*/bun=1.90/' -e 's/^rtk=.*/rtk=latest/'
  echo 'zig=1.2.3'
  echo 'node=1.2.9'
  echo 'fixture-do-not-ship-junk'
} > "$D/p.tmp" && mv "$D/p.tmp" "$P"
ln_of() { grep -n -- "$1" "$P" | tail -1 | cut -d: -f1; }
apply
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && [ "$(ledger_n)" = 7 ] && ok || bad "N4 rc=$RC calls=$(calls_n) ledger=$(ledger_n), want 4, 0 and 7 ($ERR)"
for want in \
  "$P line $(ln_of '^zig='): zig is not a pin name" \
  "$P line $(ln_of '^node='): node is set twice" \
  "$P line $(ln_of '^gh='): the value of gh is not x.y.z (3 numbers with dots, no leading v)" \
  "$P line $(ln_of '^bun='): the value of bun is not x.y.z (3 numbers with dots, no leading v)" \
  "$P line $(ln_of '^rtk='): the value of rtk is not x.y.z (3 numbers with dots, no leading v)" \
  "$P line $(ln_of 'junk'): no name=x.y.z form" \
  "$P: pnpm has no line"; do
  grep -qxF -- "  $want" <<< "$ERR" && ok || bad "N4 no line '$want': $ERR"
done
[ "$(grep -c "^  $P" <<< "$ERR")" = 7 ] && ok || bad "N4 want 7 problems of the pins file: $ERR"
for v in v2.1.0 1.90 latest junk; do
  grep -qF -- "$v" <<< "$ERR" && bad "N4 stderr holds the value $v: $ERR" || ok
done

# ── N5: no pins file ─────────────────────────────────────────────────────────
fresh n5; apply
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "N5 rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF "  $P is absent (the hub image rows need it; copy env-templates/selfhost-hub-image.pins.example)" <<< "$ERR" && ok || bad "N5 the refusal does not name the path and the template: $ERR"

# ── N6: CRLF, a byte order mark, trailing blanks, comments, blank lines ──────
fresh n6; hub_seeded; pins_valid "$D/p.lf"
{
  printf '\357\273\277# the pins of the acme hub\n\n'
  j=0
  while IFS= read -r l; do
    j=$((j+1))
    case "$j" in 1) printf '%s  \t\n' "$l" ;; 2) printf '\n# a comment\n%s \n' "$l" ;; *) printf '%s\n' "$l" ;; esac
  done < "$D/p.lf"
  printf '   \n'
} | sed 's/$/\r/' > "$P"
apply
[ "$RC" = 0 ] && ok || bad "N6 rc=$RC, want 0 ($ERR)"
grep -qF "$P" <<< "$ERR" && bad "N6 stderr names the pins file: $ERR" || ok
# N6b: the byte order mark is dropped on line 1 only, when line 1 is a pin.
fresh n6b; hub_seeded; pins_valid "$D/p.lf"; { printf '\357\273\277'; cat "$D/p.lf"; } > "$P"; apply
[ "$RC" = 0 ] && ok || bad "N6b a byte order mark before the first pin: rc=$RC, want 0 ($ERR)"

# ── N7: a folder with a space ────────────────────────────────────────────────
fresh 'n7/my install'; hub_seeded; pins_valid "$P"; apply
[ "$RC" = 0 ] && ok || bad "N7 an absolute --config in a folder with a space: rc=$RC, want 0 ($ERR)"
OUT=$(cd "$D" && FLY_API_TOKEN="$FTOKEN" bash "$SH" --config ./selfhost.conf --apply --state "$ST" 2>"$D/err.rel"); RC=$?
[ "$RC" = 0 ] && ok || bad "N7 --config ./selfhost.conf from that folder: rc=$RC, want 0 ($(cat "$D/err.rel"))"

# ── N8: the pins file is read only when an image row has work ────────────────
fresh n8; hub_seeded
printf 'fly\timage\tacme-hub/base\tregistry.fly.io/acme-hub:base-example\t2026-10-04T00:00:00Z\nfly\timage\tacme-hub/hub\tregistry.fly.io/acme-hub:hub-example\t2026-10-04T00:00:00Z\n' >> "$ST/ledger.tsv"
apply
[ "$RC" = 0 ] && ok || bad "N8 the 2 image rows are recorded and there is no pins file: rc=$RC, want 0 ($ERR)"
fresh n8b; conf "$D/selfhost.conf" SELFHOST_HUB=vm SELFHOST_HUB_HOST=hub.acme.example; apply
[ "$RC" = 0 ] && [ "$(calls_n)" = 0 ] && ok || bad "N8b a VM hub with no pins file: rc=$RC calls=$(calls_n), want 0 and 0 ($ERR)"

# ── N9, N10: a tree that cannot build the images ─────────────────────────────
# mk_tree <dir> — a scratch copy of the tree: the installer with its libs, the
# catalog, and the 4 files the image rows are built from.
mk_tree() {
  scratch_install_closure bin/selfhost-install.sh "$1" >/dev/null || return 1
  mkdir -p "$1/catalog" "$1/fly/hub" "$1/bin/lib"
  cp -R "$REPO/catalog/selfhost" "$1/catalog/selfhost"
  cp "$REPO/bin/lib/bake-deps.sh" "$1/bin/lib/bake-deps.sh"
  cp "$REPO/fly/Dockerfile" "$1/fly/Dockerfile"
  cp "$REPO/fly/hub/Dockerfile" "$REPO/fly/hub/entrypoint.sh" "$1/fly/hub/"
}
fresh n9; pins_valid "$P"; mk_tree "$D/tree" || exit 1
sed 's/^flyctl FLYCTL_VERSION flyctl$/&\nzig ZIG_VERSION -/' "$REPO/bin/lib/bake-deps.sh" > "$D/tree/bin/lib/bake-deps.sh"
grep -qx 'zig ZIG_VERSION -' "$D/tree/bin/lib/bake-deps.sh" && ok || bad "N9 setup: the tree has no zig row"
SH="$D/tree/bin/selfhost-install.sh"; apply; SH="$REPO/bin/selfhost-install.sh"
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "N9 rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF "  $P: zig has no line" <<< "$ERR" && ok || bad "N9 the refusal does not say that zig has no line: $ERR"
fresh n10; pins_valid "$P"; mk_tree "$D/tree" || exit 1; rm "$D/tree/fly/hub/entrypoint.sh"
SH="$D/tree/bin/selfhost-install.sh"; apply; SH="$REPO/bin/selfhost-install.sh"
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "N10 no entrypoint: rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF '  fly/hub/entrypoint.sh is absent (the hub image rows are built from it)' <<< "$ERR" && ok || bad "N10 the refusal does not name the absent entrypoint: $ERR"
fresh n10b; pins_valid "$P"; mk_tree "$D/tree" || exit 1
sed 's/$/\r/' "$REPO/fly/hub/entrypoint.sh" > "$D/tree/fly/hub/entrypoint.sh"
SH="$D/tree/bin/selfhost-install.sh"; apply; SH="$REPO/bin/selfhost-install.sh"
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && ok || bad "N10b a CRLF entrypoint: rc=$RC calls=$(calls_n), want 4 and 0 ($ERR)"
grep -qxF '  fly/hub/entrypoint.sh has CRLF line ends (build the hub image from a checkout with LF line ends)' <<< "$ERR" && ok || bad "N10b the refusal does not say has CRLF line ends: $ERR"

# ── N11: no Fly token and a bad pins file, in 1 message ──────────────────────
fresh n11; pins_valid "$P"; echo 'zig=1.2.3' >> "$P"
OUT=$(bash "$SH" --config "$D/selfhost.conf" --apply --state "$ST" 2>"$D/err"); RC=$?; ERR=$(cat "$D/err")
[ "$RC" = 4 ] && [ "$(calls_n)" = 0 ] && [ "$(grep -c 'refused' <<< "$ERR")" = 1 ] && ok || bad "N11 rc=$RC calls=$(calls_n), want 4, 0 and 1 refusal ($ERR)"
grep -qxF '  FLY_API_TOKEN is not set in the environment' <<< "$ERR" && grep -qxF "  $P line 13: zig is not a pin name" <<< "$ERR" && ok || bad "N11 the refusal does not name both problems: $ERR"

[ -s "$T/forbidden.log" ] && bad "a forbidden command ran: $(head -3 "$T/forbidden.log")" || ok
echo "selfhost-install-apply-fly-image.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
