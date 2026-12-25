#!/bin/bash
# Builds an IPA for sideloading and publishes it as a release: ./release.sh 0.2.0 ["What changed"]
# Publishing redeploys the AltStore source (.github/workflows/ios-release.yml).
# Repeat releases from the same Mac are quick because only changed files compile again.
set -euo pipefail
cd "$(dirname "$0")"
version="${1:-}" notes="${2:-}" tag="ios-v${1:-}"
# Named outright: in a fork, gh can default to the upstream repository.
repo="${GITHUB_REPOSITORY:-domainus/sakuracord-ios}"
fail() { echo "$1" >&2; exit 1; }

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: $0 VERSION [NOTES], with a version such as 0.2.0"
[ -z "$(git status --porcelain)" ] || fail "Commit your changes first; the release must match its commit."
commit="$(git rev-parse HEAD)"
gh api "repos/$repo/commits/$commit" --silent || fail "Push $commit to $repo first."
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then fail "$tag is already published."; fi

./build-xcode.sh device -quiet -configuration Release CODE_SIGNING_ALLOWED=NO \
  DEBUG_INFORMATION_FORMAT=dwarf COMPILER_INDEX_STORE_ENABLE=NO MARKETING_VERSION="$version"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/Payload"
ditto .build/xcode/Build/Products/Release-iphoneos/SakuraCord.app "$work/Payload/SakuraCord.app"
built="$(plutil -extract CFBundleVersion raw "$work/Payload/SakuraCord.app/Info.plist")"
[ "$built" = "$version" ] || fail "The app was built as $built, not $version."

# Stores learn from the signature which entitlements to ask Apple for, so the app carries a
# placeholder one. It is replaced when the app is installed.
app="$work/Payload/SakuraCord.app"
bundle="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
sed "s/\$(SAKURACORD_BUNDLE_ID)/$bundle/" SakuraCord.entitlements > "$work/app.entitlements"
codesign --force --sign - "$app"/Frameworks/* "$app/PlugIns/SakuraCordBroadcastExtension.appex"
for signed in "$app/PlugIns/SakuraCordShareExtension.appex" "$app/PlugIns/SakuraCordWidgetExtension.appex" "$app"; do
  codesign --force --sign - --entitlements "$work/app.entitlements" "$signed"
done
codesign --verify --deep --strict "$app"

ipa="$work/SakuraCord-$version.ipa"
(cd "$work" && zip -qry "$ipa" Payload)
gh release create "$tag" "$ipa" --repo "$repo" --target "$commit" \
  --title "SakuraCord $version for iPhone and iPad" --notes "${notes:-SakuraCord $version}"
