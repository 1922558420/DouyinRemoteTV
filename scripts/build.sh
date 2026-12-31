#!/usr/bin/env bash
# Produce device or simulator builds from a clean checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mkdir -p build
case "${1:-device}" in
  device) sdk=appletvos; destination='generic/platform=tvOS';;
  sim) sdk=appletvsimulator; destination='generic/platform=tvOS Simulator';;
  test) sdk=appletvsimulator; destination="id=${2:?Specify the tvOS simulator UDID}";;
  *) echo 'Usage: scripts/build.sh [device|sim|test UDID]' >&2; exit 2;;
esac

compile() {
  local platform="$1" arch="$2" goarch="$2" suffix="" flags
  if [[ "$platform" == appletvsimulator ]]; then suffix=-simulator; fi
  if [[ "$arch" == x86_64 ]]; then goarch=amd64; fi
  flags="-target $arch-apple-tvos16.0$suffix -isysroot \"$(xcrun --sdk "$platform" --show-sdk-path)\""
  (
    cd native
    export CGO_ENABLED=1 GOOS=ios GOARCH="$goarch" CGO_CFLAGS="$flags" CGO_LDFLAGS="$flags"
    CC="$(xcrun --sdk "$platform" --find clang)" go build -buildmode=c-archive \
       -trimpath -ldflags='-s -w' -o "$root/build/$platform-$arch/libFeedCore.a" ./bridge
  )
}
compile appletvos arm64
libs=(-library build/appletvos-arm64/libFeedCore.a)
if [[ "$sdk" == appletvsimulator ]]; then
  compile appletvsimulator arm64
  compile appletvsimulator x86_64
  xcrun lipo -create build/appletvsimulator-*/libFeedCore.a -output build/libFeedCore.a
  libs+=(-library build/libFeedCore.a)
fi

# Generate in an empty temporary directory before replacing the previous framework.
stage="$(mktemp -d "$root/build/pack.XXXXXXXX")"
trap 'rm -r "$stage"' EXIT
xcodebuild -create-xcframework "${libs[@]}" -output "$stage/FeedCore.xcframework"
if [[ -e build/FeedCore.xcframework ]]; then mv build/FeedCore.xcframework "$stage/previous"; fi
mv "$stage/FeedCore.xcframework" build/
xc=(xcodebuild -project DouyinRemoteTV.xcodeproj -scheme DouyinRemoteTV
    -sdk "$sdk" -destination "$destination" -derivedDataPath "$root/build/Derived")
if [[ "${1:-}" == test ]]; then
  "${xc[@]}" -parallel-testing-enabled NO test
  exit
fi
# The simulator needs its default application identifier to access Keychain.
if [[ "$sdk" == appletvsimulator ]]; then
  "${xc[@]}" -configuration Release build
else
  "${xc[@]}" -configuration Release CODE_SIGNING_ALLOWED=NO build
fi
app="build/Derived/Build/Products/Release-$sdk/DouyinRemoteTV.app"
if [[ "$sdk" == appletvsimulator ]]; then echo "$app"; exit; fi
xcrun lipo "$app/DouyinRemoteTV" -verify_arch arm64
mkdir -p "$stage/Payload" dist
ditto "$app" "$stage/Payload/DouyinRemoteTV.app"
# Remove local paths from the Mach-O debug map without changing the build products.
xcrun strip -S "$stage/Payload/DouyinRemoteTV.app/DouyinRemoteTV"
(cd "$stage" && /usr/bin/zip -q -r -y package.ipa Payload)
python3 scripts/check_ipa.py "$stage/package.ipa"
mv "$stage/package.ipa" dist/DouyinRemoteTV-tvos-unsigned.ipa
