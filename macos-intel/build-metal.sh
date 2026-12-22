#!/usr/bin/env bash
# Build llama.cpp with the Metal backend on an Intel Mac (AMD dGPU supported).
# See BUILD-macos-intel.md for the full guide.
#
# Note: on Intel Macs the Metal build only behaves correctly when launched
# through ./llama.sh (or ./llamactl.py), which applies two required runtime
# settings. Running the raw binary directly gives garbage output.
#
# Overridable environment variables:
#   LLAMA_WORKSPACE  where sources/builds/models live (default: ~/llama-macos-intel)
#   LLAMA_REPO       git repo to build from          (default: upstream ggml-org/llama.cpp)
#   LLAMA_REF        branch, tag or commit to build  (default: the tested release in common.sh)
#   LLAMA_METAL_REF  same, for this build only
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

REPO="${LLAMA_REPO:-https://github.com/ggml-org/llama.cpp}"
REF="${LLAMA_METAL_REF:-${LLAMA_REF:-$DEFAULT_REF}}"
SRC="$ROOT/src-metal"

require_build_tools
if [[ "$(uname -m)" != "x86_64" ]]; then
  say "Note: you are on $(uname -m), not an Intel Mac. The build will still work,"
  say "but this kit is aimed at Intel Macs with AMD GPUs."
fi

mkdir -p "$ROOT" "$ROOT/models" "$ROOT/logs"
fetch_source "$REPO" "$REF" "$SRC"

say "Configuring (Metal backend)"
cmake -S "$SRC" -B "$SRC/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF

say "Building (a few minutes)"
build_tools "$SRC/build"

BIN="$SRC/build/bin/llama-server"
[[ -x "$BIN" ]] || die "Build finished but $BIN is missing. Check the output above."

say "Done. Metal build ($REF) is at: $BIN"
say "Check the GPU is detected:   ./llama.sh metal --list-devices"
say "Check the output is correct: ./selftest.sh metal      (needs a .gguf in $ROOT/models)"
say "Then start chatting:         ./llama.sh metal -m <model.gguf>   (WebUI on http://127.0.0.1:8080)"
