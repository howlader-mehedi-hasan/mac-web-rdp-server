#!/bin/bash
# ============================================
# MacWebRDP .pkg Build Script
# Builds for Apple Silicon (arm64)
# ============================================

set -e

PRODUCT_NAME="MacWebRDP"
IDENTIFIER="com.macwebrdp.server"
VERSION="2.0.0"
INSTALL_DIR="/Library/Application Support/MacWebRDP"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DOWNLOADS_DIR="$HOME/Downloads"

echo "============================================"
echo "  Building ${PRODUCT_NAME} v${VERSION}"
echo "  Target: Apple Silicon (arm64)"
echo "============================================"
echo ""

# 1. Build the release binary
echo "▶ Step 1: Building release binary..."
swift build -c release --arch arm64
echo "  ✓ Build complete"

BINARY_PATH=".build/arm64-apple-macosx/release/mac-web-rdp-server"

if [ ! -f "$BINARY_PATH" ]; then
    echo "  ✗ Binary not found at $BINARY_PATH"
    exit 1
fi

# 2. Create the launcher app (Needed for the payload)
echo ""
echo "▶ Step 2: Creating MacWebRDP.app launcher..."
APP_DIR="${SCRIPT_DIR}/${PRODUCT_NAME}.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# Create the launcher script
cat > "$APP_DIR/Contents/MacOS/MacWebRDP" << 'LAUNCHER'
#!/bin/bash
# MacWebRDP Launcher
# Opens the Host Control Panel in the default browser

open "http://localhost:8081"
LAUNCHER
chmod +x "$APP_DIR/Contents/MacOS/MacWebRDP"

# Create Info.plist
cat > "$APP_DIR/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>MacWebRDP</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.macwebrdp.launcher</string>
    <key>CFBundleName</key>
    <string>MacWebRDP</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
echo "  ✓ Launcher app created"

# 3. Create payload directory structure
echo ""
echo "▶ Step 3: Creating payload..."
PAYLOAD_DIR="${SCRIPT_DIR}/.pkg_payload"
rm -rf "$PAYLOAD_DIR"

# Application files
mkdir -p "${PAYLOAD_DIR}${INSTALL_DIR}"
mkdir -p "${PAYLOAD_DIR}${INSTALL_DIR}/Public"
mkdir -p "${PAYLOAD_DIR}/Library/LaunchAgents"
mkdir -p "${PAYLOAD_DIR}/Library/Logs/MacWebRDP"
mkdir -p "${PAYLOAD_DIR}/Applications"

# Copy binary
cp "$BINARY_PATH" "${PAYLOAD_DIR}${INSTALL_DIR}/mac-web-rdp-server"

# Copy WebRTC framework
echo "▶ Step 3b: Bundling WebRTC.framework..."
WEBRTC_FRAMEWORK=".build/arm64-apple-macosx/release/WebRTC.framework"
if [ -d "$WEBRTC_FRAMEWORK" ]; then
    cp -R "$WEBRTC_FRAMEWORK" "${PAYLOAD_DIR}${INSTALL_DIR}/"
    echo "  ✓ WebRTC.framework bundled"
else
    echo "  ✗ WebRTC.framework not found at $WEBRTC_FRAMEWORK"
    exit 1
fi

# 4. Sign the binary
echo ""
echo "▶ Step 4: Signing binary with entitlements..."
if [ -f "entitlements.plist" ]; then
    codesign --force --options runtime --entitlements entitlements.plist --sign - "${PAYLOAD_DIR}${INSTALL_DIR}/mac-web-rdp-server"
    codesign --force --options runtime --sign - "${PAYLOAD_DIR}${INSTALL_DIR}/WebRTC.framework"
    echo "  ✓ Binary and Framework signed (ad-hoc)"
else
    echo "  ⚠ entitlements.plist not found, skipping signing"
fi

# Copy web assets
cp Public/*.html "${PAYLOAD_DIR}${INSTALL_DIR}/Public/"
cp Public/*.js "${PAYLOAD_DIR}${INSTALL_DIR}/Public/"
cp Public/*.css "${PAYLOAD_DIR}${INSTALL_DIR}/Public/"

# Copy any additional web assets that exist
if ls Public/*.json 1>/dev/null 2>&1; then
    cp Public/*.json "${PAYLOAD_DIR}${INSTALL_DIR}/Public/"
fi

# Copy LaunchAgent plist
cp com.macwebrdp.server.plist "${PAYLOAD_DIR}/Library/LaunchAgents/"

# Copy default settings
if [ -f host_settings.json ]; then
    cp host_settings.json "${PAYLOAD_DIR}${INSTALL_DIR}/"
else
    echo '{"allowHostAudio":true,"allowClientCamera":true,"allowClientMic":true,"allowHostMicToClient":true,"allowClientMuteControl":true,"serviceRunning":true,"maintenanceMode":false,"runOnStartup":true}' > "${PAYLOAD_DIR}${INSTALL_DIR}/host_settings.json"
fi

# Copy launcher app to Applications in payload
cp -R "$APP_DIR" "${PAYLOAD_DIR}/Applications/"

echo "  ✓ Payload created"

# 5. Prepare scripts
echo ""
echo "▶ Step 5: Preparing installer scripts..."
SCRIPTS_DIR="${SCRIPT_DIR}/.pkg_scripts"
rm -rf "$SCRIPTS_DIR"
mkdir -p "$SCRIPTS_DIR"

cp scripts/preinstall "$SCRIPTS_DIR/"
cp scripts/postinstall "$SCRIPTS_DIR/"
chmod +x "$SCRIPTS_DIR/preinstall"
chmod +x "$SCRIPTS_DIR/postinstall"

echo "  ✓ Scripts prepared"

# 6. Build the component package
echo ""
echo "▶ Step 6: Building component package..."
COMPONENT_PKG="${SCRIPT_DIR}/.pkg_component/${PRODUCT_NAME}.pkg"
mkdir -p "$(dirname "$COMPONENT_PKG")"

pkgbuild \
    --root "$PAYLOAD_DIR" \
    --identifier "$IDENTIFIER" \
    --version "$VERSION" \
    --install-location / \
    --scripts "$SCRIPTS_DIR" \
    "$COMPONENT_PKG"

echo "  ✓ Component package built"

# 7. Build the final product archive
echo ""
echo "▶ Step 7: Building final installer..."
BUILD_DIR="${SCRIPT_DIR}/build"
mkdir -p "$BUILD_DIR"
OUTPUT_PKG="${BUILD_DIR}/${PRODUCT_NAME}-${VERSION}-arm64.pkg"

productbuild \
    --package "$COMPONENT_PKG" \
    "$OUTPUT_PKG"

echo "  ✓ Installer built"

# 8. Cleanup temp files
echo ""
echo "▶ Step 8: Cleaning up..."
rm -rf "$PAYLOAD_DIR" "$SCRIPTS_DIR" "$(dirname "$COMPONENT_PKG")"
# Also remove the local .app copy since it's now in the installer
rm -rf "$APP_DIR"
echo "  ✓ Cleanup complete"

# 9. Summary
echo ""
echo "============================================"
echo "  ✅ Build Complete!"
echo "============================================"
echo ""
echo "  Installer saved to: $OUTPUT_PKG"
echo ""
echo "  To install:    sudo installer -pkg \"$OUTPUT_PKG\" -target /"
echo "  Or double-click the .pkg file in Finder."
echo ""
echo "  After install:"
echo "  - The service starts automatically"
echo "  - The MacWebRDP application will be in your /Applications folder"
echo "  - Open MacWebRDP from Applications to access Host Control Panel"
echo ""
