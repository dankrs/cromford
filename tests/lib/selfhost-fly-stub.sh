#!/bin/bash
# tests/lib/selfhost-fly-stub.sh — a PATH stub that plays flyctl for the
# bin/selfhost-install.sh --apply suites (BH-4081 C2). Sourced, never executed.
#
#   selfhost_fly_stub <dir>   write the stub to <dir>/flyctl
#
# The stub is a fake flyctl over a Fly account kept in $FLY_CLOUD: apps/<name>
# holds the app's org, volumes/<app>/<n> (n counts from 1) holds 2 lines, the
# volume name and then the create arguments. A volume's id is vol_fixture_<n>.
# It logs one line per call to $FLY_LOG:
#   <args>|token=<set|unset>|access=<same|other|unset>|stdin=<target>|under=<words>
# <args> is $* on 1 line. access compares FLY_ACCESS_TOKEN with FLY_API_TOKEN.
# <words> are the first 2 words of the parent's command line (`timeout 120`
# when the installer runs it under timeout), and a third word after
# `--foreground` (`timeout --foreground 3600`). The stub uses bash builtins only,
# so it runs on a PATH that holds few tools.
#
# Calls it knows:
#   apps list --json --org <org>   (the apps of that org only; a bare
#                                   `apps list --json` is an unknown call)
#   apps create <app> --org <org>  (a name taken in any org fails)
#   volumes list -a <app> --json
#   volumes create <name> -a <app> --size <n> -r <region> --vm-size <s> --vm-memory <m> -y
#   deploy --app <app> --config <file> --dockerfile <file> --build-only --push
#          --remote-only --image-label <label> [--build-arg K=V]... <context dir>
#                                  (the app must exist, the config must be the 1
#                                  line `app = "<app>"`. It saves builds/<kind>.Dockerfile
#                                  and builds/<kind>.files, the context's files 3
#                                  levels deep; <kind> is the label up to its first -.
#                                  It prints `--> Building image done`, `image:
#                                  registry.fly.io/<app>:<label>`, `image size: 10 MB`)
# Any other call prints `stub: unknown flyctl args: <args>` and exits 2.
#
# Failure switches, files in $FLY_CLOUD, each read before the command runs:
#   fail       line 1 is an args prefix; a call whose args start with it fails
#              and prints the token, so a suite can prove the redaction
#   failnth    line 1 is an args prefix, line 2 a number N: the Nth matching
#              call fails the way `fail` does. The count is kept in failnth.n.
#   ratelimit  line 1 is an args prefix: the call fails with a rate limit
#   garbage    line 1 is an args prefix: the call prints `not json` and exits 0
#   emptynth   line 1 is an args prefix, line 2 a number N: the Nth matching
#              call prints `[]` and exits 0. The count is kept in emptynth.n.
#   silent     line 1 is an args prefix, line 2 an exit code: the call prints
#              nothing and exits with that code
#   noimage    line 1 is an args prefix: a deploy prints its first and third
#              line only and exits 0
#   imgstderr  (the file exists) a deploy prints its image: line on stderr
#   imgtag     line 1 is a tag: a deploy prints its image: line with that tag
#              in place of its label
selfhost_fly_stub() {
  mkdir -p "$1" || return 1
  cat > "$1/flyctl" <<'STUB'
#!/bin/bash
args="$*"; args="${args//$'\n'/ }"
tok=unset; [ -n "${FLY_API_TOKEN:-}" ] && tok=set
acc=unset
if [ -n "${FLY_ACCESS_TOKEN:-}" ]; then
  acc=other; [ "$FLY_ACCESS_TOKEN" = "${FLY_API_TOKEN:-}" ] && acc=same
fi
if [ /proc/$$/fd/0 -ef /dev/null ]; then sin=/dev/null; else sin=other; fi
w1=""; w2=""; w3=""
{ IFS= read -r -d '' w1; IFS= read -r -d '' w2; IFS= read -r -d '' w3; } < "/proc/$PPID/cmdline"
[ "$w2" != --foreground ] || w2+=" $w3"
printf '%s|token=%s|access=%s|stdin=%s|under=%s %s\n' "$args" "$tok" "$acc" "$sin" "$w1" "$w2" >> "$FLY_LOG"
C="$FLY_CLOUD"
line() { local l=""; IFS= read -r l < "$1"; printf '%s' "$l"; }
stub_fail() { echo "Error: stub failure token=${FLY_API_TOKEN:-}" >&2; exit 1; }
if [ -f "$C/fail" ]; then
  f=$(line "$C/fail")
  case "$args" in "$f"*) stub_fail ;; esac
fi
if [ -f "$C/failnth" ]; then
  { IFS= read -r f; IFS= read -r nth; } < "$C/failnth"
  case "$args" in
    "$f"*)
      k=0; [ -f "$C/failnth.n" ] && k=$(line "$C/failnth.n")
      k=$((k+1)); echo "$k" > "$C/failnth.n"
      [ "$k" = "$nth" ] && stub_fail ;;
  esac
fi
if [ -f "$C/ratelimit" ]; then
  f=$(line "$C/ratelimit")
  case "$args" in "$f"*) echo "Error: rate limit exceeded (429)" >&2; exit 1 ;; esac
fi
if [ -f "$C/garbage" ]; then
  f=$(line "$C/garbage")
  case "$args" in "$f"*) echo "not json"; exit 0 ;; esac
fi
if [ -f "$C/emptynth" ]; then
  { IFS= read -r f; IFS= read -r nth; } < "$C/emptynth"
  case "$args" in
    "$f"*)
      k=0; [ -f "$C/emptynth.n" ] && k=$(line "$C/emptynth.n")
      k=$((k+1)); echo "$k" > "$C/emptynth.n"
      [ "$k" = "$nth" ] && { echo "[]"; exit 0; } ;;
  esac
fi
if [ -f "$C/silent" ]; then
  { IFS= read -r f; IFS= read -r nth; } < "$C/silent"
  case "$args" in "$f"*) exit "$nth" ;; esac
fi
case "$args" in
  "apps list --json --org "*)
    [ "$#" = 5 ] || { echo "stub: unknown flyctl args: $args"; exit 2; }
    out="["; sep=""
    for a in "$C/apps"/*; do
      [ -f "$a" ] && [ "$(line "$a")" = "$5" ] || continue
      out+="$sep{\"Name\": \"${a##*/}\", \"Organization\": {\"Slug\": \"$(line "$a")\"}}"; sep=", "
    done
    echo "$out]"; exit 0 ;;
  "apps create "*)
    [ "$#" = 5 ] && [ "$4" = --org ] || { echo "stub: unknown flyctl args: $args"; exit 2; }
    if [ -e "$C/apps/$3" ]; then echo "Error: Validation failed: Name has already been taken" >&2; exit 1; fi
    echo "$5" > "$C/apps/$3"
    echo "New app created: $3"; exit 0 ;;
  "volumes list -a "*" --json")
    app="$4"
    [ -f "$C/apps/$app" ] || { echo "Error: app not found" >&2; exit 1; }
    out="["; sep=""; n=1
    while [ -f "$C/volumes/$app/$n" ]; do
      out+="$sep{\"id\": \"vol_fixture_$n\", \"name\": \"$(line "$C/volumes/$app/$n")\"}"; sep=", "
      n=$((n+1))
    done
    echo "$out]"; exit 0 ;;
  "volumes create "*)
    name="$3"; app=""; seen=""; prev=""
    for a in "$@"; do
      case "$prev" in -a) app="$a" ;; esac
      case "$a" in -a|--size|-r|--vm-size|--vm-memory|-y) seen+=" $a" ;; esac
      prev="$a"
    done
    for need in -a --size -r --vm-size --vm-memory -y; do
      case "$seen " in *" $need "*) ;; *) echo "stub: volumes create needs --size -r --vm-size --vm-memory -y" >&2; exit 2 ;; esac
    done
    mkdir -p "$C/volumes/$app"
    n=1; while [ -f "$C/volumes/$app/$n" ]; do n=$((n+1)); done
    printf '%s\n%s\n' "$name" "$args" > "$C/volumes/$app/$n"
    echo "ID: vol_fixture_$n"; exit 0 ;;
  "deploy "*)
    unk() { echo "stub: unknown flyctl args: $args"; exit 2; }
    app=""; cfg=""; df=""; label=""; ctx=""; seen=""; shift
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --app|--config|--dockerfile|--image-label|--build-arg)
          [ "$#" -ge 2 ] || unk
          case "$1" in --app) app="$2" ;; --config) cfg="$2" ;; --dockerfile) df="$2" ;; --image-label) label="$2" ;; esac
          seen+=" $1"; shift 2 ;;
        --build-only|--push|--remote-only) seen+=" $1"; shift ;;
        -*) unk ;;
        *) [ "$#" = 1 ] || unk; ctx="$1"; shift ;;
      esac
    done
    for need in --app --config --dockerfile --build-only --push --remote-only --image-label; do
      case "$seen " in *" $need "*) ;; *) unk ;; esac
    done
    [ -f "$C/apps/$app" ] && [ -f "$cfg" ] && [ -f "$df" ] && [ -d "$ctx" ] || unk
    n=0; c1=""; while IFS= read -r l || [ -n "$l" ]; do n=$((n+1)); c1="$l"; done < "$cfg"
    [ "$n" = 1 ] && [ "$c1" = "app = \"$app\"" ] || unk
    k="${label%%-*}"
    while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$df" > "$C/builds/$k.Dockerfile"
    for f in "$ctx"/* "$ctx"/*/* "$ctx"/*/*/*; do [ -f "$f" ] && printf '%s\n' "${f#"$ctx"/}"; done > "$C/builds/$k.files"
    echo "--> Building image done"
    noimg=""
    if [ -f "$C/noimage" ]; then case "$args" in "$(line "$C/noimage")"*) noimg=1 ;; esac; fi
    [ ! -f "$C/imgtag" ] || label=$(line "$C/imgtag")
    if [ -z "$noimg" ]; then
      if [ -f "$C/imgstderr" ]; then echo "image: registry.fly.io/$app:$label" >&2; else echo "image: registry.fly.io/$app:$label"; fi
    fi
    echo "image size: 10 MB"; exit 0 ;;
  *) echo "stub: unknown flyctl args: $args"; exit 2 ;;
esac
STUB
  chmod +x "$1/flyctl"
}
