#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
native="$root/.native"
mkdir -p "$native/deps" "$native/lib"

if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    echo "Build the VoiceGarden native runtime on an Apple Silicon Mac." >&2
    exit 1
fi

checkout() {
    local url=$1 revision=$2 folder=$3
    if [[ ! -d "$folder/.git" ]]; then
        git init -q "$folder"
    fi
    if [[ $(git -C "$folder" rev-parse HEAD 2>/dev/null || true) != "$revision" ]]; then
        git -C "$folder" fetch --depth 1 "$url" "$revision"
        git -C "$folder" checkout --detach FETCH_HEAD
    fi
    git -C "$folder" submodule update --init --recursive --depth 1
}

export MACOSX_DEPLOYMENT_TARGET=14.0
export OMNIVOICE_LIB="$native/deps/omnivoice"
export QWEN3_TTS_LIB="$native/deps/qwen3-tts"
jobs=$(sysctl -n hw.ncpu)
checkout https://github.com/ServeurpersoCom/omnivoice.cpp.git a650381a67905fd6ad08b323ed026b042a07b623 "$OMNIVOICE_LIB"
checkout https://github.com/predict-woo/qwen3-tts.cpp.git 134251fbf573036f4aebb0a2283a4fbfe7c31633 "$QWEN3_TTS_LIB"

cmake_options=(-DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET")
# Each project uses a different GGML version. Keep OmniVoice's copy private.
cmake -S "$OMNIVOICE_LIB" -B "$OMNIVOICE_LIB/build" "${cmake_options[@]}" \
    -DOMNIVOICE_SHARED=ON -DGGML_SHARED=OFF -DBUILD_SHARED_LIBS=OFF
cmake --build "$OMNIVOICE_LIB/build" --parallel "$jobs" --target omnivoice
cmake -S "$QWEN3_TTS_LIB/ggml" -B "$QWEN3_TTS_LIB/ggml/build" "${cmake_options[@]}"
cmake --build "$QWEN3_TTS_LIB/ggml/build" --parallel "$jobs"
cmake -S "$QWEN3_TTS_LIB" -B "$QWEN3_TTS_LIB/build" "${cmake_options[@]}"
cmake --build "$QWEN3_TTS_LIB/build" --parallel "$jobs" --target qwen3tts_shared

# Copy the names recorded in LC_ID_DYLIB plus the names used by the linker.
cp -L "$OMNIVOICE_LIB/build/libomnivoice.dylib" "$native/lib/"
cp -L "$QWEN3_TTS_LIB/build/libqwen3tts.dylib" "$QWEN3_TTS_LIB"/build/libqwen3tts.0.dylib "$native/lib/"
for lib in "$QWEN3_TTS_LIB"/ggml/build/src/libggml*.0.dylib \
    "$QWEN3_TTS_LIB"/ggml/build/src/ggml-{blas,metal}/libggml*.0.dylib; do
    cp -L "$lib" "$native/lib/"
done

CARGO_TARGET_DIR="$native/target" cargo +stable build --locked --release --manifest-path "$root/Native/Cargo.toml"
cp "$native/target/release/libvoicegarden_native.a" "$native/lib/"
