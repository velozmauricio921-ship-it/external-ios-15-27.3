#!/usr/bin/env bash
# Builds BAIJ-STORE.ipa (arm64, ad-hoc signed with the App Group entitlement;
# re-sign with your sideloading tool, keeping an App Group).
# The app policy is iOS 15.0 or later; the SDK version is intentionally not the
# deployment target. Set WQFILES_FINAL_IPA to override the publication path.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT"
MINIMUM_IOS_VERSION=15.0
FINAL_IPA=${WQFILES_FINAL_IPA:-BAIJ-STORE.ipa}
TROLLSTORE_IPA=${WQFILES_TROLLSTORE_IPA:-}

# Publish only after the host regression suite passes. The packaged artifact
# still needs device validation, but this prevents a known-broken source tree
# from replacing the release IPA. The runner is required: a missing runner
# fails the build. WQ_SKIP_PREFLIGHT=1 is the only bypass and says so loudly.
PREFLIGHT_RUNNER="$ROOT/tests/run_all_tests.sh"
if [[ "${WQ_SKIP_PREFLIGHT:-0}" == 1 ]]; then
    {
        echo "************************************************************"
        echo "WARNING: host regression preflight SKIPPED (WQ_SKIP_PREFLIGHT=1)."
        echo "This IPA has not passed tests/run_all_tests.sh."
        echo "************************************************************"
    } >&2
else
    if [[ ! -f "$PREFLIGHT_RUNNER" ]]; then
        echo "preflight runner missing: $PREFLIGHT_RUNNER" >&2
        echo "restore it, or set WQ_SKIP_PREFLIGHT=1 to build without the regression gate" >&2
        exit 1
    fi
    # Through bash, so a lost executable bit cannot silently skip the gate.
    bash "$PREFLIGHT_RUNNER" || {
        echo "preflight failed: $PREFLIGHT_RUNNER (no IPA written)" >&2
        exit 1
    }
fi
if [[ "$FINAL_IPA" != /* ]]; then
    FINAL_IPA="$ROOT/$FINAL_IPA"
fi
FINAL_DIR=$(dirname -- "$FINAL_IPA")
if [[ ! -d "$FINAL_DIR" ]]; then
    echo "final IPA directory does not exist: $FINAL_DIR" >&2
    exit 1
fi
if [[ -n "$TROLLSTORE_IPA" && "$TROLLSTORE_IPA" != /* ]]; then
    TROLLSTORE_IPA="$ROOT/$TROLLSTORE_IPA"
fi

plist_value() {
    plutil -extract "$1" raw -o - "$2"
}

fail() {
    echo "build validation failed: $*" >&2
    exit 1
}

if [[ -n "$TROLLSTORE_IPA" && ! -d "$(dirname -- "$TROLLSTORE_IPA")" ]]; then
    fail "TrollStore IPA directory does not exist: $(dirname -- "$TROLLSTORE_IPA")"
fi
if [[ -n "$TROLLSTORE_IPA" && "$TROLLSTORE_IPA" == "$FINAL_IPA" ]]; then
    fail "TrollStore IPA path must differ from the regular IPA path"
fi

# Every action WQShortcuts.swift declares has to be in the metadata: a file
# that is there but lists nothing gives an app without actions.
check_shortcut_actions() {
    local metadata="$1/Metadata.appintents/extract.actionsdata" intent count=0
    for intent in $(sed -n 's/^struct \([A-Za-z0-9_]*\): AppIntent.*/\1/p' "$ROOT/WQShortcuts.swift"); do
        grep -q "\"$intent\"" "$metadata" || fail "the Shortcuts metadata does not list $intent"
        count=$((count + 1))
    done
    [[ "$count" -gt 0 ]] || fail "WQShortcuts.swift declares no Shortcuts actions"
}

EXPECTED_BUNDLE_ID=$(plist_value CFBundleIdentifier Info.plist)
EXPECTED_VERSION=$(plist_value CFBundleShortVersionString Info.plist)
EXPECTED_BUILD=$(plist_value CFBundleVersion Info.plist)
EXPECTED_MINIMUM_OS=$(plist_value MinimumOSVersion Info.plist)
# The default signature keeps the App Group needed by worse_query. For hotd0g
# the app also needs com.apple.developer.siri: sign with a Siri-enabled
# profile and WQ_ENTITLEMENTS=entitlements-hotd0g.plist (or add the same key in
# the sideloading tool's Custom Entitlements).
ENTITLEMENTS=${WQ_ENTITLEMENTS:-$ROOT/entitlements.plist}
[[ -f "$ENTITLEMENTS" ]] || fail "entitlements file not found: $ENTITLEMENTS"
APP_GROUP=$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$ENTITLEMENTS")
[[ -n "$APP_GROUP" ]] || fail "$(basename "$ENTITLEMENTS") has no App Group"
TROLLSTORE_ENTITLEMENTS=${WQ_TROLLSTORE_ENTITLEMENTS:-$ROOT/entitlements-trollstore.plist}
TROLLSTORE_APP_GROUP=""
if [[ -n "$TROLLSTORE_IPA" ]]; then
    [[ -f "$TROLLSTORE_ENTITLEMENTS" ]] || fail "TrollStore entitlements file not found: $TROLLSTORE_ENTITLEMENTS"
    TROLLSTORE_APP_GROUP=$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$TROLLSTORE_ENTITLEMENTS")
    [[ "$TROLLSTORE_APP_GROUP" == "$APP_GROUP" ]] || fail "TrollStore entitlements must use the same App Group"
fi
# WQ Files' folder (Backups, AppBackups) shows in the Files app only with both
# keys on; 0.9.12 and 0.9.13 shipped without it.
for key in UIFileSharingEnabled LSSupportsOpeningDocumentsInPlace; do
    [[ "$(plist_value "$key" Info.plist)" == "true" ]] || \
        fail "Info.plist $key must be true (WQ Files' folder in the Files app)"
done
[[ "$EXPECTED_MINIMUM_OS" == "$MINIMUM_IOS_VERSION" ]] || \
    fail "Info.plist minimum OS $EXPECTED_MINIMUM_OS does not match build policy $MINIMUM_IOS_VERSION"

OUT=$(mktemp -d "$FINAL_DIR/.WQFiles-build.XXXXXX")
IPA_TMP=$(mktemp "$FINAL_DIR/.WQFiles.ipa.XXXXXX")
rm -f -- "$IPA_TMP"
TROLLSTORE_IPA_TMP=""
if [[ -n "$TROLLSTORE_IPA" ]]; then
    TROLLSTORE_IPA_TMP=$(mktemp "$(dirname -- "$TROLLSTORE_IPA")/.BAIJ-STORE-trollstore.ipa.XXXXXX")
    rm -f -- "$TROLLSTORE_IPA_TMP"
fi
CHECK_DIR=""
TROLLSTORE_CHECK_DIR=""
cleanup() {
    if [[ -n "${OUT:-}" && -d "$OUT" ]]; then rm -rf -- "$OUT"; fi
    if [[ -n "${IPA_TMP:-}" && -e "$IPA_TMP" ]]; then rm -f -- "$IPA_TMP"; fi
    if [[ -n "${TROLLSTORE_IPA_TMP:-}" && -e "$TROLLSTORE_IPA_TMP" ]]; then rm -f -- "$TROLLSTORE_IPA_TMP"; fi
    if [[ -n "${CHECK_DIR:-}" && -d "$CHECK_DIR" ]]; then rm -rf -- "$CHECK_DIR"; fi
    if [[ -n "${TROLLSTORE_CHECK_DIR:-}" && -d "$TROLLSTORE_CHECK_DIR" ]]; then rm -rf -- "$TROLLSTORE_CHECK_DIR"; fi
}
trap cleanup EXIT

APP="$OUT/Payload/WQFiles.app"
mkdir -p "$APP"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
# Shortcuts actions: App Intents exist in Swift only (and only from iOS 16: on
# iOS 15 the framework is missing, so it is weak-linked below), so the one Swift file is
# compiled here and linked with the Objective-C sources. The compiler also
# writes what the actions declare (titles, parameters) for the metadata step
# further down.
SWIFT_TARGET="arm64-apple-ios$MINIMUM_IOS_VERSION"
SWIFT_OBJECT="$OUT/WQShortcutsIntents.o"
# Below iOS 15.4 the Swift object asks for the toolchain's static
# compatibility libraries (swiftCompatibility56, ...), which aren't in the SDK.
SWIFT_COMPAT_LIBS="$(dirname "$(dirname "$(xcrun --sdk iphoneos --find swiftc)")")/lib/swift/iphoneos"
cat > "$OUT/appintents-protocols.json" <<'JSON'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","_GenerativeFunctionExtractable","IntentValueQuery","Resolver"]
JSON
xcrun --sdk iphoneos swiftc -target "$SWIFT_TARGET" -sdk "$SDK" -module-name WQFiles -parse-as-library -O \
    -swift-version 5 -warnings-as-errors -module-cache-path "$OUT/ModuleCache" -import-objc-header WQShortcuts.h \
    -emit-const-values-path "$OUT/WQShortcutsIntents.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$OUT/appintents-protocols.json" \
    -c WQShortcuts.swift -o "$SWIFT_OBJECT"
[[ -f "$SWIFT_OBJECT" && -f "$OUT/WQShortcutsIntents.swiftconstvalues" ]] || fail "swiftc wrote no Shortcuts object or constant values"
xcrun --sdk iphoneos clang -fobjc-arc -fmodules -fmodules-cache-path="$OUT/ModuleCache" -arch arm64 \
    -miphoneos-version-min="$MINIMUM_IOS_VERSION" \
    -isysroot "$SDK" -Wall -Wextra -Werror -O2 ${WQ_EXTRA_CFLAGS:-} \
    -framework UIKit -framework Foundation -framework ImageIO -framework Security -framework UniformTypeIdentifiers -framework JavaScriptCore \
    -weak_framework AppIntents \
    WQCore.m WQAccess.m WQScanTask.m WQLocalization.m WQLaunchServices.m WQUI.m WQSharing.m WQApps.m WQCache.m WQPlistEditor.m WQHexViewer.m WQSQLiteViewer.m WQSQLiteSave.m WQHealth.m WQTrash.m WQArchive.m WQSyntax.m WQMediaStream.m WQWebServer.m WQTheme.m WQInspector.m WQShortcuts.m WQCrash.m WQHotdog.m WQPatchCrypto.m WQPatch.m WQAuthGate.m main.m "$SWIFT_OBJECT" \
    -L "$SDK/usr/lib/swift" -L "$SWIFT_COMPAT_LIBS" -Xlinker -rpath -Xlinker /usr/lib/swift -lsqlite3 -lz -o "$APP/WQFiles"
strip -Sx "$APP/WQFiles" 2>/dev/null || true
cp Info.plist "$APP/Info.plist"
if [[ -z "${WQ_AUTH_API_URL:-}" ]]; then
    fail "Authentication API is not configured; set WQ_AUTH_API_URL"
fi
if [[ ! "${WQ_AUTH_PROFILE_ID:-}" =~ ^[a-z0-9][a-z0-9_-]{0,39}$ ]]; then
    fail "Authentication profile is invalid; set WQ_AUTH_PROFILE_ID"
fi
/usr/bin/plutil -insert WQAuthAPIBaseURL -string "$WQ_AUTH_API_URL" "$APP/Info.plist"
/usr/bin/plutil -insert WQAuthProfileID -string "$WQ_AUTH_PROFILE_ID" "$APP/Info.plist"
# What the Shortcuts app reads to list the actions: without this folder in the
# app, the Swift code is there but no action shows up.
SWIFT_TOOLCHAIN=$(dirname "$(dirname "$(dirname "$(xcrun --sdk iphoneos --find swiftc)")")")
XCODE_BUILD=$(xcodebuild -version 2>/dev/null | awk '/Build version/ { print $3 }') || true
printf '%s\n' "$ROOT/WQShortcuts.swift" > "$OUT/appintents-sources.txt"
printf '%s\n' "$OUT/WQShortcutsIntents.swiftconstvalues" > "$OUT/appintents-constvalues.txt"
xcrun appintentsmetadataprocessor --output "$APP" --toolchain-dir "$SWIFT_TOOLCHAIN" --module-name WQFiles \
    --sdk-root "$SDK" --xcode-version "${XCODE_BUILD:-unknown}" --platform-family iOS \
    --deployment-target "$MINIMUM_IOS_VERSION" --target-triple "$SWIFT_TARGET" \
    --source-file-list "$OUT/appintents-sources.txt" --swift-const-vals-list "$OUT/appintents-constvalues.txt" \
    --force >"$OUT/appintents.log" 2>&1 || { cat "$OUT/appintents.log" >&2; fail "the Shortcuts metadata could not be written"; }
[[ -f "$APP/Metadata.appintents/extract.actionsdata" ]] || fail "the app has no Shortcuts metadata (Metadata.appintents)"
check_shortcut_actions "$APP"
# Compile the single app icon into Assets.car and the classic PNG sizes.
ICON_CATALOG="$OUT/Icons.xcassets"
mkdir -p "$ICON_CATALOG/AppIcon.appiconset"
cp icons/AppIcon1024.png "$ICON_CATALOG/AppIcon.appiconset/"
cat > "$ICON_CATALOG/Contents.json" <<'JSON'
{ "info" : { "author" : "xcode", "version" : 1 } }
JSON
cat > "$ICON_CATALOG/AppIcon.appiconset/Contents.json" <<'JSON'
{
  "images" : [
        { "filename" : "AppIcon1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
xcrun actool "$ICON_CATALOG" --compile "$APP" --platform iphoneos \
    --minimum-deployment-target "$MINIMUM_IOS_VERSION" --target-device iphone --target-device ipad \
    --app-icon AppIcon --output-partial-info-plist "$OUT/icon-info.plist" \
    --errors --warnings --output-format human-readable-text >/dev/null || fail "actool could not compile the app icon"
[[ -f "$APP/Assets.car" ]] || fail "actool wrote no Assets.car"
cp "$ROOT/icons/AppIcon1024.png" "$APP/AppIcon1024.png"
PATCHES_BANNER_SOURCE="$ROOT/Resources/PatchesBanner.gif"
if [[ ! -f "$PATCHES_BANNER_SOURCE" ]]; then
    PATCHES_BANNER_SOURCE="$ROOT/icons/src/IMG_7378.gif"
fi
[[ -f "$PATCHES_BANNER_SOURCE" ]] || fail "missing Patches banner GIF"
cp "$PATCHES_BANNER_SOURCE" "$APP/PatchesBanner.gif"
PATCH_CARD_BACKGROUND_SOURCE="$ROOT/icons/src/segundo.gif"
[[ -f "$PATCH_CARD_BACKGROUND_SOURCE" ]] || fail "missing patch card background GIF"
cp "$PATCH_CARD_BACKGROUND_SOURCE" "$APP/PatchCardBackground.gif"
for key in CFBundleIcons 'CFBundleIcons~ipad'; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$APP/Info.plist" >/dev/null 2>&1 || true
done
/usr/libexec/PlistBuddy -c "Merge $OUT/icon-info.plist" "$APP/Info.plist" >/dev/null
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName' "$APP/Info.plist")" == AppIcon ]] || \
    fail "Info.plist has no catalog app icon"
# Ship only the supported app languages.
for language in en es; do
    lproj="$ROOT/$language.lproj"
    [[ -d "$lproj" ]] && cp -R "$lproj" "$APP/"
done
# The example themes ship in the app (Settings → Theme shows them built in).
if compgen -G "$ROOT/themes/*.wqtheme" >/dev/null; then
    mkdir -p "$APP/Themes"
    cp "$ROOT"/themes/*.wqtheme "$APP/Themes/"
fi
# Every version's release notes ship in the app (Settings → Release Notes, #75).
if compgen -G "$ROOT/RELEASE_NOTES_*.md" >/dev/null; then
    mkdir -p "$APP/ReleaseNotes"
    cp "$ROOT"/RELEASE_NOTES_*.md "$APP/ReleaseNotes/"
fi
# Preloaded patch packages are imported from the app bundle when Patches opens.
if [[ -d "$ROOT/Resources/Preloaded" ]]; then
    mkdir -p "$APP/Preloaded"
    cp -R "$ROOT/Resources/Preloaded/." "$APP/Preloaded/"
fi
# The commit the build comes from, so a Log names the exact build: every
# preview shares one version and build number. "+" marks local changes.
BUILD_COMMIT=$(git -C "$ROOT" rev-parse --short=7 HEAD 2>/dev/null || true)
if [[ -n "$BUILD_COMMIT" ]]; then
    git -C "$ROOT" diff --quiet HEAD -- 2>/dev/null || BUILD_COMMIT="$BUILD_COMMIT+"
    /usr/libexec/PlistBuddy -c "Add :WQBuildCommit string $BUILD_COMMIT" "$APP/Info.plist" >/dev/null
fi
plutil -convert binary1 "$APP/Info.plist"
codesign -f -s - --entitlements "$ENTITLEMENTS" "$APP"

validate_app() {
    local app_path=$1
    [[ -x "$app_path/WQFiles" ]] || fail "missing executable in $app_path"
    [[ -f "$app_path/Info.plist" ]] || fail "missing Info.plist in $app_path"
    cmp -s "$ROOT/icons/AppIcon1024.png" "$app_path/AppIcon1024.png" || fail "missing BAIJ STORE logo resource in $app_path"
    cmp -s "$PATCHES_BANNER_SOURCE" "$app_path/PatchesBanner.gif" || fail "missing Patches banner GIF in $app_path"
        cmp -s "$ROOT/icons/src/segundo.gif" "$app_path/PatchCardBackground.gif" || fail "missing patch card background GIF in $app_path"
    [[ -f "$app_path/Metadata.appintents/extract.actionsdata" ]] || fail "missing Shortcuts metadata in $app_path"
    if [[ -d "$ROOT/Resources/Preloaded" ]]; then
        [[ -d "$app_path/Preloaded" ]] || fail "missing preloaded patches in $app_path"
        diff -qr "$ROOT/Resources/Preloaded" "$app_path/Preloaded" >/dev/null || \
            fail "preloaded patches in $app_path do not match Resources/Preloaded"
    fi
    check_shortcut_actions "$app_path"
    [[ "$(plist_value CFBundleIdentifier "$app_path/Info.plist")" == "$EXPECTED_BUNDLE_ID" ]] || \
        fail "bundle identifier does not match source metadata"
    [[ "$(plist_value CFBundleShortVersionString "$app_path/Info.plist")" == "$EXPECTED_VERSION" ]] || \
        fail "short version does not match source metadata"
    [[ "$(plist_value CFBundleVersion "$app_path/Info.plist")" == "$EXPECTED_BUILD" ]] || \
        fail "build version does not match source metadata"
    [[ "$(plist_value MinimumOSVersion "$app_path/Info.plist")" == "$EXPECTED_MINIMUM_OS" ]] || \
        fail "minimum OS does not match source metadata"
    codesign --verify --deep --strict "$app_path"
    local signed_entitlements
    signed_entitlements=$(codesign -d --entitlements :- "$app_path" 2>&1) || \
        fail "unable to inspect signed entitlements"
    [[ "$signed_entitlements" == *"$APP_GROUP"* ]] || \
        fail "signed app is missing required App Group $APP_GROUP"
}

# Package to a same-directory temporary sibling, then validate the actual ZIP
# contents and signature. The final path is untouched until all checks pass.
(cd "$OUT" && zip -qry "$IPA_TMP" Payload)
unzip -tqq "$IPA_TMP"
CHECK_DIR=$(mktemp -d "$OUT/ipa-check.XXXXXX")
unzip -q "$IPA_TMP" -d "$CHECK_DIR"
validate_app "$CHECK_DIR/Payload/WQFiles.app"

if [[ -n "$TROLLSTORE_IPA" ]]; then
    TROLLSTORE_OUT="$OUT/trollstore"
    TROLLSTORE_APP="$TROLLSTORE_OUT/Payload/WQFiles.app"
    mkdir -p "$(dirname -- "$TROLLSTORE_APP")"
    cp -R "$APP" "$TROLLSTORE_APP"
    codesign -f -s - --entitlements "$TROLLSTORE_ENTITLEMENTS" "$TROLLSTORE_APP"
    (cd "$TROLLSTORE_OUT" && zip -qry "$TROLLSTORE_IPA_TMP" Payload)
    unzip -tqq "$TROLLSTORE_IPA_TMP"
    TROLLSTORE_CHECK_DIR=$(mktemp -d "$OUT/trollstore-check.XXXXXX")
    unzip -q "$TROLLSTORE_IPA_TMP" -d "$TROLLSTORE_CHECK_DIR"
    TROLLSTORE_APP_CHECK="$TROLLSTORE_CHECK_DIR/Payload/WQFiles.app"
    validate_app "$TROLLSTORE_APP_CHECK"
    TROLLSTORE_SIGNED_ENTITLEMENTS=$(codesign -d --entitlements :- "$TROLLSTORE_APP_CHECK" 2>&1) || \
        fail "unable to inspect TrollStore entitlements"
    [[ "$TROLLSTORE_SIGNED_ENTITLEMENTS" == *"$TROLLSTORE_APP_GROUP"* ]] || \
        fail "TrollStore app is missing required App Group $TROLLSTORE_APP_GROUP"
    [[ "$TROLLSTORE_SIGNED_ENTITLEMENTS" == *"application-identifier"* ]] || \
        fail "TrollStore app is missing application-identifier"
fi

mv -f -- "$IPA_TMP" "$FINAL_IPA"
IPA_TMP=""
echo "wrote $FINAL_IPA"
if [[ -n "$TROLLSTORE_IPA" ]]; then
    mv -f -- "$TROLLSTORE_IPA_TMP" "$TROLLSTORE_IPA"
    TROLLSTORE_IPA_TMP=""
    echo "wrote $TROLLSTORE_IPA"
fi
