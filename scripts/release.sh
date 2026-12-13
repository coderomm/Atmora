#!/bin/bash
# Make a release: build, zip, sign for Sparkle, and add it to the update feed on the website.
#
#   scripts/release.sh 1.0.1 "Short note about what changed"
#
# Needs the website repo next to this one (../atmora-site, or set SITE=path) and the
# Sparkle key in the Keychain (account "atmora"). Set SIGN_IDENTITY to your
# "Developer ID Application: ..." certificate for a build that opens without warnings.
# Afterwards commit and push the website repo; Vercel publishes the feed and the zip.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [notes]}"
NOTES="${2:-Improvements and fixes.}"
SITE="${SITE:-../atmora-site}"
FEED="$SITE/appcast.xml"
BASE_URL="https://atmora.omsharma.tech"
SIGN_UPDATE=".build/artifacts/sparkle/Sparkle/bin/sign_update"

[[ -f "$FEED" ]] || { echo "No feed at $FEED"; exit 1; }
if grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$FEED"; then
  echo "Version $VERSION is already in the feed."; exit 1
fi
[[ -n "${SIGN_IDENTITY:-}" ]] || echo "warning: SIGN_IDENTITY is not set; this build is ad hoc signed and macOS will warn on first launch."

# Version: the short version is what people see; the build number must only ever go up.
BUILD=$(( $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" Info.plist

RELEASE=1 ./build.sh

mkdir -p "$SITE/downloads"
ZIP="Atmora-$VERSION.zip"
rm -f "$SITE/downloads/$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/Atmora.app "$SITE/downloads/$ZIP"
# Stable link for the website's Download button: /download redirects to the newest zip.
printf '{\n  "redirects": [\n    { "source": "/download", "destination": "/downloads/%s", "permanent": false }\n  ]\n}\n' "$ZIP" > "$SITE/vercel.json"

SIG=$("$SIGN_UPDATE" --account atmora "$SITE/downloads/$ZIP")   # sparkle:edSignature="..." length="..."
MIN=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Info.plist)
DATE=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
NOTES_XML=$(printf '%s' "$NOTES" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')

ITEM="    <item>
      <title>Atmora $VERSION</title>
      <pubDate>$DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>$NOTES_XML</p>]]></description>
      <enclosure url=\"$BASE_URL/downloads/$ZIP\" type=\"application/octet-stream\" $SIG />
    </item>"

# Newest first: put the item right after the channel header.
python3 - "$FEED" "$ITEM" <<'PY'
import sys
path, item = sys.argv[1], sys.argv[2]
s = open(path).read()
mark = "<!-- releases -->"
s = s.replace(mark, mark + "\n" + item, 1)
open(path, "w").write(s)
PY

echo
echo "Added Atmora $VERSION (build $BUILD) to $FEED"
echo "Next: commit Info.plist here, then commit and push $SITE to publish."
