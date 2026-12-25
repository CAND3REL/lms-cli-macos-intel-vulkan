#!/usr/bin/env bash
# Build "Llama Chat.app": a double-click Mac app around the chat interface.
#
# The app starts the engine (Vulkan by default) serving every model in the
# models folder, shows llama.cpp's chat WebUI in its own window, and stops the
# engine when you quit. Its Engine menu switches between Vulkan and Metal.
#
# Build at least one engine first (./build-vulkan.sh). Needs Xcode or the
# Command Line Tools for the Swift compiler. Nothing here needs admin rights.
#
# Overridable environment variables:
#   LLAMA_WORKSPACE  workspace the app uses (default: ~/llama-macos-intel)
#   LLAMA_PORT       port the app's engine listens on (default: 8080)
#   LLAMA_APP_DIR    where to put the app (default: ~/Applications)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/common.sh"

[[ "$(uname -s)" == "Darwin" ]] || die "This script must run on macOS."
command -v swiftc >/dev/null 2>&1 \
  || die "The Swift compiler was not found. Install Xcode or run: xcode-select --install"

NAME="Llama Chat"
APP_DIR="${LLAMA_APP_DIR:-$HOME/Applications}"
APP="$APP_DIR/$NAME.app"
PORT="${LLAMA_PORT:-8080}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
BUNDLE="$STAGE/$NAME.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"

say "Compiling the app"
swiftc -O -swift-version 5 "$HERE/app/LlamaChat.swift" \
  -framework Cocoa -framework WebKit \
  -o "$BUNDLE/Contents/MacOS/LlamaChat"

# The app carries its own copy of the launcher, so it keeps working if this
# folder is moved or deleted. Rebuild the app after updating the kit.
cp "$HERE/llama.sh" "$HERE/common.sh" "$BUNDLE/Contents/Resources/"

# Draw the Dock icon. If any step fails the app simply gets the generic icon.
say "Drawing the icon"
ICONSET="$STAGE/AppIcon.iconset"
if swift "$HERE/app/MakeIcon.swift" "$STAGE/icon.png" >/dev/null 2>&1 && mkdir "$ICONSET"; then
  for px in 16 32 128 256 512; do
    sips -z "$px" "$px" "$STAGE/icon.png" --out "$ICONSET/icon_${px}x${px}.png" >/dev/null 2>&1 || true
    sips -z "$((px * 2))" "$((px * 2))" "$STAGE/icon.png" --out "$ICONSET/icon_${px}x${px}@2x.png" >/dev/null 2>&1 || true
  done
  iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 \
    || say "Note: could not assemble the icon; the app will use the generic one."
else
  say "Note: could not draw the icon; the app will use the generic one."
fi

cat > "$BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>local.llama-macos-intel.chat</string>
  <key>CFBundleExecutable</key><string>LlamaChat</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>LlamaWorkspace</key><string>$ROOT</string>
  <key>LlamaPort</key><integer>$PORT</integer>
</dict>
</plist>
EOF

# An ad-hoc signature: enough for an app built and run on the same Mac.
codesign --force --sign - "$BUNDLE" >/dev/null 2>&1 \
  || say "Note: could not sign the app; it should still run on this Mac."

mkdir -p "$APP_DIR"
rm -rf "$APP"
mv "$BUNDLE" "$APP"

say "Built: $APP"
say "Open it from Finder (the Applications folder inside your home folder),"
say "from Spotlight, or with:  open \"$APP\""
