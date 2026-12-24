#!/bin/bash
# Builds StayUp.app in this folder and signs it for this Mac.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p StayUp.app/Contents/MacOS
cp Info.plist StayUp.app/Contents/Info.plist
swiftc -swift-version 5 -O main.swift -o StayUp.app/Contents/MacOS/StayUp
codesign --force --sign - StayUp.app
echo "Built: $PWD/StayUp.app"
