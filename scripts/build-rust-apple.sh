#!/bin/sh
# Xcode build phase. Produce the slice(s) for this SDK and configuration.
set -eu
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
export CARGO_TARGET_DIR="$TARGET_TEMP_DIR/afar-cargo"
manifest="$SRCROOT/rust/afar/Cargo.toml"
set --
for arch in $ARCHS; do
    case "$PLATFORM_NAME/$arch" in
        macosx/arm64) target=aarch64-apple-darwin ;;
        macosx/x86_64) target=x86_64-apple-darwin ;;
        iphoneos/arm64) target=aarch64-apple-ios ;;
        iphonesimulator/arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator/x86_64) target=x86_64-apple-ios ;;
        *) echo "Unsupported Apple target: $PLATFORM_NAME/$arch" >&2; exit 1 ;;
    esac
    if [ "$CONFIGURATION" = Debug ]; then
        profile=debug
        cargo build --locked --manifest-path "$manifest" --target "$target"
    else
        profile=release
        cargo build --release --locked --manifest-path "$manifest" --target "$target"
    fi
    set -- "$@" "$CARGO_TARGET_DIR/$target/$profile/libafar.a"
done
xcrun lipo -create "$@" -output "$BUILT_PRODUCTS_DIR/libafar.a"
