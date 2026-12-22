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
#   N7  the settings file and the pins file in a folder with a space, a fresh
#       state per run: the hub image is created with an absolute --config from
#       the suite's own working folder, and with `cd` there and
#       `--config ./selfhost.conf` or `--config selfhost.conf`
#   N8  both image rows are in the ledger and there is no pins file: rc 0.
#       A VM hub and no pins file: rc 0
#   N9  a tree whose bin/lib/bake-deps.sh has 1 more manifest row: rc 4, that
#       name has no line
#   N10 a tree with no fly/hub/entrypoint.sh: rc 4 names it. A tree whose
#       fly/hub/entrypoint.sh has CRLF line ends: rc 4, "has CRLF line ends"
#   N11 a blank Fly token and a bad pins file: 1 message names both problems
#   N12 a tree whose bin/lib/bake-deps.sh is empty: rc 4, "gives no pin name",
#       and no line of the pins file
#   N13 a pins path that is a directory: rc 4, "cannot be read"
#   N14 a tree with no bin/lib/bake-deps.sh and no pins file: rc 4, 1 problem,
#       and it names bin/lib/bake-deps.sh
#
# The B cases build the base image (fly image acme-hub/base) from a scratch copy
# of the tree ($BT). The stub's deploy saves the Dockerfile it got.
#   B1  a clean account: the row is created, its ledger id is the image ref;
#       the deploy line has the flags, the 10 build arguments of the pins, the
#       token in its environment only, no stdin, under timeout --foreground 3600
#   B2  the Dockerfile the build got has no project block, no bake-flyctl
#       block and no /root/.fly/bin; it keeps bake-node and cli-pin-verify
#   B3  the tree is the same byte for byte after B1, and $TMPDIR is empty
#   B4  4 fly/Dockerfile defects of the bake-flyctl block, and an unclosed
#       project block: rc 5 at copy, no deploy, no image ledger line
#   B5  a deploy that fails: rc 5 at build, the token is masked; the same
#       command then creates the row
#   B6  no image line: rc 5 at push check, the build output stays above the
#       cause. An image line with another tag: rc 5, that line is in stderr.
#       The image line on stderr: created
#   B7  the progress line, with the time limit, comes before the summary
#   B8  a manifest with 1 more row and its pin: 11 build arguments
#   B9  a build that runs into its time limit (rc 124): rc 5, the limit is named
#   B10 the build pushes and the ledger write fails: rc 5, the cause names the ref
#
# The U cases build the hub image (fly image acme-hub/hub) FROM the base id of
# the ledger. U1, U5, U6 and U8 are the run of B1.
#   U1  both image rows are created; the hub id has the stamp of the base id;
#       the hub deploy has the hub context, timeout --foreground 1800 and exactly 3 build
#       arguments; the context holds the 2 files of fly/hub/; no pending(C2b)
#   U2  the base row in the ledger: 1 deploy, FROM that id
#   U3  the hub build fails: the base line only; the same command builds the hub
#   U4  no base row in the catalog and no base line: rc 5 at ids, 0 deploys
#   U5  the same command after U1: 0 calls, no token and no pins file
#   U6  the token is in no call and no output of U1, B5 and U3
#   U7  a VM hub: the 5 hub rows print skip(hub=fly)
#   U8  the tree is the same byte for byte after U1 (B3)
#   U9  a third image row <hub>/x: rc 5 at ids, "apply has no build", 0 deploys
#   D1  the guide, --help, the template and the catalog header name the pins
#       file or the hub images; the guide has pending(C2c) and no pending(C2b);
#       OPERATOR-SETUP.md does not say that apply builds no hub image
#
# N2, N6 and N7 also seed the app and the volume, in the ledger and in the fake
# account. N2 and N6 assert rc 0 and the stderr text only, N7 rc 0 and the
# created hub image line. None of them asserts a call count.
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
  mkdir -p "$FLY_CLOUD/apps" "$FLY_CLOUD/volumes" "$FLY_CLOUD/builds" "$ST"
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
in_tree() { local s="$SH"; SH="$1/bin/selfhost-install.sh"; apply; SH="$s"; }  # in_tree <tree> — apply from that tree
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
# A fresh state per run, so each run has image rows to build and reads the pins file.
for cf in "$T/n7/my install/selfhost.conf" ./selfhost.conf selfhost.conf; do
  fresh 'n7/my install'; hub_seeded; pins_valid "$P"
  wd="$D"; [ "${cf#/}" = "$cf" ] || wd=.   # the absolute form runs from the suite's own folder
  OUT=$(cd "$wd" && FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$cf" --apply --state "$ST" 2>"$D/err"); RC=$?
  [ "$RC" = 0 ] && has "RESOURCE fly image acme-hub/hub created from=HARNESS_HUB_BOX" && ok || bad "N7 --config $cf in a folder with a space: rc=$RC, want 0 and the hub image created ($(cat "$D/err"))"
done

# ── N8: the pins file is read only when an image row has work ────────────────
fresh n8; hub_seeded
printf 'fly\timage\tacme-hub/base\tregistry.fly.io/acme-hub:base-example\t2026-10-04T00:00:00Z\nfly\timage\tacme-hub/hub\tregistry.fly.io/acme-hub:hub-example\t2026-10-04T00:00:00Z\n' >> "$ST/ledger.tsv"
apply
[ "$RC" = 0 ] && ok || bad "N8 the 2 image rows are recorded and there is no pins file: rc=$RC, want 0 ($ERR)"
fresh n8b; conf "$D/selfhost.conf" SELFHOST_HUB=vm SELFHOST_HUB_HOST=hub.acme.example; apply
[ "$RC" = 0 ] && [ "$(calls_n)" = 0 ] && ok || bad "N8b a VM hub with no pins file: rc=$RC calls=$(calls_n), want 0 and 0 ($ERR)"
[ "$(grep -c '^RESOURCE fly .* skip(hub=fly) ' <<< "$OUT")" = 5 ] && has "RESOURCE fly image acme-hub/hub skip(hub=fly) from=HARNESS_HUB_BOX" && ok || bad "U7 want the 5 hub rows skip(hub=fly): $OUT"

# ── N9, N10: a tree that cannot build the images ─────────────────────────────
# mk_tree <dir> — a scratch copy of the tree: the installer with its libs, the
# catalog, bin/lib/bake-deps.sh and fly/, which the image rows are built from.
mk_tree() {
  scratch_install_closure bin/selfhost-install.sh "$1" >/dev/null || return 1
  mkdir -p "$1/catalog" "$1/bin/lib"
  cp -R "$REPO/catalog/selfhost" "$1/catalog/selfhost"
  cp "$REPO/bin/lib/bake-deps.sh" "$1/bin/lib/bake-deps.sh"
  cp -R "$REPO/fly" "$1/"
}
fresh n9; pins_valid "$P"; mk_tree "$D/tree" || exit 1; N9T="$D/tree"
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

# ── N12-N14: a manifest with no name, a pins path that is a directory ────────
fresh n12; pins_valid "$P"; mk_tree "$D/tree" || exit 1; NT="$D/tree"; : > "$NT/bin/lib/bake-deps.sh"; in_tree "$NT"
[ "$RC" = 4 ] && grep -qxF '  bin/lib/bake-deps.sh gives no pin name (the hub image rows are built from it)' <<< "$ERR" && ok || bad "N12 an empty bake-deps.sh: rc=$RC ($ERR)"
grep -qF "$P" <<< "$ERR" && bad "N12 the pins file was read: $ERR" || ok
fresh n13; mkdir "$P"; apply
[ "$RC" = 4 ] && grep -qxF "  $P cannot be read" <<< "$ERR" && ! grep -qF 'is absent' <<< "$ERR" && ok || bad "N13 a pins path that is a directory: rc=$RC ($ERR)"
fresh n14; rm "$NT/bin/lib/bake-deps.sh"; in_tree "$NT"
[ "$RC" = 4 ] && [ "$(grep -c '^  ' <<< "$ERR")" = 1 ] && grep -qxF '  bin/lib/bake-deps.sh is absent (the hub image rows are built from it)' <<< "$ERR" && ok || bad "N14 no bake-deps.sh and no pins file: rc=$RC, want 4 and 1 problem that names bake-deps.sh ($ERR)"

# ── B1-B3: the base image from a clean account ───────────────────────────────
BT="$T/bt"; mk_tree "$BT" || exit 1
tree_sum() { (cd "$BT" && find . -type f -exec cksum {} + | sort); }
pv() { sed -n "s/^$1=//p" "$P"; }
deploy_args() { DL=$(grep "^deploy .* --image-label ${1:-base}-" "$FLY_LOG"); DA="${DL%%|*}"; }  # deploy_args [base|hub]
nargs() { grep -o -- '--build-arg ' <<< "$DA" | grep -c .; }
before=$(tree_sum)
fresh b1; pins_valid "$P"; in_tree "$BT"; deploy_args
[ "$RC" = 0 ] && has "RESOURCE fly image acme-hub/base created from=HARNESS_HUB_BOX" && ok || bad "B1 rc=$RC, want 0 and the row created ($OUT $ERR)"
ref=$(awk -F'\t' '$1 == "fly" && $2 == "image" && $3 == "acme-hub/base" { print $4 }' "$ST/ledger.tsv")
[[ "$ref" =~ ^registry\.fly\.io/acme-hub:base-[0-9]{8}T[0-9]{6}Z$ ]] && ok || bad "B1 the ledger id is '$ref'"
grep -qE '^SUMMARY resources=[0-9]+ created=4 deployed=0 exists=0 recorded=7 skipped=5 pending=8 failed=0 live_calls=7 writes=4$' <<< "$OUT" && ok || bad "B1 the summary: $(grep '^SUMMARY' <<< "$OUT")"
for p in ' --app acme-hub ' ' --build-only --push --remote-only ' " --image-label ${ref##*:} "; do
  [[ "$DA" == *"$p"* ]] && ok || bad "B1 the deploy line has no '$p': $DL"
done
re=' --dockerfile [^ ]*/hub-image/fly/Dockerfile\.hub-base '
[[ "$DA" =~ $re ]] && [[ "${DA##* }" == */hub-image/fly ]] && ok || bad "B1 the Dockerfile or the context of the deploy: $DA"
[[ "$DL" == *'|token=set|access=same|stdin=/dev/null|under=timeout --foreground 3600' ]] && ok || bad "B1 the deploy ran with: $DL"
[ "$(nargs)" = 10 ] && ok || bad "B1 want 10 --build-arg: $DA"
while read -r nm arg _; do
  [ "$nm" = flyctl ] || { [[ "$DA" == *" --build-arg $arg=$(pv "$nm") "* ]] && ok || bad "B1 no --build-arg $arg with the pin of $nm: $DA"; }
done <<< "$(bake_deps)"
[[ "$DA" == *" --build-arg CLAUDE_CODE_VERSION=$(pv claude_code) --build-arg CODEX_VERSION=$(pv codex) "* ]] && ok || bad "B1 no CLI pins: $DA"
for p in FLYCTL_VERSION PNPM_VERSION WARM_ --build-secret; do [[ "$DA" == *"$p"* ]] && bad "B1 the deploy line holds $p" || ok; done
grep -qF -- "$FTOKEN" "$FLY_LOG" && bad "B1 the token is in an argument" || ok
grep -qF -- "$FTOKEN" <<< "$OUT$ERR" && bad "B1 the token is in the output" || ok
R="$FLY_CLOUD/builds/base.Dockerfile"
[ -s "$R" ] && ! grep -q '^# >>> project-' "$R" && ! grep -qF -e bake-flyctl -e /root/.fly/bin "$R" && ok || bad "B2 the render keeps a project block, bake-flyctl or /root/.fly/bin"
grep -qxF '# >>> bake-node' "$R" && grep -qxF '# >>> cli-pin-verify' "$R" && ok || bad "B2 the render lost bake-node or cli-pin-verify"
[ "$before" = "$(tree_sum)" ] && ok || bad "B3 U8 the apply changed the tree"
[ -z "$(ls -A "$TMPDIR")" ] && ok || bad "B3 \$TMPDIR is not empty: $(ls -A "$TMPDIR")"
grep -qxF "selfhost-install: fly image acme-hub/base: the build runs on Fly's remote builder (limit 3600 s); apply prints nothing until it ends" <<< "$ERR" && ok || bad "B7 no progress line: $ERR"
# ── U1: the hub image of the same run ────────────────────────────────────────
has "RESOURCE fly image acme-hub/hub created from=HARNESS_HUB_BOX" && has "RESOURCE fly machine acme-hub/hub pending(C2c) from=HARNESS_HUB_BOX" && ok || bad "U1 the hub image is not created or the machine is not pending(C2c): $OUT"
grep -qF 'pending(C2b)' <<< "$OUT" && bad "U1 a row prints pending(C2b): $OUT" || ok
href=$(awk -F'\t' '$1 == "fly" && $2 == "image" && $3 == "acme-hub/hub" { print $4 }' "$ST/ledger.tsv")
[[ "$href" =~ ^registry\.fly\.io/acme-hub:hub-[0-9]{8}T[0-9]{6}Z$ ]] && [ "${href##*:hub-}" = "${ref##*:base-}" ] && ok || bad "U1 the hub ledger id is '$href' (base '$ref')"
deploy_args hub; re=' --dockerfile [^ ]*/hub-image/ctx/fly/hub/Dockerfile '
[[ "$DA" =~ $re ]] && [[ "${DA##* }" == */hub-image/ctx ]] && [[ "$DL" == *'|under=timeout --foreground 1800' ]] && ok || bad "U1 the hub deploy: $DL"
[ "$(nargs)" = 3 ] && [[ "$DA" == *" --build-arg HUB_BASE_IMAGE=$ref --build-arg FLYCTL_VERSION=$(pv flyctl) --build-arg PNPM_VERSION=$(pv pnpm) "* ]] && ok || bad "U1 want the 3 hub build arguments: $DA"
[ "$(cat "$FLY_CLOUD/builds/hub.files" 2>/dev/null)" = $'fly/hub/Dockerfile\nfly/hub/entrypoint.sh' ] && ok || bad "U1 the hub context: $(cat "$FLY_CLOUD/builds/hub.files" 2>/dev/null)"
[ "$(grep -c "the build runs on Fly's remote builder" <<< "$ERR")" = 2 ] && grep -qxF "selfhost-install: fly image acme-hub/hub: the build runs on Fly's remote builder (limit 1800 s); apply prints nothing until it ends" <<< "$ERR" && ok || bad "U1 want 1 progress line per build: $ERR"
# ── U5: the same command again, with no token and no pins file ──────────────
n=$(calls_n); rm -f "$P"
OUT=$(bash "$BT/bin/selfhost-install.sh" --config "$D/selfhost.conf" --apply --state "$ST" 2>"$D/err"); RC=$?
[ "$RC" = 0 ] && [ "$(calls_n)" = "$n" ] && has "RESOURCE fly image acme-hub/hub recorded from=HARNESS_HUB_BOX" && ok || bad "U5 rc=$RC calls=$(calls_n) (was $n), want 0 and no call ($(cat "$D/err"))"

# ── B4: a bad bake-flyctl block, or an unclosed project block ───────────────
for v in noclose nomarker twice after unclosed; do
  case "$v" in
    unclosed) cat "$REPO/fly/Dockerfile"; echo '# >>> project-x' ;;
    noclose)  sed '/^# <<< bake-flyctl$/d' "$REPO/fly/Dockerfile" ;;
    nomarker) sed '/^# [<>]\{3\} bake-flyctl$/d' "$REPO/fly/Dockerfile" ;;
    twice)    cat "$REPO/fly/Dockerfile"; sed -n '/^# >>> bake-flyctl$/,/^# <<< bake-flyctl$/p' "$REPO/fly/Dockerfile" ;;
    after)    cat "$REPO/fly/Dockerfile"; echo 'ENV PATH=/root/.fly/bin:$PATH' ;;
  esac > "$BT/fly/Dockerfile"
  want='fly/Dockerfile does not hold exactly 1 "# >>> bake-flyctl" line with 1 "# <<< bake-flyctl" line after it'
  [ "$v" != after ] || want='fly/Dockerfile names /root/.fly/bin outside its bake-flyctl block, and fly/hub/Dockerfile refuses a base that has a flyctl there'
  [ "$v" != unclosed ] || want='fly/Dockerfile: the project blocks cannot be cut'
  fresh "b4$v"; pins_valid "$P"; in_tree "$BT"
  [ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: copy failed (rc 1)' <<< "$ERR" && grep -qxF "  $want" <<< "$ERR" && ok || bad "B4 $v: rc=$RC ($ERR)"
  { grep -q '^deploy ' "$FLY_LOG" || grep -q $'^fly\timage\t' "$ST/ledger.tsv"; } && bad "B4 $v: a deploy ran or an image was recorded" || ok
done
cp "$REPO/fly/Dockerfile" "$BT/fly/Dockerfile"

# ── B5, B6: a deploy that fails, an output with no image line ────────────────
fresh b5; pins_valid "$P"; echo deploy > "$FLY_CLOUD/fail"; in_tree "$BT"
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: build failed' <<< "$ERR" && grep -qF 'token=***' <<< "$ERR" && ok || bad "B5 rc=$RC, want 5 at build with the token masked ($ERR)"
grep -qF -- "$FTOKEN" <<< "$OUT$ERR" && bad "B5 U6 the token is in the output" || ok
grep -qF -- "$FTOKEN" "$FLY_LOG" && bad "B5 U6 the token is in an argument" || ok
grep -q $'^fly\timage\t' "$ST/ledger.tsv" && bad "B5 a failed build was recorded" || ok
rm "$FLY_CLOUD/fail"; in_tree "$BT"
[ "$RC" = 0 ] && has "RESOURCE fly image acme-hub/base created from=HARNESS_HUB_BOX" && ok || bad "B5 the same command again: rc=$RC ($ERR)"
fresh b6; pins_valid "$P"; echo deploy > "$FLY_CLOUD/noimage"; in_tree "$BT"
re='^  the build ended with rc 0 and its output has no "image: registry\.fly\.io/acme-hub:base-[0-9]*T[0-9]*Z" line; nothing was recorded$'
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: push check failed (rc 1)' <<< "$ERR" && grep -q "$re" <<< "$ERR" && ok || bad "B6 no image line: rc=$RC, want 5 at push check ($ERR)"
grep -qxF '  --> Building image done' <<< "$ERR" && grep -q "$re" <<< "$(tail -1 <<< "$ERR")" && ok || bad "B6 the build output is not kept above the cause: $ERR"
grep -q 'push check failed (rc 1); .*; read the lines below before you run any command again$' <<< "$ERR" && ok || bad "B6 the failure line does not say to read the lines below: $ERR"
grep -q $'^fly\timage\t' "$ST/ledger.tsv" && bad "B6 an image with no image line was recorded" || ok
fresh b6c; pins_valid "$P"; echo deployment-example > "$FLY_CLOUD/imgtag"; in_tree "$BT"
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: push check failed (rc 1)' <<< "$ERR" && grep -qxF '  image: registry.fly.io/acme-hub:deployment-example' <<< "$ERR" && ok || bad "B6 an image line with another tag: rc=$RC, want 5 at push check and that line in stderr ($ERR)"
grep -q $'^fly\timage\t' "$ST/ledger.tsv" && bad "B6 an image with another tag was recorded" || ok
fresh b6b; pins_valid "$P"; : > "$FLY_CLOUD/imgstderr"; in_tree "$BT"
[ "$RC" = 0 ] && has "RESOURCE fly image acme-hub/base created from=HARNESS_HUB_BOX" && ok || bad "B6 the image line on stderr: rc=$RC ($ERR)"

# ── B7: the progress line comes before the summary ───────────────────────────
fresh b7; hub_seeded; pins_valid "$P"
ALL=$(FLY_API_TOKEN="$FTOKEN" bash "$BT/bin/selfhost-install.sh" --config "$D/selfhost.conf" --apply --state "$ST" 2>&1)
lp=$(grep -n "fly image acme-hub/base: the build runs on Fly's remote builder (limit 3600 s)" <<< "$ALL" | cut -d: -f1)
ls_=$(grep -n '^SUMMARY ' <<< "$ALL" | cut -d: -f1)
[ -n "$lp" ] && [ -n "$ls_" ] && [ "$lp" -lt "$ls_" ] && ok || bad "B7 the progress line is not before the summary: $ALL"

# ── B8: 1 more manifest row and its pin ──────────────────────────────────────
fresh b8; pins_valid "$P"; echo 'zig=1.2.3' >> "$P"; in_tree "$N9T"; deploy_args
[ "$RC" = 0 ] && [[ "$DA" == *" --build-arg ZIG_VERSION=1.2.3 "* ]] && [ "$(nargs)" = 11 ] && ok || bad "B8 rc=$RC, want 0 and 11 --build-arg with ZIG_VERSION ($DA $ERR)"

# ── B9: a build that runs into its time limit ────────────────────────────────
fresh b9; pins_valid "$P"; printf 'deploy\n124\n' > "$FLY_CLOUD/silent"; in_tree "$BT"
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: build failed (rc 124)' <<< "$ERR" && grep -qxF '  The build ran into its time limit of 3600 s. A rerun starts a new build.' <<< "$ERR" && ok || bad "B9 rc=$RC, want 5 at build with the limit named ($ERR)"
grep -q $'^fly\timage\t' "$ST/ledger.tsv" && bad "B9 a build that ran into its limit was recorded" || ok

# ── B10: the build pushes the image and the ledger write fails ───────────────
# A catalog of the base row only, and a ledger path that is a folder (R4 of the C1a suite).
fresh b10; pins_valid "$P"; echo acme-fly > "$FLY_CLOUD/apps/acme-hub"; rm "$ST/ledger.tsv"; mkdir "$ST/ledger.tsv"
awk -F'\t' '/^#/ || $1 == "fly-hub-image-base"' "$REPO/catalog/selfhost/resources.tsv" > "$D/resources.tsv"
OUT=$(SELFHOST_CATALOG="$D/resources.tsv" FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$D/selfhost.conf" --apply --state "$ST" 2>"$D/err"); RC=$?; ERR=$(cat "$D/err")
re='^  flyctl built and pushed registry\.fly\.io/acme-hub:base-[0-9]{8}T[0-9]{6}Z, and the ledger has no line for it; the next run builds it again$'
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/base: ledger write failed (rc 1)' <<< "$ERR" && grep -qE "$re" <<< "$ERR" && ok || bad "B10 rc=$RC, want 5 at ledger write with the ref named ($ERR)"

# ── U2-U4, U6: the hub row on its own ────────────────────────────────────────
deploys() { grep -c '^deploy ' "$FLY_LOG"; }
fresh u2; hub_seeded; pins_valid "$P"; b0=registry.fly.io/acme-hub:base-20261004T000000Z
printf 'fly\timage\tacme-hub/base\t%s\t2026-10-04T00:00:00Z\n' "$b0" >> "$ST/ledger.tsv"; in_tree "$BT"; deploy_args hub
[ "$RC" = 0 ] && [ "$(deploys)" = 1 ] && [[ "$DA" == *" --build-arg HUB_BASE_IMAGE=$b0 "* ]] && ok || bad "U2 rc=$RC deploys=$(deploys), want 0 and 1 deploy FROM $b0 ($DL $ERR)"
fresh u3; pins_valid "$P"; printf 'deploy\n2\n' > "$FLY_CLOUD/failnth"; in_tree "$BT"; U6O="$OUT$ERR"
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/hub: build failed (rc 1)' <<< "$ERR" && ok || bad "U3 rc=$RC, want 5 at the hub build ($ERR)"
[ "$(grep -c $'^fly\timage\t' "$ST/ledger.tsv")" = 1 ] && grep -q $'^fly\timage\tacme-hub/base\t' "$ST/ledger.tsv" && ok || bad "U3 the ledger: $(cat "$ST/ledger.tsv")"
in_tree "$BT"; U6O+="$OUT$ERR"
[ "$RC" = 0 ] && [ "$(deploys)" = 3 ] && [[ "$(grep '^deploy ' "$FLY_LOG" | tail -1)" == *' --image-label hub-'* ]] && ok || bad "U3 the same command again: rc=$RC deploys=$(deploys), want 0 and 1 more, the hub build ($ERR)"
{ grep -qF -- "$FTOKEN" <<< "$U6O" || grep -qF -- "$FTOKEN" "$FLY_LOG"; } && bad "U3 U6 the token is in an argument or the output" || ok
grep -v $'^fly-hub-image-base\t' "$REPO/catalog/selfhost/resources.tsv" > "$BT/catalog/selfhost/resources.tsv"
fresh u4; pins_valid "$P"; in_tree "$BT"
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/hub: ids failed (rc 1)' <<< "$ERR" && grep -qxF '  the ledger has no line for fly image acme-hub/base' <<< "$ERR" && [ "$(deploys)" = 0 ] && ok || bad "U4 rc=$RC deploys=$(deploys), want 5 at ids and 0 deploys ($ERR)"
cp "$REPO/catalog/selfhost/resources.tsv" "$BT/catalog/selfhost/resources.tsv"

# ── U9: an image row that apply has no build for ─────────────────────────────
fresh u9; hub_seeded; pins_valid "$P"
awk -F'\t' '$1 == "fly-hub-image-base" { print "fly-hub-image-x\tfly\timage\t${HARNESS_HUB_BOX}/x\tHARNESS_HUB_BOX\thub=fly\tFLY_API_TOKEN\tA row with no build." } { print }' \
  "$REPO/catalog/selfhost/resources.tsv" > "$D/resources.tsv"
OUT=$(SELFHOST_CATALOG="$D/resources.tsv" FLY_API_TOKEN="$FTOKEN" bash "$SH" --config "$D/selfhost.conf" --apply --state "$ST" 2>"$D/err"); RC=$?; ERR=$(cat "$D/err")
[ "$RC" = 5 ] && grep -qF 'fly image acme-hub/x: ids failed (rc 1)' <<< "$ERR" && grep -qxF '  apply has no build for the image row acme-hub/x' <<< "$ERR" && ok || bad "U9 rc=$RC, want 5 at ids with the cause ($ERR)"
[ "$(deploys)" = 0 ] && ! grep -q $'^fly\timage\t' "$ST/ledger.tsv" && ok || bad "U9 deploys=$(deploys), or an image was recorded: $(cat "$ST/ledger.tsv")"

# ── D1: the guide, --help, the template and the catalog say what apply builds ─
G="$REPO/docs/SELF-HOST.md"
grep -qF 'hub-image.pins' "$G" && grep -qF 'env-templates/selfhost-hub-image.pins.example' "$G" && ok || bad "D1 the guide does not name the pins file and its template"
grep -qF 'pending(C2c)' "$G" && ! grep -qF 'pending(C2b)' "$G" && ok || bad "D1 the guide does not hold pending(C2c), or still holds pending(C2b)"
grep -qF 'that is only `harness-jobs`' "$G" && bad "D1 the guide says a rerun after an older installer builds only harness-jobs" || ok
HELP=$(bash "$SH" --help)
grep -qF 'hub-image.pins' <<< "$HELP" && [[ "$(tail -1 <<< "$HELP")" == 'Exit: '* ]] && ok || bad "D1 --help does not name hub-image.pins or does not end at the Exit line"
grep -qF 'pending(C2b)' <<< "$HELP" && bad "D1 --help still says pending(C2b)" || ok
[[ "$(tail -1 <<< "$HELP")" == *'hub image row'* ]] && ok || bad "D1 the Exit line of --help does not name a hub image row"
grep -qF 'It does not build the hub image' "$REPO/docs/OPERATOR-SETUP.md" && bad "D1 OPERATOR-SETUP.md says apply does not build the hub image" || ok
grep -qF 'bad interpreter' "$G" && grep -qF -- "\$'\\r': command not found" "$G" && ok || bad "D1 the guide has no entry for a checkout with CRLF line ends"
grep -qF 'Ctrl-C' "$G" && grep -qF 'The lines above it are the end of the build output' "$G" && ok || bad "D1 the guide does not say what Ctrl-C does, or that a failed push check keeps the build output"
for f in "$TPL" "$REPO/catalog/selfhost/resources.tsv"; do
  hd=$(awk '!/^#/ { exit } { print }' "$f")
  grep -qF 'hub image' <<< "$hd" && ! grep -qF 'pending(C2b)' <<< "$hd" && ok || bad "D1 the header of $f does not name the hub images, or says pending(C2b)"
done

[ -s "$T/forbidden.log" ] && bad "a forbidden command ran: $(head -3 "$T/forbidden.log")" || ok
echo "selfhost-install-apply-fly-image.bh-4081: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
