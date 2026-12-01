#!/usr/bin/env bash
# Prune stale build artifacts but KEEP the warm caches that make rebuilds fast.
#
# Strategy: never `cargo clean` / wipe DerivedData wholesale. Only remove things not touched for
# N days (default 14), so recently used targets and this project's Xcode cache are re-used as-is.
#
# Usage:
#   scripts/clean-caches.sh                 # dry run: shows what would be removed + sizes
#   scripts/clean-caches.sh --apply         # actually delete
#   scripts/clean-caches.sh --apply --days 7
#   scripts/clean-caches.sh --install       # weekly launchd job (Sun 10:00) running --apply
#   scripts/clean-caches.sh --uninstall
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DAYS=14
APPLY=0
LABEL=com.remuzik.clean-caches
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --days) DAYS="$2"; shift ;;
    --install)
      mkdir -p "$(dirname "$PLIST")"
      cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>$ROOT/scripts/clean-caches.sh</string><string>--apply</string>
  </array>
  <key>StartCalendarInterval</key><dict><key>Weekday</key><integer>0</integer><key>Hour</key><integer>10</integer></dict>
  <key>StandardOutPath</key><string>/tmp/remuzik-clean-caches.log</string>
  <key>StandardErrorPath</key><string>/tmp/remuzik-clean-caches.log</string>
</dict></plist>
EOF
      launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$PLIST"
      echo "Installed weekly job: $PLIST (log: /tmp/remuzik-clean-caches.log)"
      exit 0 ;;
    --uninstall)
      launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
      rm -f "$PLIST"; echo "Removed $LABEL"; exit 0 ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done

freed=0
# remove <path>: report size, delete only with --apply
remove() {
  local p="$1" kb
  [[ -e "$p" ]] || return 0
  kb=$(du -sk "$p" 2>/dev/null | cut -f1)
  freed=$((freed + kb))
  printf '  %s %8.1f MB  %s\n' "$([[ $APPLY == 1 ]] && echo rm || echo would-rm)" "$(echo "$kb/1024" | bc -l)" "$p"
  [[ $APPLY == 1 ]] && rm -rf "$p"
  return 0
}

echo "== Rust target/ (incremental + stale deps, >${DAYS}d) =="
for t in "$ROOT/target" "$ROOT/src-tauri/target"; do
  [[ -d "$t" ]] || continue
  # Incremental caches are the biggest, fastest-growing part and cheap to regenerate.
  while IFS= read -r d; do remove "$d"; done < <(find "$t" -maxdepth 3 -type d -name incremental -mtime +"$DAYS" 2>/dev/null)
  # Compiled artifacts nobody has read recently (cargo rewrites them if needed).
  while IFS= read -r f; do remove "$f"; done < <(find "$t" -path '*/deps/*' -type f -atime +"$DAYS" 2>/dev/null)
done

echo "== Xcode DerivedData (projects untouched >${DAYS}d; keeps remuzik-app + shared caches) =="
if [[ -d "$DERIVED" ]]; then
  while IFS= read -r d; do
    case "$(basename "$d")" in
      remuzik-app-*|*.noindex|SDKExplicitPrecompiledModules) continue ;;
    esac
    remove "$d"
  done < <(find "$DERIVED" -mindepth 1 -maxdepth 1 -type d -mtime +"$DAYS")
fi

echo "== Tauri iOS build output (>${DAYS}d) =="
b="$ROOT/src-tauri/gen/apple/build"
[[ -d "$b" ]] && find "$b" -maxdepth 0 -mtime +"$DAYS" | while read -r d; do remove "$d"; done

echo "== Unavailable simulators =="
if [[ $APPLY == 1 ]]; then xcrun simctl delete unavailable 2>/dev/null || true
else echo "  would run: xcrun simctl delete unavailable"; fi

printf '\n%s ~%.1f MB (excluding simulators)\n' "$([[ $APPLY == 1 ]] && echo Freed || echo 'Would free')" "$(echo "$freed/1024" | bc -l)"
[[ $APPLY == 1 ]] || echo "Dry run. Re-run with --apply to delete."
