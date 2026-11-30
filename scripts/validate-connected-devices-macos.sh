#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  printf 'This script requires macOS and Xcode. Use the portable Node script on Windows.\n' >&2
  exit 1
fi
command -v xcodebuild >/dev/null
command -v xcrun >/dev/null
command -v ruby >/dev/null
xcodebuild -version
xcrun swift --version
git status --short --branch

results="${GAIA_IOS_VALIDATION_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/gaia-ios-acceptance.XXXXXX")}"
mkdir -p "$results"
results="$(cd "$results" && pwd)"
printf 'Validation output: %s\n' "$results"
xcodebuild -resolvePackageDependencies -project gaia-ios.xcodeproj -scheme gaia-ios \
  | tee "$results/package-resolution.log"

settings="$results/build-settings.json"
xcodebuild -project gaia-ios.xcodeproj -scheme gaia-ios -configuration Debug \
  -sdk iphonesimulator -showBuildSettings -json > "$settings"
MINIMUM_IOS=$(ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0])).find { |t| t["target"] == "Gaia" }.fetch("buildSettings").fetch("IPHONEOS_DEPLOYMENT_TARGET")' "$settings")
SDK_IOS=$(xcrun --sdk iphonesimulator --show-sdk-version)
export MINIMUM_IOS SDK_IOS
simulator_id=$(xcrun simctl list devices available -j | ruby -rjson -rrubygems -e '
  minimum = Gem::Version.new(ENV.fetch("MINIMUM_IOS"))
  sdk = Gem::Version.new(ENV.fetch("SDK_IOS"))
  eligible = JSON.parse(STDIN.read).fetch("devices").each_with_object([]) do |(runtime, devices), matches|
    version = runtime[/iOS-([0-9-]+)$/, 1]
    next unless version
    version = Gem::Version.new(version.tr("-", "."))
    next unless version >= minimum && version <= sdk
    matches << [version, devices]
  end
  phone = eligible.sort_by(&:first).reverse.flat_map(&:last).find { |d| d["name"].include?("iPhone") }
  abort "No compatible iPhone simulator is installed. Install one in Xcode Settings > Components." unless phone
  puts phone.fetch("udid")')
printf 'Selected simulator: %s (minimum iOS %s, SDK %s)\n' "$simulator_id" "$MINIMUM_IOS" "$SDK_IOS"

xcodebuild -project gaia-ios.xcodeproj -scheme gaia-ios -configuration Debug \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -derivedDataPath "$results/DerivedData" -resultBundlePath "$results/Debug.xcresult" \
  -parallel-testing-enabled NO CODE_SIGN_IDENTITY=- clean build test analyze \
  | tee "$results/debug.log"
xcodebuild -project gaia-ios.xcodeproj -scheme gaia-ios -configuration Release \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -derivedDataPath "$results/DerivedData" -resultBundlePath "$results/Release.xcresult" \
  CODE_SIGN_IDENTITY=- build \
  | tee "$results/release.log"
git diff --check
printf '\nBuild/tests finished. Review Package.resolved and the Xcode results below.\n'
printf 'Results: %s\n' "$results"
