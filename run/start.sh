#!/bin/bash
# Runs TrendGuard on the demo, and starts MT5 again if it ever stops.
# TG_REMOTE=1: take the orders of the web app instead of following the gold trend.
export PATH=/opt/wine/bin:$HOME/w/bin:$PATH WINEDLLOVERRIDES="mscoree=;mshtml=" DISPLAY=:99
M="$HOME/.mt5/drive_c/Program Files/MetaTrader 5 EXNESS"; cd "$M" || exit 1
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99; Xvfb :99 -screen 0 1400x900x24 & sleep 2
umask 077
chosen=$HOME/account/account   # written by the web app: login=, server= and password= lines; it wins over TG_LOGIN and the rest
sign_in() {
  local login=${TG_LOGIN:?} server=${TG_SERVER:?} password; password=$(cat "${TG_PASSWORD_FILE:-$HOME/demo.pw}")
  [ -f "$chosen" ] && { login=$(sed -n 's/^login=//p' "$chosen"); server=$(sed -n 's/^server=//p' "$chosen"); password=$(sed -n 's/^password=//p' "$chosen"); }
  { printf '[Common]\r\nLogin=%s\r\nPassword=%s\r\nServer=%s\r\nKeepPrivate=1\r\n' "$login" "$password" "$server"
  printf '[Experts]\r\nAllowLiveTrading=1\r\nEnabled=1\r\nAccount=0\r\nProfile=0\r\n[StartUp]\r\nExpert=TrendGuard\\TrendGuard\r\nSymbol=XAUUSDm\r\nPeriod=H1\r\nExpertParameters=run.set\r\n'; } > real.ini
}
sign_in
mkdir -p MQL5/Presets; printf 'InpRemote=%s\r\nInpPush=false\r\n' "$([ "$TG_REMOTE" = 1 ] && echo true || echo false)" | iconv -t utf-16 > MQL5/Presets/run.set
seen=MQL5/Files/TrendGuard.status; touch -c "$seen"
while true; do
  grep -qP "^\S+\t00000000\t" /proc/net/route || { echo "container lost its network; exiting so systemd restarts it"; exit 1; }
  # The bot writes this file every few seconds: five minutes of silence means MT5 hangs.
  [ -n "$(find "$seen" -mmin +5 2>/dev/null)" ] && { echo "MT5 hangs; starting it again"; pkill -9 -f '[t]erminal64.exe'; sleep 2; touch -c "$seen"; }
  [ "$chosen" -nt real.ini ] && { echo "another account was chosen; signing in again"; pkill -9 -f '[t]erminal64.exe'; sleep 2; rm -f MQL5/Files/TrendGuard.trades; sign_in; }
  if ! pgrep -f '[t]erminal64.exe' >/dev/null; then
    rm -f MQL5/Profiles/Charts/*/*.chr          # old charts would start a second copy
    wine terminal64.exe /portable /config:real.ini >/tmp/term.log 2>&1 &
  fi
  sleep 15
done
