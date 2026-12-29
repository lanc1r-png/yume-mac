#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
swiftc Yume/Core/OfflineFilePolicy.swift Yume/Core/BackupFormatPolicy.swift \
    Tests/FoundationTests.swift -o "$temp/foundation-tests"
"$temp/foundation-tests"

# Compile the same pure rules in the existing standalone regression suite.
# An optional existing local checkout can supply the source offline; hash must match.
revision="$(awk '$1 == "revision:" { print $2; exit }' project.yml)"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]]
if [[ -n "${YUME_CORE_SOURCE:-}" ]]; then
    cp "$YUME_CORE_SOURCE/CorePackage/Sources/YumeCore/SmartNetworkPolicy.swift" "$temp/SmartNetworkPolicy.swift"
else
    curl -fsSL --retry 2 "https://raw.githubusercontent.com/lanc1r-png/hehe-ios/$revision/CorePackage/Sources/YumeCore/SmartNetworkPolicy.swift" -o "$temp/SmartNetworkPolicy.swift"
fi
test "$(git hash-object "$temp/SmartNetworkPolicy.swift")" = "822a98b2d8d28aeec94a1c35a9bb0d387ee9556c"
swiftc "$temp/SmartNetworkPolicy.swift" Yume/Core/SmartNetworkEngine.swift Tests/SmartNetworkEngineTests.swift -o "$temp/network-tests"
"$temp/network-tests"

if [[ -n "${YUME_CORE_SOURCE:-}" ]]; then
    cp "$YUME_CORE_SOURCE/CorePackage/Sources/YumeCore/DesignTokens.swift" "$temp/DesignTokens.swift"
else
    curl -fsSL --retry 2 "https://raw.githubusercontent.com/lanc1r-png/hehe-ios/$revision/CorePackage/Sources/YumeCore/DesignTokens.swift" -o "$temp/DesignTokens.swift"
fi
test "$(git hash-object "$temp/DesignTokens.swift")" = "daa98c44da64b033dd9a63aa821d5b1e4f20f73b"
if [[ -n "${YUME_CORE_SOURCE:-}" ]]; then
    cp "$YUME_CORE_SOURCE/CorePackage/Sources/YumeCore/HubPolicy.swift" "$temp/HubPolicy.swift"
else
    curl -fsSL --retry 2 "https://raw.githubusercontent.com/lanc1r-png/hehe-ios/$revision/CorePackage/Sources/YumeCore/HubPolicy.swift" -o "$temp/HubPolicy.swift"
fi
test "$(git hash-object "$temp/HubPolicy.swift")" = "24ba8f16a6a51d0916fc8b2162c978f0a47fdea5"
swiftc "$temp/DesignTokens.swift" "$temp/HubPolicy.swift" Yume/Core/MacNavigationPolicy.swift Tests/MacDesignPolicyTests.swift -o "$temp/design-tests"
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
if [[ -n "${YUME_CORE_SOURCE:-}" ]]; then
    cp "$YUME_CORE_SOURCE/CorePackage/Sources/YumeCore/MediaContinuityPolicy.swift" "$temp/MediaContinuityPolicy.swift"
else
    curl -fsSL --retry 2 "https://raw.githubusercontent.com/lanc1r-png/hehe-ios/$revision/CorePackage/Sources/YumeCore/MediaContinuityPolicy.swift" -o "$temp/MediaContinuityPolicy.swift"
fi
test "$(git hash-object "$temp/MediaContinuityPolicy.swift")" = "793a5bb7a24283f9bf2337f3b0f1cf9e9ea01482"
swiftc "$temp/MediaContinuityPolicy.swift" Yume/Core/DesktopPlaybackPolicy.swift Tests/DesktopPlaybackPolicyTests.swift -o "$temp/playback-tests"
"$temp/playback-tests"
swiftc Yume/Core/DesktopNovelPolicy.swift Tests/DesktopNovelPolicyTests.swift -o "$temp/novel-tests"
"$temp/novel-tests"
swiftc Yume/Core/AnimePlaybackPolicy.swift Tests/AnimePlaybackPolicyTests.swift -o "$temp/anime-policy-tests"
"$temp/anime-policy-tests"
swiftc Yume/Core/DesktopPerformancePolicy.swift Tests/DesktopPerformancePolicyTests.swift -o "$temp/performance-tests"
"$temp/performance-tests"
