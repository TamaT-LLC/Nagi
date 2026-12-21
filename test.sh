#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./check-privacy.sh Resources/Info.plist
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
swiftc -warnings-as-errors Sources/Session.swift Sources/SpaceRemoval.swift Sources/Favicons.swift Sources/TabMemory.swift Sources/BrowserState.swift Sources/Import.swift Sources/SavedTabs.swift Sources/TabPlacement.swift Sources/SidebarReveal.swift Sources/Pulls.swift Sources/Engine.swift Sources/DefaultBrowser.swift Sources/UpdateInstaller.swift Sources/Updater.swift Tests/DefaultBrowserTests.swift Tests/UpdaterTests.swift Tests/FaviconTests.swift Tests/SpaceRemovalTests.swift Tests/SidebarRevealTests.swift Tests/TabMemoryTests.swift Tests/Tests.swift -framework Security -o "$build/tests"
"$build/tests"
