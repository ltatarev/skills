#!/bin/bash
# Delete what an iOS simulator can rebuild: wallpaper snapshots, system logs and
# Siri voice temp files. Apps and their data are not touched.
#
#   slim-simulator.sh <UDID>           list what would go, change nothing
#   slim-simulator.sh <UDID> --apply   delete it (the simulator must be shut down)
set -euo pipefail

udid="${1:-}"
mode="${2:-}"

if ! [[ "$udid" =~ ^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$ ]] ||
  { [ -n "$mode" ] && [ "$mode" != "--apply" ]; }; then
  echo "usage: $0 <UDID> [--apply]" >&2
  exit 2
fi

data="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data"
posters="$data/Library/Application Support/PRBPosterExtensionDataStore"
logs="$data/var/db/diagnostics"
siri="$data/tmp/com.apple.sirittsd"

[ -d "$data" ] || { echo "no simulator data at $data" >&2; exit 1; }

if [ "$mode" = "--apply" ] &&
  ! xcrun simctl list devices | grep -F "$udid" | grep -qF "(Shutdown)"; then
  echo "$udid is not shut down; nothing deleted" >&2
  exit 1
fi

total=0
# Reads NUL-separated paths, adds up their size, and deletes them with --apply.
clean() {
  local label="$1" count=0 kb=0 path size
  while IFS= read -r -d '' path; do
    size=$(du -sk "$path" | cut -f1)
    kb=$((kb + size))
    count=$((count + 1))
    if [ "$mode" = "--apply" ]; then rm -rf "$path"; fi
  done
  total=$((total + kb))
  printf '%6d MB  %5d items  %s\n' $((kb / 1024)) "$count" "$label"
}

# Each cache goes as a whole: it holds images and the database that indexes them.
if [ -d "$posters" ]; then
  clean "wallpaper snapshot caches" \
    < <(find "$posters" -type d -name SnapshotCache.cachedb -prune -print0)
  clean "loose wallpaper snapshots" \
    < <(find "$posters" -type f -name 'RuntimeSnapshot-*.atx' \
      -not -path '*/SnapshotCache.cachedb/*' -print0)
fi
if [ -d "$logs" ]; then
  clean "system logs" < <(find "$logs" -type f -print0)
fi
if [ -d "$siri" ]; then
  clean "Siri voice temp files" < <(find "$siri" -maxdepth 0 -print0)
fi

if [ "$mode" = "--apply" ]; then word="deleted"; else word="would delete"; fi
printf '%6d MB  %s\n' $((total / 1024)) "$word"
