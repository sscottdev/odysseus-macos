#!/bin/bash
# Build dist/Odysseus.app and dist/Odysseus.dmg: the native SwiftUI app with a
# self-contained Python backend inside it. Apple Silicon, macOS 26+.
#
#   scripts/macos/build-app.sh
#
# Environment:
#   CODESIGN_IDENTITY  "Developer ID Application: …" (default "-", ad-hoc: runs
#                      on this Mac only, Gatekeeper blocks it elsewhere)
#   NOTARY_PROFILE     notarytool keychain profile; when set, the app and DMG
#                      are notarized and stapled (needs a real identity)
#   SPARKLE_FEED_URL, SPARKLE_PUBLIC_KEY
#                      appcast URL and EdDSA public key for updates; without
#                      both the app never checks (see scripts/macos/appcast.sh)
#
# The bundle is read-only once signed: the app keeps data in
# ~/Library/Application Support/Odysseus and logs in ~/Library/Logs/Odysseus.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIST="$REPO/dist"
APP="$DIST/Odysseus.app"
RES="$APP/Contents/Resources"
CACHE="$REPO/build/macos-cache"
IDENTITY="${CODESIGN_IDENTITY:--}"

# python-build-standalone, pinned to the interpreter the venv is tested on.
PBS_TAG=20261003
PBS_ASSET="cpython-3.11.17+${PBS_TAG}-aarch64-apple-darwin-install_only.tar.gz"
PBS_SHA256=3663b71c18364eccfbad74c4f21f9f6149e40b07329cd776287410cc1da5d612
# requirements.txt ships chromadb-client; the app runs its own server, which needs the full package.
CHROMADB_VERSION=1.5.9

[ "$(uname -m)" = arm64 ] || { echo "Build on Apple Silicon." >&2; exit 1; }
VERSION="$(sed -n 's/^APP_VERSION = "\(.*\)"/\1/p' "$REPO/src/constants.py")"
echo "▶ Odysseus $VERSION, signing identity: $IDENTITY"

# ── 1. Swift app ──
swift build -c release --arch arm64 --package-path "$REPO/macos"
BIN="$(swift build -c release --arch arm64 --package-path "$REPO/macos" --show-bin-path)/Odysseus"

# ── 2. Bundle skeleton ──
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES/app"
cp "$BIN" "$APP/Contents/MacOS/Odysseus"
sed "s/__VERSION__/$VERSION/g" "$REPO/macos/Resources/Info.plist" > "$APP/Contents/Info.plist"

# ── Sparkle (updates): framework into Contents/Frameworks, signed in step 5 ──
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Odysseus"
[ -n "${SPARKLE_FEED_URL:-}" ] && plutil -replace SUFeedURL -string "$SPARKLE_FEED_URL" "$APP/Contents/Info.plist"
[ -n "${SPARKLE_PUBLIC_KEY:-}" ] && plutil -replace SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"

if [ -f "$REPO/assets/branding/odysseus.jpg" ]; then
  TMPIMG="$(mktemp -d)"
  sips -s format png -c 720 720 "$REPO/assets/branding/odysseus.jpg" --out "$TMPIMG/sq.png" >/dev/null
  sips -z 512 512 "$TMPIMG/sq.png" --out "$TMPIMG/icon.png" >/dev/null
  sips -s format icns "$TMPIMG/icon.png" --out "$RES/odysseus.icns" >/dev/null
  rm -rf "$TMPIMG"
fi

# ── 3. Python runtime ──
mkdir -p "$CACHE"
if [ ! -f "$CACHE/$PBS_ASSET" ]; then
  echo "▶ Downloading $PBS_ASSET"
  curl -fL --retry 3 -o "$CACHE/$PBS_ASSET.part" \
    "https://github.com/astral-sh/python-build-standalone/releases/download/$PBS_TAG/$PBS_ASSET"
  mv "$CACHE/$PBS_ASSET.part" "$CACHE/$PBS_ASSET"
fi
echo "$PBS_SHA256  $CACHE/$PBS_ASSET" | shasum -a 256 -c - >/dev/null
tar -xzf "$CACHE/$PBS_ASSET" -C "$RES"   # → $RES/python

PY="$RES/python/bin/python3"
export PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1
echo "▶ Installing requirements into the bundled Python"
"$PY" -m pip install -q -r "$REPO/requirements.txt"
"$PY" -m pip uninstall -q -y chromadb-client
"$PY" -m pip install -q "chromadb==$CHROMADB_VERSION"

# ── 3b. Slim: drop what the app never runs (measured: see git log for this step) ──
# kubernetes (+ its own deps): only chromadb's distributed mode imports it; the
# local Chroma server runs without it. pytest/httpx2: test-only entries in
# requirements.txt. pip/setuptools: the bundle is read-only, nothing installs.
echo "▶ Slimming"
"$PY" -m pip uninstall -q -y kubernetes durationpy oauthlib requests-oauthlib websocket-client \
  pytest pytest-asyncio pluggy iniconfig httpx2 httpcore2 setuptools
"$PY" -m pip uninstall -q -y pip
PYLIB="$RES/python/lib/python3.11"
# Vendored test suites, onnxruntime's model-conversion tooling (inference only
# needs onnxruntime.capi), and the GUI/installer parts of the stdlib.
find "$PYLIB/site-packages" -depth -type d \( -name tests -o -name test \) -exec rm -rf {} +
rm -rf "$PYLIB"/site-packages/onnxruntime/{transformers,quantization,tools} \
  "$PYLIB"/{idlelib,tkinter,turtledemo,ensurepip} "$PYLIB"/lib-dynload/_tkinter.*.so \
  "$RES"/python/lib/{tcl9,tcl9.0,tk9.0,itcl4.*,thread3.*,libtcl9.0.dylib,libtcl9tk9.0.dylib}

# ── 4. App source: tracked + untracked-but-not-ignored files, minus dev-only trees ──
git -C "$REPO" ls-files -co --exclude-standard \
  | grep -vE '^(tests|website|docker|swift|macos|specs|\.github)/' \
  | rsync -a --files-from=- "$REPO/" "$RES/app/"

# Precompile once; at runtime PYTHONDONTWRITEBYTECODE keeps the bundle untouched.
# (A few vendored test files in site-packages don't compile; that's harmless.)
"$PY" -m compileall -q -j0 "$RES/app" "$RES/python/lib" >/dev/null || true

# ── 5. Sign inside-out: every Mach-O, then the interpreter with its entitlements, then the app ──
# Hardened runtime only with a real identity (notarization needs it). Ad-hoc
# signatures have no Team ID, so under the runtime's library validation the
# app couldn't load its own embedded Sparkle.framework.
sign() {
  local opts=()
  [ "$IDENTITY" != "-" ] && opts=(--options runtime --timestamp)
  codesign --force ${opts[@]+"${opts[@]}"} --sign "$IDENTITY" "$@"
}
echo "▶ Signing"
COUNT=0
while IFS= read -r -d '' f; do
  # strip -x drops local symbols (~55 MB across the wheels); the re-sign follows.
  if file -b "$f" | grep -q 'Mach-O'; then strip -x "$f" 2>/dev/null || true; sign "$f"; COUNT=$((COUNT + 1)); fi
done < <(find "$RES" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0)
echo "  $COUNT binaries"
sign --entitlements "$REPO/macos/Resources/python.entitlements" "$RES/python/bin/python3.11"
# Sparkle, inside-out (Sparkle's documented order for Developer ID signing).
SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPK/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
sign "$SPK/Autoupdate" "$SPK/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP"
codesign --verify --deep --strict "$APP"

notarize() {
  [ -n "${NOTARY_PROFILE:-}" ] || return 0
  echo "▶ Notarizing $(basename "$1")"
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
}
if [ -n "${NOTARY_PROFILE:-}" ]; then
  ditto -c -k --keepParent "$APP" "$DIST/Odysseus.zip"
  notarize "$DIST/Odysseus.zip"
  xcrun stapler staple "$APP"
  rm -f "$DIST/Odysseus.zip"
fi

# ── 6. DMG ──
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DIST/Odysseus.dmg"
hdiutil create -quiet -volname Odysseus -srcfolder "$STAGE" -ov -format UDZO "$DIST/Odysseus.dmg"
rm -rf "$STAGE"
if [ "$IDENTITY" != "-" ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DIST/Odysseus.dmg"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    notarize "$DIST/Odysseus.dmg"
    xcrun stapler staple "$DIST/Odysseus.dmg"
  fi
fi

echo "✓ $APP ($(du -sh "$APP" | cut -f1))"
echo "✓ $DIST/Odysseus.dmg ($(du -sh "$DIST/Odysseus.dmg" | cut -f1))"
