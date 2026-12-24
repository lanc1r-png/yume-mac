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

swiftc Yume/Core/UniversalSearchPolicy.swift Tests/UniversalSearchTests.swift -o "$temp/search-tests"
"$temp/search-tests"
swiftc Yume/Core/CatalogFilterPolicy.swift Tests/CatalogFilterPolicyTests.swift -o "$temp/catalog-tests"
"$temp/catalog-tests"

swiftc Yume/Core/LibraryCollectionPolicy.swift Tests/LibraryCollectionPolicyTests.swift -o "$temp/library-tests"
"$temp/library-tests"

swiftc Yume/Core/DesktopReaderPolicy.swift Tests/DesktopReaderPolicyTests.swift -o "$temp/reader-tests"
"$temp/reader-tests"

swiftc Yume/Core/ReaderVisionPolicy.swift Tests/ReaderVisionPolicyTests.swift -o "$temp/vision-tests"
"$temp/vision-tests"
swiftc Yume/Core/ReaderMagnifierPolicy.swift Tests/ReaderMagnifierPolicyTests.swift -o "$temp/magnifier-tests"
"$temp/magnifier-tests"
swiftc Yume/Core/ReaderVisionPolicy.swift Yume/Core/DesktopVisionGeometry.swift Tests/DesktopVisionGeometryTests.swift -o "$temp/desktop-vision-tests"
"$temp/desktop-vision-tests"
swiftc Yume/Manga/DesktopPageExport.swift Tests/DesktopPageExportTests.swift -o "$temp/desktop-export-tests"
"$temp/desktop-export-tests"
swiftc Yume/Core/DesktopPlaybackPolicy.swift Tests/DesktopPlaybackPolicyTests.swift -o "$temp/playback-tests"
"$temp/playback-tests"
swiftc Yume/Core/DesktopNovelPolicy.swift Tests/DesktopNovelPolicyTests.swift -o "$temp/novel-tests"
"$temp/novel-tests"
swiftc Yume/Core/AnimePlaybackPolicy.swift Tests/AnimePlaybackPolicyTests.swift -o "$temp/anime-policy-tests"
"$temp/anime-policy-tests"
swiftc Yume/Core/DesktopPerformancePolicy.swift Tests/DesktopPerformancePolicyTests.swift -o "$temp/performance-tests"
"$temp/performance-tests"
