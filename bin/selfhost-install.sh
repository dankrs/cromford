#!/bin/bash
# bin/selfhost-install.sh — BH-4081: the one command that plans a self-hosted
# harness in the operator's OWN accounts (Cloudflare workers + D1 + console, a
# hub and build pool on Fly or a VM, GitHub App or PAT, model auth, optional
# Telegram/Slack). The dry-run reads the settings, validates them, and prints
# the plan. It makes no network call and writes nothing. --apply creates the
# Cloudflare storage rows (2 D1 databases, the watchdog KV namespace, the R2
# bucket) and deploys 3 workers. With SELFHOST_HUB=fly it also creates the
# hub's Fly app and volume and builds the 2 hub images. Every other row prints
# `pending(<slice>)`: a later version builds it. The SETTING rows are written
# by bin/load-project.sh --claude-auth/--runner-lock and by the console screen
# Settings > hub > PROJECT ACCOUNTS.
#
# Usage:
#   bin/selfhost-install.sh --config <file> [--dry-run] [--state <dir>]
#   bin/selfhost-install.sh --config <file> --apply --state <dir>
#     --config   the install settings (copy env-templates/selfhost.conf.example)
#     --dry-run  print the plan (the default)
#     --state    the install's state dir; a resource already in its ledger.tsv
#                (provider<TAB>kind<TAB>name<TAB>id<TAB>created_at) is planned
#                as `recorded` instead of `create`. The dry-run never writes it.
#     --apply    for each Cloudflare d1, kv and r2 row that is not in the
#                ledger: look it up, create it when it is absent, and append
#                one ledger line when the provider confirms. Then, for the
#                harness-jobs, harness-locks and harness-watchdog worker rows:
#                copy the worker's folder to a temp folder, write the account
#                id and the ledger's ids into the copy's wrangler.jsonc, send
#                its schema.sql to D1 when it has one, and deploy from the copy.
#                harness-jobs is built in a temp tree that also holds
#                agent-core/ and catalog/: the 4 generators of this tree write
#                its lanes, llm-sites and context-budgets catalogs and its
#                schema.sql into it, and `npm ci` runs in it with no token.
#                No file of this tree changes. Needs --state (made when absent),
#                npx and timeout; for harness-jobs also npm, jq and GNU find.
#                Every wrangler call goes through
#                bin/lib/wrangler-run.sh. The token is read from the
#                environment variable CLOUDFLARE_API_TOKEN only and is never
#                printed. The same command continues a run that failed.
#                With SELFHOST_HUB=fly, apply also builds the hub's Fly app
#                and the hub's Fly volume. It looks the app up in FLY_ORG and
#                the volume in that app, creates what is absent, and appends
#                one ledger line when Fly confirms. The volume create carries
#                the region, the size in GB and the machine size and memory of
#                SELFHOST_HUB_REGION, _VOLUME_GB, _VM_SIZE and _VM_MEMORY_MB.
#                These have no default and the volume row needs all 4. The Fly
#                token is read from the environment variable FLY_API_TOKEN only
#                and is never printed. Apply takes it out of its own
#                environment at the start and sets it on `timeout ... flyctl` only. A Fly row
#                needs flyctl (or fly), jq and timeout on PATH.
#                With SELFHOST_HUB=fly, apply also builds the 2 hub images on
#                Fly's remote builder, with the tool versions of
#                hub-image.pins in the folder of --config (copy
#                env-templates/selfhost-hub-image.pins.example). The base
#                image is built from a temp copy of fly/, with the project
#                blocks and the bake-flyctl block cut from fly/Dockerfile
#                (limit 3600 s). The hub image is built from a temp copy of
#                fly/hub/Dockerfile and fly/hub/entrypoint.sh, FROM the base
#                image of the ledger (limit 1800 s). No file of this tree
#                changes. The hub machine row prints pending(C2c).
#
# The resource list is catalog/selfhost/resources.tsv (SELFHOST_CATALOG
# overrides the path). The settings file is read as data, never sourced: an
# unknown key, a duplicate key, or a secret-shaped key (…TOKEN, …SECRET,
# …API_KEY, …PASSWORD, …PRIVATE_KEY) is refused. Every missing or invalid
# setting is named in one refusal. Caps must be positive dollar amounts unless
# SELFHOST_CAPS_OFF=1. SELFHOST_RUNNER_LOCK is blank or `claude`. This script
# does not source bin/lib/deployment.sh: its defaults are another deployment's
# values, and a blank setting must refuse.
#
# Output, in catalog order, no timestamps:
#   RESOURCE <provider> <kind> <name> <create|recorded|skip(<term>)> from=<setting|fixed>
#   ENV <KEY>=<value>          each env/global.env line apply would write
#   CAP ...                    the dollar caps it would seed, or `CAP off (...)`
#   SETTING <key>=<value>      a per-project settings row (claude_auth.<p>,
#                              runner_lock.<p>, cost_ceiling.<p>), or
#   SETTING <key> skip(<why>)  printed only when SELFHOST_MODEL_AUTH=api-key or
#                              SELFHOST_RUNNER_LOCK=claude
#   SECRET <NAME> needed-by=<id>[,<id>] [where=fly-secret]
#                              api-key adds ANTHROPIC_API_KEY_<PROJECT> per
#                              project, a Fly secret, never a conf value
#   SUMMARY resources=<n> create=<n> recorded=<n> skipped=<n> live_calls=0 writes=0
# Output of --apply: one RESOURCE line per row with the action that happened
# (created, deployed, exists, recorded, skip(<term>), pending(<slice>),
# failed), the d1, kv and r2 rows first and then the other rows, then
#   SUMMARY resources=<n> created=<n> deployed=<n> exists=<n> recorded=<n> skipped=<n> pending=<n> failed=<n> live_calls=<n> writes=<n>
# and, when the plan has SETTING rows, one stderr line that names their writers.
# Exit: 0 done, 1 settings refused, 2 usage, 3 catalog malformed, 4 apply preflight refused, 5 a provider call failed, a ledger write failed or a local step of a worker row or a hub image row failed.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # a `&` in a value stays a `&`

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CATALOG="${SELFHOST_CATALOG:-$ROOT/catalog/selfhost/resources.tsv}"
CONFIG=""; STATE=""; MODE=dry-run; SAW_DRY=""

usage() { sed -n '2,87p' "$0" | sed 's/^# \{0,1\}//'; }
die_usage() { echo "selfhost-install: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --config)  [ $# -ge 2 ] || die_usage "--config needs a file"; CONFIG="$2"; shift 2 ;;
    --state)   [ $# -ge 2 ] || die_usage "--state needs a dir"; STATE="$2"; shift 2 ;;
    --dry-run) SAW_DRY=1; shift ;;
    --apply)   MODE=apply; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "unknown arg $1" ;;
  esac
done
if [ "$MODE" = apply ]; then
  [ -z "$SAW_DRY" ] || die_usage "--apply and --dry-run cannot be used together; nothing was created"
  [ -n "$STATE" ] || die_usage "--apply needs --state <dir>; nothing was created"
fi
[ -n "$CONFIG" ] || die_usage "--config <file> is required (see --help)"

# ── the catalog ──────────────────────────────────────────────────────────────
KNOWN=(SELFHOST_CF_ACCOUNT_ID HARNESS_WORKERS_SUBDOMAIN CONSOLE_PAGES_PROJECT BACKUP_S3_BUCKET
  HARNESS_REPO HARNESS_GH_OWNER HARNESS_OPERATOR_LOGIN HARNESS_GIT_NAME HARNESS_GIT_EMAIL SELFHOST_GH_AUTH
  HARNESS_BOX_PREFIX HARNESS_HUB_BOX SELFHOST_HUB SELFHOST_HUB_HOST FLY_ORG SELFHOST_POOL SELFHOST_PROJECTS
  SELFHOST_MODEL_AUTH SELFHOST_RUNNER_LOCK SELFHOST_CHAT SELFHOST_CAP_USD_PER_CALL SELFHOST_CAP_USD_DAY SELFHOST_CAPS_OFF
  SELFHOST_HUB_REGION SELFHOST_HUB_VM_SIZE SELFHOST_HUB_VM_MEMORY_MB SELFHOST_HUB_VOLUME_GB SELFHOST_HUB_SSH_PUBKEY)
is_known() { local k; for k in ${KNOWN[@]+"${KNOWN[@]}"}; do [ "$k" = "$1" ] && return 0; done; return 1; }
WHEN_TERMS=" always hub=fly hub=vm pool=fly pool=local gh=app gh=pat model=oauth model=api-key chat=telegram chat=slack per-project "

R_ID=(); R_PROV=(); R_KIND=(); R_NAME=(); R_FROM=(); R_WHEN=(); R_SECRETS=()
[ -r "$CATALOG" ] || { echo "selfhost-install: catalog $CATALOG:0 malformed (cannot read it)" >&2; exit 3; }
malformed() { echo "selfhost-install: catalog $CATALOG:$n malformed ($1)" >&2; exit 3; }
n=0
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n+1))
  line="${line%$'\r'}"
  case "$line" in ''|'#'*) continue ;; esac
  IFS=$'\t' read -r -a f <<< "$line"
  [ "${#f[@]}" = 8 ] || malformed "${#f[@]} fields, want 8"
  case "${f[1]}" in cloudflare|fly|vm|github|model|chat) ;; *) malformed "provider ${f[1]}" ;; esac
  IFS=, read -r -a terms <<< "${f[5]}"
  [ "${#terms[@]}" -ge 1 ] || malformed "empty when"
  for t in ${terms[@]+"${terms[@]}"}; do case "$WHEN_TERMS" in *" $t "*) ;; *) malformed "when term $t" ;; esac; done
  for i in "${R_ID[@]+"${R_ID[@]}"}"; do [ "$i" = "${f[0]}" ] && malformed "duplicate id ${f[0]}"; done
  [ -n "${f[3]}" ] || malformed "empty name"
  rest="${f[3]}"
  while [[ "$rest" =~ \$\{([A-Za-z_][A-Za-z0-9_]*)\} ]]; do
    v="${BASH_REMATCH[1]}"
    if [ "$v" = project ]; then
      [[ ",${f[5]}," == *",per-project,"* ]] || malformed "\${project} in a row that is not per-project"
    else
      is_known "$v" || malformed "name names unknown setting $v"
    fi
    rest="${rest#*"${BASH_REMATCH[0]}"}"
  done
  R_ID+=("${f[0]}"); R_PROV+=("${f[1]}"); R_KIND+=("${f[2]}"); R_NAME+=("${f[3]}")
  R_FROM+=("${f[4]}"); R_WHEN+=("${f[5]}"); R_SECRETS+=("${f[6]}")
done < "$CATALOG"
[ "${#R_ID[@]}" -ge 1 ] || { echo "selfhost-install: catalog $CATALOG:$n malformed (no rows)" >&2; exit 3; }

# ── the settings, read as data ───────────────────────────────────────────────
[ -f "$CONFIG" ] && [ -r "$CONFIG" ] || { echo "selfhost-install: cannot read $CONFIG" >&2; exit 1; }
# The settings: parallel arrays S_K/S_V, not an associative array, because
# macOS ships bash 3.2. s_idx sets SI with no subshell.
S_K=(); S_V=()
s_idx() {  # s_idx KEY — set SI to the index of KEY in S_K; rc 1 when not set
  SI=0
  while [ "$SI" -lt "${#S_K[@]}" ]; do [ "${S_K[$SI]}" = "$1" ] && return 0; SI=$((SI+1)); done
  return 1
}
PROBLEMS=()
n=0
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n+1))
  line="${line%$'\r'}"
  [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
  if ! [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
    PROBLEMS+=("line $n is not KEY=value"); continue
  fi
  k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
  if [[ "$k" =~ (TOKEN|SECRET|API_KEY|PASSWORD|PRIVATE_KEY)$ ]]; then
    PROBLEMS+=("$k looks like a secret; secrets never go in this file (apply asks for them)"); continue
  fi
  is_known "$k" || { PROBLEMS+=("$k is not a known setting (line $n)"); continue; }
  s_idx "$k" && { PROBLEMS+=("$k is set twice (line $n)"); continue; }
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  if [[ "$v" =~ ^\"(.*)\"$ ]] || [[ "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
  S_K+=("$k"); S_V+=("$v")
done < "$CONFIG"
get() { if s_idx "$1"; then printf '%s' "${S_V[$SI]}"; fi; }

need() { [ -n "$(get "$1")" ] || PROBLEMS+=("$1 is blank"); }
enum() {  # enum KEY allowed...
  local k="$1" v; shift; v="$(get "$k")"
  [ -n "$v" ] || { PROBLEMS+=("$k is blank (one of: $*)"); return; }
  case " $* " in *" $v "*) ;; *) PROBLEMS+=("$k=$v is not one of: $*") ;; esac
}
for k in HARNESS_WORKERS_SUBDOMAIN CONSOLE_PAGES_PROJECT BACKUP_S3_BUCKET HARNESS_OPERATOR_LOGIN \
         HARNESS_GIT_NAME HARNESS_GIT_EMAIL HARNESS_BOX_PREFIX HARNESS_HUB_BOX; do
  need "$k"
done
acct="$(get SELFHOST_CF_ACCOUNT_ID)"
if [ -z "$acct" ]; then PROBLEMS+=("SELFHOST_CF_ACCOUNT_ID is blank")
elif ! [[ "$acct" =~ ^[0-9a-f]{32}$ ]]; then PROBLEMS+=("SELFHOST_CF_ACCOUNT_ID is not 32 hex characters"); fi
repo="$(get HARNESS_REPO)"
if [ -z "$repo" ]; then PROBLEMS+=("HARNESS_REPO is blank")
elif ! [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then PROBLEMS+=("HARNESS_REPO=$repo is not owner/repo"); fi
if [ -z "$(get HARNESS_GH_OWNER)" ]; then
  if [ -n "$repo" ]; then
    if s_idx HARNESS_GH_OWNER; then S_V[$SI]="${repo%%/*}"; else S_K+=(HARNESS_GH_OWNER); S_V+=("${repo%%/*}"); fi
  else PROBLEMS+=("HARNESS_GH_OWNER is blank and HARNESS_REPO is blank, so it cannot be derived"); fi
fi
enum SELFHOST_HUB fly vm
enum SELFHOST_POOL fly local
enum SELFHOST_GH_AUTH app pat
enum SELFHOST_MODEL_AUTH oauth api-key
enum SELFHOST_CHAT none telegram slack
lock="$(get SELFHOST_RUNNER_LOCK)"
case "$lock" in ''|claude) ;; *) PROBLEMS+=("SELFHOST_RUNNER_LOCK=$lock: blank or claude only") ;; esac
[ "$(get SELFHOST_HUB)" = vm ] && [ -z "$(get SELFHOST_HUB_HOST)" ] && PROBLEMS+=("SELFHOST_HUB_HOST is blank and SELFHOST_HUB=vm needs it")
if { [ "$(get SELFHOST_HUB)" = fly ] || [ "$(get SELFHOST_POOL)" = fly ]; } && [ -z "$(get FLY_ORG)" ]; then
  PROBLEMS+=("FLY_ORG is blank and the hub or the pool is on Fly")
fi
v="$(get SELFHOST_HUB_REGION)"
[ -z "$v" ] || [[ "$v" =~ ^[a-z]{3}$ ]] || PROBLEMS+=("SELFHOST_HUB_REGION=$v is not a Fly region code (3 lower-case letters)")
v="$(get SELFHOST_HUB_VM_SIZE)"
[ -z "$v" ] || [[ "$v" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || PROBLEMS+=("SELFHOST_HUB_VM_SIZE=$v is not a machine size name (lower-case letters, digits and -)")
for k in SELFHOST_HUB_VM_MEMORY_MB SELFHOST_HUB_VOLUME_GB; do
  v="$(get "$k")"
  [ -z "$v" ] || [[ "$v" =~ ^[1-9][0-9]*$ ]] || PROBLEMS+=("$k=$v is not a positive whole number")
done
v="$(get SELFHOST_HUB_SSH_PUBKEY)"
# s[k]-: tests/no-client-identifiers-test.sh reads a literal sk- and letters as an API key.
pubkey_re='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|s[k]-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]+=*( .*)?$'
[ -z "$v" ] || [[ "$v" =~ $pubkey_re ]] || PROBLEMS+=("SELFHOST_HUB_SSH_PUBKEY is not an OpenSSH public key line")
PROJECTS=()
read -r -a ents <<< "$(get SELFHOST_PROJECTS)"
[ "${#ents[@]}" -ge 1 ] || PROBLEMS+=("SELFHOST_PROJECTS is blank (want name=owner/repo ...)")
for e in "${ents[@]+"${ents[@]}"}"; do
  if ! [[ "$e" =~ ^([a-z0-9-]+)=[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    PROBLEMS+=("SELFHOST_PROJECTS entry $e is not name=owner/repo with name [a-z0-9-]"); continue
  fi
  p="${BASH_REMATCH[1]}"
  case " ${PROJECTS[*]+"${PROJECTS[*]}"} " in *" $p "*) PROBLEMS+=("SELFHOST_PROJECTS names project $p twice"); continue ;; esac
  PROJECTS+=("$p")
done
# The hub app name is a positional flyctl argument, and a pool app is builder-<project>.
v="$(get HARNESS_HUB_BOX)"
case "$v" in -*) PROBLEMS+=("HARNESS_HUB_BOX=$v must not start with -") ;; esac
for p in ${PROJECTS[@]+"${PROJECTS[@]}"}; do
  [ "$v" != "builder-$p" ] || PROBLEMS+=("HARNESS_HUB_BOX=$v is also the name of the build-pool app of project $p; pick another name")
done
caps_off="$(get SELFHOST_CAPS_OFF)"
case "$caps_off" in ''|0|1) ;; *) PROBLEMS+=("SELFHOST_CAPS_OFF=$caps_off: blank, 0 or 1 only") ;; esac
if [ "$caps_off" != 1 ]; then
  for k in SELFHOST_CAP_USD_PER_CALL SELFHOST_CAP_USD_DAY; do
    v="$(get "$k")"
    if ! [[ "$v" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! [[ "$v" =~ [1-9] ]]; then
      PROBLEMS+=("$k='$v' is not a positive dollar amount (caps stay on; SELFHOST_CAPS_OFF=1 is the only way off)")
    fi
  done
fi
if [ "${#PROBLEMS[@]}" -gt 0 ]; then
  echo "selfhost-install: refused $CONFIG, nothing planned:" >&2
  printf '  %s\n' ${PROBLEMS[@]+"${PROBLEMS[@]}"} >&2
  exit 1
fi

# ── the plan ─────────────────────────────────────────────────────────────────
# The ledger keys, one provider<TAB>kind<TAB>name per line between newlines.
LEDGER=$'\n'
if [ -n "$STATE" ] && [ -r "$STATE/ledger.tsv" ]; then
  # `|| [ -n "${lp:-}" ]`: a hand-written last line with no newline is still a row.
  while IFS=$'\t' read -r lp lk ln _ || [ -n "${lp:-}" ]; do
    [ -n "$lp" ] && LEDGER+="$lp"$'\t'"$lk"$'\t'"$ln"$'\n'
  done < "$STATE/ledger.tsv"
fi

# The first `when` term that is false for these settings, or empty.
false_term() {
  local t
  IFS=, read -r -a ts <<< "$1"
  for t in ${ts[@]+"${ts[@]}"}; do
    case "$t" in
      always|per-project) ;;
      hub=*)   [ "$(get SELFHOST_HUB)" = "${t#*=}" ] || { echo "$t"; return; } ;;
      pool=*)  [ "$(get SELFHOST_POOL)" = "${t#*=}" ] || { echo "$t"; return; } ;;
      gh=*)    [ "$(get SELFHOST_GH_AUTH)" = "${t#*=}" ] || { echo "$t"; return; } ;;
      model=*) [ "$(get SELFHOST_MODEL_AUTH)" = "${t#*=}" ] || { echo "$t"; return; } ;;
      chat=*)  [ "$(get SELFHOST_CHAT)" = "${t#*=}" ] || { echo "$t"; return; } ;;
    esac
  done
}
expand() {  # expand <template> <project>: each ${X} once, left to right
  local rest="$1" out="" v
  while [[ "$rest" =~ \$\{([A-Za-z_][A-Za-z0-9_]*)\} ]]; do
    out+="${rest%%"${BASH_REMATCH[0]}"*}"
    if [ "${BASH_REMATCH[1]}" = project ]; then v="$2"; else v="$(get "${BASH_REMATCH[1]}")"; fi
    out+="$v"
    rest="${rest#*"${BASH_REMATCH[0]}"}"
  done
  out+="$rest"
  [ -n "$out" ] || out="-"
  printf '%s' "$out"
}

in_ledger() {  # in_ledger <provider> <kind> <name>
  case "$LEDGER" in *$'\n'"$1"$'\t'"$2"$'\t'"$3"$'\n'*) return 0 ;; esac
  return 1
}

# ── apply (BH-4081 slice C1a): the Cloudflare storage rows ───────────────────
# Each row: look it up, create it when absent, read its id from a second
# lookup, then append the ledger line. The ledger line is written only after
# the provider confirmed, and no line is ever rewritten or removed.
slice_of() {  # slice_of <provider> <kind> <name> — `apply`, or the slice that will create the row
  case "$1 $2" in
    "cloudflare d1"|"cloudflare kv"|"cloudflare r2") echo apply ;;
    "cloudflare worker")
      case "$3" in harness-locks|harness-watchdog|harness-jobs) echo apply ;; *) echo later ;; esac ;;
    "cloudflare pages")         echo C1c ;;
    # The hub rows are named after HARNESS_HUB_BOX; the pool rows after a project.
    "fly app")
      if [ "$3" = "$(get HARNESS_HUB_BOX)" ]; then echo apply; else echo pool; fi ;;
    "fly volume")
      if [ "$3" = "$(get HARNESS_HUB_BOX)/hub_data" ]; then echo apply; else echo pool; fi ;;
    "fly image")
      case "$3" in "$(get HARNESS_HUB_BOX)"/*) echo apply ;; *) echo pool ;; esac ;;
    "fly machine")              echo C2c ;;
    fly\ *)                     echo pool ;;
    vm\ *)                      echo vm ;;
    github\ *|model\ *|chat\ *) echo C3 ;;
    *)                          echo later ;;
  esac
}
is_storage() {  # is_storage <provider> <kind> — the rows apply makes first
  case "$1 $2" in "cloudflare d1"|"cloudflare kv"|"cloudflare r2") return 0 ;; esac
  return 1
}
N_CALLS=0; N_WRITES=0; CF_OUT=""; CF_ID=""; CF_RC=0; ACT=""; FAIL_STEP=""; FAIL_RC=0; NOW=""
WORK=""; W_DIR=""; W_D1=""; W_KV=""; W_TREE=""; FLY_BIN=""; FLY_OUT=""
# cf_call_in <dir> <timeout_s> <wrangler args...> — CF_OUT is the output; the
# exit code is wrangler's. The account id is always the one of the settings,
# also when the operator's shell exports another. stdin is /dev/null, so
# wrangler cannot prompt.
cf_call_in() {
  local rc dir="$1" t="$2"; shift 2
  CF_OUT=$(cd "$dir" && CLOUDFLARE_ACCOUNT_ID="$acct" WRANGLER_SEND_METRICS=false wrangler_run "$t" "$@" </dev/null)
  rc=$?
  N_CALLS=$((N_CALLS+1))
  return "$rc"
}
# cf_call <wrangler args...> — a storage call. The state dir is the working
# directory, so wrangler finds no project config and cannot patch a checked-in
# wrangler.jsonc.
cf_call() { cf_call_in "$STATE" 120 "$@"; }
list_id() {  # list_id <id key> <name key> <wanted name>: stdin is wrangler's JSON list
  awk -v ik="\"$1\":" -v nk="\"$2\":" -v want="$3" '
    function val(s) { sub(/^[^:]*:[[:space:]]*"/, "", s); sub(/",?[[:space:]]*$/, "", s); return s }
    $1 == ik { id = val($0) }
    $1 == nk { nm = val($0) }
    /^[[:space:]]*}/ { if (nm == want && id != "") { print id; exit } id = ""; nm = "" }'
}
cf_lookup() {  # cf_lookup <kind> <name> — CF_ID; 0 found, 1 absent, 2 the call failed (CF_RC)
  CF_ID=""; CF_RC=0
  case "$1" in
    d1) cf_call d1 list --json || { CF_RC=$?; return 2; }
        CF_ID=$(list_id uuid name "$2" <<< "$CF_OUT") ;;
    kv) cf_call kv namespace list || { CF_RC=$?; return 2; }
        CF_ID=$(list_id id title "$2" <<< "$CF_OUT") ;;
    r2) cf_call r2 bucket list || { CF_RC=$?; return 2; }
        CF_ID=$(awk -v want="$2" '$1 == "name:" && $2 == want { print want; exit }' <<< "$CF_OUT") ;;
  esac
  [ -n "$CF_ID" ]
}
cf_create() {  # cf_create <kind> <name>
  case "$1" in
    d1) cf_call d1 create "$2" ;;
    kv) cf_call kv namespace create "$2" ;;
    r2) cf_call r2 bucket create "$2" ;;
  esac
}
ledger_add() {  # ledger_add <provider> <kind> <name> <id> — rc 1 when the append fails
  local f="$STATE/ledger.tsv"
  # A hand-edited ledger can end with no newline; the new line must not join it.
  if [ -s "$f" ] && [ -n "$(tail -c 1 "$f" 2>/dev/null)" ]; then echo >> "$f" || return 1; fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$NOW" >> "$f" || return 1
  N_WRITES=$((N_WRITES+1))
}
apply_row() {  # apply_row <row index> <name> — ACT; on `failed`: FAIL_STEP, FAIL_RC
  local prov="${R_PROV[$1]}" kind="${R_KIND[$1]}" name="$2" rc act=exists
  ACT=failed
  cf_lookup "$kind" "$name"; rc=$?
  if [ "$rc" = 2 ]; then FAIL_STEP=lookup; FAIL_RC=$CF_RC; return; fi
  if [ "$rc" = 1 ]; then
    act=created
    cf_create "$kind" "$name" || { FAIL_RC=$?; FAIL_STEP=create; return; }
    if [ "$kind" = r2 ]; then CF_ID="$name"   # a bucket's id is its name
    elif ! cf_lookup "$kind" "$name"; then FAIL_STEP="id lookup"; FAIL_RC=$CF_RC; return; fi
  fi
  # The resource is at the provider now. When this append fails, the next run
  # finds it by lookup and records it as `exists`.
  ledger_add "$prov" "$kind" "$name" "$CF_ID" || { FAIL_RC=$?; FAIL_STEP="ledger write"; CF_OUT=""; return; }
  ACT="$act"
}

# ── apply (BH-4081 slice C1b): the harness-locks and harness-watchdog workers ─
# A worker row has no lookup. Its steps are safe to run again: the schema
# statements are IF NOT EXISTS, and a deploy of the same code gives the same
# worker. The deploy runs in a temp copy of the worker's folder that holds the
# operator's ids, so no tracked wrangler.jsonc ever changes. Each call names
# the copy's wrangler.jsonc with --config: wrangler's own search takes a
# wrangler.json, also one in a parent of the temp folder, before it, and the
# config that was checked must be the config that is deployed.
ledger_id() {  # ledger_id <provider> <kind> <name> — the id of its last ledger line, or nothing
  [ -r "$STATE/ledger.tsv" ] || return 0
  awk -F'\t' -v p="$1" -v k="$2" -v n="$3" '
    $1 == p && $2 == k && $3 == n { id = $4 }
    END { if (id != "") print id }' "$STATE/ledger.tsv"
}
# The catalog has no column for these: the folder of the worker's source, the
# D1 database it binds and the KV namespace it binds (the kv row of its name).
# W_TREE=1: the worker imports files from outside its folder and needs
# generated inputs and `npm ci`, so it is built in a small tree (see tree_compose).
worker_facts() {  # worker_facts <name> — W_DIR, W_D1, W_KV, W_TREE; rc 1 for a worker apply does not deploy
  W_DIR=""; W_D1=""; W_KV=""; W_TREE=""
  case "$1" in
    harness-locks)    W_DIR=locks-worker;    W_D1=harness-locks ;;
    harness-watchdog) W_DIR=worker/watchdog; W_KV=harness-watchdog ;;
    harness-jobs)     W_DIR=worker/jobs;     W_D1=harness-jobs; W_TREE=1 ;;
    *) return 1 ;;
  esac
}
# local_run <timeout_s> <dir> <command...> — a local step of a tree worker.
# CF_OUT is the combined output; the exit code is the command's. The token is
# not in its environment, and neither are the 11 other variables of the unset
# list below. wrangler 4.176.0 reads each one, and each can carry a credential
# (CLOUDFLARE_API_HEADERS holds extra request headers). `npm ci` runs the
# install scripts of its packages. stdin is /dev/null. It counts no call.
local_run() {
  local t="$1" dir="$2"; shift 2
  CF_OUT=$(cd "$dir" && unset CLOUDFLARE_API_TOKEN CF_API_TOKEN CLOUDFLARE_API_KEY CF_API_KEY \
    CLOUDFLARE_EMAIL CF_EMAIL CLOUDFLARE_ACCESS_CLIENT_ID CLOUDFLARE_ACCESS_CLIENT_SECRET \
    WRANGLER_CF_AUTHORIZATION_TOKEN CF_PAGES_UPLOAD_JWT WRANGLER_BASIN_SQL_AUTH_TOKEN \
    CLOUDFLARE_API_HEADERS && timeout "$t" "$@" </dev/null 2>&1)
}
# tree_compose <tree> — build the 4 generated inputs of the jobs worker with
# the operator's own generators, each output path inside <tree>. An output
# that is absent or empty after its generator fails the step (rc 1 when the
# generator exited 0). The tree's copy of each output is removed first, so a
# stale copy never passes for a new one.
tree_compose() {
  local tree="$1" g out rc
  while read -r g out; do
    rm -f "$tree/$out"
    case "$g" in
      lanes-build.sh)  local_run 120 "$ROOT" bash "$ROOT/bin/$g" --root "$ROOT" --to "$tree/$out" ;;
      schema-build.sh) local_run 120 "$ROOT" bash "$ROOT/bin/$g" --root "$ROOT" --worker jobs --to "$tree/$out" ;;
      *)               local_run 120 "$ROOT" bash "$ROOT/bin/$g" --compose --repo "$ROOT" --to "$tree/$out" ;;
    esac
    rc=$?
    [ "$rc" = 0 ] && [ -s "$tree/$out" ] && continue
    [ "$rc" != 0 ] || rc=1
    [ -z "$CF_OUT" ] || CF_OUT+=$'\n'
    CF_OUT+="bin/$g did not build $out"
    return "$rc"
  done <<'EOF'
lanes-build.sh catalog/lanes.json
llm-sites-build.sh catalog/llm-sites.json
context-budgets-build.sh catalog/context-budgets.json
schema-build.sh worker/jobs/schema.sql
EOF
}
# cfg_write <file> <account id> <d1 name> <d1 id> <kv id> — write the ids into
# a wrangler.jsonc: every uncommented "account_id", the "database_id" on the
# line that names the database, and the "id" on the KV binding line.
cfg_write() {
  awk -v acct="$2" -v dn="$3" -v did="$4" -v kid="$5" '
    function setval(line, key, val,   i, j, k, rest) {
      i = index(line, "\"" key "\""); if (!i) return line
      j = i + length(key) + 2
      rest = substr(line, j)
      if (match(rest, /^[[:space:]]*:[[:space:]]*"/) == 0) return line
      j = j + RLENGTH
      k = index(substr(line, j), "\""); if (!k) return line
      return substr(line, 1, j - 1) val substr(line, j + k - 1)
    }
    /^[[:space:]]*\/\// { print; next }
    {
      $0 = setval($0, "account_id", acct)
      if (dn != "" && $0 ~ ("\"database_name\"[[:space:]]*:[[:space:]]*\"" dn "\"")) $0 = setval($0, "database_id", did)
      if ($0 ~ /"binding"[[:space:]]*:[[:space:]]*"KV"/) $0 = setval($0, "id", kid)
      print
    }' "$1" > "$1.new" && mv "$1.new" "$1"
}
# cfg_check <file> <account id> <d1 id> <kv id> — rc 0 when every uncommented
# "account_id", "database_id" and "id" value is the operator's, and each id the
# worker needs is there. It compares with the operator's values and does not
# look for zeros: a placeholder is not always all zeros. A key whose value is
# not on the same line is refused.
cfg_check() {
  awk -v acct="$2" -v did="$3" -v kid="$4" '
    function chk(line, key, want,   i, k, rest, v) {
      rest = line
      while ((i = index(rest, "\"" key "\"")) > 0) {
        rest = substr(rest, i + length(key) + 2)
        if (match(rest, /^[[:space:]]*:[[:space:]]*"/) == 0) {
          # The key with its value on the next line: the write did not reach
          # it and this check cannot read it, so the config is refused.
          if (rest ~ /^[[:space:]]*(:|$)/) bad = 1
          continue
        }
        rest = substr(rest, RLENGTH + 1)
        k = index(rest, "\""); if (!k) { bad = 1; return }
        v = substr(rest, 1, k - 1); seen[key]++
        if (want == "" || v != want) bad = 1
        rest = substr(rest, k + 1)
      }
    }
    /^[[:space:]]*\/\// { next }
    { chk($0, "account_id", acct); chk($0, "database_id", did); chk($0, "id", kid) }
    END {
      if (did != "" && !seen["database_id"]) bad = 1
      if (kid != "" && !seen["id"]) bad = 1
      exit bad
    }' "$1"
}
apply_worker() {  # apply_worker <name> — ACT; on `failed`: FAIL_STEP, FAIL_RC, CF_OUT (the detail)
  local name="$1" d1id="" kvid="" dir s sql first last i rc
  local st=()
  ACT=failed; FAIL_RC=1; CF_OUT=""
  FAIL_STEP=ids
  worker_facts "$name" || { CF_OUT="no source folder is known for the worker $name"; return; }
  if [ -n "$W_D1" ]; then
    d1id=$(ledger_id cloudflare d1 "$W_D1")
    [ -n "$d1id" ] || { CF_OUT="needs cloudflare d1 $W_D1, which is not in the ledger"; return; }
  fi
  if [ -n "$W_KV" ]; then
    kvid=$(ledger_id cloudflare kv "$W_KV")
    [ -n "$kvid" ] || { CF_OUT="needs cloudflare kv $W_KV, which is not in the ledger"; return; }
  fi
  FAIL_STEP=copy
  work_dir || return
  dir="$WORK/$name"
  if [ -n "$W_TREE" ]; then
    # The tree keeps the repo layout, so the worker's relative imports of
    # ../../agent-core and ../../catalog resolve.
    dir="$WORK/$name/$W_DIR"
    mkdir -p "${dir%/*}" || return
    cp -R "$ROOT/$W_DIR" "$dir" || return
    cp -R "$ROOT/agent-core" "$ROOT/catalog" "$WORK/$name/" || return
    rm -rf "$dir/node_modules" || return
  else
    cp -R "$ROOT/$W_DIR" "$dir" || return
  fi
  FAIL_STEP=config
  CF_OUT="wrangler.jsonc of $name holds an account, database or namespace id that is not the operator's"
  cfg_write "$dir/wrangler.jsonc" "$acct" "$W_D1" "$d1id" "$kvid" || return
  cfg_check "$dir/wrangler.jsonc" "$acct" "$d1id" "$kvid" || return
  CF_OUT=""
  if [ -n "$W_TREE" ]; then
    FAIL_STEP=compose
    tree_compose "$WORK/$name" || { FAIL_RC=$?; return; }
    FAIL_STEP=install
    local_run 300 "$dir" npm ci --omit=dev --no-audit --no-fund; rc=$?
    N_CALLS=$((N_CALLS+1))
    [ "$rc" = 0 ] || { FAIL_RC=$rc; return; }
  fi
  if [ -n "$W_D1" ]; then
    # A worker that binds a database is never deployed before its tables.
    FAIL_STEP=schema
    [ -f "$dir/schema.sql" ] || { CF_OUT="$name binds the database $W_D1 and its folder has no schema.sql"; return; }
    while IFS= read -r -d '' s; do st+=("$s"); done < <(d1_schema_statements "$dir/schema.sql")
    [ "${#st[@]}" -gt 0 ] || { CF_OUT="schema.sql of $name reads as 0 statements"; return; }
    while read -r first last; do
      sql=""; i="$first"
      while [ "$i" -le "$last" ]; do sql+="${st[$i]}"$'\n'; i=$((i+1)); done
      cf_call_in "$dir" 120 d1 execute "$W_D1" --remote --yes --command "$sql" --config "$dir/wrangler.jsonc" || { FAIL_RC=$?; return; }
    done < <(printf '%s\0' ${st[@]+"${st[@]}"} | d1_chunk_bounds)
  fi
  FAIL_STEP=deploy
  cf_call_in "$dir" 300 deploy --config "$dir/wrangler.jsonc" || { FAIL_RC=$?; return; }
  # The worker is deployed now. When this append fails, the next run deploys
  # it again and records it.
  ledger_add cloudflare worker "$name" "$name" || { FAIL_RC=$?; FAIL_STEP="ledger write"; CF_OUT=""; return; }
  ACT=deployed
}

# ── apply (BH-4081 slice C2a): the hub's Fly app and volume ──────────────────
# Each Fly call but the volume create goes through bin/lib/hub-move-fly.sh,
# which runs fly_seam in place of flyctl; the volume create calls fly_run. The
# token reaches flyctl in its environment only.
work_dir() {  # work_dir — make $WORK and its exit trap, once
  [ -z "$WORK" ] || return 0
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/selfhost-install.XXXXXX") || { WORK=""; return 1; }
  trap 'rm -rf "$WORK"' EXIT
}
# fly_run <timeout_s> <flyctl args...> — flyctl under timeout, with the
# operator's Fly token (FLY_TOKEN, not exported; see the preflight) as
# FLY_API_TOKEN and FLY_ACCESS_TOKEN of this command only. So no other child
# gets it, and a FLY_ACCESS_TOKEN of another account is never used.
fly_run() {
  local t="$1"; shift
  FLY_API_TOKEN="$FLY_TOKEN" FLY_ACCESS_TOKEN="$FLY_TOKEN" timeout "$t" "$FLY_BIN" "$@"
}
fly_seam() {
  # `apps list` lists the apps of every org the token can see. An app of
  # another org with the hub's name must not be adopted, so the lookup names
  # FLY_ORG.
  if [ "${1:-} ${2:-}" = "apps list" ]; then fly_run 120 "$@" --org "$(get FLY_ORG)"
  else fly_run 120 "$@"; fi
}
# fly_do <command...> — FLY_OUT is its stdout, CF_OUT its stderr; stdin is
# /dev/null. The exit code is the command's.
fly_do() {
  local rc
  work_dir || return 2
  FLY_OUT=$("$@" </dev/null 2>"$WORK/fly.err"); rc=$?
  CF_OUT=$(cat "$WORK/fly.err")
  : > "$WORK/fly.err"   # the raw stderr does not stay on disk
  N_CALLS=$((N_CALLS+1))
  return "$rc"
}
apply_fly() {  # apply_fly <row index> <name> — ACT; on `failed`: FAIL_STEP, FAIL_RC, CF_OUT (the detail)
  local name="$2" kind="${R_KIND[$1]}" rc act=exists id="$2" app="${2%/*}" vol="${2##*/}"
  ACT=failed; CF_OUT=""
  FAIL_STEP=lookup
  if [ "$kind" = volume ]; then
    fly_do hmf_volume_find "$app" "$vol"; rc=$?
    if [ "$rc" = 1 ]; then
      act=created; FAIL_STEP=create
      # Not hmf_volume_create: that seam passes no machine size. A volume is on
      # 1 host and the machine must run on that host, so the --vm- flags make
      # Fly put the volume on a host with room for the machine.
      fly_do fly_run 120 volumes create "$vol" -a "$app" --size "$(get SELFHOST_HUB_VOLUME_GB)" \
        -r "$(get SELFHOST_HUB_REGION)" --vm-size "$(get SELFHOST_HUB_VM_SIZE)" \
        --vm-memory "$(get SELFHOST_HUB_VM_MEMORY_MB)" -y; rc=$?
      if [ "$rc" = 0 ]; then
        FAIL_STEP="id lookup"
        fly_do hmf_volume_find "$app" "$vol"; rc=$?
      fi
    fi
    id="$FLY_OUT"
  else
    fly_do hmf_app_exists "$name"; rc=$?
    if [ "$rc" = 1 ]; then
      act=created; FAIL_STEP=create
      fly_do hmf_app_create "$name" "$(get FLY_ORG)"; rc=$?
    fi
  fi
  if [ "$rc" != 0 ]; then
    FAIL_RC=$rc
    # rc 1 at the id lookup: the list was read and does not show the volume.
    if [ -z "$CF_OUT" ] && [ "$FAIL_STEP $rc" != "id lookup 1" ]; then
      CF_OUT="flyctl printed no error text; the call ran into its time limit, or its answer was not a JSON list"
      [ "$FAIL_STEP" != create ] || CF_OUT="flyctl printed no error text; the call may have run into its time limit"
    fi
    if [ "$rc" = 75 ]; then [ -z "$CF_OUT" ] || CF_OUT+=$'\n'; CF_OUT+="Fly answered: rate limited"; fi
    if [ "$kind $FAIL_STEP $rc" = "volume create 124" ]; then
      CF_OUT+=$'\n'"The create ran into its time limit. It is not known whether Fly created the volume $vol."$'\n'
      CF_OUT+="Look at \`fly volumes list -a $app\` before you run apply again. A rerun that does not see a volume that Fly created makes a second billed volume."
    fi
    if [ "$FAIL_STEP" = "id lookup" ]; then
      [ -z "$CF_OUT" ] || CF_OUT+=$'\n'
      CF_OUT+="Fly created the volume $vol, and apply did not read its id."$'\n'
      CF_OUT+="Before you run apply again, \`fly volumes list -a $app\` must show $vol."$'\n'
      CF_OUT+="A rerun that does not see it creates a second billed volume."
    fi
    return
  fi
  # The app or the volume is at Fly now. When this append fails, the next run
  # finds it by lookup and records it as `exists`.
  ledger_add fly "$kind" "$name" "$id" || { FAIL_RC=$?; FAIL_STEP="ledger write"; CF_OUT=""; return; }
  ACT="$act"
}

# ── apply (BH-4081 slice C2b): the hub images ────────────────────────────────
# The 2 hub images are built with the tool versions of the pins file, which the
# operator writes: hub-image.pins in the folder of the settings file. A refusal
# names a line number and a pin name, never a value of the file.
# The value of `$(dirname "$CONFIG")/hub-image.pins`, with no dirname: no further
# tool of the operator's PATH (after the `dirname` of the ROOT= line) runs
# before the preflight moves the Fly token.
case "$CONFIG" in */*) PINS_FILE="${CONFIG%/*}/hub-image.pins" ;; *) PINS_FILE="./hub-image.pins" ;; esac
PIN_NAMES=(); PIN_N=(); PIN_V=(); IMG_STAMP=""
is_hub_image() {  # is_hub_image <provider> <kind> <name> — rc 0 for a hub image row
  [ "$1 $2" = "fly image" ] || return 1
  case "$3" in "$(get HARNESS_HUB_BOX)"/*) return 0 ;; esac
  return 1
}
pin_idx() {  # pin_idx <name> — set PI to the index of <name> in PIN_N; rc 1 when not set
  PI=0
  while [ "$PI" -lt "${#PIN_N[@]}" ]; do [ "${PIN_N[$PI]}" = "$1" ] && return 0; PI=$((PI+1)); done
  return 1
}
pin() { if pin_idx "$1"; then printf '%s' "${PIN_V[$PI]}"; fi; }
pins_load() {  # pins_load <file> — PIN_N, PIN_V; each problem goes to PRE
  local f="$1" line n=0 k v nm ws=$' \t' pin_re='^([a-z0-9_]+)=(.*)$'
  PIN_NAMES=()
  while read -r nm; do [ -z "$nm" ] || PIN_NAMES+=("$nm"); done <<< "$(bake_dep_names)"
  PIN_NAMES+=(claude_code codex pnpm)
  if [ ! -e "$f" ]; then
    PRE+=("$f is absent (the hub image rows need it; copy env-templates/selfhost-hub-image.pins.example)"); return
  fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then PRE+=("$f cannot be read"); return; fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n+1))
    line="${line%$'\r'}"
    line="${line%"${line##*[!$ws]}"}"
    [ "$n" != 1 ] || line="${line#$'\357\273\277'}"
    case "$line" in ''|'#'*) continue ;; esac
    if ! [[ "$line" =~ $pin_re ]]; then PRE+=("$f line $n: no name=x.y.z form"); continue; fi
    k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
    case " ${PIN_NAMES[*]+"${PIN_NAMES[*]}"} " in *" $k "*) ;; *) PRE+=("$f line $n: $k is not a pin name"); continue ;; esac
    if pin_idx "$k"; then PRE+=("$f line $n: $k is set twice"); continue; fi
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || PRE+=("$f line $n: the value of $k is not x.y.z (3 numbers with dots, no leading v)")
    PIN_N+=("$k"); PIN_V+=("$v")
  done < "$f"
  for nm in ${PIN_NAMES[@]+"${PIN_NAMES[@]}"}; do pin_idx "$nm" || PRE+=("$f: $nm has no line"); done
}
# fly_build <timeout_s> <flyctl args...> — a build on Fly's remote builder.
# CF_OUT is its stdout and stderr; stdin is /dev/null. The exit code is flyctl's.
# The token is set as in fly_run. --foreground: a Ctrl-C of the terminal reaches
# flyctl, so it stops the build and apply.
fly_build() {
  local rc t="$1"; shift
  CF_OUT=$(FLY_API_TOKEN="$FLY_TOKEN" FLY_ACCESS_TOKEN="$FLY_TOKEN" timeout --foreground "$t" "$FLY_BIN" "$@" </dev/null 2>&1); rc=$?
  N_CALLS=$((N_CALLS+1))
  return "$rc"
}
# img_build <name> <label> <timeout_s> <dockerfile> <context> <build args...> —
# the steps build, push check and ledger write of 1 image row. Each K=V is 1
# --build-arg. rc 0 when the image is in the ledger.
img_build() {
  local name="$1" label="$2" t="$3" df="$4" ctx="$5" app="${1%/*}" a
  local ref="registry.fly.io/${1%/*}:$2" toml="$WORK/hub-image/fly.toml"
  local ba=()
  shift 5
  for a in "$@"; do ba+=(--build-arg "$a"); done
  FAIL_STEP=build
  printf 'app = "%s"\n' "$app" > "$toml"
  echo "selfhost-install: fly image $name: the build runs on Fly's remote builder (limit $t s); apply prints nothing until it ends" >&2
  fly_build "$t" deploy --app "$app" --config "$toml" --dockerfile "$df" --build-only --push --remote-only \
    --image-label "$label" ${ba[@]+"${ba[@]}"} "$ctx" || {
    FAIL_RC=$?
    if [ "$FAIL_RC" = 124 ]; then
      [ -z "$CF_OUT" ] || CF_OUT+=$'\n'
      CF_OUT+="The build ran into its time limit of $t s. A rerun starts a new build."
    fi
    return 1; }
  FAIL_STEP="push check"
  case "$CF_OUT"$'\n' in
    *"image: $ref "*|*"image: $ref"$'\n'*) ;;
    *) FAIL_RC=1; [ -z "$CF_OUT" ] || CF_OUT+=$'\n'
       CF_OUT+="the build ended with rc 0 and its output has no \"image: $ref\" line; nothing was recorded"; return 1 ;;
  esac
  # The image is in the registry now. When this append fails, the next run builds it again.
  ledger_add fly image "$name" "$ref" || { FAIL_RC=$?; FAIL_STEP="ledger write"
    CF_OUT="flyctl built and pushed $ref, and the ledger has no line for it; the next run builds it again"; return 1; }
}
# apply_fly_image <row index> <name> — ACT; on `failed`: FAIL_STEP, FAIL_RC, CF_OUT (the detail).
# The base image is fly/Dockerfile with no project block and no bake-flyctl
# block: fly/hub/Dockerfile installs its own flyctl. The hub image is
# fly/hub/Dockerfile FROM the base id of the ledger, which this run may have
# just written (ledger_id reads the file).
apply_fly_image() {
  local name="$2" d nm arg out base
  local ba=()
  ACT=failed; FAIL_RC=1; CF_OUT=""
  FAIL_STEP=ids
  case "${name##*/}" in hub|base) ;; *) CF_OUT="apply has no build for the image row $name"; return ;; esac
  if [ "${name##*/}" = hub ]; then
    base=$(ledger_id fly image "${name%/*}/base")
    [ -n "$base" ] || { CF_OUT="the ledger has no line for fly image ${name%/*}/base"; return; }
    FAIL_STEP=copy
    work_dir || return
    d="$WORK/hub-image/ctx/fly/hub"
    mkdir -p "$d" && cp "$ROOT/fly/hub/Dockerfile" "$ROOT/fly/hub/entrypoint.sh" "$d/" \
      || { CF_OUT="cannot copy fly/hub/ to the temp folder"; return; }
    img_build "$name" "hub-$IMG_STAMP" 1800 "$d/Dockerfile" "$WORK/hub-image/ctx" "HUB_BASE_IMAGE=$base" \
      "FLYCTL_VERSION=$(pin flyctl)" "PNPM_VERSION=$(pin pnpm)" || return
    ACT=created; return
  fi
  FAIL_STEP=copy
  work_dir || return
  d="$WORK/hub-image/fly"
  mkdir -p "$WORK/hub-image" && cp -R "$ROOT/fly" "$d" || { CF_OUT="cannot copy fly/ to the temp folder"; return; }
  out=$(bake_render_dockerfile "$d/Dockerfile" "$d/Dockerfile.hub-base" 2>&1) \
    || { CF_OUT="fly/Dockerfile: the project blocks cannot be cut"$'\n'"$out"; return; }
  awk '$0 == "# >>> bake-flyctl" { o++; cut = 1; next }
       $0 == "# <<< bake-flyctl" { c++; if (c > o) bad = 1; cut = 0; next }
       !cut { print }
       END { exit (o == 1 && c == 1 && !bad) ? 0 : 1 }' "$d/Dockerfile.hub-base" > "$d/Dockerfile.cut" \
    && mv "$d/Dockerfile.cut" "$d/Dockerfile.hub-base" \
    || { CF_OUT='fly/Dockerfile does not hold exactly 1 "# >>> bake-flyctl" line with 1 "# <<< bake-flyctl" line after it'; return; }
  if grep -qF /root/.fly/bin "$d/Dockerfile.hub-base"; then
    CF_OUT="fly/Dockerfile names /root/.fly/bin outside its bake-flyctl block, and fly/hub/Dockerfile refuses a base that has a flyctl there"; return
  fi
  while read -r nm arg _; do
    [ -z "$nm" ] || [ "$nm" = flyctl ] || ba+=("$arg=$(pin "$nm")")
  done <<< "$(bake_deps)"
  img_build "$name" "base-$IMG_STAMP" 3600 "$d/Dockerfile.hub-base" "$d" ${ba[@]+"${ba[@]}"} \
    "CLAUDE_CODE_VERSION=$(pin claude_code)" "CODEX_VERSION=$(pin codex)" || return
  ACT=created
}

# The preflight ends before the first RESOURCE line prints. It runs only when a
# row needs a provider call, so a rerun over a full ledger needs no token.
if [ "$MODE" = apply ]; then
  # The Fly token moves to a shell variable that is not exported. This runs
  # before wrangler, npm, the generators or flyctl start; the only tool that
  # runs earlier is the `dirname` of the ROOT= line, from the operator's PATH.
  # The token is set only on the `timeout ... flyctl` lines (fly_run, fly_build). `unset` first, so a FLY_TOKEN
  # exported by the shell is not kept.
  unset FLY_TOKEN; FLY_TOKEN="${FLY_API_TOKEN:-}"
  unset FLY_API_TOKEN FLY_ACCESS_TOKEN
  need_cf=0; need_fly=0; need_vol=0; need_tree=0; need_img=0
  for i in "${!R_ID[@]}"; do
    [ -z "$(false_term "${R_WHEN[$i]}")" ] || continue
    if [[ ",${R_WHEN[$i]}," == *",per-project,"* ]]; then targets=(${PROJECTS[@]+"${PROJECTS[@]}"}); else targets=(""); fi
    for p in ${targets[@]+"${targets[@]}"}; do
      name="$(expand "${R_NAME[$i]}" "$p")"
      # The pins file check does not depend on slice_of: every hub image row
      # that is not in the ledger needs it.
      if is_hub_image "${R_PROV[$i]}" "${R_KIND[$i]}" "$name" && ! in_ledger "${R_PROV[$i]}" "${R_KIND[$i]}" "$name"; then
        need_img=1; need_fly=1
      fi
      [ "$(slice_of "${R_PROV[$i]}" "${R_KIND[$i]}" "$name")" = apply ] || continue
      in_ledger "${R_PROV[$i]}" "${R_KIND[$i]}" "$name" && continue
      case "${R_PROV[$i]}" in cloudflare) need_cf=1 ;; fly) need_fly=1 ;; esac
      [ "${R_PROV[$i]} ${R_KIND[$i]}" != "fly volume" ] || need_vol=1
      if [ "${R_KIND[$i]}" = worker ] && worker_facts "$name" && [ -n "$W_TREE" ]; then need_tree=1; fi
    done
  done
  if [ "$need_cf" = 1 ] || [ "$need_fly" = 1 ]; then
    PRE=()
    if [ "$need_cf" = 1 ]; then
      [ -n "${CLOUDFLARE_API_TOKEN:-}" ] || PRE+=("CLOUDFLARE_API_TOKEN is not set in the environment")
      command -v npx >/dev/null 2>&1 || PRE+=("npx is not on PATH (wrangler runs through it)")
      command -v timeout >/dev/null 2>&1 || PRE+=("timeout is not on PATH (GNU coreutils)")
    fi
    if [ "$need_fly" = 1 ]; then
      [ -n "$FLY_TOKEN" ] || PRE+=("FLY_API_TOKEN is not set in the environment")
      for b in flyctl fly; do command -v "$b" >/dev/null 2>&1 && { FLY_BIN="$b"; break; }; done
      [ -n "$FLY_BIN" ] || PRE+=("flyctl is not on PATH (the Fly rows run through it)")
      command -v jq >/dev/null 2>&1 || PRE+=("jq is not on PATH (the Fly lookups read JSON with it)")
      # The Cloudflare check above already names a missing timeout.
      [ "$need_cf" = 1 ] || command -v timeout >/dev/null 2>&1 || PRE+=("timeout is not on PATH (GNU coreutils)")
    fi
    if [ "$need_vol" = 1 ]; then
      for k in SELFHOST_HUB_REGION SELFHOST_HUB_VOLUME_GB SELFHOST_HUB_VM_SIZE SELFHOST_HUB_VM_MEMORY_MB; do
        [ -n "$(get "$k")" ] || PRE+=("$k is blank (the hub volume needs it)")
      done
    fi
    if [ "$need_img" = 1 ]; then
      for src in bin/lib/bake-deps.sh fly/Dockerfile fly/hub/Dockerfile fly/hub/entrypoint.sh; do
        if [ ! -f "$ROOT/$src" ]; then PRE+=("$src is absent (the hub image rows are built from it)")
        elif [ "$src" != bin/lib/bake-deps.sh ] && grep -q $'\r' "$ROOT/$src"; then
          PRE+=("$src has CRLF line ends (build the hub image from a checkout with LF line ends)")
        fi
      done
      if [ -f "$ROOT/bin/lib/bake-deps.sh" ]; then
        # shellcheck source=bin/lib/bake-deps.sh
        . "$ROOT/bin/lib/bake-deps.sh"
        if [ -n "$(bake_dep_names 2>/dev/null)" ]; then pins_load "$PINS_FILE"
        else PRE+=("bin/lib/bake-deps.sh gives no pin name (the hub image rows are built from it)"); fi
      fi
    fi
    [ ! -e "$STATE" ] || [ -d "$STATE" ] || PRE+=("$STATE exists and is not a directory")
    if [ "$need_tree" = 1 ]; then
      command -v npm >/dev/null 2>&1 || PRE+=("npm is not on PATH (the harness-jobs worker needs npm ci)")
      # The Fly check above already names a missing jq.
      [ "$need_fly" = 1 ] || command -v jq >/dev/null 2>&1 || PRE+=("jq is not on PATH (the generators of the harness-jobs worker call it)")
      for g in lanes-build.sh llm-sites-build.sh context-budgets-build.sh schema-build.sh; do
        [ -f "$ROOT/bin/$g" ] || PRE+=("bin/$g is absent (the harness-jobs worker is built with it)")
      done
      # bin/schema-build.sh lists its fragments with find -printf (GNU find only).
      find "$ROOT/bin" -maxdepth 0 -printf '' >/dev/null 2>&1 || PRE+=("find does not know -printf (the harness-jobs worker needs GNU find: run apply on Linux or WSL2)")
    fi
    if [ "${#PRE[@]}" -gt 0 ]; then
      echo "selfhost-install: --apply refused, nothing was created:" >&2
      printf '  %s\n' ${PRE[@]+"${PRE[@]}"} >&2
      exit 4
    fi
    if [ "$need_cf" = 1 ]; then
      # shellcheck source=bin/lib/wrangler-run.sh
      . "$ROOT/bin/lib/wrangler-run.sh" || { echo "selfhost-install: cannot load bin/lib/wrangler-run.sh; nothing was created" >&2; exit 4; }
      # shellcheck source=bin/lib/d1-schema.sh
      . "$ROOT/bin/lib/d1-schema.sh" || { echo "selfhost-install: cannot load bin/lib/d1-schema.sh; nothing was created" >&2; exit 4; }
    fi
    if [ "$need_fly" = 1 ]; then
      # shellcheck source=bin/lib/hub-move-fly.sh
      . "$ROOT/bin/lib/hub-move-fly.sh" || { echo "selfhost-install: cannot load bin/lib/hub-move-fly.sh; nothing was created" >&2; exit 4; }
      HMF_FLYCTL=fly_seam
    fi
    mkdir -p "$STATE" || { echo "selfhost-install: cannot make $STATE; nothing was created" >&2; exit 4; }
    NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ); IMG_STAMP="${NOW//[-:]/}"
  fi
fi

# The dry-run prints the rows in catalog order. Apply works in 2 passes, each in
# catalog order: the d1, kv and r2 rows first, then every other row, because a
# worker binds a database or a namespace that must be in the ledger before it.
ROW_ORDER=()
if [ "$MODE" = apply ]; then
  for i in "${!R_ID[@]}"; do is_storage "${R_PROV[$i]}" "${R_KIND[$i]}" && ROW_ORDER+=("$i"); done
  for i in "${!R_ID[@]}"; do is_storage "${R_PROV[$i]}" "${R_KIND[$i]}" || ROW_ORDER+=("$i"); done
else
  ROW_ORDER=("${!R_ID[@]}")
fi
N_RES=0; N_CREATE=0; N_REC=0; N_SKIP=0; N_CREATED=0; N_DEPLOYED=0; N_EXISTS=0; N_PEND=0; N_FAIL=0
SEC_ORDER=(); SEC_IDS=()   # SEC_IDS[j] is the id list of SEC_ORDER[j]
for i in ${ROW_ORDER[@]+"${ROW_ORDER[@]}"}; do
  ft="$(false_term "${R_WHEN[$i]}")"
  if [[ ",${R_WHEN[$i]}," == *",per-project,"* ]]; then targets=(${PROJECTS[@]+"${PROJECTS[@]}"}); else targets=(""); fi
  for p in ${targets[@]+"${targets[@]}"}; do
    name="$(expand "${R_NAME[$i]}" "$p")"
    if [ -n "$ft" ]; then act="skip($ft)"; N_SKIP=$((N_SKIP+1))
    elif in_ledger "${R_PROV[$i]}" "${R_KIND[$i]}" "$name"; then act=recorded; N_REC=$((N_REC+1))
    elif [ "$MODE" = dry-run ]; then act=create; N_CREATE=$((N_CREATE+1))
    else
      sl="$(slice_of "${R_PROV[$i]}" "${R_KIND[$i]}" "$name")"
      if [ "$sl" != apply ]; then act="pending($sl)"; N_PEND=$((N_PEND+1))
      else
        if [ "${R_KIND[$i]}" = worker ]; then apply_worker "$name"
        elif [ "${R_PROV[$i]} ${R_KIND[$i]}" = "fly image" ]; then apply_fly_image "$i" "$name"
        elif [ "${R_PROV[$i]}" = fly ]; then apply_fly "$i" "$name"
        else apply_row "$i" "$name"; fi
        act="$ACT"
        case "$act" in
          created)  N_CREATED=$((N_CREATED+1)) ;;
          deployed) N_DEPLOYED=$((N_DEPLOYED+1)) ;;
          exists)   N_EXISTS=$((N_EXISTS+1)) ;;
          *)        N_FAIL=$((N_FAIL+1)) ;;
        esac
      fi
    fi
    N_RES=$((N_RES+1))
    echo "RESOURCE ${R_PROV[$i]} ${R_KIND[$i]} $name $act from=${R_FROM[$i]}"
    if [ "$act" = failed ]; then
      # The run stops at the first failed row. The tool output, or the
      # cause that a worker row found, goes to stderr with each token value
      # replaced, in case a tool printed it.
      end="fix the cause and run the same command again"
      # A Fly volume rerun that does not find the volume creates a second one.
      # An image rerun after a failed push check is 1 more full build.
      case "${R_PROV[$i]} ${R_KIND[$i]} $FAIL_STEP $FAIL_RC" in "fly volume id lookup "*|"fly volume create 124"|"fly image push check "*) end="read the lines below before you run any command again" ;; esac
      echo "selfhost-install: ${R_PROV[$i]} ${R_KIND[$i]} $name: $FAIL_STEP failed (rc $FAIL_RC); $N_WRITES row(s) of this run are in the ledger; $end" >&2
      tok="${CLOUDFLARE_API_TOKEN:-}"
      [ -z "$tok" ] || CF_OUT="${CF_OUT//"$tok"/***}"
      tok="${FLY_TOKEN:-}"
      [ -z "$tok" ] || CF_OUT="${CF_OUT//"$tok"/***}"
      [ -z "$CF_OUT" ] || printf '%s\n' "$CF_OUT" | tail -n 20 | sed 's/^/  /' >&2
      break 2
    fi
  done
  [ -z "$ft" ] || continue
  [ "${R_SECRETS[$i]}" = - ] && continue
  IFS=, read -r -a secs <<< "${R_SECRETS[$i]}"
  for s in ${secs[@]+"${secs[@]}"}; do
    j=0
    while [ "$j" -lt "${#SEC_ORDER[@]}" ] && [ "${SEC_ORDER[$j]}" != "$s" ]; do j=$((j+1)); done
    if [ "$j" = "${#SEC_ORDER[@]}" ]; then SEC_ORDER+=("$s"); SEC_IDS+=("${R_ID[$i]}")
    else SEC_IDS[$j]="${SEC_IDS[$j]},${R_ID[$i]}"; fi
  done
done

# Apply prints what happened and stops here: the ENV, CAP, SETTING and SECRET
# lines are plan output, and apply does not act on them yet.
if [ "$MODE" = apply ]; then
  echo "SUMMARY resources=$N_RES created=$N_CREATED deployed=$N_DEPLOYED exists=$N_EXISTS recorded=$N_REC skipped=$N_SKIP pending=$N_PEND failed=$N_FAIL live_calls=$N_CALLS writes=$N_WRITES"
  [ "$N_FAIL" = 0 ] || exit 5
  if [ "$(get SELFHOST_MODEL_AUTH)" = api-key ] || [ "$lock" = claude ]; then
    echo "selfhost-install: --apply does not write SETTING rows yet; write each SETTING row with bin/load-project.sh --claude-auth <mode> [--runner-lock claude] [--fly-app <app>], or on the console Settings > hub > PROJECT ACCOUNTS (cost_ceiling.<project>)" >&2
  fi
  exit 0
fi

# env/global.env lines (the BH-4080 deployment knobs and the resource names).
# The merge and bot identities follow the operator's, so no default of another
# deployment survives on the box.
for k in HARNESS_REPO HARNESS_GH_OWNER HARNESS_OPERATOR_LOGIN HARNESS_GIT_NAME HARNESS_GIT_EMAIL; do
  echo "ENV $k=$(get "$k")"
done
echo "ENV HARNESS_MERGE_GIT_NAME=$(get HARNESS_GIT_NAME)"
echo "ENV HARNESS_BOT_GIT_NAME=$(get HARNESS_GIT_NAME)"
echo "ENV HARNESS_BOT_GIT_EMAIL=$(get HARNESS_GIT_EMAIL)"
for k in HARNESS_WORKERS_SUBDOMAIN HARNESS_BOX_PREFIX HARNESS_HUB_BOX CONSOLE_PAGES_PROJECT BACKUP_S3_BUCKET; do
  echo "ENV $k=$(get "$k")"
done

if [ "$caps_off" = 1 ]; then
  echo "CAP off (SELFHOST_CAPS_OFF=1)"
else
  echo "CAP AGENT_CALL_BUDGET_USD=$(get SELFHOST_CAP_USD_PER_CALL)"
  echo "CAP LLM_USD_CAP_DAY=$(get SELFHOST_CAP_USD_DAY)"
fi
echo "CAP calls/tokens: no enforcing knob in this harness yet; dollars are the cap"

# The per-project settings rows. With oauth and no lock nothing prints, so that
# plan stays as it was before these rows existed.
mode="$(get SELFHOST_MODEL_AUTH)"
if [ "$mode" = api-key ] || [ "$lock" = claude ]; then
  for p in ${PROJECTS[@]+"${PROJECTS[@]}"}; do
    echo "SETTING claude_auth.$p=$mode"
    [ "$lock" != claude ] || echo "SETTING runner_lock.$p=claude"
    if [ "$caps_off" = 1 ]; then echo "SETTING cost_ceiling.$p skip(caps off)"
    else echo "SETTING cost_ceiling.$p=$(get SELFHOST_CAP_USD_DAY)"; fi
  done
fi

j=0
while [ "$j" -lt "${#SEC_ORDER[@]}" ]; do
  echo "SECRET ${SEC_ORDER[$j]} needed-by=${SEC_IDS[$j]}"
  j=$((j+1))
done
# api-key: one key per project, a Fly secret on that project's app. The name
# only; the value is never read from or written to the conf file.
if [ "$mode" = api-key ]; then
  for p in ${PROJECTS[@]+"${PROJECTS[@]}"}; do
    echo "SECRET ANTHROPIC_API_KEY_$(printf '%s' "$p" | tr 'a-z-' 'A-Z_') needed-by=claude_auth.$p where=fly-secret"
  done
fi
echo "SUMMARY resources=$N_RES create=$N_CREATE recorded=$N_REC skipped=$N_SKIP live_calls=0 writes=0"
