#!/bin/zsh
# Ships a notarized Dispatch build from Buildkite as a Sparkle update. Two steps:
#
#   ./release.sh --bump 0.7.0
#       Sets the version in Info.plist (CFBundleShortVersionString, and CFBundleVersion + 1).
#       Commit it and push it before the Buildkite run: Buildkite builds the app from the repo,
#       so the version is baked into the zip it makes.
#
#   ./release.sh 0.7.0 ~/Downloads/Dispatch.zip [--dry-run]
#       Takes the Buildkite zip (dist/Dispatch.zip from the build's annotation) and:
#       1. checks the release notes (site/releases/Dispatch-<version>.html) and the website demo,
#       2. checks the app in the zip: Dispatch, this version, Developer ID signed and stapled,
#       3. EdDSA-signs the zip with the Sparkle key in the login Keychain (account "dispatch"),
#       4. writes site/appcast.xml with this one release (no deltas, no older versions),
#       5. puts the zip in site/releases/ and points /download at it,
#       6. publishes site/ to the Dispatch Space.
#       --dry-run does everything except publishing, on a copy of the site in build/dry-run/site/,
#       so site/ is left as it was.
#
# It never changes the site's copy or who can download: only the files listed above.
# Full runbook: docs/releasing.md
set -e
cd "${0:A:h}"
SITE_URL=https://dispatchapp.space.fast
# Dispatch's own download counter (counter/, docs/usage-counts.md). Empty: downloads go straight to
# the zip, as before. Once the counter is live, put https://dispatch-counts.space.fast after the "-"
# below: /download and the appcast's update URL then go through it, so first-time downloads and Sparkle
# updates are counted apart. RELEASE_COUNTER overrides it for one run (a --dry-run to see the difference).
COUNTER=${RELEASE_COUNTER-}
SPACE_ID=spc_6f81e0c2ca994ef597cc94eb55f421d5 # the "dispatchapp" Space, as in site/.spacefast/space.json
TEAM_ID=PZYM8XX95Q
IDENTITY="Developer ID Application: Automattic, Inc. ($TEAM_ID)"
BUNDLE_ID=com.automattic.dispatch
TOOLS=.build/artifacts/sparkle/Sparkle/bin
PLIST=Info.plist
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
fail() { print -- "$1" >&2; exit 1; }
usage="usage: ./release.sh --bump <version>   then   ./release.sh <version> <path/to/Dispatch.zip> [--dry-run]"

# Step 1: the version bump, committed before Buildkite builds.
if [[ "$1" == "--bump" ]]; then
  VERSION=$2
  [[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "$usage"
  BUILD=$(( $(plist CFBundleVersion $PLIST) + 1 ))
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" $PLIST
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" $PLIST
  print "Info.plist is now Dispatch $VERSION ($BUILD). Next:"
  print "  1. git commit -m \"Bump to $VERSION\" Info.plist, and push it to Automattic/wp-dispatch (the public remote)."
  print "  2. On Buildkite, build that commit, unblock \"Build a signed and notarized artifact?\" and download dist/Dispatch.zip."
  print "  3. ./release.sh $VERSION <path/to/Dispatch.zip> --dry-run, then without --dry-run."
  exit 0
fi

# Step 2: the release.
VERSION=$1
ZIP_IN=$2
DRY_RUN=false
[[ "$3" == "--dry-run" ]] && DRY_RUN=true
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && -f "$ZIP_IN" && ( -z "$3" || $DRY_RUN == true ) ]] || fail "$usage"
# Only for testing this script with a build that isn't notarized; never for a real release.
ALLOW_UNSIGNED=false
if [[ -n "$RELEASE_ALLOW_UNSIGNED" ]]; then
  $DRY_RUN || fail "RELEASE_ALLOW_UNSIGNED only works with --dry-run."
  ALLOW_UNSIGNED=true
fi

BUILD=$(plist CFBundleVersion $PLIST)
[[ "$(plist CFBundleShortVersionString $PLIST)" == "$VERSION" ]] ||
  fail "Info.plist isn't at $VERSION yet. Run ./release.sh --bump $VERSION, commit and push it, then build it on Buildkite."

# Every release gets notes. Without them, show what's changed and stop.
NOTES=site/releases/Dispatch-$VERSION.html
if [[ ! -f $NOTES ]]; then
  ./tools/release/changes.sh
  fail "\nNo release notes yet. Review the changes above, write $NOTES
(like the others: <h2>Dispatch $VERSION</h2><ul><li><strong>What's better.</strong> Why it matters.</li></ul>), then release again."
fi

# The website shows a working copy of the app. Don't ship if the two have drifted apart.
./tools/drift/check.sh ||
  fail "\nThe website demo no longer matches the app. Fix site/sim.js or site/sim.css (see build/drift/report.html), then release again."

# Sparkle's tools come with the SwiftPM package. The private key has to match Info.plist's public key.
[[ -x $TOOLS/sign_update ]] || swift package resolve
KEY=$(plist SUPublicEDKey $PLIST)
[[ "$($TOOLS/generate_keys --account dispatch -p 2>/dev/null)" == "$KEY" ]] ||
  fail "The Sparkle signing key isn't in this Mac's Keychain (account \"dispatch\"). See docs/releasing.md."

# The app in the zip: the right app, the right version, signed by Automattic and notarized.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp "$ZIP_IN" "$WORK/Dispatch.zip" # a copy, in case the input is in site/releases
ZIP_IN=$WORK/Dispatch.zip
ditto -x -k "$ZIP_IN" "$WORK"
APP=$WORK/Dispatch.app
[[ -d $APP ]] || fail "$2 doesn't have Dispatch.app at its top level."
INFO=$APP/Contents/Info.plist
[[ "$(plist CFBundleIdentifier $INFO)" == "$BUNDLE_ID" ]] || fail "The app in the zip isn't $BUNDLE_ID."
[[ "$(plist CFBundleShortVersionString $INFO)" == "$VERSION" && "$(plist CFBundleVersion $INFO)" == "$BUILD" ]] ||
  fail "The zip is Dispatch $(plist CFBundleShortVersionString $INFO) ($(plist CFBundleVersion $INFO)), not $VERSION ($BUILD). Build the commit with the version bump on Buildkite."
[[ "$(plist SUPublicEDKey $INFO)" == "$KEY" ]] || fail "The app in the zip has a different SUPublicEDKey from Info.plist."
signed() {
  codesign --verify --deep --strict "$APP" 2>&1 || return 1
  codesign -dvv "$APP" 2>&1 | grep -qxF "Authority=$IDENTITY" || { print "not signed with $IDENTITY"; return 1; }
  codesign -dvv "$APP" 2>&1 | grep -q '^Timestamp=' || { print "no secure timestamp"; return 1; }
  xcrun stapler validate "$APP" >/dev/null 2>&1 || { print "no notarization ticket stapled"; return 1; }
  spctl --assess --type execute "$APP" 2>&1 || return 1
}
if ! PROBLEM=$(signed); then
  $ALLOW_UNSIGNED || fail "The app in $2 isn't a notarized Developer ID build: $PROBLEM"
  print "Warning: the app isn't a notarized Developer ID build ($PROBLEM). Going on because RELEASE_ALLOW_UNSIGNED is set."
fi
print "Dispatch $VERSION ($BUILD), from $2"

# A dry run works on a fresh copy of the site, so site/ never holds a build that wasn't released.
SITE=site
if $DRY_RUN; then
  SITE=build/dry-run/site
  rm -rf build/dry-run && mkdir -p build/dry-run
  rsync -a --exclude '*.zip' --exclude '*.delta' --exclude 'old_updates' --exclude '.spacefast/state.json' site/ $SITE/
fi

# Only this release's zip goes in releases/: publishing replaces the whole Space.
ZIP=$SITE/releases/Dispatch-$VERSION.zip
rm -rf $SITE/releases/*.zip(N) $SITE/releases/*.delta(N) $SITE/releases/old_updates
cp "$ZIP_IN" "$ZIP"

# Where Sparkle downloads it: through the counter (counted as an update) when it's on.
ENCLOSURE=$SITE_URL/releases/Dispatch-$VERSION.zip
[[ -n "$COUNTER" ]] && ENCLOSURE=$COUNTER/update/$VERSION.zip

# Sign the zip, and check the signature before it goes in the appcast.
SIG=$($TOOLS/sign_update --account dispatch -p "$ZIP")
$TOOLS/sign_update --account dispatch --verify "$ZIP" "$SIG" || fail "The zip's EdDSA signature didn't verify."
LENGTH=$(stat -f %z "$ZIP")
MIN_OS=$(plist LSMinimumSystemVersion $INFO)

# The appcast: this one release, its notes shown in Sparkle's update window. Then the feed itself
# is signed too, so sign_update --verify can check the whole file.
{
  print '<?xml version="1.0" standalone="yes"?>'
  print '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">'
  print '    <channel>'
  print '        <title>Dispatch</title>'
  print '        <item>'
  print "            <title>$VERSION</title>"
  print "            <pubDate>$(LC_ALL=C date '+%a, %d %b %Y %H:%M:%S %z')</pubDate>"
  print "            <sparkle:version>$BUILD</sparkle:version>"
  print "            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>"
  print "            <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>"
  print -n '            <description><![CDATA['; cat $NOTES; print ']]></description>'
  print "            <enclosure url=\"$ENCLOSURE\" length=\"$LENGTH\" type=\"application/octet-stream\" sparkle:edSignature=\"$SIG\"/>"
  print '        </item>'
  print '    </channel>'
  print '</rss>'
} > $SITE/appcast.xml
$TOOLS/sign_update --account dispatch $SITE/appcast.xml
$TOOLS/sign_update --account dispatch --verify $SITE/appcast.xml || fail "The appcast's signature didn't verify."

# The demo's ⋯ menu shows the version; the cache-busting query is each file's content hash.
sed -i '' -E "s#(const VERSION = )\"[^\"]*\"#\1\"$VERSION\"#" $SITE/sim.js
./bust-site.sh $SITE

# The public release log, from every release's notes.
node tools/release/log.mjs $SITE

# /download gets this zip. With the counter on, /download goes through it (counted as a first-time
# download), and it sends people to /get/latest.zip, which always names the current zip.
if [[ -n "$COUNTER" ]]; then
  { print -r -- "/download $COUNTER/download 302"
    print -r -- "/get/latest.zip /releases/Dispatch-$VERSION.zip 302"; } > $SITE/_redirects
else
  print -r -- "/download /releases/Dispatch-$VERSION.zip 302" > $SITE/_redirects
fi

if $DRY_RUN; then
  print "Dry run: nothing published, and site/ is unchanged. The release is staged in $SITE/:"
  print "  diff -r site $SITE"
  exit 0
fi
(cd site && sf publish --space $SPACE_ID --yes --wait -m "Dispatch $VERSION")
print "Released $VERSION. Commit what changed: git add site && git commit -m \"Release $VERSION\""
