#!/bin/bash
# Add a release to the Sparkle appcast.
#
#   scripts/macos/appcast.sh dist/Odysseus.dmg 0.9.3
#
# Signs the (already notarized and stapled) DMG with Sparkle's EdDSA key and
# adds an <item> for that version to the appcast, creating it if needed.
#
# Environment:
#   DOWNLOAD_URL_BASE  where the DMG will be served from; the enclosure URL is
#                      $DOWNLOAD_URL_BASE/Odysseus-<version>.dmg (required).
#                      Upload the DMG under exactly that name.
#   APPCAST            appcast file to update (default dist/appcast.xml)
#   SPARKLE_KEY_FILE   private key file for sign_update (default: the key
#                      generate_keys stored in the login Keychain)
#   RELEASE_NOTES_URL  optional <sparkle:releaseNotesLink>
#
# ── One-time setup ──
# 1. Generate the EdDSA key pair (after `swift package resolve` in macos/):
#      macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys
#    The private key stays in your login Keychain. Back it up with
#    `generate_keys -x private-key-file`, keep that file out of the repo, and
#    never commit it: anyone holding it can ship updates to every install.
#    The command prints the public key.
# 2. Build releases with the public key and the feed URL baked in:
#      SPARKLE_PUBLIC_KEY=<printed key> \
#      SPARKLE_FEED_URL=https://<host>/odysseus/appcast.xml \
#      CODESIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… \
#      scripts/macos/build-app.sh
#    Without both, the app is built with placeholders and never checks for updates.
# 3. Host appcast.xml and the DMGs on any static HTTPS host (GitHub Releases
#    for DMGs plus GitHub Pages for the appcast, S3, a CDN). The feed URL is
#    baked into every shipped copy, so pick one you can keep forever.
#
# ── Each release ──
#   bump APP_VERSION in src/constants.py → build-app.sh (notarized) →
#   DOWNLOAD_URL_BASE=… scripts/macos/appcast.sh dist/Odysseus.dmg <version> →
#   upload Odysseus-<version>.dmg, then the appcast (in that order).
set -euo pipefail

[ $# -eq 2 ] || { sed -n '2,6p' "$0" >&2; exit 2; }
DMG="$1"
VERSION="$2"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APPCAST="${APPCAST:-$REPO/dist/appcast.xml}"
: "${DOWNLOAD_URL_BASE:?set DOWNLOAD_URL_BASE to where the DMG will be hosted}"
SIGN_UPDATE="$REPO/macos/.build/artifacts/sparkle/Sparkle/bin/sign_update"

[ -f "$DMG" ] || { echo "No such DMG: $DMG" >&2; exit 1; }
[ -x "$SIGN_UPDATE" ] || swift package resolve --package-path "$REPO/macos"
xcrun stapler validate -q "$DMG" || echo "warning: $DMG is not stapled; notarize it before publishing" >&2

# → sparkle:edSignature="…" length="…"
SIGNATURE="$("$SIGN_UPDATE" ${SPARKLE_KEY_FILE:+--ed-key-file "$SPARKLE_KEY_FILE"} "$DMG")"
[[ "$SIGNATURE" == sparkle:edSignature=* ]] || { echo "sign_update failed: $SIGNATURE" >&2; exit 1; }

if [ ! -f "$APPCAST" ]; then
  mkdir -p "$(dirname "$APPCAST")"
  cat > "$APPCAST" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Odysseus</title>
    <!-- items: newest first -->
  </channel>
</rss>
XML
fi
grep -q "<sparkle:version>$VERSION</sparkle:version>" "$APPCAST" \
  && { echo "$APPCAST already has $VERSION" >&2; exit 1; }

NOTES=""
[ -n "${RELEASE_NOTES_URL:-}" ] && NOTES=$'\n'"      <sparkle:releaseNotesLink>$RELEASE_NOTES_URL</sparkle:releaseNotesLink>"
ITEM="$(cat <<XML
    <item>
      <title>Odysseus $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>$NOTES
      <enclosure url="${DOWNLOAD_URL_BASE%/}/Odysseus-$VERSION.dmg" type="application/octet-stream" $SIGNATURE />
    </item>
XML
)"
# Insert after the marker so the newest release is listed first.
TMP="$(mktemp)"
ITEM="$ITEM" awk '{ print } /<!-- items: newest first -->/ { print ENVIRON["ITEM"] }' "$APPCAST" > "$TMP"
grep -q "<sparkle:version>$VERSION</sparkle:version>" "$TMP" || { rm -f "$TMP"; echo "Couldn't find the items marker in $APPCAST" >&2; exit 1; }
mv "$TMP" "$APPCAST"
echo "✓ $APPCAST: added $VERSION → ${DOWNLOAD_URL_BASE%/}/Odysseus-$VERSION.dmg"
