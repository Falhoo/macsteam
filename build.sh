#!/bin/bash
# Builds ONE app that contains macSteam and the NotProton that goes with it.
#
#   ./build.sh                          (the pinned, tested NotProton; components shipped in the tree)
#   ./build.sh --notproton-latest       (the newest NotProton release: source and components together)
#   ./build.sh --notproton-app PATH     (PATH = a NotProton .app, or the NotProton.zip you downloaded)
#
# Result: dist/macSteam.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# NotProton ships the Wine loader, the Steam bridge, the signature database for each Steam
# client build and the ntdll detours for each CrossOver build, so it and macSteam have to
# agree. The pair is pinned: the version in Resources/payload-version is both the source the
# UI integration is patched onto and the components that ship. --notproton-latest takes a
# newer release of both at once, never one without the other.
NP_TAG=""
NP_REPO="https://github.com/NotProtonNot/NotProton.git"
PATCH_DIR="$ROOT/patches"
NP_DIR="$ROOT/notproton"
APP_FILE="macSteam.app"
DIST="$ROOT/dist"

NP_SOURCE_APP=""
NP_USE_LATEST=0
BUILD_PAYLOAD_FROM_SOURCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --notproton-latest) NP_USE_LATEST=1; shift ;;
        --notproton-app) NP_SOURCE_APP="${2:-}"; shift 2 ;;
        --payload-from-source) BUILD_PAYLOAD_FROM_SOURCE=1; shift ;;
        -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 1. checks
say "Checking your Mac"
[ "$(uname -s)" = "Darwin" ] || die "This has to be run on a Mac."
[ "$(uname -m)" = "arm64" ]  || die "macSteam and NotProton both need an Apple Silicon Mac."
command -v git   >/dev/null || die "git is missing. Run: xcode-select --install"
command -v clang >/dev/null || die "Apple's developer tools are missing. Run: xcode-select --install"
command -v swift >/dev/null || die "Swift is missing. Install Xcode 26 (free, App Store) and open it once."
command -v cmake >/dev/null || die "cmake is missing. Install Homebrew (brew.sh) and run: brew install cmake"

SWIFT_VER="$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | head -1)"
SWIFT_MAJOR="${SWIFT_VER%% *}"; SWIFT_MINOR="${SWIFT_VER##* }"
if [ -z "$SWIFT_MAJOR" ] || [ "$SWIFT_MAJOR" -lt 6 ] || { [ "$SWIFT_MAJOR" -eq 6 ] && [ "$SWIFT_MINOR" -lt 2 ]; }; then
    die "Swift 6.2 or newer is needed (you have: ${SWIFT_VER:-unknown}). Update to Xcode 26 and run: sudo xcode-select -s /Applications/Xcode.app"
fi
if ! xcrun --find xcstringstool >/dev/null 2>&1; then
    die "You have Apple's small 'Command Line Tools' but not the full Xcode app, and NotProton's translations need Xcode. Install Xcode 26 from the App Store, open it once and accept the licence, then run in Terminal:  sudo xcode-select -s /Applications/Xcode.app  and try again."
fi
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || die "macOS 15 or newer is needed."

newest_tag() {
    command -v curl >/dev/null || return 1
    curl -fsSL --max-time 15 "https://api.github.com/repos/NotProtonNot/NotProton/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

fetch_release_zip() {  # fetch_release_zip TAG DEST
    curl -fL --max-time 900 -o "$2" \
        "https://github.com/NotProtonNot/NotProton/releases/download/$1/NotProton.zip" 2>/dev/null
}

ver_gt() {  # ver_gt A B -> true when A is a newer version than B
    [ "$1" = "$2" ] && return 1
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

# ---------------------------------------------------------------- 2. NotProton source
PAYLOAD_DEST="$NP_DIR/app/Sources/NotProtonApp/Resources/payload"
PAYLOAD_VERSION_FILE="$NP_DIR/payload-version"
BUNDLED_NP_VERSION="$(tr -d ' \n' < "$PAYLOAD_VERSION_FILE" 2>/dev/null | sed 's/^v//' || true)"
[ -n "$BUNDLED_NP_VERSION" ] || die "$PAYLOAD_VERSION_FILE is missing; it records which NotProton the components in the tree are."
if [ "$NP_USE_LATEST" -eq 1 ]; then
    NP_TAG="$(newest_tag || true)"
    [ -n "$NP_TAG" ] || NP_TAG="v$BUNDLED_NP_VERSION"
    echo "Newest NotProton on GitHub: ${NP_TAG#v} (bundled: $BUNDLED_NP_VERSION)"
else
    NP_TAG="v$BUNDLED_NP_VERSION"
fi
NP_VERSION="${NP_TAG#v}"
say "Getting NotProton $NP_VERSION source"
# The sources ship with this repository; a bare checkout from before they were
# added still fetches them, so both kinds of working copy build.
if [ ! -d "$NP_DIR" ]; then
    git clone --depth 1 --branch "$NP_TAG" "$NP_REPO" "$NP_DIR"
fi
if [ ! -f "$NP_DIR/app/Sources/NotProtonApp/Embed.swift" ]; then
    NP_PATCH="$PATCH_DIR/notproton-$NP_VERSION.patch"
    [ -f "$NP_PATCH" ] || NP_PATCH="$(ls -1 "$PATCH_DIR"/notproton-[0-9]*.patch 2>/dev/null | sort -V | tail -1)"
    [ -n "${NP_PATCH:-}" ] && [ -f "$NP_PATCH" ] || die "The NotProton patch is missing from patches/."
    git -C "$NP_DIR" apply --3way "$NP_PATCH" 2>/dev/null \
        || ( cd "$NP_DIR" && patch -p1 -N -f < "$NP_PATCH" >/dev/null 2>&1 ) \
        || die "Couldn't apply $(basename "$NP_PATCH") to NotProton $NP_VERSION. Delete the 'notproton' folder and run this again."
    echo "Applied $(basename "$NP_PATCH") to NotProton."
else
    echo "NotProton source already patched."
fi

# ---------------------------------------------------------------- 3. NotProton prebuilt parts
if [ "$BUILD_PAYLOAD_FROM_SOURCE" -eq 1 ]; then
    say "Building NotProton's components from source (slow; this is the advanced path)"
    ( cd "$NP_DIR" && make bridge fonts app-payload )
else
    say "Taking NotProton's prebuilt components"
    TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
    if [ -z "$NP_SOURCE_APP" ]; then
        for c in /Applications/NotProton.app "$HOME/Applications/NotProton.app" \
                 "$ROOT"/NotProton*.zip "$HOME"/Downloads/NotProton*.zip; do
            [ -e "$c" ] && { NP_SOURCE_APP="$c"; break; }
        done
    fi
    # Asking for the newest means the newest of both halves. Downloading the release's own
    # components keeps macSteam's integration and NotProton's loader on the same version.
    if [ "$NP_USE_LATEST" -eq 1 ] && [ "$NP_VERSION" != "$BUNDLED_NP_VERSION" ]; then
        if [ -n "$NP_SOURCE_APP" ]; then
            LOCAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
                "$(case "$NP_SOURCE_APP" in *.zip) echo "$NP_SOURCE_APP";; *) echo "$NP_SOURCE_APP/Contents/Info.plist";; esac" 2>/dev/null || true)"
            if [ "$LOCAL_VERSION" != "$NP_VERSION" ]; then
                echo "Local NotProton is ${LOCAL_VERSION:-unknown}, but the newest release is $NP_VERSION; fetching its components."
                NP_SOURCE_APP=""
            fi
        fi
        if [ -z "$NP_SOURCE_APP" ]; then
            echo "Downloading NotProton $NP_VERSION components"
            fetch_release_zip "$NP_TAG" "$TMP/NotProton-$NP_VERSION.zip" \
                || die "Couldn't download NotProton $NP_VERSION components. Run ./build.sh --notproton-app with that version, or drop --notproton-latest to build the pinned pair."
            NP_SOURCE_APP="$TMP/NotProton-$NP_VERSION.zip"
        fi
    fi
    # The components already in the tree are the ones this repository ships with, so they are
    # the floor: a local NotProton only replaces them when it is newer. A version that does
    # not match exactly is fine, which is what used to stop people from installing.
    HAVE_PAYLOAD=0
    [ -f "$PAYLOAD_DEST/notproton.dylib" ] && HAVE_PAYLOAD=1
    FOUND=""
    if [ -n "$NP_SOURCE_APP" ]; then
        case "$NP_SOURCE_APP" in
            *.zip) ditto -x -k "$NP_SOURCE_APP" "$TMP/x"; NP_SOURCE_APP="$(find "$TMP/x" -maxdepth 2 -name '*.app' | head -1)" ;;
        esac
        [ -d "$NP_SOURCE_APP" ] || die "Not an app: $NP_SOURCE_APP"
        FOUND="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$NP_SOURCE_APP/Contents/Info.plist" 2>/dev/null || true)"
        SRC_PAYLOAD="$NP_SOURCE_APP/Contents/Resources/NotProtonApp_NotProtonApp.bundle/Contents/Resources/payload"
        [ -d "$SRC_PAYLOAD" ] || die "That NotProton app doesn't contain the expected components folder."
        if [ "$HAVE_PAYLOAD" -eq 1 ] && ! ver_gt "${FOUND:-0}" "$NP_VERSION"; then
            echo "NotProton ${FOUND:-unknown} is not newer than the bundled $NP_VERSION; keeping the bundled components."
            NP_SOURCE_APP=""
        fi
    fi
    PAYLOAD_VERSION="$BUNDLED_NP_VERSION"
    if [ -z "$NP_SOURCE_APP" ]; then
        [ "$HAVE_PAYLOAD" -eq 1 ] || die "I couldn't find NotProton's prebuilt components. Download NotProton.zip from https://github.com/NotProtonNot/NotProton/releases (version $NP_VERSION), then run: ./build.sh --notproton-app ~/Downloads/NotProton.zip"
        echo "Using the components already in $PAYLOAD_DEST (NotProton $PAYLOAD_VERSION)."
    else
        mkdir -p "$PAYLOAD_DEST"
        # Our runner carries the invoice for what OnlineFix games need, and the released
        # NotProton's runner has since dropped that block, so keep the one from this tree.
        KEEP_RUNNER="$TMP/run.macsteam"
        cp "$PAYLOAD_DEST/run" "$KEEP_RUNNER" 2>/dev/null || true
        rsync -a --delete "$SRC_PAYLOAD/" "$PAYLOAD_DEST/"
        if [ -f "$KEEP_RUNNER" ]; then
            cp "$KEEP_RUNNER" "$PAYLOAD_DEST/run"
            chmod +x "$PAYLOAD_DEST/run"
        fi
        PAYLOAD_VERSION="${FOUND:-unknown}"
        echo "Copied components from: $NP_SOURCE_APP (NotProton $PAYLOAD_VERSION)"
    fi
    # macSteam's integration compiles against the source tree and ships these components; a
    # pair that does not line up is how "it installs but nothing works" reports start.
    if [ "$PAYLOAD_VERSION" != "$NP_VERSION" ]; then
        echo "WARNING: the app is patched for NotProton $NP_VERSION but the components are $PAYLOAD_VERSION." >&2
        echo "         Build the pinned pair (./build.sh) or pass --notproton-app with $NP_VERSION." >&2
    fi
    printf '%s\n' "$PAYLOAD_VERSION" > "$PAYLOAD_VERSION_FILE"
fi
[ -f "$PAYLOAD_DEST/notproton.dylib" ] || die "NotProton's components are incomplete (notproton.dylib missing)."
# A bare checkout has no payload folder, so the patch is what gives its runner the
# OnlineFix block. Applying it to an already-fixed runner is a no-op.
RUNNER_PATCH="$ROOT/patches/notproton-run-onlinefix.patch"
if [ -f "$RUNNER_PATCH" ]; then
    ( cd "$PAYLOAD_DEST" && patch -p1 -N -f < "$RUNNER_PATCH" >/dev/null 2>&1 ) || true
    rm -f "$PAYLOAD_DEST"/run.rej* "$PAYLOAD_DEST"/run.orig*
fi
grep -q 'np_launch_exe=' "$PAYLOAD_DEST/run"     || die "The NotProton runner is missing the whole-path launch fix."
grep -q 'np_nested_onlinefix' "$PAYLOAD_DEST/run" || die "The NotProton runner is missing the nested OnlineFix scan."

# ---------------------------------------------------------------- 4. macSteam dylib
say "Building macSteam's dylib (this downloads and compiles Dobby, a few minutes the first time)"
make rebuild
[ -f out/macsteam.dylib ] || die "macSteam's dylib didn't build."

# ---------------------------------------------------------------- 5. the app
say "Compiling the combined app (first time downloads Sparkle, a few minutes)"
( cd macsteam-app && swift build -c release )
BIN_DIR="$(cd macsteam-app && swift build -c release --show-bin-path)"
[ -x "$BIN_DIR/MacsteamApp" ] || die "The app didn't compile."

say "Assembling $APP_FILE"
APP="$DIST/$APP_FILE"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp "$BIN_DIR/MacsteamApp" "$APP/Contents/MacOS/MacsteamApp"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/MacsteamApp"
cp macsteam-app/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# macSteam's own resource bundle (the Store button's script, etc.)
MS_BUNDLE="$BIN_DIR/MacsteamApp_MacsteamApp.bundle"
[ -d "$MS_BUNDLE" ] || die "macSteam's resource bundle wasn't produced by the build."
cp -R "$MS_BUNDLE" "$APP/Contents/Resources/"

# macSteam's parts
cp out/macsteam.dylib "$APP/Contents/Resources/macsteam.dylib"
MS_VERSION="$(sed -n 's/.*MACSTEAM_VERSION[[:space:]]*"\(.*\)".*/\1/p' src/version.h)"
printf '%s' "$MS_VERSION" > "$APP/Contents/Resources/macsteam.dylib.version"
cp -R signatures "$APP/Contents/Resources/signatures"

# NotProton's parts: its resource bundle (holds the components) and its translations
NP_BUNDLE="$BIN_DIR/NotProtonApp_NotProtonApp.bundle"
[ -d "$NP_BUNDLE" ] || die "NotProton's resource bundle wasn't produced by the build."
cp -R "$NP_BUNDLE" "$APP/Contents/Resources/"
for lproj in "$NP_BUNDLE"/Contents/Resources/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done
[ -f "$APP/Contents/Resources/NotProtonApp_NotProtonApp.bundle/Contents/Resources/payload/notproton.dylib" ] \
    || die "NotProton's components didn't make it into the app."

# OnlineFix Manager's parts: My Games and Add Games are compiled into the app; its
# dylib, 7-Zip and Steam build profiles are installed by the OnlineFix script.
say "Building CloudRedirect's cloud runtime"
"$ROOT/scripts/build-cloudredirect.sh" "$APP"

"$ROOT/scripts/build-onlinefix.sh" "$APP"

# Sparkle: the updater framework (feed and key are set in Info.plist below)
if [ -d "$BIN_DIR/Sparkle.framework" ]; then
    ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
else
    SPARKLE_FW="$(find macsteam-app/.build/artifacts -type d -name Sparkle.framework -path '*macos*' | head -1)"
    [ -n "$SPARKLE_FW" ] || die "Couldn't find Sparkle.framework."
    ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
fi

NP_APP_VERSION="$(sed -n 's/^#define NOTPROTON_VERSION "\(.*\)"/\1/p' "$NP_DIR/dylib/version.h")"
# Automatic updates (Sparkle). The app checks this repo's appcast.xml, and only
# installs an update signed with the private key whose public half is below
# (the app is ad-hoc signed, so this key is what proves an update is ours).
# Until the key is pasted after ":-" below, builds leave updates off, as before.
# Set MACSTEAM_FEED_URL="" to build a copy that never updates.
SPARKLE_FEED_URL="${MACSTEAM_FEED_URL-https://raw.githubusercontent.com/Falhoo/macsteam/main/appcast.xml}"
SPARKLE_PUBLIC_KEY="${MACSTEAM_SPARKLE_PUBLIC_KEY:-6RrQmVDggbP9mn2I5o7yJDyBtgr6/4PsrOI84sFg+XE=}"
SPARKLE_PLIST=""
if [ -n "$SPARKLE_FEED_URL" ] && [ -n "$SPARKLE_PUBLIC_KEY" ]; then
    SPARKLE_PLIST="<key>SUFeedURL</key> <string>$SPARKLE_FEED_URL</string>
    <key>SUPublicEDKey</key> <string>$SPARKLE_PUBLIC_KEY</string>
    <key>SUEnableAutomaticChecks</key> <true/>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>               <string>macSteam</string>
    <key>CFBundleDisplayName</key>        <string>macSteam</string>
    <key>CFBundleIdentifier</key>         <string>com.macsteam.app</string>
    <key>CFBundleExecutable</key>         <string>MacsteamApp</string>
    <key>CFBundleIconFile</key>           <string>AppIcon</string>
    <key>CFBundlePackageType</key>        <string>APPL</string>
    <key>CFBundleDevelopmentRegion</key>  <string>en</string>
    <key>CFBundleLocalizations</key>
    <array><string>en</string><string>de</string><string>fr</string><string>it</string><string>zh-Hans</string></array>
    <key>CFBundleShortVersionString</key> <string>$MS_VERSION</string>
    <key>CFBundleVersion</key>            <string>$MS_VERSION</string>
    $SPARKLE_PLIST
    <key>NotProtonVersion</key>           <string>$NP_APP_VERSION</string>
    <key>LSMinimumSystemVersion</key>     <string>26.0</string>
    <key>LSApplicationCategoryType</key>  <string>public.app-category.utilities</string>
    <key>NSHumanReadableCopyright</key>   <string>macSteam/CloudRedirect © 2026 Selectively11/ElfariaKensington. NotProton © NotProtonNot. Achievements, merging and others by Falhoo.</string>
    <key>NSHighResolutionCapable</key>    <true/>
    <key>NSRemovableVolumesUsageDescription</key> <string>macSteam installs and removes game fixes in game folders on external drives.</string>
    <key>NSNetworkVolumesUsageDescription</key> <string>macSteam installs and removes game fixes in game folders on network drives.</string>
    <key>NSDesktopFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep on the Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep in Documents.</string>
    <key>NSDownloadsFolderUsageDescription</key> <string>macSteam installs and removes game fixes in game folders you keep in Downloads.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key> <true/>
        <key>NSExceptionDomains</key>
        <dict>
            <!-- LuaTools' public source checker is HTTP-only. -->
            <key>167.235.229.108</key>
            <dict>
                <key>NSExceptionAllowsInsecureHTTPLoads</key> <true/>
            </dict>
        </dict>
    </dict>
    <key>NSPrincipalClass</key>           <string>NSApplication</string>
</dict>
</plist>
PLIST
echo "APPL????" > "$APP/Contents/PkgInfo"

# Copy the license files that go with the code that's inside
mkdir -p "$APP/Contents/Resources/Licenses"
[ -f LICENSE ] && cp LICENSE "$APP/Contents/Resources/Licenses/LICENSE.macsteam" || echo "Note: no LICENSE file at the top of the project; skipped."
for f in LICENSE NOTICE LICENSE.lsteamclient LICENSE.steam-shim LICENSE.fonts; do
    [ -f "$NP_DIR/$f" ] && cp "$NP_DIR/$f" "$APP/Contents/Resources/Licenses/${f}.notproton"
done

xattr -cr "$APP" 2>/dev/null || true
codesign -f -s - "$APP"
codesign --verify --strict "$APP"

say "Done"
echo "Built: $APP"
echo
echo "Next: drag it into your Applications folder, open it, and use Install."
