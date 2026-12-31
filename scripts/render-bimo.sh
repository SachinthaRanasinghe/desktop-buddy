#!/bin/zsh
# Makes the iPhone app's pictures of Bimo again, from the Mac's 3D character. Needed only when he or a pose changes.
set -e
cd "${0:A:h}/.."
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
swiftc -swift-version 6 -default-isolation MainActor -O -o "$out/render" scripts/render-bimo/main.swift \
  DesktopBuddy/Character/Rendering/*.swift DesktopBuddy/Character/Expressions/Expression.swift
"$out/render" "${1:-BimoMobile/Assets.xcassets}"
