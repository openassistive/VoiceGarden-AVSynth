#!/usr/bin/env bash
# Builds the VoiceGarden native runtime for iOS.
#
# The iOS build keeps the Sherpa-ONNX engine and leaves the desktop engines
# out: Qwen3, OmniVoice, Pocket and Phonon need the C++ and GGML toolchain
# that does not build for iOS. The Sherpa-ONNX and ONNX Runtime libraries come
# from the wrapper's iOS XCFrameworks and are bundled into the runtime archive.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
native="$root/.native"

# Keep these paired with the sherpa-onnx-sys pin in the wrapper.
sherpa_version=2.0.1
onnx_version=1.28.2
sherpa_sha=88aa569f71b7903e0bbdfbe6e2e114b3b95862b1ef0759eea3024f82926d7374
onnx_sha=2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599

mode=${1:-device}
profile=${2:-release}
case "$mode" in
  device) slices=(aarch64-apple-ios) ;;
  simulator) slices=(aarch64-apple-ios-sim x86_64-apple-ios) ;;
  *) echo "Usage: $0 <device|simulator> [release|debug]" >&2; exit 2 ;;
esac
case "$profile" in
  release) cargo_profile=--release ;;
  debug) cargo_profile= ;;
  *) echo "Expected release or debug, got: $profile" >&2; exit 2 ;;
esac

cache="$native/ios/cache"
mkdir -p "$cache"
cache=$(cd "$cache" && pwd)

download() {
  local url=$1 filename=$2 checksum=$3
  if [[ -f "$cache/$filename" ]] &&
    (cd "$cache" && printf '%s  %s\n' "$checksum" "$filename" | shasum -a 256 -c --status); then
    return
  fi
  curl --fail --silent --show-error --location --retry 3 "$url" -o "$cache/$filename"
  (cd "$cache" && printf '%s  %s\n' "$checksum" "$filename" | shasum -a 256 -c)
}

# The XCFramework slice and the architecture each build target needs.
slice_for() {
  case "$1" in
    aarch64-apple-ios) echo "ios-arm64 arm64" ;;
    aarch64-apple-ios-sim) echo "ios-arm64_x86_64-simulator arm64" ;;
    x86_64-apple-ios) echo "ios-arm64_x86_64-simulator x86_64" ;;
  esac
}

thin_archive() {
  local source=$1 output=$2 arch=$3
  case "$(LC_ALL=C xcrun lipo -info "$source")" in
    "Non-fat file:"*) cp "$source" "$output" ;;
    *) xcrun lipo "$source" -thin "$arch" -output "$output" ;;
  esac
}

if [[ ! -f "$cache/sherpa.zip" || ! -f "$cache/onnx.zip" ]]; then
  download "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v$sherpa_version-ios-static.xcframework.zip" sherpa.zip "$sherpa_sha"
  download "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v$onnx_version/onnxruntime-ios-static-xcframework-$onnx_version.xcframework.zip" onnx.zip "$onnx_sha"
fi

scratch=$(mktemp -d "$cache/.prepare.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
if [[ ! -d "$scratch/sherpa" ]]; then
  ditto -x -k "$cache/sherpa.zip" "$scratch/sherpa"
  ditto -x -k "$cache/onnx.zip" "$scratch/onnx"
fi

export IPHONEOS_DEPLOYMENT_TARGET=${IPHONEOS_DEPLOYMENT_TARGET:-16.0}
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$native/target-ios}"

outputs=()
for target in "${slices[@]}"; do
  read -r slice arch <<<"$(slice_for "$target")"
  lib_dir="$cache/$target-thin"
  if [[ ! -f "$lib_dir/libsherpa-onnx-c-api.a" || ! -f "$lib_dir/libonnxruntime.a" ]]; then
    mkdir -p "$lib_dir"
    thin_archive "$scratch/sherpa/sherpa-onnx.xcframework/$slice/SherpaOnnxC.framework/SherpaOnnxC" \
      "$lib_dir/libsherpa-onnx-c-api.a" "$arch"
    thin_archive "$scratch/onnx/onnxruntime.xcframework/$slice/onnxruntime.framework/onnxruntime" \
      "$lib_dir/libonnxruntime.a" "$arch"
  fi

  # sherpa-onnx-sys 2.0.1 chooses shared linkage on iOS. Cargo's links
  # override skips that build script for this target and bundles the two
  # static archives.
  link_path=${lib_dir//\\/\\\\}
  link_path=${link_path//\"/\\\"}
  cat > "$scratch/sherpa-$target.toml" <<TOML
[target.$target.sherpa-onnx]
rustc-link-search = ["native=$link_path"]
rustc-link-lib = [
  "static=sherpa-onnx-c-api", "static=onnxruntime", "dylib=c++",
  "framework=Accelerate", "framework=CoreFoundation", "framework=CoreML", "framework=Foundation",
]
TOML

  cargo build --locked $cargo_profile \
    --config "$scratch/sherpa-$target.toml" \
    --target "$target" \
    --manifest-path "$root/Native/Cargo.toml" \
    --no-default-features

  outputs+=("$CARGO_TARGET_DIR/$target/${profile}/libvoicegarden_native.a")
done

case "$mode" in
  device) out="$native/ios/device/lib" ;;
  simulator) out="$native/ios/simulator/lib" ;;
esac
mkdir -p "$out"

if [[ ${#outputs[@]} -eq 1 ]]; then
  cp "${outputs[0]}" "$out/libvoicegarden_native.a"
else
  xcrun lipo -create "${outputs[@]}" -output "$out/libvoicegarden_native.a"
fi

# The static libraries are bundled into the runtime archive, but they are kept
# here as well so a link can name them directly.
for target in "${slices[@]}"; do
  for library in libsherpa-onnx-c-api libonnxruntime; do
    file="$cache/$target-thin/$library.a"
    [[ -f "$file" ]] && cp "$file" "$out/$library.a"
  done
done

echo "Built the iOS runtime in $out"
