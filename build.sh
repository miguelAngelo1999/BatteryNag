#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARCH="${1:-$(uname -m)}"
APP="${2:-$SCRIPT_DIR/BatteryNag.app}"
SRC="$SCRIPT_DIR/BatteryNag"
HELPER_DIR="$SCRIPT_DIR/helper"

echo "Building SMC helper ($ARCH)..."
clang -O2 -Wall -Wextra -Werror \
  -arch "$ARCH" \
  -framework IOKit \
  -framework CoreFoundation \
  "$HELPER_DIR/batterynag-helper.c" \
  -o "$HELPER_DIR/batterynag-helper"

echo "Building BatteryNag ($ARCH)..."

mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources/helper"

swiftc -O -o "$APP/Contents/MacOS/BatteryNag" \
  -framework AppKit \
  -framework IOKit \
  -framework UserNotifications \
  -framework ServiceManagement \
  -target "${ARCH}-apple-macos13.0" \
  "$SRC/BatteryNagApp.swift" \
  "$SRC/SMCClient.swift" \
  "$SRC/ChargeController.swift" \
  "$SRC/BatteryMonitor.swift" \
  "$SRC/MainWindow.swift" \
  "$SRC/MenuBarPopover.swift" \
  "$SRC/PowerFlowView.swift" \
  "$SRC/DashboardView.swift" \
  "$SRC/ChargeControlView.swift" \
  "$SRC/ProtectionView.swift" \
  "$SRC/SleepView.swift" \
  "$SRC/EnergyView.swift" \
  "$SRC/ScheduleView.swift" \
  "$SRC/ShortcutsView.swift" \
  "$SRC/SettingsView.swift"

cp -f "$SRC/Info.plist" "$APP/Contents/Info.plist"
cp -f "$SRC/MenuBarIcon.png" "$APP/Contents/Resources/"
if [ -f "$SRC/AppIcon.icns" ]; then
  cp -f "$SRC/AppIcon.icns" "$APP/Contents/Resources/"
fi
cp -f "$HELPER_DIR/batterynag-helper" "$APP/Contents/Resources/helper/"
cp -f "$HELPER_DIR/com.batterynag.helper.plist" "$APP/Contents/Resources/helper/"
cp -f "$HELPER_DIR/install-helper.sh" "$APP/Contents/Resources/helper/"
chmod +x "$APP/Contents/Resources/helper/batterynag-helper" "$APP/Contents/Resources/helper/install-helper.sh"

codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "Done! App at: $APP"
echo ""
echo "To install app:    rm -rf /Applications/BatteryNag.app && cp -R \"$APP\" /Applications/"
echo "To install helper: sudo \"$HELPER_DIR/install-helper.sh\""
echo "To run:            open /Applications/BatteryNag.app"
