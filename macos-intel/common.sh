#!/usr/bin/env bash
# Shared helpers for the macos-intel kit. Sourced by the other scripts, not run.

ROOT="${LLAMA_WORKSPACE:-$HOME/llama-macos-intel}"

# The llama.cpp release both builds default to: the last one tested with this
# kit on real hardware (Radeon Pro 5600M, macOS 15.7.3, Vulkan SDK 1.4.370.0,
# on 2026-12-22). Build something newer with LLAMA_REF=master (or a tag), then
# run ./selftest.sh to confirm the output is still correct.
DEFAULT_REF="b13605"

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

# Fetch llama.cpp at a given ref (branch, tag or commit) into a directory.
#   fetch_source <repo-url> <ref> <dir>
fetch_source() {
  local repo="$1" ref="$2" dir="$3"
  if [[ -d "$dir/.git" ]]; then
    say "Updating existing checkout at $dir (ref: $ref)"
    git -C "$dir" remote set-url origin "$repo"
  else
    say "Fetching $repo (ref: $ref) into $dir"
    git init --quiet "$dir"
    git -C "$dir" remote add origin "$repo"
  fi
  git -C "$dir" fetch --quiet --depth 1 origin "$ref"
  git -C "$dir" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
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
      if [[ -z "${LLAMA_ARG_DEVICE:-}" ]]; then pick_vulkan_device; fi
      ;;
    *)
      die "Unknown backend '$1' (expected 'metal' or 'vulkan')"
      ;;
  esac
}

# Choose the discrete GPU for the Vulkan build. MoltenVK also exposes the Intel
# integrated GPU, and llama.cpp spreads a model across every device it finds,
# which is several times slower than the discrete card alone. A --device flag
# on the command line, or LLAMA_ARG_DEVICE in the environment, overrides this.
pick_vulkan_device() {
  local bin="$ROOT/src-vulkan/build/bin/llama-server" dev
  [[ -x "$bin" ]] || return 0
  dev="$("$bin" --list-devices 2>/dev/null \
          | sed -n -E 's/^ *(Vulkan[0-9]+): *(.*)$/\1 \2/p' \
          | grep -v -i 'intel' | head -1 | cut -d' ' -f1 || true)"
  if [[ -n "$dev" ]]; then export LLAMA_ARG_DEVICE="$dev"; fi
}

# Extra llama-bench flags matching what backend_env sets (llama-bench does not
# read the LLAMA_ARG_* environment variables). Call after backend_env.
#   bench_flags <metal|vulkan> <path-to-llama-bench>
bench_flags() {
  local backend="$1" bench="$2" help
  case "$backend" in
    metal)
      if [[ "$(uname -m)" == "x86_64" && "${LLAMA_INTEL_METAL_FIXES:-1}" != "0" ]]; then
        help="$("$bench" --help 2>&1 || true)"
        if [[ "$help" == *"--load-mode"* ]]; then echo "-lm none"; else echo "-mmp 0"; fi
      fi
      ;;
    vulkan)
      if [[ -n "${LLAMA_ARG_DEVICE:-}" ]]; then echo "-dev $LLAMA_ARG_DEVICE"; fi
      ;;
  esac
}
