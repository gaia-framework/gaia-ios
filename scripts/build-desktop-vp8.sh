#!/bin/bash
# Reproduce the decoder-only static library with Xcode's Apple SDKs.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
build="$(mktemp -d)"
src="${VPX_SOURCE:-$build/libvpx}"
revision=6df3ec34557879fff673706f4a1d9fbd0f3a6f0e
if [[ ! -d "$src" ]]; then
  git clone --depth 1 --branch v1.17.0 https://github.com/webmproject/libvpx.git "$src"
fi
[[ "$(git -C "$src" rev-parse HEAD)" == "$revision" ]]
export LC_ALL=C
for target in arm64-apple-ios18.6 arm64-apple-ios18.6-simulator x86_64-apple-ios18.6-simulator; do
  sdk=iphoneos
  [[ "$target" != *simulator ]] || sdk=iphonesimulator
  mkdir -p "$build/$target"
  cd "$build/$target"
  flags="-target $target -isysroot $(xcrun --sdk "$sdk" --show-sdk-path)"
  LD="$(xcrun -f clang) $flags" CC="$(xcrun -f clang) $flags" CXX="$(xcrun -f clang++) $flags" AR="$(xcrun -f ar)" \
    "$src/configure" --target=generic-gnu --extra-cflags=-fvisibility=hidden \
    --disable-vp9 --disable-vp8-encoder --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    --disable-webm-io --disable-libyuv --disable-runtime-cpu-detect --disable-multithread
  make -j4 libvpx.a
done
headers="$build/include"
mkdir -p "$headers/vpx"
cp "$src"/vpx/{vpx_frame_buffer.h,vp8.h,vp8dx.h,vpx_codec.h,vpx_decoder.h,vpx_image.h,vpx_integer.h} "$headers/vpx/"
cp "$root/Vendor/DesktopVP8/"{module.modulemap,DesktopDecoder.h} "$headers/"
xcrun lipo -create "$build/arm64-apple-ios18.6-simulator/libvpx.a" "$build/x86_64-apple-ios18.6-simulator/libvpx.a" -output "$build/libvpx.a"
xcodebuild -create-xcframework -library "$build/arm64-apple-ios18.6/libvpx.a" -headers "$headers" \
  -library "$build/libvpx.a" -headers "$headers" -output "$build/DesktopVP8.xcframework"
dest="$root/Vendor/DesktopVP8"
cp "$src/LICENSE" "$src/PATENTS" "$dest/"
{ echo "libvpx v1.17.0 (VP8 decoder)"; echo; cat "$src/LICENSE"; echo; cat "$src/PATENTS"; } > "$dest/DesktopVP8Notices.txt"
ditto "$build/DesktopVP8.xcframework" "$dest/DesktopVP8.xcframework"
