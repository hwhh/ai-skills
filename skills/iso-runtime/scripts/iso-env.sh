#!/usr/bin/env bash
# iso-env.sh — per-agent isolated runtime primitives for parallel UI testing.
#
# Source this, then call the iso_* functions. Every agent (one per git worktree)
# gets its OWN simulator (a fresh `simctl create`, targeted only by UDID) and its
# OWN servers on FRESH, PROBED-FREE ports — each port is the first unused one at
# iso_init time, then pinned for this agent in $ISO_SCRATCH/ports.env so every later
# shell sees the same ports (re-probed fresh after iso_down). Atomic per-port leases
# prevent two agents from pinning the same free port before either service binds.
#
# THE ONE RULE: never use `booted`, never use a default/shared port. Always pass
# --udid "$ISO_UDID" (iOS) or -s "$ISO_SERIAL" (Android) and bind the iso_* ports.
#
# Automation is simctl + idb_companion + adb only. NEVER computer-use.
#
# Usage:
#   source iso-env.sh
#   iso_init                         # compute identity + ports (idempotent)
#   iso_ios_up                       # create + boot a private simulator
#   iso_idb_up                       # start an idb companion for it
#   iso_metro_up                     # start a dedicated Expo/Metro on $ISO_METRO_PORT
#   iso_ios_load                     # point the dev client at this agent's Metro
#   iso_shot first-screen            # capture evidence into $ISO_EVIDENCE
#   iso_down                         # tear everything down (idempotent)
#   iso_smoke ios|android            # boot a device, prove it answers, tear it down

# NO `set -u` / `set -o pipefail` here, deliberately. This file is SOURCED, so any option it
# sets leaks into the caller's shell and stays there: `-u` turns an unrelated unset variable
# into a fatal error later in the same shell, and `pipefail` silently changes the meaning of
# every pipeline the caller writes. It also broke this file — `yes | sdkmanager` returns 141
# under pipefail (yes dies of SIGPIPE when sdkmanager exits), so a SUCCESSFUL image install
# read as a failure. Functions here guard their own vars with ${VAR:-} instead.

# Bash only: this file relies on printf -v, ${!var} and BASH_SOURCE. Sourced from zsh, iso_init
# half-runs ("bad substitution"), leaves an empty ports.env and an unset identity, and a later
# iso_ios_up then matched EVERY booted simulator and adopted another agent's. Refuse instead.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "iso-env.sh must be sourced from bash, e.g.: bash -c 'source iso-env.sh; iso_init; ...'" >&2
  return 1 2>/dev/null || exit 1
fi

# ---------------------------------------------------------------------------
# Fresh free-port allocation (no fixed/hashed ports → no cross-agent collisions)
# ---------------------------------------------------------------------------
_ISO_ROOT="/tmp/iso-ci"
_ISO_LEASE_ROOT="$_ISO_ROOT/.port-leases"

iso_touch() {
  [ -n "${ISO_SCRATCH:-}" ] && [ -f "$ISO_SCRATCH/.managed" ] || return 0
  touch "$ISO_SCRATCH/.last-active"
}

# Device-provisioning entry points require this shell's identity. An empty or bare "ci-" tag
# would match (and reuse) any other agent's booted device.
_iso_require_identity() {
  case "${ISO_TAG:-}" in
    ci-?*) return 0 ;;
  esac
  echo "iso: no agent identity in this shell (ISO_TAG='${ISO_TAG:-}') — run iso_init first, from bash" >&2
  return 2
}

_iso_started() {
  ps -p "$1" -o lstart= 2>/dev/null | awk '{$1=$1; print}'
}

_iso_record_pid() {
  local name="${1:?}" pid="${2:?}" group="${3:-0}" started="" pgid="" attempt=0
  while [ "$attempt" -lt 20 ]; do
    started="$(_iso_started "$pid")"
    pgid="$(ps -p "$pid" -o pgid= 2>/dev/null | tr -d ' ')"
    [ -n "$started" ] && { [ "$group" = 0 ] || [ "$pgid" = "$pid" ]; } && break
    attempt=$((attempt+1)); sleep 0.05
  done
  if [ -z "$started" ] || { [ "$group" != 0 ] && [ "$pgid" != "$pid" ]; }; then
    kill "$pid" 2>/dev/null
    echo "could not record process identity for $name" >&2
    return 1
  fi
  printf '%s\n' "$pid" > "$ISO_SCRATCH/$name.pid"
  printf '%s\n' "$started" > "$ISO_SCRATCH/$name.started"
  [ "$group" = 0 ] || printf '%s\n' "$pid" > "$ISO_SCRATCH/$name.pgid"
}

_iso_pid_owned() {
  local name="${1:?}" pid started
  [ -f "$ISO_SCRATCH/$name.pid" ] && [ -f "$ISO_SCRATCH/$name.started" ] || return 1
  pid="$(cat "$ISO_SCRATCH/$name.pid" 2>/dev/null)"
  case "$pid" in ""|*[!0-9]*) return 1 ;; esac
  started="$(_iso_started "$pid")"
  [ -n "$started" ] && [ "$started" = "$(cat "$ISO_SCRATCH/$name.started" 2>/dev/null)" ]
}

_iso_spawn_group() {
  local name="${1:?}" log="${2:?}" pid cmd recorded; shift 2
  # A retry after a readiness timeout must not start a second copy: overwriting the record
  # would orphan the first group, which then outlives iso_down once its port lease is released.
  # The same command is reused; a different one must not be silently ignored either. A record
  # without a command predates this check, so it is reused as before.
  cmd="$(printf '%q ' "$@")"
  if _iso_pid_owned "$name"; then
    pid="$(cat "$ISO_SCRATCH/$name.pid")"
    recorded="$(cat "$ISO_SCRATCH/$name.cmd" 2>/dev/null || true)"
    if [ -z "$recorded" ] || [ "$recorded" = "$cmd" ]; then
      echo "$name is already running this command for this runtime (pid $pid) — reusing it" >&2
      return 0
    fi
    echo "$name is already running a different command (process group $pid); stop it first: kill -TERM -- -$pid" >&2
    return 1
  fi
  python3 -c '
import os, signal, subprocess, sys, time
os.setsid()
child = subprocess.Popen(sys.argv[1:])
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
while True:
    code = child.poll()
    if code is not None:
        sys.exit(code)
    time.sleep(1)
' "$@" \
    > "$log" 2>&1 &
  pid="$!"
  _iso_record_pid "$name" "$pid" 1 || return 1
  printf '%s' "$cmd" > "$ISO_SCRATCH/$name.cmd"
}

_iso_port_free() { ! lsof -iTCP:"$1" -sTCP:LISTEN -nP >/dev/null 2>&1; }  # true = nothing listening

_iso_wait_port() {
  local port="${1:?}" name="${2:?}" timeout="${ISO_READY_TIMEOUT:-60}" ticks attempt=0
  case "$timeout" in ""|*[!0-9]*) timeout=60 ;; esac
  [ "$timeout" -gt 0 ] || return 0
  ticks=$((timeout*10))
  while [ "$attempt" -lt "$ticks" ]; do
    _iso_port_free "$port" || return 0
    if [ -f "$ISO_SCRATCH/$name.pid" ] && ! _iso_pid_owned "$name"; then
      echo "$name exited before port $port became ready" >&2
      tail -20 "$ISO_EVIDENCE/$name.log" >&2 2>/dev/null || true
      return 1
    fi
    attempt=$((attempt+1)); sleep 0.1
  done
  echo "$name did not listen on port $port within ${timeout}s" >&2
  tail -20 "$ISO_EVIDENCE/$name.log" >&2 2>/dev/null || true
  return 1
}

_iso_release_port() {
  local p="${1:?}" d="$_ISO_LEASE_ROOT/${1:?}"
  [ -f "$d/owner" ] && [ "$(cat "$d/owner" 2>/dev/null)" = "$ISO_WORKTREE" ] || return 0
  rm "$d/owner" 2>/dev/null
  rmdir "$d" 2>/dev/null
}

# Atomically lease a port before pinning it. A free-port probe alone is a check-then-use race:
# two agents can both observe "free", write the same pin, and bind later. mkdir is the shared
# arbitration point; the second agent moves on even before either service starts listening.
_iso_claim_port() {
  local p="${1:?}" d="$_ISO_LEASE_ROOT/${1:?}"
  if [ -f "$d/owner" ] && [ "$(cat "$d/owner" 2>/dev/null)" = "$ISO_WORKTREE" ]; then
    return 0
  fi
  _iso_port_free "$p" || return 1
  mkdir "$d" 2>/dev/null || return 1
  printf '%s\n' "$ISO_WORKTREE" > "$d/owner"
  if ! _iso_port_free "$p"; then
    _iso_release_port "$p"
    return 1
  fi
}

# This agent's identity. EVERYTHING keys off it — device name, scratch dir, pinned ports —
# so it must be (a) unique per agent and (b) identical in every shell that agent opens.
#
# It used to be `basename $PWD`, which is neither: three repos here have a `mobile/`
# subdirectory, so two agents working in different checkouts collided on one identity and
# then fought over one device. The git worktree root is the right key — unique per checkout,
# and the same whether the shell sits at the root or in a subdirectory. The short hash
# disambiguates same-named checkouts; the basename is kept only so the name stays readable.
_iso_identity() {
  local root label
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || root="$PWD"
  root="$(cd "$root" 2>/dev/null && pwd -P)" || root="$PWD"
  label="$(basename "$root" | sed 's/[^A-Za-z0-9._-]/-/g; s/^\.*//')"
  [ -n "$label" ] || label=worktree
  printf '%s-%s' "$label" "$(printf '%s' "$root" | shasum | cut -c1-12)"
}

# _iso_alloc <varname> <start> — set <varname> to the first free port >= start not already
# handed out this iso_init. Sets the var BY NAME (not via $(...)): a command-substitution
# subshell would discard the _ISO_ALLOC reservation, so two services could get the same port.
_iso_alloc() {
  local __var="${1:?}" p="${2:?}"
  while : ; do
    case " ${_ISO_ALLOC:-} " in *" $p "*) p=$((p+1)); continue ;; esac
    _iso_claim_port "$p" && break
    p=$((p+1))
  done
  _ISO_ALLOC="${_ISO_ALLOC:-} $p"
  printf -v "$__var" '%s' "$p"
}

# ---------------------------------------------------------------------------
# Identity + fresh free ports (call once; idempotent — re-reads the pinned ports)
# ---------------------------------------------------------------------------
iso_init() {
  ISO_WORKTREE="${ISO_WORKTREE:-$(_iso_identity)}"
  case "$ISO_WORKTREE" in
    ""|.*|*[!A-Za-z0-9._-]*)
      echo "invalid ISO_WORKTREE '$ISO_WORKTREE' — use a non-hidden slug of letters, digits, dot, underscore or hyphen" >&2
      return 2
      ;;
  esac
  [ "${#ISO_WORKTREE}" -le 96 ] || { echo "ISO_WORKTREE is too long (max 96 characters)" >&2; return 2; }
  ISO_TAG="ci-${ISO_WORKTREE}"
  ISO_SCRATCH="$_ISO_ROOT/${ISO_WORKTREE}"
  ISO_EVIDENCE="${ISO_SCRATCH}/evidence"
  mkdir -p "$ISO_SCRATCH" "$ISO_EVIDENCE" "$_ISO_LEASE_ROOT"
  printf '%s\n' "$ISO_TAG" > "$ISO_SCRATCH/.managed"
  touch "$ISO_SCRATCH/.last-active"

  local pf="$ISO_SCRATCH/ports.env"
  if [ -f "$pf" ]; then
    # shellcheck source=/dev/null
    . "$pf"                                   # reuse THIS agent's pinned ports (cross-shell stable)
    local valid=1 p
    for p in "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" \
             "$ISO_ADB_PORT" "$((ISO_ADB_PORT+1))"; do
      _iso_claim_port "$p" || valid=0
    done
    if [ "$valid" = 0 ]; then
      for p in "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" \
               "$ISO_ADB_PORT" "$((ISO_ADB_PORT+1))"; do _iso_release_port "$p"; done
      rm "$pf"
    fi
  fi
  if [ ! -f "$pf" ]; then
    _ISO_ALLOC=""
    # Per-agent spread (0..59) so two agents that call iso_init at the same instant start
    # probing at different ports; _iso_alloc then guarantees the port is actually free.
    local off; off=$(( 0x$(printf '%s' "$ISO_WORKTREE" | shasum | cut -c1-3) % 60 ))
    _iso_alloc ISO_METRO_PORT  $((8090  + off))     # Metro / Expo dev server
    _iso_alloc ISO_IDB_PORT    $((10900 + off))     # idb_companion gRPC
    _iso_alloc ISO_API_PORT    $((8100  + off))     # project mock API (project hook)
    _iso_alloc ISO_FBAUTH_PORT $((9200  + off))     # firebase auth emulator
    _iso_alloc ISO_WEB_PORT    $((9300  + off))     # web dev server / chrome debug
    ISO_ADB_PORT=$(( 5560 + off*2 ))                # android console (always even; +1 is adb) — lease both
    while ! { _iso_claim_port "$ISO_ADB_PORT" && _iso_claim_port $((ISO_ADB_PORT+1)); }; do
      _iso_release_port "$ISO_ADB_PORT"
      _iso_release_port $((ISO_ADB_PORT+1))
      ISO_ADB_PORT=$((ISO_ADB_PORT+2))
    done
    for v in ISO_METRO_PORT ISO_IDB_PORT ISO_API_PORT ISO_FBAUTH_PORT ISO_WEB_PORT ISO_ADB_PORT; do
      printf '%s=%s\n' "$v" "${!v}"
    done > "$pf"
  fi

  # The emulator's serial always follows its console port, so DERIVE it here instead of
  # letting iso_android_up be the only thing that sets it. Every tool call is a new shell;
  # without this, iso_android_shot and iso_down target -s "" and silently do nothing (the
  # emulator survives teardown and the AVD leaks).
  ISO_SERIAL="emulator-${ISO_ADB_PORT}"

  # Same new-shell problem for iOS: iso_ios_up records the sim's UDID in
  # $ISO_SCRATCH/udid, but only the shell that ran it holds ISO_UDID — every
  # later shell's helpers (iso_shot, iso_tap, iso_ios_install) would target
  # --udid "" and fail with "Invalid device:". Restore it from that record, which
  # iso_ios_up rewrites on every provision and teardown removes with the sim. The
  # record always wins: an ISO_UDID inherited from another identity's shell would
  # steer this agent's taps at that simulator and let iso_down delete it.
  ISO_UDID="$(_iso_recorded_udid)"
  if [ -n "$ISO_UDID" ]; then export ISO_UDID; else unset ISO_UDID; fi

  export ISO_WORKTREE ISO_TAG ISO_METRO_PORT ISO_IDB_PORT ISO_API_PORT \
         ISO_FBAUTH_PORT ISO_WEB_PORT ISO_ADB_PORT ISO_SERIAL ISO_SCRATCH ISO_EVIDENCE
  printf 'iso tag=%s metro=%s idb=%s api=%s fbauth=%s web=%s adb=%s (fresh free ports)\n' \
    "$ISO_TAG" "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" \
    "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" "$ISO_ADB_PORT"
}

# Non-mutating prerequisite check. Run before provisioning so missing host tools fail once,
# before a native build or simulator boot has spent minutes.
iso_doctor() {
  local target="${1:-ios}" missing=0 tool pick
  for tool in git gh jq shasum lsof python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "missing: $tool" >&2; missing=1; }
  done
  case "$target" in
    ios)
      for tool in xcrun idb idb_companion npx; do
        command -v "$tool" >/dev/null 2>&1 || { echo "missing: $tool" >&2; missing=1; }
      done
      if [ "$missing" = 0 ]; then
        pick="$(_iso_pick_ios)"
        [ -n "$pick" ] || { echo "missing: compatible installed iOS runtime/device type" >&2; missing=1; }
      fi
      ;;
    android)
      iso_android_env
      for tool in adb avdmanager emulator; do
        command -v "$tool" >/dev/null 2>&1 || { echo "missing: $tool" >&2; missing=1; }
      done
      ;;
    web) ;;
    *) echo "usage: iso_doctor [ios|android|web]" >&2; return 2 ;;
  esac
  [ "$missing" = 0 ] || return 1
  echo "iso doctor: $target prerequisites ready"
}

# Hash only native-build inputs. Projects can use this as the exact key for a persistent
# dev-client artifact cache; storing/restoring the artifact remains project-owned.
_iso_native_digest() {
  local file="${1:?}" deps
  # A package.json that is not valid JSON (a test fixture, say) is hashed whole instead.
  if [ "${file##*/}" = package.json ] && deps="$(python3 -c '
import json, sys
data = json.load(open(sys.argv[1]))
keys = ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies",
        "resolutions", "overrides", "packageManager")
json.dump({key: data.get(key) for key in keys if key in data}, sys.stdout,
          sort_keys=True, separators=(",", ":"))
' "$file" 2>/dev/null)"; then
    printf '%s' "$deps" | shasum -a 256
  else
    shasum -a 256 "$file"
  fi
}

iso_native_key() {
  local root file inputs
  if [ "$#" -gt 0 ]; then
    for file in "$@"; do
      [ -f "$file" ] || { echo "native key input not found: $file" >&2; return 1; }
    done
    for file in "$@"; do printf '%s\t' "$file"; _iso_native_digest "$file"; done \
      | shasum -a 256 | awk '{print $1}'
    return 0
  fi
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    echo "iso_native_key: not in a git checkout — pass the native input files explicitly" >&2
    return 1
  }
  # Match at any depth: an app under mobile/ must change the key when mobile/ios/Podfile.lock
  # changes, not only when a root-level file does. Paths stay checkout-relative so the key is
  # identical across worktrees.
  inputs="$(
    cd "$root" || exit 1
    git ls-files -z --cached --others --exclude-standard -- \
      ':(glob)**/package.json' ':(glob)**/yarn.lock' ':(glob)**/package-lock.json' \
      ':(glob)**/pnpm-lock.yaml' ':(glob)**/app.json' ':(glob)**/app.config.js' \
      ':(glob)**/app.config.ts' ':(glob)**/react-native.config.js' ':(glob)**/ios/Podfile.lock' \
      ':(glob)**/ios/Podfile' ':(glob)**/ios/*.xcodeproj/project.pbxproj' \
      ':(glob)**/android/settings.gradle' ':(glob)**/android/build.gradle' \
      ':(glob)**/android/app/build.gradle' ':(glob)**/android/gradle.properties' \
      ':(glob)**/android/gradle/wrapper/gradle-wrapper.properties' ':(glob)**/patches/*.patch' \
      | LC_ALL=C sort -zu | while IFS= read -r -d '' file; do
          [ -f "$file" ] || continue
          printf '%s\t' "$file"
          _iso_native_digest "$file"
        done
  )" || return 1
  [ -n "$inputs" ] || { echo "no native build inputs found" >&2; return 1; }
  printf '%s' "$inputs" | shasum -a 256 | awk '{print $1}'
}

# Default device set (NOT a private --set): a private set is invisible to idb_companion,
# so taps/typing fail. Each agent's device is unique by name (ci-<worktree>) + targeted by UDID.
_iso_simctl() { xcrun simctl "$@"; }

# The simulator this identity provisioned, or nothing. Never trust an inherited ISO_UDID.
_iso_recorded_udid() {
  local udid
  udid="$(cat "$ISO_SCRATCH/udid" 2>/dev/null || true)"
  if printf '%s' "$udid" | grep -Eq '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$'; then
    printf '%s' "$udid"
  fi
}

# Succeeds only once the simulator is really gone, so a failed delete keeps its record.
_iso_sim_delete() {
  local udid="${1:?}" out devices
  _iso_simctl shutdown "$udid" >/dev/null 2>&1 || true      # already shut down is fine
  out="$(_iso_simctl delete "$udid" 2>&1)" && return 0
  devices="$(_iso_simctl list devices 2>&1)" || {
    echo "simctl delete $udid failed and the device list is unavailable: $out" >&2
    return 1
  }
  case "$devices" in *"($udid)"*) echo "simctl delete $udid failed: $out" >&2; return 1 ;; esac
}

# ---------------------------------------------------------------------------
# iOS simulator (private device set; targeted only by UDID)
# ---------------------------------------------------------------------------
# iso_ios_list — show installed iPhone device types + iOS runtimes (what you can create).
iso_ios_list() {
  echo "iPhone device types:"; xcrun simctl list devicetypes | grep iPhone
  echo "iOS runtimes:";        xcrun simctl list runtimes | grep iOS
}

# _iso_pick_ios — echo a COMPATIBLE "runtime-id\ndevicetype-id" pair: newest available
# iOS runtime + the highest-numbered iPhone that runtime actually supports. (Pairing a
# new runtime with an arbitrary old device type fails with SimError 403 "Incompatible device".)
_iso_pick_ios() {
  python3 - <<'PY'
import subprocess, json, re, sys
out = subprocess.run(["xcrun", "simctl", "list", "runtimes", "-j"],
                     capture_output=True, text=True).stdout
rts = [r for r in json.loads(out)["runtimes"]
       if r["name"].startswith("iOS") and r.get("isAvailable")]
if not rts:
    sys.exit(0)
ver = lambda r: tuple(int(x) for x in re.findall(r"\d+", r.get("version", "0")))
rt = sorted(rts, key=ver)[-1]
model = lambda n: int(m.group(1)) if (m := re.search(r"iPhone (\d+)", n)) else 0
iphones = [d for d in rt.get("supportedDeviceTypes", []) if "iPhone" in d.get("name", "")]
if not iphones:
    sys.exit(0)
print(rt["identifier"])
print(sorted(iphones, key=lambda d: model(d["name"]))[-1]["identifier"])
PY
}

# iso_ios_up [devicetype-id] [runtime-id]   — defaults resolve a compatible newest iPhone + iOS.
# No iOS runtime installed? Install one (no App Store): xcodebuild -downloadPlatform iOS
iso_ios_up() {
  _iso_require_identity || return 2
  iso_touch
  local dtype="${1:-}" rt="${2:-}"
  if [ -z "$dtype" ] || [ -z "$rt" ]; then
    local pick; pick="$(_iso_pick_ios)"
    rt="${rt:-$(printf '%s\n' "$pick" | sed -n 1p)}"
    dtype="${dtype:-$(printf '%s\n' "$pick" | sed -n 2p)}"
  fi
  [ -n "$rt" ]    || { echo "no iOS runtime installed — run: xcodebuild -downloadPlatform iOS"; return 1; }
  [ -n "$dtype" ] || { echo "no compatible iPhone device type for the runtime"; return 1; }
  # A BOOTED device with this name belongs to a live run — reuse it, never delete it. This
  # unconditional delete is what used to let a second agent kill a first agent's simulator.
  local live
  # Exact device-name match: a substring match would also catch "xci-foo" or "ci-foo-bar".
  live="$(_iso_simctl list devices | awk -v tag="$ISO_TAG" '
            { line = $0; sub(/^[ \t]+/, "", line); i = index(line, " (")
              if (i > 0 && substr(line, 1, i - 1) == tag && index(line, "(Booted)")) print line }' \
          | grep -oE '[0-9A-Fa-f-]{36}' | head -1)"
  if [ -n "$live" ]; then
    ISO_UDID="$live"; export ISO_UDID
    echo "$ISO_UDID" > "$ISO_SCRATCH/udid"
    # "Booted" can precede boot completion: a retry after a bootstatus failure must still wait.
    _iso_simctl bootstatus "$ISO_UDID" -b >/dev/null || {
      echo "simulator $ISO_UDID did not finish booting; iso_down removes it" >&2
      return 1
    }
    echo "ios udid=$ISO_UDID (already booted as $ISO_TAG — reusing, not recreating)"
    return 0
  fi
  _iso_simctl delete "$ISO_TAG" 2>/dev/null || true     # only a SHUT-DOWN leftover gets replaced
  ISO_UDID="$(_iso_simctl create "$ISO_TAG" "$dtype" "$rt")" || { echo "create failed: $ISO_UDID"; return 1; }
  echo "$ISO_UDID" > "$ISO_SCRATCH/udid"
  _iso_simctl boot "$ISO_UDID" || { echo "simctl boot $ISO_UDID failed; iso_down removes it" >&2; return 1; }
  _iso_simctl bootstatus "$ISO_UDID" -b >/dev/null || {
    echo "simulator $ISO_UDID did not finish booting; iso_down removes it" >&2
    return 1
  }
  export ISO_UDID
  echo "ios udid=$ISO_UDID ($dtype / $rt)"
}

iso_ios_install() { iso_touch; _iso_simctl install "$ISO_UDID" "$1"; }            # .app path
iso_ios_launch()  { iso_touch; _iso_simctl launch --terminate-running-process "$ISO_UDID" "$1"; }  # bundle id

# Point the installed dev client at THIS agent's dev server (no GUI menu).
# arg1 = url scheme (e.g. "myapp"). EXPO-SPECIFIC: the path is expo-development-client's.
# Any other stack uses iso_ios_openurl with whatever deep link the app actually handles.
iso_ios_load() {
  iso_touch
  _iso_simctl openurl "$ISO_UDID" \
    "${1}://expo-development-client/?url=http://127.0.0.1:${ISO_METRO_PORT}"
}
iso_ios_openurl() { iso_touch; _iso_simctl openurl "$ISO_UDID" "$1"; }   # any deep link, any stack

# ---------------------------------------------------------------------------
# idb companion — one per UDID on this agent's port; then drive via idb client
# ---------------------------------------------------------------------------
# Xcode 27 moved SimulatorKit.framework out of Developer/Library/PrivateFrameworks (the
# path idb_companion hardcodes) into Contents/SharedFrameworks, so every HID call — tap,
# text, swipe, button — fails with "SimulatorKit is required for HID interactions" while
# describe-all and simctl screenshots keep working. idb is unmaintained here (companion
# built 2022), so point it at a DEVELOPER_DIR that has the framework where it expects.
# The shim must mirror Xcode's BUNDLE layout: FBControlCore reads ../Info.plist off the
# developer dir, so a bare directory of symlinks aborts on a missing plist.
_iso_xcode_shim() {
  local dev shim
  dev="$(xcode-select -p 2>/dev/null)" || return 1
  [ -d "$dev/Library/PrivateFrameworks/SimulatorKit.framework" ] && { printf '%s' "$dev"; return 0; }
  local shared="${dev%/Contents/Developer}/Contents/SharedFrameworks/SimulatorKit.framework"
  [ -d "$shared" ] || { printf '%s' "$dev"; return 0; }   # nothing to shim; use Xcode as-is
  shim="$HOME/.local/state/iso-runtime/xcode-shim/Contents"
  if [ ! -e "$shim/Developer/Library/PrivateFrameworks/SimulatorKit.framework" ]; then
    mkdir -p "$shim/Developer/Library/PrivateFrameworks" || return 1
    ln -sfn "${dev%/Developer}/Info.plist" "$shim/Info.plist"
    ln -sfn "${dev%/Developer}/version.plist" "$shim/version.plist" 2>/dev/null
    local entry
    for entry in "$dev"/*; do ln -sfn "$entry" "$shim/Developer/$(basename "$entry")"; done
    for entry in "$dev"/Library/*; do ln -sfn "$entry" "$shim/Developer/Library/$(basename "$entry")"; done
    ln -sfn "$shared" "$shim/Developer/Library/PrivateFrameworks/SimulatorKit.framework"
  fi
  printf '%s' "$shim/Developer"
}

# The idb client can AUTO-SPAWN a companion, and companions log their inherited environment, so
# every idb process starts through this shim: it passes on only the nonsecret keys below, read
# from the caller's environment at exec time. It is a program, not `env -i KEY=VALUE ...` in
# argv, because _iso_spawn_group compares the recorded command and PATH differs between shells.
_ISO_IDB_ENV=(/bin/sh -c 'exec env -i \
  HOME="${HOME:-}" PATH="${PATH:-/usr/bin:/bin}" TMPDIR="${TMPDIR:-/tmp}" \
  USER="${USER:-}" LOGNAME="${LOGNAME:-}" SHELL="${SHELL:-/bin/sh}" \
  LANG="${LANG:-}" LC_ALL="${LC_ALL:-}" LC_CTYPE="${LC_CTYPE:-}" \
  DEVELOPER_DIR="${DEVELOPER_DIR:-}" "$@"' idb-env)

# No fallback to the unshimmed Xcode: on Xcode 27 idb would start but every HID call would fail.
_iso_idb_developer_dir() {
  _iso_xcode_shim || {
    echo "iso: could not compute a DEVELOPER_DIR for idb (xcode-select or the SimulatorKit shim failed)" >&2
    return 1
  }
}

_iso_idb() {
  local developer_dir; developer_dir="$(_iso_idb_developer_dir)" || return 1
  DEVELOPER_DIR="$developer_dir" "${_ISO_IDB_ENV[@]}" idb "$@"
}

iso_idb_up() {
  iso_touch
  local developer_dir; developer_dir="$(_iso_idb_developer_dir)" || return 1
  # DEVELOPER_DIR rides in the spawned argv, not the spawner's env: python3 may be Apple's xcrun shim, which dies on it.
  _iso_spawn_group companion "$ISO_EVIDENCE/companion.log" \
    env DEVELOPER_DIR="$developer_dir" "${_ISO_IDB_ENV[@]}" idb_companion --udid "$ISO_UDID" --grpc-port "$ISO_IDB_PORT" || return 1
  _iso_wait_port "$ISO_IDB_PORT" companion || return 1
  _iso_idb connect 127.0.0.1 "$ISO_IDB_PORT" >/dev/null 2>&1 || {
    echo "idb could not connect to companion on $ISO_IDB_PORT" >&2
    return 1
  }
  echo "idb companion on 127.0.0.1:$ISO_IDB_PORT"
}
iso_ui_tree() { iso_touch; _iso_idb ui describe-all --udid "$ISO_UDID"; }        # a11y frames in POINTS
iso_tap()  { iso_touch; _iso_idb ui tap  --udid "$ISO_UDID" "$1" "$2" --duration "${3:-0.15}"; }  # RN Pressable needs duration
iso_type() { iso_touch; _iso_idb ui text --udid "$ISO_UDID" "$1"; }

# ---------------------------------------------------------------------------
# Dev server / bundler — a dedicated one per agent, on $ISO_METRO_PORT
# ---------------------------------------------------------------------------
# The default command is Expo's, because that's what most projects here are. ANY other stack
# — bare React Native, Vite, Next, a backend dev server — sets ISO_BUNDLER_CMD instead. The
# only requirement is that the command binds $ISO_METRO_PORT and stays in the foreground:
#   ISO_BUNDLER_CMD='npm run dev -- --port $ISO_METRO_PORT' iso_metro_up
iso_metro_up() {
  local pid="" cmd
  iso_touch
  # This agent's own server is reused or refused by _iso_spawn_group, by command.
  if ! _iso_pid_owned metro && ! _iso_port_free "$ISO_METRO_PORT"; then
    echo "dev server: leased port $ISO_METRO_PORT is occupied by an unowned process" >&2
    return 1
  fi
  cmd="${ISO_BUNDLER_CMD:-npx expo start --dev-client --port $ISO_METRO_PORT}"
  _iso_spawn_group metro "$ISO_EVIDENCE/metro.log" \
    env RCT_METRO_PORT="$ISO_METRO_PORT" sh -c "$cmd" || return 1
  pid="$(cat "$ISO_SCRATCH/metro.pid")"
  _iso_wait_port "$ISO_METRO_PORT" metro || return 1
  echo "dev server ready on port $ISO_METRO_PORT (pid $pid): $cmd"
}

# ---------------------------------------------------------------------------
# Evidence capture (iOS by default; pass serial for android)
# ---------------------------------------------------------------------------
iso_shot() {  # iso_shot <name>  — capture to $ISO_EVIDENCE (a tmp dir), echo the path
  iso_touch
  local out="$ISO_EVIDENCE/$(printf '%s' "${1:-shot}" | tr ' /' '__').png"
  _iso_simctl io "$ISO_UDID" screenshot "$out" && echo "$out"
}

# iso_publish <png> [name] — upload a screenshot so it renders INLINE in a PR body.
# Pushes to the evidence repo named by ISO_EVIDENCE_REPO=owner/repo (private-repo PRs don't
# render private images, so it is usually PUBLIC) and echoes a raw URL you can drop into the
# PR description as ![name](url). MOCK-DATA shots only. There is deliberately no default repo:
# an unset variable must not publish a private project's screenshot somewhere public.
iso_publish() {
  local file="${1:?png path required}" name="${2:-$(basename "$1")}" repo="${ISO_EVIDENCE_REPO:-}"
  local key="${ISO_TAG:-shot}/$(date +%s)-${name%.png}.png" body
  [ -n "$repo" ] || {
    echo "iso_publish: set ISO_EVIDENCE_REPO=owner/repo to the evidence repo authorized for this project" >&2
    return 2
  }
  [ -f "$file" ] || { echo "iso_publish: no such file: $file" >&2; return 1; }
  # The base64 body goes through a file: as one argument it exceeds ARG_MAX (1 MiB on macOS)
  # for any screenshot over ~750 KB.
  body="$(mktemp "${TMPDIR:-/tmp}/iso-publish.XXXXXX")" || return 1
  python3 -c '
import base64, json, sys
with open(sys.argv[1], "rb") as source:
    content = base64.b64encode(source.read()).decode()
json.dump({"message": sys.argv[2], "content": content}, sys.stdout)
' "$file" "evidence: ${key}" > "$body" || { rm -f "$body"; return 1; }
  if gh api -X PUT "repos/${repo}/contents/${key}" --input "$body" >/dev/null; then
    rm -f "$body"
    echo "https://raw.githubusercontent.com/${repo}/main/${key}"
  else
    rm -f "$body"
    echo "iso_publish failed — is ${repo} created + public, and gh authed?" >&2
    return 1
  fi
}
iso_oslog() {  # stream app oslog to a file in the background; arg1 = process name filter
  iso_touch
  _iso_spawn_group oslog "$ISO_EVIDENCE/oslog.txt" \
    xcrun simctl spawn "$ISO_UDID" log stream --level=debug \
    --predicate "processImagePath CONTAINS \"${1:-}\"" \
    || return 1
}

# ---------------------------------------------------------------------------
# Android (optional) — adb serial is the UDID-equivalent; always pass -s
# ---------------------------------------------------------------------------
# iso_android_env — point ANDROID_HOME at the SDK and put its tools on PATH for THIS shell.
# (On many Macs only `adb` is on PATH; sdkmanager/avdmanager/emulator live under the SDK.)
iso_android_env() {
  export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
  export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
}

# iso_android_list — installed system images (what you can create an AVD from).
iso_android_list() {
  iso_android_env
  sdkmanager --list_installed 2>/dev/null | grep -i "system-images" \
    || echo "(none — install one, e.g.: sdkmanager 'system-images;android-35;google_apis;x86_64')"
}

# iso_android_up [system-image] — install the image if needed, then create + boot a headless AVD.
# Default system image, chosen for THIS host: an x86_64 image on Apple Silicon has no
# hardware acceleration and is effectively unusable, so match the host arch. Prefer an
# image that's already on disk — otherwise a bare `iso_android_up` triggers a multi-GB
# download before it will boot anything.
_iso_android_default_img() {
  local abi api tag d
  case "$(uname -m)" in arm64|aarch64) abi="arm64-v8a" ;; *) abi="x86_64" ;; esac
  d="${ANDROID_HOME:-$HOME/Library/Android/sdk}/system-images"
  if [ -d "$d" ]; then
    for api in $(ls -1 "$d" 2>/dev/null | sort -rV); do          # newest API level first
      for tag in google_apis google_apis_playstore default aosp_atd; do
        [ -d "$d/$api/$tag/$abi" ] && { printf '%s' "system-images;$api;$tag;$abi"; return 0; }
      done
    done
  fi
  printf '%s' "system-images;android-35;google_apis;$abi"        # nothing installed — fetch this
}

_iso_android_wait_boot() {
  local timeout="${ISO_ANDROID_BOOT_TIMEOUT:-180}" attempt=0 completed="" state=""
  case "$timeout" in ""|*[!0-9]*) timeout=180 ;; esac
  while [ "$attempt" -lt "$timeout" ]; do
    state="$(adb -s "$ISO_SERIAL" get-state 2>/dev/null || true)"
    if [ "$state" = device ]; then
      completed="$(adb -s "$ISO_SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
    fi
    if [ "$state" = device ] && [ "$completed" = 1 ]; then
      adb -s "$ISO_SERIAL" shell cmd package list packages >/dev/null 2>&1 || {
        attempt=$((attempt+1)); sleep 1; continue
      }
      return 0
    fi
    attempt=$((attempt+1)); sleep 1
  done
  echo "android emulator $ISO_SERIAL did not finish booting within ${timeout}s" >&2
  tail -20 "$ISO_EVIDENCE/emulator.log" >&2 2>/dev/null || true
  return 1
}

# Guest RAM for every AVD. The 2 GB default idles at its low watermark, where the API 36
# guest kernel's vsock TX path (one linear order-5 allocation per 64 KiB chunk) fails with
# ENOMEM; adbd then drops the transport, so large exec-out/pull/uiautomator output
# ends early with exit 0 and the serial goes briefly offline.
_ISO_ANDROID_RAM_MB=4096

iso_android_up() {
  _iso_require_identity || return 2
  iso_touch
  iso_android_env
  local img="${1:-$(_iso_android_default_img)}"
  local log="${ISO_SCRATCH:-/tmp}/sdkmanager.log"
  # `avdmanager create --force` overwrites an existing AVD — including one a live emulator is
  # running from. If this identity's emulator is up, or still booting (adb shows it offline or
  # not at all yet), wait for it and reuse it rather than recreating underneath it.
  if _iso_pid_owned emulator \
     || { [ -n "${ISO_SERIAL:-}" ] && adb devices 2>/dev/null | grep -qE "^${ISO_SERIAL}[[:space:]]+device"; }; then
    _iso_android_wait_boot || return 1
    # A first call that timed out in the boot wait never reached its reverse below.
    adb -s "$ISO_SERIAL" reverse "tcp:${ISO_METRO_PORT}" "tcp:${ISO_METRO_PORT}" || true
    echo "android serial=$ISO_SERIAL already running (avd $ISO_TAG) — reusing, not recreating"
    return 0
  fi
  # Don't suggest `sdkmanager` here: sdkmanager IS part of cmdline-tools, so if avdmanager
  # is missing sdkmanager is too. These are the paths that work from nothing.
  command -v avdmanager >/dev/null || {
    cat >&2 <<EOF
avdmanager not found — Android cmdline-tools are not installed under $ANDROID_HOME.
(sdkmanager lives in cmdline-tools too, so it can't be used to bootstrap them.)

Install one of these, then re-run:
  brew install --cask android-commandlinetools
      then point this at it, once:
      ln -s "\$(brew --prefix)/share/android-commandlinetools/cmdline-tools/latest" \\
            "$ANDROID_HOME/cmdline-tools/latest"
  or Android Studio -> Settings -> Languages & Frameworks -> Android SDK
      -> SDK Tools -> tick "Android SDK Command-line Tools"
  or unzip Google's commandlinetools-mac zip into
      $ANDROID_HOME/cmdline-tools/latest/   (bin/ must land directly inside 'latest')
EOF
    return 1
  }
  # `yes` always dies of SIGPIPE once sdkmanager exits, so the PIPELINE's status is 141 even
  # on a clean install the moment anything turns pipefail on. Read sdkmanager's own status.
  yes | sdkmanager --install "$img" > "$log" 2>&1
  if [ "${PIPESTATUS[1]}" -ne 0 ]; then
    echo "could not install $img — full output in $log"; tail -3 "$log"; return 1
  fi
  export ANDROID_AVD_HOME="${ISO_SCRATCH}/avd"; mkdir -p "$ANDROID_AVD_HOME"
  echo no | avdmanager create avd -n "$ISO_TAG" -k "$img" --force >/dev/null
  _iso_spawn_group emulator "$ISO_EVIDENCE/emulator.log" \
    emulator -avd "$ISO_TAG" -no-window -no-audio -no-boot-anim -no-snapshot \
      -memory "$_ISO_ANDROID_RAM_MB" -port "$ISO_ADB_PORT" || return 1
  ISO_SERIAL="emulator-${ISO_ADB_PORT}"; export ISO_SERIAL
  _iso_android_wait_boot || return 1
  adb -s "$ISO_SERIAL" reverse "tcp:${ISO_METRO_PORT}" "tcp:${ISO_METRO_PORT}" || true
  echo "android serial=$ISO_SERIAL (avd $ISO_TAG, $img)"
}
iso_android_shot() {
  iso_touch
  local out="$ISO_EVIDENCE/$(printf '%s' "${1:-shot}" | tr ' /' '__').png"
  adb -s "$ISO_SERIAL" exec-out screencap -p > "$out" && echo "$out"
}

# ---------------------------------------------------------------------------
# Web — isolated headless Chrome profile + debug port (for dashboard/landing)
# ---------------------------------------------------------------------------
iso_web_profile() {  # echoes the flags to pass to chrome/chromium for THIS agent
  iso_touch
  local prof="${ISO_SCRATCH}/chrome-profile"; mkdir -p "$prof"
  echo "--user-data-dir=$prof --remote-debugging-port=$ISO_WEB_PORT --headless=new --no-first-run"
}

# Launch any project-owned server/browser in the background and register its PID so iso_down
# and the collector can account for it. Pass arguments directly; use `env KEY=value command`
# for per-process environment rather than wrapping a shell string.
iso_background() {  # iso_background <name> <command> [args...]
  local name="${1:?background process name required}" pid; shift
  case "$name" in ""|.*|*[!A-Za-z0-9._-]*) echo "invalid background process name: $name" >&2; return 2 ;; esac
  [ "$#" -gt 0 ] || { echo "background command required" >&2; return 2; }
  iso_touch
  _iso_spawn_group "$name" "$ISO_EVIDENCE/$name.log" "$@" || return 1
  pid="$(cat "$ISO_SCRATCH/$name.pid")"
  echo "$name started (process group $pid, log $ISO_EVIDENCE/$name.log)"
}

# ---------------------------------------------------------------------------
# Teardown — idempotent; only touches this agent's slot
# ---------------------------------------------------------------------------
iso_down() {
  [ -n "${ISO_SCRATCH:-}" ] && [ -n "${ISO_WORKTREE:-}" ] || {
    echo "iso_down requires iso_init in this shell" >&2
    return 1
  }
  case "$ISO_SCRATCH" in "$_ISO_ROOT/$ISO_WORKTREE") ;; *)
    echo "refusing unsafe scratch path: $ISO_SCRATCH" >&2; return 1 ;;
  esac
  local pidfile pid name pgid owned_groups="" owned_names="" attempt live unresolved=0
  local grace="${ISO_TEARDOWN_GRACE_TICKS:-50}"
  case "$grace" in ""|*[!0-9]*) grace=50 ;; esac
  if _iso_pid_owned emulator; then
    adb -s "$ISO_SERIAL" emu kill 2>/dev/null
  fi
  for pidfile in "$ISO_SCRATCH"/*.pgid; do
    [ -f "$pidfile" ] || continue
    name="${pidfile##*/}"; name="${name%.pgid}"
    if _iso_pid_owned "$name"; then
      pid="$(cat "$pidfile" 2>/dev/null)"
      pgid="$(ps -p "$pid" -o pgid= 2>/dev/null | tr -d ' ')"
      if [ "$pgid" = "$pid" ]; then
        kill -TERM -- "-$pid" 2>/dev/null
        owned_groups="$owned_groups $pid"
      fi
    else
      echo "skip stale process-group record: $name" >&2
    fi
  done
  for pidfile in "$ISO_SCRATCH"/*.pid; do
    [ -f "$pidfile" ] || continue
    name="${pidfile##*/}"; name="${name%.pid}"
    [ -f "$ISO_SCRATCH/$name.pgid" ] && continue
    pid="$(cat "$pidfile" 2>/dev/null)"
    if _iso_pid_owned "$name"; then
      kill -TERM "$pid" 2>/dev/null
      owned_names="$owned_names $name"
    else
      echo "skip stale process record: $name" >&2
    fi
  done
  attempt=0
  while [ "$attempt" -lt "$grace" ]; do
    live=0
    for pgid in $owned_groups; do kill -0 -- "-$pgid" 2>/dev/null && live=1; done
    for name in $owned_names; do _iso_pid_owned "$name" && live=1; done
    [ "$live" = 0 ] && break
    attempt=$((attempt+1)); sleep 0.1
  done
  for pgid in $owned_groups; do
    if kill -0 -- "-$pgid" 2>/dev/null; then kill -KILL -- "-$pgid" 2>/dev/null; fi
    wait "$pgid" 2>/dev/null || true
  done
  for name in $owned_names; do
    pid="$(cat "$ISO_SCRATCH/$name.pid" 2>/dev/null)"
    _iso_pid_owned "$name" && kill -KILL "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null || true
  done
  attempt=0
  while [ "$attempt" -lt 20 ]; do
    live=0
    for pgid in $owned_groups; do kill -0 -- "-$pgid" 2>/dev/null && live=1; done
    for name in $owned_names; do _iso_pid_owned "$name" && live=1; done
    [ "$live" = 0 ] && break
    attempt=$((attempt+1)); sleep 0.1
  done
  for pgid in $owned_groups; do kill -0 -- "-$pgid" 2>/dev/null && unresolved=1; done
  for name in $owned_names; do _iso_pid_owned "$name" && unresolved=1; done
  if [ "$unresolved" != 0 ]; then
    echo "teardown incomplete; refusing to release this runtime's leases" >&2
    return 1
  fi
  local udid; udid="$(_iso_recorded_udid)"
  if [ -n "$udid" ] && ! _iso_sim_delete "$udid"; then
    echo "teardown incomplete; keeping simulator $udid's record and this runtime's leases" >&2
    return 1
  fi
  if [ -d "${ISO_SCRATCH}/avd" ]; then
    iso_android_env 2>/dev/null || true
    ANDROID_AVD_HOME="${ISO_SCRATCH}/avd" avdmanager delete avd -n "$ISO_TAG" 2>/dev/null
  fi
  for p in "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" \
           "$ISO_ADB_PORT" "$((ISO_ADB_PORT+1))"; do _iso_release_port "$p"; done
  # Keep evidence plus the managed/activity markers for the 10-day collector. Drop the pins so
  # the next iso_init re-probes and acquires fresh leases.
  find "$ISO_SCRATCH" -mindepth 1 -not -path "${ISO_EVIDENCE}*" \
       -not -name .managed -not -name .last-active -delete 2>/dev/null || true
  touch "$ISO_SCRATCH/.last-active"
  echo "iso ${ISO_TAG:-?} torn down (evidence kept at $ISO_EVIDENCE)"
}

# ---------------------------------------------------------------------------
# Smoke — can this identity boot a device that answers? Leaves nothing behind.
# ---------------------------------------------------------------------------
# iso_smoke ios|android: boot, launch Settings and check it runs, iso_down, assert the device is gone.
# Exit 0 ok; 1 boot, response or teardown failed; 2 refused (usage, no identity, or the identity
# already has a device: iso_down covers the whole identity, so it must not adopt a live one);
# 3 a prerequisite is missing, named on stderr, with nothing created and nothing downloaded.
_iso_smoke_ios_check() {
  command -v xcrun >/dev/null 2>&1 && [ -n "$(_iso_pick_ios 2>/dev/null)" ] || {
    echo "iso_smoke: NO_IOS_RUNTIME: no usable iOS simulator runtime — run: xcodebuild -downloadPlatform iOS" >&2
    return 3
  }
}

_iso_smoke_ios_present() {  # a simulator named for this identity exists, running or not
  _iso_simctl list devices | awk -v tag="$ISO_TAG" '
    { line = $0; sub(/^[ \t]+/, "", line); i = index(line, " (")
      if (i > 0 && substr(line, 1, i - 1) == tag) found = 1 }
    END { exit !found }'
}

_iso_smoke_ios_run() {
  iso_ios_up || { echo "iso_smoke: BOOT_FAILED: iso_ios_up failed for $ISO_TAG" >&2; return 1; }
  iso_ios_launch com.apple.Preferences >/dev/null \
    && _iso_simctl spawn "$ISO_UDID" launchctl list | grep 'UIKitApplication:com.apple.Preferences' >/dev/null || {
    echo "iso_smoke: NO_RESPONSE: Settings is not running on $ISO_UDID after launch" >&2
    return 1
  }
}

_iso_smoke_android_check() {
  local tool img
  iso_android_env
  for tool in adb avdmanager emulator sdkmanager; do
    command -v "$tool" >/dev/null 2>&1 || {
      echo "iso_smoke: NO_ANDROID_SDK: $tool not found (ANDROID_HOME=$ANDROID_HOME)" >&2
      return 3
    }
  done
  img="$(_iso_android_default_img)"
  [ -d "$ANDROID_HOME/${img//;//}" ] || {
    echo "iso_smoke: NO_ANDROID_SYSTEM_IMAGE: no system image under $ANDROID_HOME/system-images — install one, e.g.: sdkmanager \"$img\"" >&2
    return 3
  }
}

_iso_smoke_android_present() {  # this identity's AVD exists or its emulator answers adb
  [ -d "$ISO_SCRATCH/avd/$ISO_TAG.avd" ] || [ "$(adb -s "$ISO_SERIAL" get-state 2>/dev/null)" = device ]
}

_iso_smoke_android_run() {
  iso_android_up || { echo "iso_smoke: BOOT_FAILED: iso_android_up failed for $ISO_TAG" >&2; return 1; }
  adb -s "$ISO_SERIAL" shell am start -W -a android.settings.SETTINGS 2>&1 | grep 'Status: ok' >/dev/null || {
    echo "iso_smoke: NO_RESPONSE: Settings did not start on $ISO_SERIAL" >&2
    return 1
  }
}

iso_smoke() {
  local platform="${1:-}" status=0
  case "$platform" in
    ios|android) ;;
    *) echo "usage: iso_smoke ios|android" >&2; return 2 ;;
  esac
  _iso_require_identity || return 2
  "_iso_smoke_${platform}_check" || return $?
  if "_iso_smoke_${platform}_present"; then
    echo "iso_smoke: DEVICE_EXISTS: $ISO_TAG already has a $platform device — iso_down first, or smoke under another ISO_WORKTREE" >&2
    return 2
  fi
  iso_touch
  "_iso_smoke_${platform}_run" || status=1
  iso_down || status=1
  if "_iso_smoke_${platform}_present"; then
    echo "iso_smoke: DEVICE_LEFT: a $platform device for $ISO_TAG survives iso_down" >&2
    status=1
  fi
  [ "$status" != 0 ] || echo "iso_smoke $platform: ok"
  return "$status"
}
