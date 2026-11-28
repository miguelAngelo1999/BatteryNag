#!/bin/bash
# Install or upgrade the BatteryNag privileged SMC helper daemon (requires root / sudo)
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "Please run with sudo: sudo $0" >&2
    exit 1
fi

DIR="$(cd "$(dirname "$0")" && pwd)"
DEST_BIN="/usr/local/bin/batterynag-helper"
PLIST_DEST="/Library/LaunchDaemons/com.batterynag.helper.plist"
LABEL="com.batterynag.helper"

mkdir -p /usr/local/bin

# Build binary if source is present and binary is missing or older
if [ -f "$DIR/batterynag-helper.c" ]; then
    if [ ! -x "$DIR/batterynag-helper" ] || [ "$DIR/batterynag-helper.c" -nt "$DIR/batterynag-helper" ]; then
        echo "Compiling batterynag-helper..."
        clang -O2 -Wall -Wextra -framework IOKit -framework CoreFoundation \
            "$DIR/batterynag-helper.c" -o "$DIR/batterynag-helper"
    fi
fi

if [ ! -x "$DIR/batterynag-helper" ]; then
    echo "ERROR: batterynag-helper binary not found in $DIR" >&2
    exit 1
fi

# Stop any previously installed daemon (legacy shell script or older helper)
launchctl bootout "system/$LABEL" 2>/dev/null || launchctl unload "$PLIST_DEST" 2>/dev/null || true
pkill -f '/usr/local/bin/batterynag-daemon.sh' 2>/dev/null || true
pkill -f '/usr/local/bin/batterynag-helper' 2>/dev/null || true
rm -f /tmp/batterynag.pipe /tmp/batterynag-helper.sock /usr/local/bin/batterynag-daemon.sh
sleep 0.5

# Install binary and LaunchDaemon plist
cp -f "$DIR/batterynag-helper" "$DEST_BIN"
xattr -d com.apple.quarantine "$DEST_BIN" 2>/dev/null || true
chown root:wheel "$DEST_BIN"
chmod 755 "$DEST_BIN"

cp -f "$DIR/com.batterynag.helper.plist" "$PLIST_DEST"
chown root:wheel "$PLIST_DEST"
chmod 644 "$PLIST_DEST"

# Enable and start daemon (retry once if launchd is still finishing bootout)
launchctl enable "system/$LABEL" 2>/dev/null || true
if ! launchctl bootstrap system "$PLIST_DEST" 2>/dev/null; then
    sleep 0.5
    launchctl bootstrap system "$PLIST_DEST" 2>/dev/null || launchctl load -w "$PLIST_DEST"
fi

# Wait briefly for socket and verify status
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -S /tmp/batterynag-helper.sock ]; then
        break
    fi
    sleep 0.2
done

if [ -S /tmp/batterynag-helper.sock ]; then
    echo "BatteryNag SMC helper installed and running."
    /usr/bin/python3 -c '
import socket
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(2)
s.connect("/tmp/batterynag-helper.sock")
s.sendall(b"status\n")
print("Helper status:", s.recv(512).decode().strip())
s.close()
' 2>/dev/null || true
else
    echo "WARNING: Helper installed, but socket did not appear yet. Check /var/log/batterynag-helper.log" >&2
    exit 1
fi
