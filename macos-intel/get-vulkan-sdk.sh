#!/usr/bin/env bash
# Install the LunarG Vulkan SDK (core + the MoltenVK driver) into
# ~/VulkanSDK/<version>: no Homebrew and no admin rights needed.
# build-vulkan.sh finds it there automatically.
#
# Running this accepts the Vulkan SDK licence terms on your behalf (the
# installer's --accept-licenses flag). They are kept in
# ~/VulkanSDK/<version>/Licenses if you want to read them.
#
# Download ~400 MB, installed size ~2.6 GB. To uninstall, delete the
# ~/VulkanSDK/<version> folder.
#
# Overridable environment variables:
#   LLAMA_WORKSPACE  workspace dir, used for the download (default: ~/llama-macos-intel)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

[[ "$(uname -s)" == "Darwin" ]] || die "This script must run on macOS."

VER="$(curl -fsS https://vulkan.lunarg.com/sdk/latest/mac.json \
        | sed -E 's/.*"mac"[[:space:]]*:[[:space:]]*"([0-9.]+)".*/\1/')"
[[ "$VER" =~ ^[0-9]+(\.[0-9]+)+$ ]] \
  || die "Could not determine the latest Vulkan SDK version from vulkan.lunarg.com"

DEST="$HOME/VulkanSDK/$VER"
if [[ -f "$DEST/macOS/share/vulkan/icd.d/MoltenVK_icd.json" && -x "$DEST/macOS/bin/glslc" ]]; then
  say "Vulkan SDK $VER with MoltenVK is already installed in $DEST"
  exit 0
fi

ZIP="vulkansdk-macos-$VER.zip"
mkdir -p "$ROOT/tools"
cd "$ROOT/tools"

say "Downloading Vulkan SDK $VER from LunarG (~400 MB)"
curl -fsSL -o "$ZIP" "https://sdk.lunarg.com/sdk/download/latest/mac/vulkan_sdk.zip"

say "Verifying the download against LunarG's published SHA-256"
SHA="$(curl -fsS "https://sdk.lunarg.com/sdk/sha/latest/mac/vulkan_sdk.zip.txt" | awk '{print $1}')"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "Could not fetch the SDK checksum from LunarG"
echo "$SHA  $ZIP" | shasum -a 256 -c - \
  || die "Checksum mismatch: refusing to run the installer"

unzip -q -o "$ZIP"
APP="$(ls -d vulkansdk-*"$VER".app 2>/dev/null | head -1 || true)"
[[ -n "$APP" ]] || die "Installer app not found inside $ZIP"
INSTALLER="$APP/Contents/MacOS/$(basename "$APP" .app)"
[[ -x "$INSTALLER" ]] || die "Installer program not found at $INSTALLER"

say "Installing the core SDK and MoltenVK into $DEST (no system-wide install)"
"$INSTALLER" --root "$DEST" --accept-licenses --default-answer --confirm-command \
  install com.lunarg.vulkan.core com.lunarg.vulkan.moltenvk >/dev/null

[[ -f "$DEST/macOS/share/vulkan/icd.d/MoltenVK_icd.json" ]] \
  || die "Install finished but the MoltenVK driver is missing from $DEST"

rm -rf "$ZIP" "$APP"
say "Installed Vulkan SDK $VER in $DEST"
say "Next: ./build-vulkan.sh"
