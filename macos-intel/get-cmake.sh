#!/usr/bin/env bash
# Install a private copy of CMake into the workspace: no Homebrew and no admin
# rights needed. The build scripts find it automatically.
#
# Skip this if you already have cmake (for example from `brew install cmake`).
#
# Overridable environment variables:
#   LLAMA_WORKSPACE  workspace dir (default: ~/llama-macos-intel)
#   CMAKE_VERSION    version to install (default: 3.31.6)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

VER="${CMAKE_VERSION:-3.31.6}"
BASE="https://github.com/Kitware/CMake/releases/download/v$VER"
NAME="cmake-$VER-macos-universal"

[[ "$(uname -s)" == "Darwin" ]] || die "This script must run on macOS."
mkdir -p "$ROOT/tools"
cd "$ROOT/tools"

if [[ -x "$NAME/CMake.app/Contents/bin/cmake" ]]; then
  say "CMake $VER is already installed in $ROOT/tools/$NAME"
  exit 0
fi

say "Downloading CMake $VER from Kitware"
curl -fsSLO "$BASE/$NAME.tar.gz"
curl -fsSLO "$BASE/cmake-$VER-SHA-256.txt"

say "Verifying the download against Kitware's published SHA-256"
grep " $NAME.tar.gz\$" "cmake-$VER-SHA-256.txt" | shasum -a 256 -c - \
  || die "Checksum mismatch: refusing to unpack $NAME.tar.gz"

tar -xzf "$NAME.tar.gz"
rm -f "$NAME.tar.gz"

say "Installed: $("$NAME/CMake.app/Contents/bin/cmake" --version | head -1)"
say "Location:  $ROOT/tools/$NAME (delete this folder to uninstall)"
