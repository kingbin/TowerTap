#!/usr/bin/env bash
set -euo pipefail
umask 077

cd "$(dirname "$0")/.."
case "${1:-}" in
    ios) scheme=TabloApp; destination='generic/platform=iOS'; profile_platform=iOS ;;
    tvos) scheme=TabloTV; destination='generic/platform=tvOS'; profile_platform=tvOS ;;
    *) echo 'Usage: deploy-testflight.sh ios|tvos [--verify]' >&2; exit 2 ;;
esac

mode="${2:-}"
if [[ $# -gt 2 || ( -n "$mode" && "$mode" != --verify ) ]]; then
    echo 'Usage: deploy-testflight.sh ios|tvos [--verify]' >&2
    exit 2
fi

: "${APP_BUNDLE_ID:?Set APP_BUNDLE_ID to the shared App Store Connect identifier}"
: "${MARKETING_VERSION:?Set MARKETING_VERSION}"
: "${BUILD_NUMBER:?Set BUILD_NUMBER}"
if [[ ! "$APP_BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ||
      ! "$MARKETING_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ||
      ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo 'Invalid bundle identifier, version, or build number.' >&2
    exit 2
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/otairloom-testflight.XXXXXX")"
temporary_profile=''
signing_keychain=''
former_keychains=()
cleanup() {
    if [[ -n "$temporary_profile" ]]; then rm -f "$temporary_profile"; fi
    if [[ -n "$signing_keychain" ]]; then
        if (( ${#former_keychains[@]} )); then
            security list-keychains -d user -s "${former_keychains[@]}" >/dev/null || true
        fi
        security delete-keychain "$signing_keychain" >/dev/null 2>&1 || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT

archive="$scratch/OTAirloom.xcarchive"
build_args=(
    -project OTAirloom.xcodeproj -scheme "$scheme" -configuration Release
    -destination "$destination" -archivePath "$archive" -derivedDataPath "$scratch/DerivedData"
    "PRODUCT_BUNDLE_IDENTIFIER=$APP_BUNDLE_ID" "MARKETING_VERSION=$MARKETING_VERSION"
    "CURRENT_PROJECT_VERSION=$BUILD_NUMBER" "TABLO_DVR_HOST="
)

if [[ "$mode" == --verify ]]; then
    xcodebuild "${build_args[@]}" CODE_SIGNING_ALLOWED=NO archive
else
    : "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID}"
    : "${ASC_KEY_ID:?Set ASC_KEY_ID}"
    : "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}"
    : "${ASC_PRIVATE_KEY_BASE64:?Set ASC_PRIVATE_KEY_BASE64}"
    : "${DISTRIBUTION_CERT_BASE64:?Set DISTRIBUTION_CERT_BASE64}"
    : "${DISTRIBUTION_CERT_PASSWORD?Set DISTRIBUTION_CERT_PASSWORD}"
    : "${APP_STORE_PROFILE_BASE64:?Set APP_STORE_PROFILE_BASE64}"
    [[ "$ASC_KEY_ID" =~ ^[A-Z0-9]+$ && "$APPLE_TEAM_ID" =~ ^[A-Z0-9]+$ ]]

    key="$scratch/AuthKey_${ASC_KEY_ID}.p8"
    cert="$scratch/distribution.p12"
    profile="$scratch/AppStore.mobileprovision"
    printf '%s' "$ASC_PRIVATE_KEY_BASE64" | base64 -D > "$key"
    printf '%s' "$DISTRIBUTION_CERT_BASE64" | base64 -D > "$cert"
    printf '%s' "$APP_STORE_PROFILE_BASE64" | base64 -D > "$profile"
    security cms -D -i "$profile" > "$scratch/profile.plist"

    python3 - "$scratch" "$APPLE_TEAM_ID" "$APP_BUNDLE_ID" "$profile_platform" <<'PY'
import datetime
from pathlib import Path
import plistlib
import sys
import uuid

scratch, team, bundle, platform = sys.argv[1:]
scratch = Path(scratch)
profile = plistlib.loads((scratch / "profile.plist").read_bytes())
entitlements = profile["Entitlements"]
if (
    team not in profile["TeamIdentifier"]
    or entitlements.get("application-identifier") != f"{team}.{bundle}"
    or platform not in profile["Platform"]
    or entitlements.get("get-task-allow")
    or profile.get("ProvisionedDevices")
    or profile.get("ProvisionsAllDevices")
    or profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
):
    raise SystemExit("Use a current App Store distribution provisioning profile for this team, bundle and platform.")

(scratch / "profile-id").write_text(str(uuid.UUID(profile["UUID"])).upper())
(scratch / "profile-name").write_text(profile["Name"])
with (scratch / "ExportOptions.plist").open("wb") as output:
    plistlib.dump({
        "method": "app-store-connect",
        "destination": "upload",
        "teamID": team,
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": {bundle: profile["Name"]},
        "manageAppVersionAndBuildNumber": False,
    }, output)
PY

    while IFS= read -r path; do
        former_keychains+=("$path")
    done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"([^"]*)"$/\1/')

    signing_keychain="$scratch/signing.keychain-db"
    keychain_password="$(openssl rand -hex 32)"
    security create-keychain -p "$keychain_password" "$signing_keychain"
    security unlock-keychain -p "$keychain_password" "$signing_keychain"
    security set-keychain-settings -lut 7200 "$signing_keychain"
    security import "$cert" -k "$signing_keychain" -P "$DISTRIBUTION_CERT_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$signing_keychain" >/dev/null
    security list-keychains -d user -s "$signing_keychain" "${former_keychains[@]}"

    profiles_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
    mkdir -p "$profiles_dir"
    installed_profile="$profiles_dir/$(cat "$scratch/profile-id").mobileprovision"
    if [[ -e "$installed_profile" ]]; then
        cmp -s "$profile" "$installed_profile"
    else
        cp "$profile" "$installed_profile"
        temporary_profile="$installed_profile"
    fi

    xcodebuild "${build_args[@]}" "DEVELOPMENT_TEAM=$APPLE_TEAM_ID" CODE_SIGN_STYLE=Manual \
        'CODE_SIGN_IDENTITY=Apple Distribution' "PROVISIONING_PROFILE_SPECIFIER=$(cat "$scratch/profile-name")" archive
fi

app_plist="$archive/Products/Applications/$scheme.app/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_plist")" = "$APP_BUNDLE_ID"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_plist")" = "$MARKETING_VERSION"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_plist")" = "$BUILD_NUMBER"
test -z "$(/usr/libexec/PlistBuddy -c 'Print :TabloDVRHost' "$app_plist" 2>/dev/null || true)"

if [[ "$mode" == --verify ]]; then
    echo "Verified unsigned $scheme archive and release metadata."
else
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$scratch/export" \
        -exportOptionsPlist "$scratch/ExportOptions.plist" -allowProvisioningUpdates \
        -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" \
        -authenticationKeyIssuerID "$ASC_ISSUER_ID"
fi
