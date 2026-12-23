#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
swiftc Yume/Core/OfflineFilePolicy.swift Yume/Core/BackupFormatPolicy.swift \
    Tests/FoundationTests.swift -o "$temp/foundation-tests"
"$temp/foundation-tests"

swiftc Yume/Core/SmartNetworkEngine.swift Tests/SmartNetworkEngineTests.swift -o "$temp/network-tests"
"$temp/network-tests"

swiftc Yume/Core/MacNavigationPolicy.swift Tests/MacDesignPolicyTests.swift -o "$temp/design-tests"
"$temp/design-tests"
