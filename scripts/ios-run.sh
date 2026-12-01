#!/usr/bin/env bash
# Run ReMuzik on the iOS Simulator or a paired physical iPhone.
# Physical devices get a STANDALONE build (UI bundled, no dev server needed); `dev` gives hot reload.
#
# Usage:
#   scripts/ios-run.sh                  # interactive: pick simulator / device
#   scripts/ios-run.sh simulator [name] # default name: iPhone 18 Pro
#   scripts/ios-run.sh device [name]    # STANDALONE on a physical phone: build with the UI bundled,
#                                       # install, launch; needs no Mac, vite or dev server afterwards.
#                                       # Default name: first connected physical phone
#   scripts/ios-run.sh sim
#   scripts/ios-run.sh physical
#   scripts/ios-run.sh install [name]   # same as `device`
#   scripts/ios-run.sh dev [name]       # HOT RELOAD: `tauri ios dev` against vite on this Mac (phone
#                                       # shows a blank window once the dev server stops)
#   scripts/ios-run.sh open             # open the Xcode project only
#   scripts/ios-run.sh status           # list simulators + physical devices
#
# Env overrides:
#   APPLE_DEVELOPMENT_TEAM   Team ID (10 chars). Auto-detected from the Apple Development cert if unset.
#   IOS_SIMULATOR            Default simulator name (default: iPhone 18 Pro)
#   IOS_DEVICE               Default physical device name (default: first connected)
#   TAURI_DEV_HOST           LAN IP for device hot-reload (auto: en0 / en1 if unset)
#
# Examples:
#   scripts/ios-run.sh simulator "iPhone 17"
#   scripts/ios-run.sh device TonyBuiz
#   IOS_DEVICE=TonyBuiz scripts/ios-run.sh physical
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "→ $*"; }

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing '$1' on PATH"
}

# Team ID (OU) from the first Apple Development certificate, e.g. HRJ3G63Q48.
detect_team_id() {
  if [[ -n "${APPLE_DEVELOPMENT_TEAM:-}" ]]; then
    echo "$APPLE_DEVELOPMENT_TEAM"
    return
  fi
  local cert name
  name=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"Apple Development: \(.*\)"/\1/p' | head -1) || true
  [[ -n "$name" ]] || return 0
  cert=$(security find-certificate -c "Apple Development: ${name%% (*}" -p 2>/dev/null | head -1) || true
  # Prefer parsing the PEM we already have via openssl on the named cert:
  security find-certificate -c "Apple Development: ${name%% (*}" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null \
    | sed -n 's/.*OU=\([^/,]*\).*/\1/p' \
    | head -1
}

lan_ip() {
  if [[ -n "${TAURI_DEV_HOST:-}" ]]; then
    echo "$TAURI_DEV_HOST"
    return
  fi
  local ip
  for iface in en0 en1; do
    ip=$(ipconfig getifaddr "$iface" 2>/dev/null || true)
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return
    fi
  done
  # Fallback: first non-loopback IPv4
  ifconfig 2>/dev/null \
    | awk '/inet / && $2 != "127.0.0.1" { print $2; exit }'
}

list_physical() {
  # "Name | UDID | State" for physical devices (JSON is stable; text columns are not).
  #
  # State is our usability label, not raw tunnelState:
  #   ready  — paired + (developer tunnel up OR USB wired + phone unlocked/booted)
  #   …      — otherwise the raw tunnel/boot hint (disconnected, shutdown, …)
  #
  # tunnelState alone is too strict: CoreDevice often reports tunnelState=disconnected
  # while the phone is still "available (paired)" over USB and Xcode/tauri can install.
  local tmp
  tmp=$(mktemp)
  if ! xcrun devicectl list devices --json-output "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    return 1
  fi
  python3 - "$tmp" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
for d in data.get("result", {}).get("devices", []):
    hw = d.get("hardwareProperties") or {}
    if hw.get("reality") != "physical":
        continue
    props = d.get("deviceProperties") or {}
    conn = d.get("connectionProperties") or {}
    name = props.get("name") or "?"
    udid = hw.get("udid") or d.get("identifier") or "?"
    paired = (conn.get("pairingState") or "") == "paired"
    tunnel = conn.get("tunnelState") or ""
    transport = conn.get("transportType") or ""
    boot = props.get("bootState") or ""
    if paired and (tunnel == "connected" or (transport == "wired" and boot == "booted")):
        state = "ready"
    else:
        state = tunnel or boot or "unavailable"
    detail = ",".join(
        x for x in (transport or None, tunnel or None, boot or None) if x
    )
    print(f"{name}\t{udid}\t{state}\t{detail}")
PY
  rm -f "$tmp"
}

# Nudge CoreDevice: listing details often brings the developer tunnel back up.
wake_physical() {
  local udid="$1"
  [[ -n "$udid" ]] || return 0
  info "Waking developer services on ${udid}..."
  xcrun devicectl device info details --device "$udid" >/dev/null 2>&1 || true
}

default_physical_name() {
  if [[ -n "${IOS_DEVICE:-}" ]]; then
    echo "$IOS_DEVICE"
    return
  fi
  list_physical | awk -F'\t' '$3=="ready" { print $1; exit }'
}

device_is_ready() {
  local name="$1"
  list_physical | awk -F'\t' -v n="$name" '$1==n && $3=="ready" { found=1 } END { exit !found }'
}

print_status() {
  echo "=== Signing ==="
  local team
  team=$(detect_team_id || true)
  if [[ -n "${team:-}" ]]; then
    echo "APPLE_DEVELOPMENT_TEAM=$team"
  else
    echo "APPLE_DEVELOPMENT_TEAM=(not found — set it before running on a physical device)"
  fi
  security find-identity -v -p codesigning 2>/dev/null | sed 's/^/  /' || true
  echo
  echo "=== Physical devices ==="
  if list_physical | grep -q .; then
    printf '  %-16s %-40s %-8s %s\n' NAME UDID STATE DETAIL
    list_physical | while IFS=$'\t' read -r name udid state detail; do
      printf '  %-16s %-40s %-8s %s\n' "$name" "$udid" "$state" "${detail:-}"
    done
  else
    echo "  (none connected)"
  fi
  echo
  echo "=== Simulators (available) ==="
  xcrun simctl list devices available 2>/dev/null \
    | awk '/iPhone|iPad/ { print "  " $0 }' | head -40
}

ensure_ui_deps() {
  if [[ ! -d "$ROOT/ui/node_modules" ]]; then
    info "ui/node_modules missing — pnpm install"
    (cd "$ROOT/ui" && pnpm install)
  fi
}

# tauri ios/desktop share vite on 5183; a leftover `pnpm dev` makes the next run fail immediately.
free_vite_port() {
  local port=5183
  local pids
  pids=$(lsof -tiTCP:"$port" -sTCP:LISTEN 2>/dev/null || true)
  if [[ -n "${pids:-}" ]]; then
    info "Freeing port ${port} (pids: ${pids})"
    # shellcheck disable=SC2086
    kill -9 $pids 2>/dev/null || true
    sleep 1
  fi
}

ensure_team() {
  local team
  team=$(detect_team_id || true)
  [[ -n "${team:-}" ]] || die "No Apple Development Team ID. Set APPLE_DEVELOPMENT_TEAM=XXXXXXXXXX"
  export APPLE_DEVELOPMENT_TEAM="$team"
  info "Using APPLE_DEVELOPMENT_TEAM=$APPLE_DEVELOPMENT_TEAM"
}

run_simulator() {
  local name="${1:-${IOS_SIMULATOR:-iPhone 18 Pro}}"
  need cargo
  ensure_ui_deps
  free_vite_port
  # Simulator builds do not need a paid team, but Tauri still accepts it if set.
  if team=$(detect_team_id); [[ -n "${team:-}" ]]; then
    export APPLE_DEVELOPMENT_TEAM="$team"
  fi
  info "Booting / targeting simulator: $name"
  xcrun simctl boot "$name" 2>/dev/null || true
  open -a Simulator 2>/dev/null || true
  info "cargo tauri ios dev \"$name\""
  exec cargo tauri ios dev "$name"
}

# Hot-reload dev build. The app loads the UI from vite on this Mac's LAN IP, so it only works
# while `tauri ios dev` is running here — for a phone that keeps working on its own use `device`.
run_dev() {
  local name="${1:-}"
  need cargo
  ensure_ui_deps
  free_vite_port
  ensure_team

  if [[ -z "$name" ]]; then
    name=$(default_physical_name || true)
  fi
  [[ -n "$name" ]] || die "No physical device connected. Plug in the phone, unlock it, trust this Mac, then retry."

  # Resolve UDID and poke CoreDevice so a sleepy USB tunnel comes back.
  local udid
  udid=$(list_physical | awk -F'\t' -v n="$name" '$1==n { print $2; exit }')
  [[ -n "${udid:-}" ]] || {
    echo "Physical devices:" >&2
    list_physical >&2 || true
    die "No physical device named '$name'."
  }
  wake_physical "$udid"

  local i
  for i in 1 2 3 4 5; do
    if device_is_ready "$name"; then
      break
    fi
    info "Waiting for '${name}' (attempt ${i}/5)..."
    sleep 1
    wake_physical "$udid"
  done

  if ! device_is_ready "$name"; then
    echo "Physical devices:" >&2
    list_physical >&2 || true
    die "Device '${name}' is paired but not ready. Unlock the phone, keep the Lock Screen off, tap Trust if asked, confirm Developer Mode is on."
  fi

  local host
  host=$(lan_ip || true)
  [[ -n "${host:-}" ]] || die "Could not detect LAN IP. Set TAURI_DEV_HOST=192.168.x.x"

  export TAURI_DEV_HOST="$host"
  info "Physical device: ${name} (${udid})"
  info "Dev server host: ${TAURI_DEV_HOST} (phone and Mac must share Wi-Fi for hot reload)"
  info "cargo tauri ios dev \"${name}\" --host \"${TAURI_DEV_HOST}\""
  exec cargo tauri ios dev "$name" --host "$TAURI_DEV_HOST"
}

# Standalone install. `ios dev` loads the UI from vite on the Mac's LAN IP, so that app is a blank
# window the moment the dev server stops. This builds in release mode with `frontendDist` embedded
# (tauri://localhost, served from inside the app) and installs the result, so it keeps working with
# the Mac off. Slow the first time (full release compile, thin LTO); later runs reuse the cache.
run_install() {
  local name="${1:-}"
  need cargo
  need xcrun
  ensure_ui_deps
  ensure_team
  [[ -n "$name" ]] || name=$(default_physical_name || true)
  [[ -n "$name" ]] || die "No physical device connected."
  local udid
  udid=$(list_physical | awk -F'\t' -v n="$name" '$1==n { print $2; exit }')
  [[ -n "${udid:-}" ]] || die "No physical device named '$name'."
  wake_physical "$udid"

  # Why `--debug` + optimized dev profile rather than `--release`: a Release Xcode config builds the
  # Tauri/plugin Swift libs (swift-rs) with hidden symbols, and the app then fails to link
  # ("Undefined symbols: _init_plugin_dialog, _register_plugin ..."). Debug config keeps them
  # public. swift-rs picks Debug/Release from cargo's DEBUG env, so debuginfo must stay on
  # (line-tables-only, never 0) or the Swift libs flip back to Release. `build` (unlike `dev`)
  # always bundles `frontendDist`, so the UI still ships inside the app. The env vars give the
  # Rust side optimized code with much smaller debug info.
  # opt-level 2 here made the app segfault in UIKit's scene connect at launch (objc_retain on a
  # bad pointer, before any of our code); 0 is verified on device. Override with
  # REMUZIK_IOS_OPT_LEVEL only if you are prepared to test the launch again.
  info "cargo tauri ios build (UI bundled, Rust opt-level ${REMUZIK_IOS_OPT_LEVEL:-0})"
  CARGO_PROFILE_DEV_OPT_LEVEL="${REMUZIK_IOS_OPT_LEVEL:-0}" CARGO_PROFILE_DEV_DEBUG=line-tables-only CARGO_PROFILE_DEV_DEBUG_ASSERTIONS=false \
    cargo tauri ios build --debug --export-method debugging

  local ipa app tmp
  ipa=$(ls -t "$ROOT"/src-tauri/gen/apple/build/arm64/*.ipa 2>/dev/null | head -1 || true)
  [[ -n "$ipa" ]] || die "no .ipa produced under src-tauri/gen/apple/build/arm64"
  tmp=$(mktemp -d)
  unzip -q "$ipa" -d "$tmp"
  app=$(ls -d "$tmp"/Payload/*.app | head -1)
  info "Installing $(basename "$app") on $name"
  xcrun devicectl device install app --device "$udid" "$app"
  rm -rf "$tmp"
  info "Launching com.remuzik.app"
  xcrun devicectl device process launch --device "$udid" com.remuzik.app || \
    info "Installed. Unlock the phone and open ReMuzik by hand."
}

run_open() {
  ensure_ui_deps
  if team=$(detect_team_id); [[ -n "${team:-}" ]]; then
    export APPLE_DEVELOPMENT_TEAM="$team"
  fi
  info "Opening Xcode project..."
  exec cargo tauri ios open
}

usage() {
  sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
}

cmd="${1:-}"
arg="${2:-}"

case "$cmd" in
  ""|-h|--help|help)
    usage
    echo
    print_status
    echo
    echo "Pick a target:"
    echo "  1) simulator"
    echo "  2) physical device (standalone install)"
    echo "  3) open Xcode"
    read -r -p "Choice [1/2/3]: " choice
    case "$choice" in
      1) run_simulator ;;
      2) run_install ;;
      3) run_open ;;
      *) die "cancelled" ;;
    esac
    ;;
  status|ls|list) print_status ;;
  simulator|sim) run_simulator "$arg" ;;
  device|physical|phone|install|standalone|release) run_install "$arg" ;;
  dev|hot) run_dev "$arg" ;;
  open|xcode) run_open ;;
  *)
    die "unknown command '$cmd' (try: simulator | device | dev | status | open)"
    ;;
esac
