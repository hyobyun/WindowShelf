#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -D PREVIEW -parse-as-library \
  Sources/{Activity,Accessibility,Monitor,ShelfView}.swift Tools/Preview.swift -o .build/preview
.build/preview
