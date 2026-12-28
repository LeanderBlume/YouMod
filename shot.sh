#!/usr/bin/env bash
# shot.sh [output.png] — capture the connected iPhone's screen.
# Uses pymobiledevice3's dvt screenshot (iOS 17+ userspace tunnel, no root).
# Self-healing: if capture fails (e.g. after a phone reboot unmounted the
# developer disk image), it remounts the DDI and retries — no Xcode needed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-$ROOT/build/screenshot-$(date +%H%M%S).png}"
PMD3="HOME=$ROOT/build/pmd3-home $ROOT/.venv/bin/pymobiledevice3"

if ! env $PMD3 developer dvt screenshot "$OUT" 2>/dev/null || [[ ! -s "$OUT" ]]; then
  echo "capture failed — remounting developer disk image and retrying" >&2
  env $PMD3 mounter auto-mount >/dev/null 2>&1 || true
  rm -f "$OUT"
  env $PMD3 developer dvt screenshot "$OUT" 2>/dev/null
fi

[[ -s "$OUT" ]] || { echo "error: screenshot failed (device connected + unlocked?)" >&2; exit 1; }
echo "$OUT"
