#!/bin/bash
# Builds the iPhone and iPad app with Xcode: ./build-xcode.sh [simulator|device] [xcodebuild arguments...]
# Requires XcodeGen. Device builds need a signing team: ./build-xcode.sh device DEVELOPMENT_TEAM=ABCDE12345
set -euo pipefail
cd "$(dirname "$0")"
python3 tools/sync_sources.py
xcodegen generate --quiet
# The project is generated, so its dependency versions are kept beside it.
resolved=SakuraCordPad.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$resolved" && cp Package.resolved "$resolved/"
case "${1:-simulator}" in
  simulator) destination="generic/platform=iOS Simulator" settings=(ARCHS=arm64) ;;
  device) destination="generic/platform=iOS" settings=(-allowProvisioningUpdates) ;;
  *) echo "usage: $0 [simulator|device] [xcodebuild arguments...]" >&2; exit 2 ;;
esac
shift || true
# Resolving again costs minutes; Xcode still resolves when nothing is cached.
if [ -d .build/xcode/SourcePackages/checkouts ]; then settings+=(-disableAutomaticPackageResolution -skipPackageUpdates); fi
exec xcodebuild -project SakuraCordPad.xcodeproj -scheme SakuraCord -destination "$destination" \
  -derivedDataPath .build/xcode "${settings[@]}" "$@" build
