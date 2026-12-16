#!/bin/bash
# Builds TrendGuard.exe into ../friend. Needs the dotnet SDK and app/TrendGuard.ex5 (compiled from bot/TrendGuard.mq5).
cd "$(dirname "$0")" && T=$(mktemp -d) && dotnet build -c Release -nologo -v q --artifacts-path "$T" && mkdir -p ../friend && cp "$T"/bin/TrendGuard/release/TrendGuard.exe ../friend/ && rm -rf "$T" && ls -la ../friend
