#!/bin/sh
set -eu
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
cd "$SRCROOT/../../backend/connect"
case "$CONFIGURATION" in
  Debug*) profile=debug; flag="" ;;
  *) profile=release; flag="--release" ;;
esac
set --
for arch in $ARCHS; do
  case "$PLATFORM_NAME-$arch" in
    iphoneos-arm64) target=aarch64-apple-ios ;;
    iphonesimulator-arm64) target=aarch64-apple-ios-sim ;;
    iphonesimulator-x86_64) target=x86_64-apple-ios ;;
    *) echo "Unsupported Dwo Connect platform $PLATFORM_NAME-$arch" >&2; exit 1 ;;
  esac
  cargo rustc --locked --target-dir target --lib --no-default-features \
    --crate-type staticlib --target "$target" $flag
  set -- "$@" "target/$target/$profile/libdwo_connect.a"
done
xcrun lipo -create "$@" -output "$BUILT_PRODUCTS_DIR/libdwo_connect.a"
