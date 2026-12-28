#!/usr/bin/env bash
# sign.sh — re-sign an injected YouMod IPA with your paid Apple Developer
# identity, optionally install on a device and launch with debug env vars.
#
# Usage:
#   ./sign.sh <ipa>                    # re-sign only → build/YouMod-signed.ipa
#   ./sign.sh <ipa> --install [UDID]   # also install (device auto-picked if omitted)
#   ./sign.sh <ipa> --install --launch # install + launch with YOUMOD_DEBUG=1 + console
#
# Required inputs:
#   - A valid "Apple Development" identity in your keychain (visible via
#     `security find-identity -v -p codesigning`), and
#   - A development provisioning profile covering com.google.ios.youtube.
#     Put it at base/dev.mobileprovision or point DEV_PROFILE= at it.
#     Override identity with CODESIGN_IDENTITY="...".
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IPA="${1:?usage: ./sign.sh <ipa> [--install [UDID]] [--launch]}"
shift || true
DO_INSTALL=0; DO_LAUNCH=0; UDID=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) DO_INSTALL=1; [[ -n "${2:-}" && "$2" != --* ]] && { UDID="$2"; shift; } ;;
    --launch)  DO_LAUNCH=1; DO_INSTALL=1 ;;
    *) echo "unknown arg: $1"; exit 1 ;;
  esac
  shift
done

PROFILE="${DEV_PROFILE:-$ROOT/base/dev.mobileprovision}"
[[ -f "$PROFILE" ]] || { echo "error: provisioning profile not found at $PROFILE (or set DEV_PROFILE=...)"; exit 1; }
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')}"
[[ -n "$IDENTITY" ]] || { echo "error: no 'Apple Development' identity found (security find-identity -v -p codesigning)"; exit 1; }
echo "==> identity: $IDENTITY"
echo "==> profile : $(basename "$PROFILE")"

WORK="$ROOT/build/sign-work"; SIGNED="$ROOT/build/YouMod-signed.ipa"
rm -rf "$WORK"; mkdir -p "$(dirname "$SIGNED")"
unzip -q "$IPA" -d "$WORK"
APP="$(echo "$WORK"/Payload/*.app)"

# Entitlements = exactly what the profile allows (subset of profile is legal;
# preserving YouTube's original app-group/aps entitlements is NOT, since our
# dev profile doesn't include them).
security cms -D -i "$PROFILE" > "$WORK/profile.plist"
/usr/libexec/PlistBuddy -c 'Print :Entitlements' -x "$WORK/profile.plist" > "$WORK/dev.entitlements"

# Swap in the development profile.
cp "$PROFILE" "$APP/embedded.mobileprovision"

# Deep-sign nested code (frameworks, appexes) first, then the app bundle.
# NOTE: bare .dylib files in Frameworks/ (injected tweaks) are NOT covered by
# the bundle walk — if left fake-signed, dyld silently skips their weak load
# commands and the tweak mysteriously never runs.
echo "==> signing bare dylibs"
find "$APP" -type f -name '*.dylib' -print0 |
  while IFS= read -r -d '' d; do
    codesign --force --sign "$IDENTITY" "$d"
  done
echo "==> signing nested code"
find "$APP" -depth -type d \( -name '*.framework' -o -name '*.appex' \) -print0 |
  while IFS= read -r -d '' d; do
    codesign --force --sign "$IDENTITY" "$d"
  done
echo "==> signing app"
codesign --force --sign "$IDENTITY" --entitlements "$WORK/dev.entitlements" "$APP"
codesign --verify --strict "$APP"

( cd "$WORK" && zip -qry "$SIGNED" Payload )
echo "==> signed: $SIGNED"

DEVCTL=""
if command -v xcrun >/dev/null 2>&1; then
  DEVCTL="$(xcrun -f devicectl 2>/dev/null || true)"
fi
if [[ -z "$DEVCTL" ]]; then
  for xc in "${DEVELOPER_DIR:-}" /Applications/Xcode*.app/Contents/Developer; do
    [[ -n "$xc" && -x "$xc/usr/bin/devicectl" ]] && { DEVCTL="$xc/usr/bin/devicectl"; break; }
  done
fi

if [[ $DO_INSTALL -eq 1 ]]; then
  if [[ -z "$DEVCTL" ]]; then
    echo "error: devicectl not found (needs full Xcode; set DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer)"
    exit 1
  fi
  if [[ -z "$UDID" ]]; then
    # usbmuxd lists only physically connected devices; simulators never appear.
    UDID="$(idevice_id -l 2>/dev/null | head -1)"
    [[ -n "$UDID" ]] || { echo "error: no connected device found (idevice_id -l)"; exit 1; }
  fi
  echo "==> installing on $UDID"
  # devicectl (this Xcode) installs .app bundles, and gets EPERM opening files
  # under the safehouse workdir — so install from a clean copy in /tmp.
  rm -rf /tmp/youmod-install.app && cp -R "$APP" /tmp/youmod-install.app
  "$DEVCTL" device install app --device "$UDID" /tmp/youmod-install.app
  # Start every session with a fresh debug log (the tweak appends to it while
  # YOUMOD_DEBUG=1; normal launches never write to it).
  : > /tmp/youmod-debug-reset.log
  "$DEVCTL" device copy to --device "$UDID" \
    --domain-type appDataContainer --domain-identifier com.google.ios.youtube \
    --source /tmp/youmod-debug-reset.log --destination tmp/youmod-debug.log >/dev/null 2>&1 || true
fi

if [[ $DO_LAUNCH -eq 1 ]]; then
  echo "==> launching with YOUMOD_DEBUG=1 (console follows, ^C to stop)"
  exec env DEVICECTL_CHILD_YOUMOD_DEBUG=1 \
    "$DEVCTL" device process launch --terminate-existing \
    --device "$UDID" --console \
    com.google.ios.youtube
fi
