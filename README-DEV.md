# YouMod local development

Local dev loop for the YouMod tweak (`Tonwalter888/YouMod`, Theos/Logos) with
device testing driven by a paid Apple Developer account.

## Layout

```
vendor/theos/            roothide Theos fork (matches CI) + iPhoneOS16.5 SDK in sdks/
.venv/                   python venv with `cyan` (the IPA injector)
base/                    YOUR inputs: base/YouTube.ipa (decrypted base), base/dev.mobileprovision
build/                   artifacts: YouMod-unsigned.ipa → YouMod-signed.ipa
Files/YouModDebug.x      opt-in debug logging + view-tree dumps (see below)
build.sh                 theos → deb → cyan inject → unsigned IPA
sign.sh                  codesign with dev identity + install/launch on device
```

## The loop (verified working end-to-end)

```bash
./build.sh                                   # edit .x → YouMod-unsigned.ipa
./sign.sh build/YouMod-unsigned.ipa --install --launch
# logs: NSLog output streams via --console; also: idevicesyslog | rg YouMod
```

1. **Edit** `Files/*.x` (Logos: `%hook`, `%orig`, `%group`, `%ctor`).
2. `./build.sh` — Theos builds a rootless `.deb`, `cyan` injects it into the
   decrypted YouTube IPA and strips `SC_Info`. Your existing YouMod IPA is a
   valid base (dyld dedupes repeated load commands of the same dylib path).
3. `./sign.sh ... --install --launch` — deep re-signs every framework/appex
   with your Apple Development identity, swaps in your dev provisioning
   profile, entitlements are set to exactly what the profile allows (YouTube's
   original app-group/APS entitlements are dropped on purpose; push-adjacent
   features break, nothing else cares).
4. **Verify**: tweak logs + `[YouMod][debug]` view-tree dumps come out of the
   console; `idevicescreenshot -o shot.png` for visual checks.

## Gotchas (all hit and solved once already)

1. **Duplicate load commands kill the app at dyld**: re-injecting YouMod onto a
   base that already contains YouMod creates a second `LC_LOAD_DYLIB` — iOS
   aborts with `duplicate linked dylib`. `build.sh` therefore strips the old
   YouMod load command from the base once (cached `build/base-clean.ipa`) via
   `tools/strip_loadcmd.py`.
2. **Bare dylibs must be re-signed**: `cyan`/ldid fake-sign injected dylibs;
   a dev-resign that only covers `.framework`/`.appex` bundles leaves them
   invalid — and since the load commands are *weak*, dyld silently skips them
   (app runs, tweak mysteriously absent). `sign.sh` signs every bare `*.dylib`.
3. **devicectl (Xcode 26-era) installs `.app` bundles, not IPAs**, and gets
   `EPERM` opening files under the safehouse workdir — `sign.sh` therefore
   installs from a clean `/tmp/youmod-install.app` copy.
4. **Env vars for the app** go via `DEVICECTL_CHILD_`-prefixed variables on
   the `devicectl device process launch` command line (no `--environment-*`
   flag in this version). `sign.sh --launch` sets `YOUMOD_DEBUG=1` this way.
5. **Debug weak-skip diagnosis**: if the tweak seems dead but the app runs,
   check `otool -l <YT binary>` for the tweak's LC type — weak loads skip
   silently when the dylib fails signature validation.

## Known gaps

- **Screenshots — solved**: `./shot.sh [out.png]` captures the current screen
  via pymobiledevice3's `dvt screenshot` (iOS 17+ userspace tunnel). The
  legacy `idevicescreenshot` screenshotr service stays broken on iOS 17+.
- **AltStore refresh**: the dev-signed install replaced the Signulous one;
  don't let AltStore/Signulous re-sign over it mid-development.
- Free of cost for 7 days: none — profile is a paid team profile, valid to
  Apr 2027.

## Debug / UI-tree inspection (agent-friendly)

`Files/YouModDebug.x` adds a constructor gated on env vars, so any launcher can
turn it on without code changes:

```bash
xcrun devicectl device process launch --terminate-existing --device <UDID> \
  --console --environment-variables '{"YOUMOD_DEBUG":"1"}' com.google.ios.youtube
```

- `YOUMOD_DEBUG=1` — enable; logs `[YouMod][debug] dylib loaded` (proves the
  tweak is actually injected and hooks' `%ctor` ran)
- `YOUMOD_DEBUG_DELAY=<sec>` (default 12) — one full `recursiveDescription`
  dump of the key window
- `YOUMOD_DEBUG_INTERVAL=<sec>` — keep dumping periodically while you tap
  around

`sign.sh --launch` already sets it via `DEVICECTL_CHILD_YOUMOD_DEBUG=1`
(devicectl passes `DEVICECTL_CHILD_*` env vars to the launched app).

Without full Xcode you can still watch logs with `idevicesyslog`; with Xcode
installed you additionally get LLDB attach + the Debug View Hierarchy debugger
(AltStore/dev-signed apps have `get-task-allow`, so attaching is allowed).

## One-time setup (all done)

- [x] `vendor/theos` = roothide fork + `sdks/iPhoneOS16.5.sdk` (CI parity)
- [x] `.venv` with cyan
- [x] brew: ldid, dpkg, make, xz, libimobiledevice, ideviceinstaller
- [x] safehouse grants: `keychain` + `xcode` + `append-profile=device.sb`
- [x] signing: Apple Development identity `9QSGHZGMCX` (keychain) + wildcard
      team profile `23X3UJX2G2.*` → `base/dev.mobileprovision`
- [x] base IPA at `base/YouTube.ipa` (YouMod 2.0.0 / YT 21.45.4 from the
      MountainofPenguin AltStore repo)
- [x] device: iPhone 13 Pro paired, Developer Mode on

## Signing prerequisites (paid account)

1. **Apple Development certificate** — easiest via Xcode (Settings → Accounts),
   which also brings `xcrun devicectl` (install/launch CLI) and the view
   hierarchy debugger. Portal-only route works too (Keychain CSR →
   developer.apple.com → download + import .cer), but you lose `devicectl`.
2. **Provisioning profile** — register App ID `com.google.ios.youtube` and
   create a Development profile including your cert + device; download it to
   `base/dev.mobileprovision`. (A wildcard `*` profile also works.)
3. Export env overrides if needed: `CODESIGN_IDENTITY=...`, `DEV_PROFILE=...`.

## Notes

- First `codesign` of a session may pop a keychain permission dialog — allow it.
- `tools/machohdr.py` (used by CI) compacts the YouTube Mach-O header if load
  commands run out of room after injection.
- `tools/stage-ffmpeg.sh` downloads prebuilt ffmpegkit frameworks into
  `.cache/ffmpegkit/` on first package.
- Upstream CI (`.github/workflows/`) builds debs (rootful/rootless/roothide)
  and full IPAs via `ipa.yml`; our local `build.sh` mirrors the IPA path.
