#!/bin/bash
# tests/lib/selfhost-wrangler-stub.sh — a PATH stub that plays wrangler for the
# bin/selfhost-install.sh --apply suites (BH-4081). Sourced, never executed.
#
#   selfhost_wrangler_stub <dir>   write the stub to <dir>/npx
#
# The stub is a fake `npx --yes <spec> <wrangler args...>` over an account kept
# in $STUB_CLOUD: {d1,kv,r2}/<name> each hold the resource id, worker/ holds
# what a deploy was given, sql/<db>.sql holds what `d1 execute` was sent. It
# logs one line per call to $STUB_LOG:
#   <args>|acct=<CLOUDFLARE_ACCOUNT_ID>|token=set/unset|cwd=<dir>|stdin=<target>
# <args> is one line: newlines and tabs become spaces, cut to 120 characters.
# `deploy` and `d1 execute` must name their config with --config <file>, as
# the installer does: wrangler's own search takes a wrangler.json, also one in
# a parent folder, before a wrangler.jsonc. The stub reads only the named file.
# The list shapes are the ones wrangler 4.176.0 prints.
#
# Failure switches, files in $STUB_CLOUD:
#   npmfail   every call fails the way npm does before wrangler starts
#   fail      line 1 is an args prefix; a call whose args start with it fails
#             and prints the token, so a suite can prove the redaction.
#             Line 2 is optional: the call fails only when its working
#             directory contains that string.
#   failnth   line 1 is an args prefix, line 2 is a number N. The Nth call
#             whose args start with the prefix fails the way `fail` does.
#             The count is kept in failnth.n.
#
# Probe, a file in $STUB_CLOUD:
#   probe     one path per line, relative to the folder of the deployed
#             config. Each deploy writes worker/<name>.probe, one line per
#             path: <path><TAB><value>. The value is the cksum number of a
#             file, `dir` for a folder, or `absent`.
selfhost_wrangler_stub() {
  mkdir -p "$1" || return 1
  cat > "$1/npx" <<'STUB'
#!/bin/bash
shift 2
args=$(printf '%s' "$*" | tr '\n\t' '  ' | cut -c1-120)
tok=unset; [ -n "${CLOUDFLARE_API_TOKEN:-}" ] && tok=set
printf '%s|acct=%s|token=%s|cwd=%s|stdin=%s\n' "$args" "${CLOUDFLARE_ACCOUNT_ID:-}" "$tok" "$PWD" "$(readlink "/proc/$$/fd/0")" >> "$STUB_LOG"
C="$STUB_CLOUD"
mkdir -p "$C/worker" "$C/sql"
if [ -f "$C/npmfail" ]; then echo "npm error code ECONNRESET"; exit 1; fi
if [ -f "$C/fail" ]; then
  f=$(sed -n 1p "$C/fail"); in=$(sed -n 2p "$C/fail")
  case "$args" in
    "$f"*) case "$PWD" in *"$in"*) echo "⛅️ wrangler 4.176.0"; echo "✘ [ERROR] stub failure token=${CLOUDFLARE_API_TOKEN:-}"; exit 1 ;; esac ;;
  esac
fi
if [ -f "$C/failnth" ]; then
  f=$(sed -n 1p "$C/failnth"); nth=$(sed -n 2p "$C/failnth")
  case "$args" in
    "$f"*)
      k=0; [ -f "$C/failnth.n" ] && k=$(cat "$C/failnth.n")
      k=$((k+1)); echo "$k" > "$C/failnth.n"
      if [ "$k" = "$nth" ]; then echo "⛅️ wrangler 4.176.0"; echo "✘ [ERROR] stub failure token=${CLOUDFLARE_API_TOKEN:-}"; exit 1; fi ;;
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
cfg=""; prev=""
for a in "$@"; do [ "$prev" = --config ] && cfg="$a"; prev="$a"; done
need_cfg() {
  [ -n "$cfg" ] || { echo "✘ [ERROR] stub: the call does not name its config with --config"; exit 1; }
  [ -f "$cfg" ] || { echo "✘ [ERROR] no config"; exit 1; }
}
case "$1 ${2:-}" in
  deploy\ *)  # deploy --config <file>
    need_cfg
    name=$(sed -n '/^[[:space:]]*\/\//d; s/^[[:space:]]*"name":[[:space:]]*"\([^"]*\)".*/\1/p' "$cfg" | sed -n 1p)
    cp "$cfg" "$C/worker/$name.jsonc"
    if [ -f "$C/probe" ]; then
      d=$(dirname "$cfg")
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        if [ -d "$d/$p" ]; then v=dir
        elif [ -f "$d/$p" ]; then v=$(cksum < "$d/$p" | cut -d' ' -f1)
        else v=absent; fi
        printf '%s\t%s\n' "$p" "$v"
      done < "$C/probe" > "$C/worker/$name.probe"
    fi
    cp "$(dirname "$cfg")/src/index.js" "$C/worker/$name.main"
    echo "Uploaded $name"; echo "Current Version ID: stub-version-1"; exit 0 ;;
  "d1 execute")  # d1 execute <db> --remote --yes --command <sql> --config <file>
    need_cfg
    [ -f "$C/d1/$3" ] || { echo "✘ [ERROR] no such database $3"; exit 1; }
    printf '%s\n' "$7" >> "$C/sql/$3.sql"
    echo "🚣 Executed"; exit 0 ;;
esac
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
  chmod +x "$1/npx"
}
