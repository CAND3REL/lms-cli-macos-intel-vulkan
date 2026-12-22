#!/usr/bin/env bash
# Build llama.cpp with the Vulkan backend (via MoltenVK) on an Intel Mac.
#
# Needs a Vulkan toolchain: run ./get-vulkan-sdk.sh first.
#
# History, in case you meet old advice: during 2026, llama.cpp builds after
# b8142 produced gibberish through MoltenVK on Intel Macs with AMD GPUs
# (ggml-org/llama.cpp issues 20029 and 20104, both closed without a code fix),
# and earlier versions of this kit pinned b8142. With the MoltenVK shipped in
# Vulkan SDK 1.4.370.0 the problem no longer reproduces on a Radeon Pro 5600M,
# and b8142 no longer compiles with that SDK's shader compiler, so the pin is
# gone. Always run ./selftest.sh vulkan after building a new version.
#
# Overridable environment variables:
#   LLAMA_WORKSPACE   where sources/builds/models live (default: ~/llama-macos-intel)
#   LLAMA_REPO        git repo to build from           (default: upstream ggml-org/llama.cpp)
#   LLAMA_REF         branch, tag or commit to build   (default: the tested release in common.sh)
#   LLAMA_VULKAN_REF  same, for this build only
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

REPO="${LLAMA_REPO:-https://github.com/ggml-org/llama.cpp}"
REF="${LLAMA_VULKAN_REF:-${LLAMA_REF:-$DEFAULT_REF}}"
SRC="$ROOT/src-vulkan"
ENV_FILE="$ROOT/env-vulkan.sh"

require_build_tools
mkdir -p "$ROOT" "$ROOT/models" "$ROOT/logs"

# ---------------------------------------------------------------------------
# Locate a Vulkan toolchain. Preferred: the LunarG Vulkan SDK (install it with
# ./get-vulkan-sdk.sh). Fallback: Homebrew packages.
# ---------------------------------------------------------------------------
EXTRA_CMAKE_ARGS=()
SDK=""   # the SDK's macOS/ directory, when using the LunarG SDK

if [[ -n "${VULKAN_SDK:-}" && -d "${VULKAN_SDK:-}" ]]; then
  SDK="$VULKAN_SDK"
else
  # Newest installed LunarG SDK, by modification time.
  NEWEST="$(ls -dt "$HOME"/VulkanSDK/*/macOS 2>/dev/null | head -1 || true)"
  if [[ -n "$NEWEST" ]]; then SDK="$NEWEST"; fi
fi

if [[ -n "$SDK" ]]; then
  say "Using LunarG Vulkan SDK at: $SDK"
  ICD="$SDK/share/vulkan/icd.d/MoltenVK_icd.json"
  [[ -f "$ICD" ]] || die "This Vulkan SDK has no MoltenVK driver ($ICD).
  MoltenVK is an optional component in recent SDKs. Install it with ./get-vulkan-sdk.sh,
  or re-run the LunarG installer and tick 'MoltenVK'."
  [[ -x "$SDK/bin/glslc" ]] || die "glslc (shader compiler) not found in $SDK/bin"
  # Set what the build needs ourselves rather than sourcing the SDK's
  # setup-env.sh, which is not safe to source under 'set -u'.
  export VULKAN_SDK="$SDK"
  export PATH="$SDK/bin:$PATH"
  # Link the plain loader library, not the SDK's vulkan.framework (which CMake
  # prefers but which the built programs then cannot locate at run time), and
  # record the SDK's lib folder in the binaries so they start without help.
  [[ -f "$SDK/lib/libvulkan.dylib" ]] || die "libvulkan.dylib not found in $SDK/lib"
  EXTRA_CMAKE_ARGS+=(
    "-DVulkan_INCLUDE_DIR=$SDK/include"
    "-DVulkan_LIBRARY=$SDK/lib/libvulkan.dylib"
    "-DCMAKE_BUILD_RPATH=$SDK/lib"
  )
  LIBDIR="$SDK/lib"
  LIBVAR="DYLD_LIBRARY_PATH"
elif command -v brew >/dev/null 2>&1 && brew --prefix molten-vk >/dev/null 2>&1; then
  say "No LunarG SDK found. Using Homebrew Vulkan packages"
  for pkg in molten-vk vulkan-headers vulkan-loader shaderc glslang; do
    brew --prefix "$pkg" >/dev/null 2>&1 \
      || die "Homebrew package '$pkg' missing. Install all with:
  brew install molten-vk vulkan-headers vulkan-loader shaderc glslang"
  done
  EXTRA_CMAKE_ARGS+=(
    "-DVulkan_INCLUDE_DIR=$(brew --prefix vulkan-headers)/include"
    "-DVulkan_LIBRARY=$(brew --prefix vulkan-loader)/lib/libvulkan.dylib"
    "-DVulkan_GLSLC_EXECUTABLE=$(brew --prefix shaderc)/bin/glslc"
    "-DVulkan_GLSLANG_VALIDATOR_EXECUTABLE=$(brew --prefix glslang)/bin/glslangValidator"
  )
  ICD="$(brew --prefix molten-vk)/share/vulkan/icd.d/MoltenVK_icd.json"
  [[ -f "$ICD" ]] || ICD="$(brew --prefix molten-vk)/etc/vulkan/icd.d/MoltenVK_icd.json"
  [[ -f "$ICD" ]] || die "MoltenVK_icd.json not found in the Homebrew molten-vk package"
  LIBDIR="$(brew --prefix vulkan-loader)/lib:$(brew --prefix molten-vk)/lib"
  LIBVAR="DYLD_FALLBACK_LIBRARY_PATH"
else
  die "No Vulkan toolchain found. Either:
  1. (Recommended) run ./get-vulkan-sdk.sh  (LunarG SDK, no admin rights needed); or
  2. brew install molten-vk vulkan-headers vulkan-loader shaderc glslang"
fi

# ---------------------------------------------------------------------------
# Fetch the source and build.
# ---------------------------------------------------------------------------
fetch_source "$REPO" "$REF" "$SRC"

say "Configuring (Vulkan backend, Metal disabled for this build)"
cmake -S "$SRC" -B "$SRC/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=1 \
  -DGGML_METAL=OFF \
  -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_EXAMPLES=OFF \
  "${EXTRA_CMAKE_ARGS[@]+"${EXTRA_CMAKE_ARGS[@]}"}"

say "Building (shader compilation makes this slower than the Metal build)"
build_tools "$SRC/build"

BIN="$SRC/build/bin/llama-server"
[[ -x "$BIN" ]] || die "Build finished but $BIN is missing. Check the output above."

# ---------------------------------------------------------------------------
# Write the runtime environment that llama.sh loads before launching the Vulkan
# build, so the loader always finds MoltenVK (and only MoltenVK: recent SDKs
# also ship a second driver that does not support Intel Macs).
# ---------------------------------------------------------------------------
say "Writing runtime environment to $ENV_FILE"
cat > "$ENV_FILE" <<EOF
# Generated by build-vulkan.sh. Loaded by llama.sh before running the Vulkan build.
export VK_ICD_FILENAMES="$ICD"
export VK_DRIVER_FILES="$ICD"
export $LIBVAR="$LIBDIR\${$LIBVAR:+:\$$LIBVAR}"
EOF

say "Done. Vulkan build ($REF) is at: $BIN"
say "Check the GPU is detected:   ./llama.sh vulkan --list-devices"
say "Check the output is correct: ./selftest.sh vulkan     (needs a .gguf in $ROOT/models)"
say "Then start chatting:         ./llama.sh vulkan -m <model.gguf>   (WebUI on http://127.0.0.1:8080)"
