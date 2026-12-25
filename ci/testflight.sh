#!/usr/bin/env bash
set -euo pipefail

upload_allowed=false
if [[ "${GITHUB_REF:-}" == refs/heads/main ]]; then
  upload_allowed=true
elif [[ "${GITHUB_REF:-}" == refs/heads/release/app-store-1.0.1-24 &&
        "${MARKETING_VERSION:-}" == 1.0.1 &&
        "${BUILD_NUMBER:-}" == 24 &&
        "${TESTFLIGHT_INTERNAL_ONLY:-}" == false ]]; then
  upload_allowed=true
elif [[ "${GITHUB_REF:-}" == refs/heads/codex/velora-flagship-three &&
        "${MARKETING_VERSION:-}" == 1.0.2 &&
        "${TESTFLIGHT_INTERNAL_ONLY:-}" == true ]]; then
  # Internal TestFlight only: this build must not be submitted to App Review
  # while 1.0.1 is still in review.
  upload_allowed=true
fi
if [[ "$upload_allowed" != true ]]; then
  echo "::error::Use main, the release branch approved for this App Store build, or codex/velora-flagship-three for an internal-only 1.0.2 TestFlight build."
  exit 1
fi
if [[ ! "${MARKETING_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      ! "${BUILD_NUMBER:-}" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Provide an app version such as 1.0.2 and a positive build number."
  exit 1
fi

internal_testing_only="${TESTFLIGHT_INTERNAL_ONLY:-true}"
if [[ "$internal_testing_only" != true && "$internal_testing_only" != false ]]; then
  echo "::error::TESTFLIGHT_INTERNAL_ONLY must equal true or false."
  exit 1
fi

gateway_url="${GATEWAY_URL:-}"
if [[ -n "$gateway_url" ]]; then
  if [[ "$gateway_url" != "https://www.velora.black/candidate" ]]; then
    echo "::error::A TestFlight gateway override may only point at https://www.velora.black/candidate."
    exit 1
  fi
  if [[ "${GITHUB_REF:-}" != refs/heads/codex/velora-flagship-three || "$internal_testing_only" != true ]]; then
    echo "::error::A candidate gateway URL is allowed only for internal TestFlight on codex/velora-flagship-three."
    exit 1
  fi
fi

for variable in IOS_DISTRIBUTION_P12_BASE64 IOS_DISTRIBUTION_P12_PASSWORD \
    ASC_KEY_P8 ASC_KEY_ID ASC_ISSUER_ID; do
  if [[ -z "${!variable:-}" ]]; then
    echo "::error::Missing GitHub Actions secret: $variable"
    exit 1
  fi
done
if [[ -z "${IOS_PROVISIONING_PROFILE_BASE64:-}" &&
      ! "${IOS_PROVISIONING_PROFILE_ID:-}" =~ ^[A-Za-z0-9-]+$ ]]; then
  echo "::error::Set IOS_PROVISIONING_PROFILE_BASE64 or IOS_PROVISIONING_PROFILE_ID for the Velora App Store profile."
  exit 1
fi

umask 077
signing_dir="$(mktemp -d "$RUNNER_TEMP/velora-signing.XXXXXXXX")"
keychain="$signing_dir/build.keychain-db"
keychain_password="$(openssl rand -hex 32)"
bundle_id=black.velora.app
profile="$signing_dir/profile.mobileprovision"
profile_plist="$signing_dir/profile.plist"
asc_key_file="$signing_dir/app-store-connect.p8"
printf '%s\n' "$ASC_KEY_P8" > "$asc_key_file"

if [[ -n "${IOS_PROVISIONING_PROFILE_BASE64:-}" ]]; then
  printf '%s' "$IOS_PROVISIONING_PROFILE_BASE64" | base64 -D > "$profile"
else
  ruby ci/fetch-profile.rb "$asc_key_file" "$IOS_PROVISIONING_PROFILE_ID" "$profile"
fi
security cms -D -i "$profile" -o "$profile_plist"
uuid="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$profile_plist")"
team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$profile_plist")"
app_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$profile_plist")"
aps_environment="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:aps-environment' "$profile_plist")"
get_task_allow="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:get-task-allow' "$profile_plist")"
if [[ "$app_id" != *".$bundle_id" || "$aps_environment" != production || "$get_task_allow" != false ]] ||
    /usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "$profile_plist" >/dev/null 2>&1 ||
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :ProvisionsAllDevices' "$profile_plist" 2>/dev/null || true)" == true ]]; then
  echo "::error::An App Store distribution profile for $bundle_id with production push is required."
  exit 1
fi

profile_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_dir"
installed_profile="$profile_dir/$uuid.mobileprovision"
cp "$profile" "$installed_profile"
trap 'security delete-keychain "$keychain" >/dev/null 2>&1 || true; rm -f "$installed_profile"' EXIT

printf '%s' "$IOS_DISTRIBUTION_P12_BASE64" | base64 -D > "$signing_dir/distribution.p12"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$signing_dir/distribution.p12" -P "$IOS_DISTRIBUTION_P12_PASSWORD" \
  -A -t cert -f pkcs12 -k "$keychain"
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
unset IOS_DISTRIBUTION_P12_BASE64 IOS_DISTRIBUTION_P12_PASSWORD IOS_PROVISIONING_PROFILE_BASE64 ASC_KEY_P8

distribution_entitlements="$signing_dir/Velora.entitlements"
cp ChatXApp/iOSApp/ChatX.entitlements "$distribution_entitlements"
/usr/libexec/PlistBuddy -c 'Set :aps-environment production' "$distribution_entitlements"

# Apply the profile to the app target only. Swift package resource bundles
# also see build settings passed on the xcodebuild command line.
ruby -rxcodeproj - "$bundle_id" "$team" "$uuid" "$distribution_entitlements" <<'RUBY'
bundle_id, team, uuid, entitlements = ARGV
project = Xcodeproj::Project.open('Velora.xcodeproj')
target = project.targets.find { |entry| entry.name == 'Velora' }
release = target&.build_configurations&.find { |entry| entry.name == 'Release' }
abort 'Velora Release target does not match the provisioning profile' unless
  release && release.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] == bundle_id
release.build_settings.merge!(
  'CODE_SIGN_STYLE' => 'Manual',
  'CODE_SIGN_IDENTITY' => 'Apple Distribution',
  'CODE_SIGN_ENTITLEMENTS' => entitlements,
  'DEVELOPMENT_TEAM' => team,
  'PROVISIONING_PROFILE_SPECIFIER' => uuid,
  'MARKETING_VERSION' => ENV.fetch('MARKETING_VERSION'),
  'CURRENT_PROJECT_VERSION' => ENV.fetch('BUILD_NUMBER')
)
project.save
RUBY

if [[ -n "$gateway_url" ]]; then
  /usr/libexec/PlistBuddy -c "Set :VELORA_GATEWAY_URL $gateway_url" ChatXApp/iOSApp/Info.plist
fi

archive="$RUNNER_TEMP/Velora.xcarchive"
xcodebuild archive \
  -project Velora.xcodeproj \
  -scheme Velora \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive"

baked_gateway="$(/usr/libexec/PlistBuddy -c 'Print :VELORA_GATEWAY_URL' "$archive/Products/Applications/Velora.app/Info.plist")"
expected_gateway="${gateway_url:-https://www.velora.black}"
if [[ "$baked_gateway" != "$expected_gateway" ]]; then
  echo "::error::Archived gateway URL is $baked_gateway, expected $expected_gateway."
  exit 1
fi
echo "Archived gateway URL: $baked_gateway"

export_options="$signing_dir/ExportOptions.plist"
cat > "$export_options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>testFlightInternalTestingOnly</key><$internal_testing_only/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>teamID</key><string>$team</string>
  <key>provisioningProfiles</key>
  <dict><key>$bundle_id</key><string>$uuid</string></dict>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportPath "$RUNNER_TEMP/VeloraExport" \
  -exportOptionsPlist "$export_options" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$asc_key_file" \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
