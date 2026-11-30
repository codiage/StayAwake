#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="StayAwake.app"
if [ -w "/Applications" ]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="$HOME/Applications"
fi
APP_PATH="$INSTALL_DIR/$APP_NAME"
PLIST_PATH="$HOME/Library/LaunchAgents/com.eugene.stayawake.plist"

echo "==> Building $APP_NAME (Apple Silicon arm64)..."
mkdir -p "$SCRIPT_DIR/$APP_NAME/Contents/MacOS"
cp "$SCRIPT_DIR/Info.plist" "$SCRIPT_DIR/$APP_NAME/Contents/Info.plist"
swiftc -O -whole-module-optimization -target arm64-apple-macos13.0 \
    -framework Cocoa -framework IOKit "$SCRIPT_DIR/main.swift" \
    -o "$SCRIPT_DIR/$APP_NAME/Contents/MacOS/StayAwake"
strip -x "$SCRIPT_DIR/$APP_NAME/Contents/MacOS/StayAwake"
codesign --force --deep --sign - "$SCRIPT_DIR/$APP_NAME"

echo "==> Installing to $APP_PATH..."
pkill -x StayAwake 2>/dev/null || true
mkdir -p "$INSTALL_DIR" "$HOME/Library/LaunchAgents"
rm -rf "$APP_PATH"
cp -R "$SCRIPT_DIR/$APP_NAME" "$APP_PATH"

echo "==> Checking passwordless sudo for pmset disablesleep..."
if ! sudo -n /usr/bin/pmset -a disablesleep 1 2>/dev/null; then
    echo "Setting up /etc/sudoers.d/stayawake_pmset (requires admin password once)..."
    SUDOERS_TMP="$(mktemp)"
    cat > "$SUDOERS_TMP" <<'EOF'
Cmnd_Alias PMSET_STAYAWAKE = /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
%admin ALL=(ALL) NOPASSWD: PMSET_STAYAWAKE
EOF
    sudo visudo -cf "$SUDOERS_TMP"
    sudo install -m 0440 -o root -g wheel "$SUDOERS_TMP" /etc/sudoers.d/stayawake_pmset
    rm -f "$SUDOERS_TMP"
fi

echo "==> Installing LaunchAgent at $PLIST_PATH..."
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.eugene.stayawake</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_PATH/Contents/MacOS/StayAwake</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
EOF

echo "==> Launching StayAwake..."
open "$APP_PATH"
echo "Done! Check the menu bar for the StayAwake icon."
