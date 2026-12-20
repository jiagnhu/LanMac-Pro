#!/bin/bash
set -e
cd "$(dirname "$0")"
APP_BIN="$HOME/Desktop/LanMac Pro.app/Contents/MacOS/LanDeskMac"
if [ ! -x "$APP_BIN" ] || [ LanDeskMac.swift -nt "$APP_BIN" ]; then
    ./build_mac_app.command
    exit 0
fi
pkill -x LanDeskMac 2>/dev/null || true
sleep 0.2
open -n "$HOME/Desktop/LanMac Pro.app" --args --lan