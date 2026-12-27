#!/bin/sh
# Builds libBaekARNative.so (include/baekar.h and the JNI entry points) as
# Embedded Swift: one small library that needs only libc and libm, no Swift
# runtime. Swift 6.4 or later.
#
#   scripts/build_native.sh linux OUT_DIR
#   scripts/build_native.sh android-arm64 OUT_DIR      needs ANDROID_NDK_HOME
#   scripts/build_native.sh android-x86_64 OUT_DIR     (emulator)
#
# CC overrides the C compiler that links.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
platform=$1
out=$2
mkdir -p "$out"

ndk_clang() { echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/"$1"-linux-android24-clang; }
# The toolchain has the Embedded standard library for bare aarch64 ELF, which
# has the same calling convention as Linux and Android. Android reserves x18.
arm64="-target aarch64-none-none-elf -Xcc -ffixed-x18"
x86="-target x86_64-unknown-linux-gnu"
case "$platform" in
    linux) case "$(uname -m)" in aarch64|arm64) target=$arm64 ;; *) target=$x86 ;; esac; cc=${CC:-clang} ;;
    linux-arm64) target=$arm64; cc=${CC:-aarch64-linux-gnu-gcc} ;;
    android-arm64) target=$arm64; cc=${CC:-$(ndk_clang aarch64)} ;;
    android-x86_64) target=$x86; cc=${CC:-$(ndk_clang x86_64)} ;;
    *) echo "unknown platform $platform" >&2; exit 2 ;;
esac

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
# Embedded Swift compiles the engine as one module, so the imports of its own
# modules go away.
for f in "$root"/Sources/BaekARCore/*.swift "$root"/Sources/BaekARVision/*.swift "$root"/Sources/BaekARLanguage/*.swift "$root"/Sources/BaekARBindings/*.swift; do
    sed '/^import BaekAR/d' "$f" > "$work/$(basename "$f")"
done
swiftc -enable-experimental-feature Embedded -enable-experimental-feature Extern -swift-version 6 \
    -wmo -O -parse-as-library -Xfrontend -function-sections $target -Xcc -fPIC \
    -module-name BaekARNative -c -o "$work/engine.o" "$work"/*.swift
"$cc" -shared -o "$out/libBaekARNative.so" "$work/engine.o" -Wl,--gc-sections -Wl,-s -Wl,--no-undefined \
    -Wl,-z,max-page-size=16384 -Wl,-soname,libBaekARNative.so \
    -Wl,--version-script="$root/scripts/native_exports.map" -lm
echo "$out/libBaekARNative.so: $(wc -c < "$out/libBaekARNative.so") bytes, $(gzip -9c "$out/libBaekARNative.so" | wc -c) compressed"
