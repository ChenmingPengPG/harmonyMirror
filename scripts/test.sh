#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
/bin/bash -n install.sh
/bin/bash -n 一键安装.command
plutil -lint Resources/Info.plist
/usr/bin/python3 -B -m unittest discover -s Tests -v
xcrun swiftc -swift-version 5 Sources/PhoneView.swift Tests/Coordinates.swift -o "$tmp/Coordinates"
"$tmp/Coordinates"
xcrun swiftc -swift-version 5 -typecheck Sources/PhoneView.swift Sources/main.swift
