#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
flags=(-swift-version 5 -target "$(uname -m)-apple-macos14.0" -parse-as-library)
xcrun swiftc "${flags[@]}" Sources/Activity.swift Tests/ActivityTests.swift -o .build/activity-tests
.build/activity-tests
xcrun swiftc "${flags[@]}" Sources/{Activity,Accessibility,Monitor}.swift Tests/WindowTests.swift -o .build/window-tests
.build/window-tests
xcrun swiftc "${flags[@]}" Sources/{Activity,Accessibility,Monitor}.swift Tests/QuitTests.swift -o .build/quit-tests
.build/quit-tests
