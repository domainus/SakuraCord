#!/bin/bash
# Builds an unsigned IPA and publishes it as a release: ./release.sh 0.2.0 ["What changed"]
# Publishing redeploys the AltStore source (.github/workflows/ios-release.yml).
# Repeat releases from the same Mac are quick because only changed files compile again.
set -euo pipefail
cd "$(dirname "$0")"
version="${1:-}" notes="${2:-}" tag="ios-v${1:-}"
# Named outright: in a fork, gh can default to the upstream repository.
repo="${GITHUB_REPOSITORY:-domainus/SakuraCord}"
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
ipa="$work/SakuraCord-$version.ipa"
(cd "$work" && zip -qry "$ipa" Payload)
gh release create "$tag" "$ipa" --repo "$repo" --target "$commit" \
  --title "SakuraCord $version for iPhone and iPad" --notes "${notes:-SakuraCord $version}"
