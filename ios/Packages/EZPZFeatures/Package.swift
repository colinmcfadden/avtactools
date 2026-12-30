// swift-tools-version: 6.2
// The iOS app's screens (docs/IOS_PLAN.md §5): SwiftUI, UIKit and MapLibre over EZPZCore's pure modules. iOS only. A feature never
// imports another feature; the app joins them.

import PackageDescription

let package = Package(
    name: "EZPZFeatures",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "FeatureMap", targets: ["FeatureMap"]),
        .library(name: "FeatureAuth", targets: ["FeatureAuth"]),
        .library(name: "FeatureWorkspace", targets: ["FeatureWorkspace"]),
        .library(name: "FeaturePacks", targets: ["FeaturePacks"]),
        .library(name: "FeatureDocuments", targets: ["FeatureDocuments"]),
    ],
    dependencies: [
        .package(path: "../EZPZCore"),
        .package(path: "../EZPZData"),
        // MapLibre Native for iOS, on the plan's owner-approved list (docs/IOS_PLAN.md §4): the SDK as a binary xcframework, one exact
        // version, as Android pins MapLibre Android.
        .package(url: "https://github.com/maplibre/maplibre-gl-native-distribution", exact: "7.0.0"),
    ],
    targets: [
        // The palettes as SwiftUI colours, the Liquid Glass controls and the parts the panels repeat.
        .target(name: "DesignSystem", dependencies: [.product(name: "DesignTokens", package: "EZPZCore")]),
        // The 2D map: MapLibre, the base maps, the crosshair and its readout, the search, GPS, the MGRS grid, the long-press menu.
        .target(
            name: "FeatureMap",
            dependencies: [
                "DesignSystem",
                .product(name: "MapLibre", package: "maplibre-gl-native-distribution"),
                .product(name: "CoreMap", package: "EZPZCore"),
                .product(name: "CoreGeo", package: "EZPZCore"),
                .product(name: "CoreModel", package: "EZPZCore"),
                .product(name: "CorePlanning", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"),
                .product(name: "ForeFlight", package: "EZPZCore"),
                .product(name: "CoreSymbols", package: "EZPZData"),
                .product(name: "CoreTemplates", package: "EZPZData"),
            ]),
        // The sign-in screens, the `.mil` gate and what else stands between the person and the app (Android's feature-auth and the
        // shell's gate screens), over CoreAuth's flows.
        .target(
            name: "FeatureAuth",
            dependencies: [
                "DesignSystem",
                .product(name: "CoreAuth", package: "EZPZCore"),
                .product(name: "CoreNetwork", package: "EZPZCore"),
            ]),
        // The LZ/PZ panel and its pages (Android's feature-workspace, S3): the open LZ/PZs, the open one's plan, analysis, weather and
        // tools, the graphics and their inspector, the held bar, the tool rail, the unit builder and the aircraft, over CoreDocuments.
        .target(
            name: "FeatureWorkspace",
            dependencies: [
                "DesignSystem",
                .product(name: "CoreDocuments", package: "EZPZCore"),
                .product(name: "ForeFlight", package: "EZPZCore"),
                .product(name: "CoreFormats", package: "EZPZCore"),
                .product(name: "CoreMap", package: "EZPZCore"),
                .product(name: "CoreModel", package: "EZPZCore"),
                .product(name: "CorePlanning", package: "EZPZCore"),
                .product(name: "CoreGeo", package: "EZPZCore"),
                .product(name: "CoreNetwork", package: "EZPZCore"),
                .product(name: "CoreSync", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"),
                .product(name: "CoreSymbols", package: "EZPZData"),
                .product(name: "CoreTemplates", package: "EZPZData"),
            ]),
        // The mission packs' screens (Android's feature-packs): the switcher, the Pack panel, New pack, Members, Teams and the copies.
        .target(
            name: "FeaturePacks",
            dependencies: [
                "DesignSystem",
                .product(name: "CoreDocuments", package: "EZPZCore"),
                .product(name: "CoreMissionPacks", package: "EZPZCore"),
                .product(name: "CoreMap", package: "EZPZCore"),
                .product(name: "CoreNetwork", package: "EZPZCore"),
                .product(name: "CoreSync", package: "EZPZCore"),
            ]),
        // The document viewer (Android's feature-documents): PDFKit over the file kept on the device, and find over the server's text.
        .target(
            name: "FeatureDocuments",
            dependencies: [
                "DesignSystem",
                .product(name: "CoreDocuments", package: "EZPZCore"),
                .product(name: "CoreModel", package: "EZPZCore"),
                .product(name: "CoreNetwork", package: "EZPZCore"),
            ]),
    ]
)
