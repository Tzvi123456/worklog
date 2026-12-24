#!/bin/bash
# Builds Worklog.app (the app, with the agent helper inside it) and signs it.
#
#   ./build.sh            build into dist/build.noindex/Worklog.app
#   ./build.sh install    build, then copy to /Applications/Worklog.app
#   ./build.sh test       run the unit tests
#   ./build.sh icon       remake the app icon from Resources/AppIcon.icon (needs Xcode)
#   ./build.sh dmg        build, then make dist/Worklog-<version>.dmg (drag-to-Applications installer)
#   ./build.sh release    make a dmg that other people can install: signed with your Developer ID
#                         and notarized by Apple (see "Releasing" in README.md for the one-time setup)
#
# The version, the app's identifier and the update feed are read from Sources/WorklogCore/Version.swift.
#
# Optional environment variables:
#   SIGN_IDENTITY    certificate to sign with. Default: "Developer ID Application" (required for
#                    `release`), otherwise "Apple Development" if you have one, otherwise ad-hoc.
#   NOTARY_PROFILE   keychain profile holding your notarization sign-in. Default: worklog-notary
#   APPEARANCE_SDK   see below.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-build}"

# The Command Line Tools ship the macOS 27 SDK without the SwiftUI macro plugin it needs, so
# without a full Xcode we build against the macOS 26 SDK (deployment target is macOS 14 either way).
if ! xcodebuild -version >/dev/null 2>&1; then
    for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; do
        if [ -d "$sdk" ]; then export SDKROOT="$sdk"; break; fi
    done
fi

if [ "$MODE" = "test" ]; then
    exec swift test
fi

if [ "$MODE" = "icon" ]; then
    # Resources/AppIcon.icon is an Icon Composer file (layered, Liquid Glass). Xcode's actool turns it
    # into Assets.car (the icon macOS 26 and later draw) and AppIcon.icns (for macOS 14 and 15).
    # Both results are kept in the repository, so a normal build does not need Xcode.
    xcrun --find actool >/dev/null 2>&1 || { echo "Making the icon needs Xcode (actool)."; exit 1; }
    OUT="$(mktemp -d)"
    xcrun actool Resources/AppIcon.icon --compile "$OUT" --platform macosx --target-device mac \
        --minimum-deployment-target 14.0 --app-icon AppIcon --output-partial-info-plist "$OUT/partial.plist" \
        --errors --warnings --output-format human-readable-text
    [ -f "$OUT/Assets.car" ] && [ -f "$OUT/AppIcon.icns" ] || { echo "actool made no icon."; exit 1; }
    cp "$OUT/Assets.car" "$OUT/AppIcon.icns" Resources/
    rm -rf "$OUT"
    echo "Made Resources/Assets.car and Resources/AppIcon.icns"
    exit 0
fi

read_info() { sed -n "s/.*static let $1 = \"\(.*\)\".*/\1/p" Sources/WorklogCore/Version.swift | head -1; }
VERSION="$(read_info version)"
BUNDLE_ID="$(read_info bundleID)"
UPDATES_REPO="$(read_info updatesRepo)"
UPDATES_KEY="$(read_info updatesKey)"
[ -n "$VERSION" ] && [ -n "$BUNDLE_ID" ] || { echo "Could not read the version from Sources/WorklogCore/Version.swift"; exit 1; }

# A failed build must stop here: an older binary may still be lying in .build.
set +e
swift build -c release 2>&1 | grep -v "search path"
STATUS=${PIPESTATUS[0]}
set -e
[ "$STATUS" = 0 ] || { echo "Build failed."; exit 1; }
BIN="$(swift build -c release --show-bin-path)"
[ -x "$BIN/Worklog" ] && [ -x "$BIN/WorklogMCP" ] || { echo "Build failed: the binaries are missing."; exit 1; }
[ -d "$BIN/Sparkle.framework" ] || { echo "Build failed: Sparkle.framework is missing from $BIN."; exit 1; }

# Built inside a ".noindex" folder so Spotlight and Launchpad don't list a second Worklog next to the
# one in Applications.
APP="dist/build.noindex/Worklog.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/Worklog" "$APP/Contents/MacOS/"
# The updater. ditto keeps the framework's internal links intact.
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# The agent helper: a plain command-line tool that AI agents start themselves (stdio, no network).
cp "$BIN/WorklogMCP" "$APP/Contents/Helpers/"
# The icon, made from Resources/AppIcon.icon by ./build.sh icon: Assets.car for macOS 26 and later,
# AppIcon.icns for earlier versions.
cp Resources/AppIcon.icns Resources/Assets.car "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# The updater compares CFBundleVersion, so it is the version itself: raise it for every release.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" \
                        -c "Set :CFBundleShortVersionString $VERSION" \
                        -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
# Where updates come from, and the key they must be signed with (see "Updates" in README.md).
# The newest release's appcast.xml is always at this address.
if [ -n "$UPDATES_REPO" ] && [ -n "$UPDATES_KEY" ]; then
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string https://github.com/$UPDATES_REPO/releases/latest/download/appcast.xml" \
                            -c "Add :SUPublicEDKey string $UPDATES_KEY" "$APP/Contents/Info.plist"
else
    echo "note: no update feed in Version.swift, so this build cannot update itself (run \"Set Up Updates.command\" once)."
fi

# SwiftPM stamps the binary as "built with the macOS 14 SDK" (it copies the deployment target),
# and macOS gives such apps the old window chrome. Stamp the app as built for the current macOS
# so it gets the current design. It still runs on macOS 14+.
# (Set APPEARANCE_SDK to override, e.g. APPEARANCE_SDK=26.0.)
APPEARANCE_SDK="${APPEARANCE_SDK:-$(sw_vers -productVersion | cut -d. -f1).0}"
vtool -set-build-version macos 14.0 "$APPEARANCE_SDK" -replace \
      -output "$APP/Contents/MacOS/Worklog" "$APP/Contents/MacOS/Worklog" 2>/dev/null \
    || echo "warning: could not stamp the SDK version; the app will use the older window style."

# --- Signing ---------------------------------------------------------------------------------
find_identity() { security find-identity -v -p codesigning | sed -n "s/.*\"\($1[^\"]*\)\".*/\1/p" | head -1; }
if [ "$MODE" = "release" ]; then
    IDENTITY="${SIGN_IDENTITY:-$(find_identity "Developer ID Application")}"
    [ -n "$IDENTITY" ] || { echo "No \"Developer ID Application\" certificate in the keychain. See \"Releasing\" in README.md."; exit 1; }
    TIMESTAMP="--timestamp"          # Apple's notary service requires a secure timestamp
else
    # Prefer the certificate releases are signed with: macOS ties permission grants to the signer,
    # so a local install and a self-update then keep the same Accessibility and Screen Recording grants.
    IDENTITY="${SIGN_IDENTITY:-$(find_identity "Developer ID Application")}"
    [ -n "$IDENTITY" ] || IDENTITY="$(find_identity "Apple Development")"
    TIMESTAMP="--timestamp=none"
    if [ -z "$IDENTITY" ]; then
        IDENTITY="-"
        echo "warning: no signing certificate found, so signing ad-hoc."
        echo "         macOS will forget Accessibility and Screen Recording grants whenever you rebuild."
    fi
fi
# The hardened runtime only lets an app load frameworks signed by the same developer, which an
# ad-hoc signature can't show, so it is left off for ad-hoc builds.
RUNTIME="--options runtime"
if [ "$IDENTITY" = "-" ]; then RUNTIME=""; fi
# Hardened runtime everywhere, so a build made for yourself behaves like the one people download.
# Inside out: the updater's own helpers, the updater, the agent helper, then the app.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
for part in "Versions/B/XPCServices/Installer.xpc" "Versions/B/XPCServices/Downloader.xpc" "Versions/B/Autoupdate" "Versions/B/Updater.app"; do
    if [ -e "$SPARKLE/$part" ]; then
        codesign --force $RUNTIME $TIMESTAMP --preserve-metadata=entitlements --sign "$IDENTITY" "$SPARKLE/$part"
    fi
done
codesign --force $RUNTIME $TIMESTAMP --sign "$IDENTITY" "$SPARKLE"
codesign --force $RUNTIME $TIMESTAMP --sign "$IDENTITY" \
         --identifier "${BUNDLE_ID%.app}.mcp" "$APP/Contents/Helpers/WorklogMCP"
codesign --force $RUNTIME $TIMESTAMP --sign "$IDENTITY" \
         --entitlements Resources/Worklog.entitlements --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict --deep "$APP" || { echo "The app's signature does not verify. Nothing was installed."; exit 1; }
echo "Built and signed Worklog $VERSION ($IDENTITY): $APP"
# Prove the app starts (everything it links to is in place) before it can replace a working one.
"$APP/Contents/MacOS/Worklog" --version >/dev/null 2>&1 \
    || { echo "The built app does not start. Nothing was installed. Run: $APP/Contents/MacOS/Worklog --version"; exit 1; }

# --- Install on this Mac ---------------------------------------------------------------------
if [ "$MODE" = "install" ]; then
    DEST="/Applications/Worklog.app"
    REOPEN=no
    if pgrep -x Worklog >/dev/null; then REOPEN=yes; pkill -x Worklog || true; sleep 1; fi
    # Worklog 1.x recorded through a separate background helper. Let that version switch its
    # helper off before it is replaced, and reopen Worklog so recording carries on.
    if launchctl print "gui/$(id -u)/local.worklog.sampler" >/dev/null 2>&1; then
        [ -x "$DEST/Contents/MacOS/Worklog" ] && "$DEST/Contents/MacOS/Worklog" --unregister || true
        launchctl bootout "gui/$(id -u)/local.worklog.sampler" 2>/dev/null || true
        REOPEN=yes
    fi
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    echo "Installed: $DEST"
    if [ "$REOPEN" = yes ]; then open "$DEST"; fi
fi

# --- Installer -------------------------------------------------------------------------------
notarize() {  # $1 = file to send to Apple; waits for the answer
    xcrun notarytool submit "$1" --keychain-profile "${NOTARY_PROFILE:-worklog-notary}" --wait
}
if [ "$MODE" = "release" ]; then
    # The app first, so the approval can be attached to it and it opens even with no network.
    ditto -c -k --keepParent "$APP" dist/Worklog.zip
    notarize dist/Worklog.zip
    xcrun stapler staple "$APP"
    rm -f dist/Worklog.zip
fi
if [ "$MODE" = "dmg" ] || [ "$MODE" = "release" ]; then
    DMG="dist/Worklog-$VERSION.dmg"
    STAGE="dist/dmg.noindex"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "Worklog" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$STAGE"
    if [ "$IDENTITY" != "-" ]; then codesign --force $TIMESTAMP --sign "$IDENTITY" "$DMG"; fi
    if [ "$MODE" = "release" ]; then
        notarize "$DMG"
        xcrun stapler staple "$DMG"
        spctl --assess --type open --context context:primary-signature --verbose "$DMG"
        echo "Ready to share: $DMG"
        # The list of releases that installed copies read. It carries the dmg's signature, made
        # with the private key in this Mac's keychain.
        if [ -n "$UPDATES_REPO" ] && [ -n "$UPDATES_KEY" ]; then
            TOOL="$(find .build/artifacts -name generate_appcast -type f 2>/dev/null | head -1)"
            [ -n "$TOOL" ] || { echo "Sparkle's generate_appcast tool was not found under .build/artifacts."; exit 1; }
            RELEASE="dist/release"
            rm -rf "$RELEASE"
            mkdir -p "$RELEASE"
            cp "$DMG" "$RELEASE/"
            "$TOOL" --download-url-prefix "https://github.com/$UPDATES_REPO/releases/download/v$VERSION/" \
                    -o "$RELEASE/appcast.xml" "$RELEASE"
            grep -q "edSignature" "$RELEASE/appcast.xml" || { echo "The appcast has no signature. Was \"Set Up Updates.command\" run on this Mac?"; exit 1; }
            echo "Ready to publish: $RELEASE/ (the dmg and appcast.xml, as release v$VERSION of $UPDATES_REPO)"
        fi
    else
        echo "Installer: $DMG"
        echo "(Not notarized: other Macs will warn about it. Use ./build.sh release for a build to share.)"
    fi
fi
