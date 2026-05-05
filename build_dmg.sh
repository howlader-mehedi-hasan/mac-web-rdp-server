#!/bin/bash
# ============================================
# MacWebRDP .dmg Build Script
# Packages the .pkg installer into a DMG
# ============================================

set -e

PRODUCT_NAME="MacWebRDP"
VERSION="2.0.0"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build"
STAGING_DIR="${SCRIPT_DIR}/.dmg_staging"
DMG_NAME="${PRODUCT_NAME}-${VERSION}-arm64.dmg"

echo "============================================"
echo "  Building ${PRODUCT_NAME} DMG v${VERSION}"
echo "============================================"

# 1. Ensure the PKG is built
echo "▶ Step 1: Building PKG..."
./build_pkg.sh

# 2. Prepare staging directory
echo ""
echo "▶ Step 2: Preparing DMG staging area..."
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"

# Find the generated PKG
PKG_FILE=$(ls "${BUILD_DIR}"/${PRODUCT_NAME}-*-arm64.pkg | head -n 1)
if [ ! -f "$PKG_FILE" ]; then
    echo "  ✗ PKG file not found in ${BUILD_DIR}"
    exit 1
fi

# Copy PKG to staging with a user-friendly name
cp "$PKG_FILE" "${STAGING_DIR}/Install MacWebRDP.pkg"

# Create a Quick Start guide
cat > "${STAGING_DIR}/Quick Start.txt" << 'EOF'
MacWebRDP Installation Guide
===========================

1. Double-click 'Install MacWebRDP.pkg' to begin installation.
2. Follow the installation prompts.
3. Once finished, the MacWebRDP service will start automatically in the background.

Accessing the Application:
- Open 'MacWebRDP' from your Applications folder to open the Control Panel.
- Or visit http://localhost:8081 in your browser.

Uninstallation:
- To uninstall, run the uninstall script provided in the documentation or remove the files from /Library/Application Support/MacWebRDP.
EOF

# 3. Create the DMG
echo ""
echo "▶ Step 3: Creating DMG..."
FINAL_DMG="${BUILD_DIR}/${DMG_NAME}"
rm -f "$FINAL_DMG"

hdiutil create \
    -volname "${PRODUCT_NAME} Installer" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$FINAL_DMG"

echo "  ✓ DMG created"

# 4. Cleanup
echo ""
echo "▶ Step 4: Cleaning up..."
rm -rf "$STAGING_DIR"

echo "============================================"
echo "  ✅ DMG Build Complete!"
echo "============================================"
echo ""
echo "  DMG saved to: $FINAL_DMG"
echo ""
echo "  You can now distribute this DMG file to users."
echo "============================================"
