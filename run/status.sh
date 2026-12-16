#!/bin/bash
# Shows whether the bot is connected, what it has been doing, and saves a picture of its MT5 screen next to this file.
D=$(cd "$(dirname "$0")" && pwd)
podman exec trendguard bash -c 'cd "$HOME/.mt5/drive_c/Program Files/MetaTrader 5 EXNESS"
pgrep -f "[t]erminal64.exe" >/dev/null && echo "MT5: running" || echo "MT5: NOT running"
last=$(for f in logs/2*.log; do iconv -f UTF-16LE -t UTF-8 "$f"; done | grep -aE "Network.*(authorized on|connection to .* lost|authorization .*failed)" | tail -1)
case "$last" in *"authorized on"*) echo "Exness: connected";; *) echo "Exness: NOT CONNECTED. $last";; esac
tail -qn 15 MQL5/Files/TrendGuard_*.csv; DISPLAY=:99 import -window root /tmp/a.png' && podman cp trendguard:/tmp/a.png "$D/screen.png" && echo "Screen: $D/screen.png"
