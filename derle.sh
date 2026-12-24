#!/bin/bash
# Uyanik.app'i bu klasörde derler ve bu Mac için imzalar.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Uyanik.app/Contents/MacOS
cp Info.plist Uyanik.app/Contents/Info.plist
swiftc -swift-version 5 -O main.swift -o Uyanik.app/Contents/MacOS/Uyanik
codesign --force --sign - Uyanik.app
echo "Hazır: $PWD/Uyanik.app"
