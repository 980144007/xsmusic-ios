#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
umask 077
: "${IOS_CERT_P12_BASE64:?Set the IOS_CERT_P12_BASE64 secret}"
: "${IOS_CERT_PASSWORD:?Set the IOS_CERT_PASSWORD secret}"
: "${IOS_PROFILE_BASE64:?Set the IOS_PROFILE_BASE64 secret}"
bundle_id="${IOS_BUNDLE_ID:-com.roadtune.xsmusic}"
scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/xsmusic-sign.XXXXXX")"
keychain="$scratch/signing.keychain-db"
keychain_password="$(uuidgen)"
installed_profile=''
previous_keychains=()
while IFS= read -r keychain_path; do
    keychain_path="${keychain_path#*\"}"
    keychain_path="${keychain_path%\"}"
    if [[ -n "$keychain_path" ]]; then previous_keychains+=("$keychain_path"); fi
done < <(security list-keychains -d user)

cleanup() {
    if [[ -n "$installed_profile" ]]; then rm -f -- "$installed_profile"; fi
    if (( ${#previous_keychains[@]} )); then security list-keychains -d user -s "${previous_keychains[@]}" || true; fi
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -f -- "$scratch/cert.p12" "$scratch/profile.mobileprovision" "$scratch/profile.plist" "$scratch/export.plist" "$scratch/signing.txt"
    rmdir "$scratch" || true
}
trap cleanup EXIT

printf '%s' "$IOS_CERT_P12_BASE64" | /usr/bin/base64 -D > "$scratch/cert.p12"
printf '%s' "$IOS_PROFILE_BASE64" | /usr/bin/base64 -D > "$scratch/profile.mobileprovision"
security cms -D -i "$scratch/profile.mobileprovision" -o "$scratch/profile.plist"
python3 - "$scratch/profile.plist" "$scratch/export.plist" "$bundle_id" > "$scratch/signing.txt" <<'PY'
from datetime import datetime, timezone
import plistlib
import re
import sys

with open(sys.argv[1], 'rb') as file:
    profile = plistlib.load(file)
bundle = sys.argv[3]
team = profile['TeamIdentifier'][0]
profile_id = profile['UUID']
entitlements = profile['Entitlements']
if not re.fullmatch(r'[A-Z0-9]{10}', team) or not re.fullmatch(r'[0-9A-Fa-f-]{36}', profile_id):
    sys.exit('Invalid team or profile identifier.')
prefixes = profile.get('ApplicationIdentifierPrefix', [team])
if entitlements['application-identifier'] not in {f'{prefix}.{bundle}' for prefix in prefixes}:
    sys.exit('The provisioning profile does not match IOS_BUNDLE_ID.')
if entitlements.get('get-task-allow') or not profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices'):
    sys.exit('Use an Ad Hoc distribution profile that includes the target devices.')
if profile['ExpirationDate'].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
    sys.exit('The Ad Hoc provisioning profile has expired.')
with open(sys.argv[2], 'wb') as file:
    plistlib.dump(dict(method='release-testing', signingStyle='manual', teamID=team,
                        signingCertificate='Apple Distribution', provisioningProfiles={bundle: profile_id}), file)
print(team)
print(profile_id)
PY
team_id="$(sed -n '1p' "$scratch/signing.txt")"
profile_id="$(sed -n '2p' "$scratch/signing.txt")"

security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 1800 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$scratch/cert.p12" -P "$IOS_CERT_PASSWORD" -t cert -f pkcs12 -k "$keychain" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" "${previous_keychains[@]}"
unset IOS_CERT_P12_BASE64 IOS_CERT_PASSWORD IOS_PROFILE_BASE64

profile_directory="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_directory"
profile_destination="$profile_directory/$profile_id.mobileprovision"
if [[ ! -e "$profile_destination" ]]; then
    cp "$scratch/profile.mobileprovision" "$profile_destination"
    installed_profile="$profile_destination"
fi

mkdir -p build/export
xcodebuild -project XSMusic.xcodeproj -scheme XSMusic -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$PWD/build/XSMusic.xcarchive" archive \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' "DEVELOPMENT_TEAM=$team_id" \
    "PROVISIONING_PROFILE_SPECIFIER=$profile_id" "PRODUCT_BUNDLE_IDENTIFIER=$bundle_id"
xcodebuild -exportArchive -archivePath "$PWD/build/XSMusic.xcarchive" \
    -exportPath "$PWD/build/export" -exportOptionsPlist "$scratch/export.plist"
codesign --verify --strict "$PWD/build/XSMusic.xcarchive/Products/Applications/XSMusic.app"
packages=(build/export/*.ipa)
if [[ ${#packages[@]} -ne 1 || ! -f "${packages[0]}" ]]; then
    echo 'Xcode did not produce exactly one IPA.' >&2
    exit 1
fi
python3 - "${packages[0]}" "$bundle_id" <<'PY'
import plistlib
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as package:
    root = 'Payload/XSMusic.app/'
    info = plistlib.loads(package.read(root + 'Info.plist'))
    if info['CFBundleIdentifier'] != sys.argv[2] or info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
        sys.exit('Unexpected bundle identifier or platform in the exported IPA.')
    for required in (info['CFBundleExecutable'], 'embedded.mobileprovision', '_CodeSignature/CodeResources'):
        if root + required not in package.namelist():
            sys.exit(f'Missing {required} in the exported IPA.')
    if package.testzip() is not None:
        sys.exit('The exported IPA failed its integrity check.')
    print(f"IPA: {info['CFBundleIdentifier']} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")
PY
shasum -a 256 "${packages[0]}"
