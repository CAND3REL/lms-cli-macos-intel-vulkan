#!/usr/bin/env bash
# Shared helpers for the macos-intel kit. Sourced by the other scripts, not run.

ROOT="${LLAMA_WORKSPACE:-$HOME/llama-macos-intel}"

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# Put a usable cmake on PATH: the system one, or the private copy that
# get-cmake.sh installs into the workspace (no Homebrew or admin rights needed).
find_cmake() {
  if command -v cmake >/dev/null 2>&1; then return 0; fi
  local d
  for d in "$ROOT"/tools/cmake-*/CMake.app/Contents/bin; do
    if [[ -x "$d/cmake" ]]; then
      PATH="$d:$PATH"; export PATH
      return 0
    fi
  done
  return 1
}

require_build_tools() {
  [[ "$(uname -s)" == "Darwin" ]] || die "This script must run on macOS."
  xcode-select -p >/dev/null 2>&1 \
    || die "Xcode Command Line Tools not found. Install with: xcode-select --install"
  find_cmake \
    || die "cmake not found. Run ./get-cmake.sh (no admin rights needed), or: brew install cmake"
}

# Clone (or update) llama.cpp at a given ref into a directory.
#   fetch_source <repo-url> <ref> <dir>
fetch_source() {
  local repo="$1" ref="$2" dir="$3"
  if [[ -d "$dir/.git" ]]; then
    say "Updating existing checkout at $dir (ref: $ref)"
    git -C "$dir" fetch --quiet --depth 1 origin tag "$ref" 2>/dev/null \
      || git -C "$dir" fetch --quiet --depth 1 origin "$ref"
    git -C "$dir" checkout -q FETCH_HEAD
  else
    say "Cloning $repo (ref: $ref) into $dir"
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$ref" "$repo" "$dir"
  fi
}

# Build only the programs the kit uses (much faster than building everything).
#   build_tools <build-dir>
build_tools() {
  local build="$1" jobs
  jobs="$(sysctl -n hw.ncpu)"
  cmake --build "$build" --config Release -j "$jobs" \
    --target llama-server llama-cli llama-bench
  # llama-completion only exists in newer llama.cpp; selftest.sh needs it.
  cmake --build "$build" --config Release -j "$jobs" --target llama-completion \
    || say "Note: this llama.cpp version has no llama-completion; ./selftest.sh will be unavailable."
}

# Set the environment a backend needs before one of its programs is launched.
#   backend_env <metal|vulkan>
backend_env() {
  case "$1" in
    metal)
      # Upstream llama.cpp's Metal backend misbehaves on Intel Macs with a
      # discrete GPU. Measured on a Radeon Pro 5600M (macOS 15.7, llama.cpp
      # b8142 and master as of December 2026):
      #   1. Concurrent dispatch races on AMD's Metal driver, so the output is
      #      garbage. GGML_METAL_CONCURRENCY_DISABLE fixes it (any value).
      #   2. Memory-mapped weights stay in system RAM and are re-streamed to
      #      the card on every step: ~20x slower than loading them into VRAM.
      #      "load mode none" (older versions: no mmap) fixes it.
      # See BUILD-macos-intel.md. Opt out with LLAMA_INTEL_METAL_FIXES=0.
      if [[ "$(uname -m)" == "x86_64" && "${LLAMA_INTEL_METAL_FIXES:-1}" != "0" ]]; then
        export GGML_METAL_CONCURRENCY_DISABLE=1
        export LLAMA_ARG_LOAD_MODE="${LLAMA_ARG_LOAD_MODE:-none}"   # newer llama.cpp
        export LLAMA_ARG_MMAP="${LLAMA_ARG_MMAP:-0}"                # older llama.cpp
      fi
      ;;
    vulkan)
      # MoltenVK driver paths, written by build-vulkan.sh.
      if [[ -f "$ROOT/env-vulkan.sh" ]]; then
        # shellcheck disable=SC1091
        source "$ROOT/env-vulkan.sh"
      fi
      ;;
    *)
      die "Unknown backend '$1' (expected 'metal' or 'vulkan')"
      ;;
  esac
}
