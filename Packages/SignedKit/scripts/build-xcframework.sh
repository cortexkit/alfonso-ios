#!/usr/bin/env bash
# Makes SignedCore.xcframework: both archives from one lockfile on Linux, packed with Xcode's tools on macOS.
#
#   build-xcframework.sh build   on Linux, with Rust's targets aarch64-apple-ios and aarch64-apple-ios-sim and clang
#   build-xcframework.sh pack    on macOS, with what the build left in .build/archives
#   build-xcframework.sh check   on macOS: whether the committed archives are exactly that build
set -euo pipefail
cd "$(dirname "$0")/.."
targets=(aarch64-apple-ios aarch64-apple-ios-sim)
headers=(SignedCore.h module.modulemap)

build() {
    export IPHONEOS_DEPLOYMENT_TARGET=26.0
    # Another compiler would make other archives. This is also the version whose licenses licenses/README.md is about.
    export RUSTUP_TOOLCHAIN=1.100.0
    export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/../../target/signed-kit}"
    # ring has some C and assembly. It needs no library of Apple's, only the compiler's own headers and one fact from
    # Apple's, so an empty SDK does. The define is the one that ring sets itself for systems without a C library.
    export SDKROOT="$PWD/.build/no-sdk"
    mkdir -p "$SDKROOT" .build/archives
    # Any "ar" will do: rustc takes the objects out of ring's archive again and writes its own.
    # No path of the machine that builds stays in the archive.
    local here cargo_home toolchain
    here=$(cd ../.. && pwd)
    cargo_home=${CARGO_HOME:-$HOME/.cargo}
    toolchain=$(rustc --print sysroot)
    export RUSTFLAGS="--remap-path-prefix=$here=/alfonso-ios --remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$toolchain=/rust"
    local target flags
    flags="-ffreestanding -DRING_CORE_NOSTDLIBINC=1 -g0 -I$PWD/scripts/ios-headers"
    for target in "${targets[@]}"; do
        export "CC_${target//-/_}=clang" "AR_${target//-/_}=ar" "CFLAGS_${target//-/_}=$flags"
        # The library is also an "rlib" for tests, and Cargo does no link-time optimisation for one of those.
        cargo rustc --locked --release --target "$target" -p signed-kit --lib --crate-type staticlib
        gzip -n -9 -c "$CARGO_TARGET_DIR/$target/release/libsigned_kit.a" >".build/archives/$target.a.gz"
    done
    (cd .build/archives && sha256sum "${targets[@]/%/.a.gz}" >SHA256SUMS)
}

# Takes debug information out, and leaves no date and no user of this machine in the index.
strip_archive() {
    gzip -dc ".build/archives/$1.a.gz" >"$2.original"
    ZERO_AR_DATE=1 xcrun strip -S -o "$2" "$2.original"
}

platform() {
    case "$1" in
        *-sim) echo ios-arm64-simulator ;;
        *) echo ios-arm64 ;;
    esac
}

prepare() {
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    (cd .build/archives && shasum -c SHA256SUMS)
    tmp=$(mktemp -d "$PWD/.build/pack.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
}

pack() {
    prepare
    local args=() target lib exports wanted
    # Exactly the calls that the header declares.
    wanted=$(grep -oE '(signed_kit|rules)_[a-z_]+\(' bridge/include/SignedCore/SignedCore.h | tr -d '(' | sort -u | sed 's/^/_/')
    for target in "${targets[@]}"; do
        mkdir "$tmp/$target"
        lib="$tmp/$target/libSignedCore.a"
        strip_archive "$target" "$lib"
        test "$(xcrun lipo -archs "$lib")" = arm64
        exports=$(xcrun nm -gjU "$lib" 2>/dev/null | grep -E '^_(signed_kit|rules)_' | sort -u)
        if [[ "$exports" != "$wanted" ]]; then
            echo "error: the archive for $target doesn't have exactly the calls of the header" >&2
            exit 1
        fi
        args+=(-library "$lib" -headers "$PWD/bridge/include")
    done
    xcrun xcodebuild -create-xcframework "${args[@]}" -output "$tmp/SignedCore.xcframework"
    rm -rf SignedCore.xcframework
    mv "$tmp/SignedCore.xcframework" .
    check_files
}

check_files() {
    local target file folder
    for target in "${targets[@]}"; do
        folder="SignedCore.xcframework/$(platform "$target")"
        # Xcode puts the headers of all binary packages into one folder. A module map at its top would replace another
        # package's.
        if [[ -e "$folder/Headers/module.modulemap" ]]; then
            echo "error: $folder has a module map at the top" >&2
            exit 1
        fi
        for file in "${headers[@]}"; do cmp "bridge/include/SignedCore/$file" "$folder/Headers/SignedCore/$file"; done
        strip_archive "$target" "$tmp/$target.a"
        cmp "$tmp/$target.a" "$folder/libSignedCore.a"
        shasum -a 256 "$folder/libSignedCore.a"
    done
}

case "${1:-}" in
    build) build ;;
    pack) pack ;;
    check) prepare && check_files ;;
    *) echo "usage: $0 build | pack | check" >&2; exit 2 ;;
esac
