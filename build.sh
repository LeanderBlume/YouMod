#!/usr/bin/env bash
# build.sh — YouMod local build pipeline:
#   Theos (rootless .deb)  →  cyan injection into decrypted base IPA  →  unsigned IPA
#
# Usage:
#   ./build.sh [path/to/base.ipa]
#
# The base IPA is a *decrypted* YouTube IPA. Your currently-installed YouMod
# IPA (the file you sideloaded via AltStore) works as a base: dyld dedupes
# repeated load commands of the same path, and machohdr.py keeps header room
# in check.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_IPA="${1:-$ROOT/base/YouTube.ipa}"
OUT_DIR="$ROOT/build"
export THEOS="${THEOS:-$ROOT/vendor/theos}"

[[ -f "$BASE_IPA" ]] || {
  echo "error: base IPA not found: $BASE_IPA"
  echo "  → drop your decrypted YouTube/YouMod IPA at $ROOT/base/YouTube.ipa"
  echo "    or pass a path: ./build.sh /path/to/YouMod.ipa"
  exit 1
}
command -v ldid >/dev/null || { echo "error: ldid missing — brew install ldid dpkg make xz"; exit 1; }

# GNU make 4+ if available (theos parallel build); fall back to system make.
MAKE="$(command -v gmake || true)"
[[ -n "$MAKE" ]] || MAKE="$(ls /opt/homebrew/opt/make/libexec/gnubin/make 2>/dev/null || echo make)"

# ---- prepare a clean injection base ---------------------------------------
# The base IPA was built by upstream CI and already contains YouMod (and
# friends) load commands. Re-injecting YouMod on top of it would create a
# duplicate LC_LOAD_DYLIB, which iOS dyld rejects at launch. So we strip the
# old YouMod load command once and cache the cleaned base.
CLEAN_BASE="$OUT_DIR/base-clean.ipa"
if [[ ! -f "$CLEAN_BASE" || "$BASE_IPA" -nt "$CLEAN_BASE" ]]; then
  echo "==> Preparing clean base (stripping pre-existing YouMod load command)"
  STAGE="$OUT_DIR/base-stage"
  rm -rf "$STAGE"; mkdir -p "$STAGE"
  unzip -q "$BASE_IPA" -d "$STAGE"
  APP_BIN="$STAGE/Payload/YouTube.app/YouTube"
  python3 "$ROOT/tools/strip_loadcmd.py" "$APP_BIN" YouMod.dylib
  ( cd "$STAGE" && rm -f "$CLEAN_BASE" && zip -qry "$CLEAN_BASE" Payload )
  rm -rf "$STAGE"
fi
BASE_IPA="$CLEAN_BASE"

echo "==> Building tweak (rootless scheme)"
"$MAKE" -C "$ROOT" clean package FINALPACKAGE=1 DEBUG=0 THEOS_PACKAGE_SCHEME=rootless
DEB="$(ls -t "$ROOT"/packages/*_iphoneos-arm64.deb | head -1)"

echo "==> Injecting $(basename "$DEB") into $(basename "$BASE_IPA")"
mkdir -p "$OUT_DIR"

# Distinct identity for the dev build so it can coexist with the stable
# sideloaded app on the same phone (bundle id stays com.google.ios.youtube,
# so the tweak filter and app data are unaffected).
APP_NAME="${YOUMOD_APP_NAME:-YouTube Dev}"
ICON="$OUT_DIR/dev-icon.png"
if [[ ! -f "$ICON" ]]; then
  "$ROOT/.venv/bin/python" - "$ICON" <<'PYEOF'
import sys
from PIL import Image, ImageDraw
path = sys.argv[1]
S = 180
img = Image.new("RGBA", (S, S), (255, 59, 48, 255))   # iOS red
d = ImageDraw.Draw(img)
# white play triangle
d.polygon([(65, 52), (65, 128), (130, 90)], fill=(255, 255, 255, 255))
# bottom banner with DEV label
d.rectangle([0, S - 34, S, S], fill=(0, 0, 0, 200))
img.save(path)
PYEOF
  "$ROOT/.venv/bin/python" - "$ICON" <<'PYEOF'
import sys
from PIL import Image, ImageDraw, ImageFont
path = sys.argv[1]
img = Image.open(path)
d = ImageDraw.Draw(img)
font = None
for name in ("/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial Bold.ttf"):
    try:
        font = ImageFont.truetype(name, 26)
        break
    except OSError:
        pass
font = font or ImageFont.load_default()
text = "DEV"
w = d.textlength(text, font=font)
d.text(((180 - w) / 2, 146), text, font=font, fill=(255, 255, 255, 255))
img.save(path)
PYEOF
  echo "==> generated dev icon $ICON"
fi

"$ROOT/.venv/bin/cyan" --overwrite -i "$BASE_IPA" -o "$OUT_DIR/YouMod-unsigned.ipa" \
  -uwef "$DEB" -n "$APP_NAME" -b "com.google.ios.youtube" -k "$ICON"

# Strip FairPlay leftovers (same as CI).
zip -d "$OUT_DIR/YouMod-unsigned.ipa" 'Payload/*.app/SC_Info/*' >/dev/null 2>&1 || true

echo "==> Built $OUT_DIR/YouMod-unsigned.ipa"
