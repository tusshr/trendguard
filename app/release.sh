#!/bin/bash
# Sends an update to everyone who runs the app. First raise <Version> in TrendGuard.csproj (and recompile TrendGuard.ex5 if the bot changed).
#   ./release.sh          build, sign and publish on GitHub
#   ./release.sh DIR      build and sign into DIR only
# The signing key is in ~/.config/trendguard. Lose it and installed copies can no longer be updated; leak it and others can.
set -euo pipefail; cd "$(dirname "$0")"
V=$(sed -n 's|.*<Version>\(.*\)</Version>.*|\1|p' TrendGuard.csproj); D=${1:-$(mktemp -d)}; mkdir -p "$D"
./build.sh; cp ../friend/TrendGuard.exe "$D/"
H=$(sha256sum "$D/TrendGuard.exe" | cut -d' ' -f1)
{ echo "$V"; echo "$H"; printf 'TrendGuard|%s|%s' "$V" "$H" | openssl dgst -sha256 -sign ~/.config/trendguard/update-key.pem | base64 -w0; echo; } > "$D/release.txt"
[ $# -gt 0 ] || gh release create "v$V" "$D/TrendGuard.exe" "$D/release.txt" --repo tusshr/trendguard --title "TrendGuard $V" --notes "Update"
