// swift-tools-version: 6.2
import PackageDescription

// The app's database: GRDB (owner-approved, docs/IOS_PLAN.md §4), the twin of Android's Room database. Its own package so the pure
// packages stay free of it; it builds and tests on the Mac like EZPZCore.
let package = Package(
    name: "EZPZData",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "CoreDatabase", targets: ["CoreDatabase"]), .library(name: "CoreSymbols", targets: ["CoreSymbols"]),
        .library(name: "CoreTemplates", targets: ["CoreTemplates"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
        .package(url: "https://github.com/swhitty/SwiftDraw", exact: "0.30.0"),
        .package(path: "../EZPZCore"),
    ],
    targets: [
        .target(
            name: "CoreDatabase",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"), .product(name: "CoreSync", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"), .product(name: "CoreFormats", package: "EZPZCore"),
                .product(name: "CoreModel", package: "EZPZCore"), .product(name: "CoreMissionPacks", package: "EZPZCore"),
            ]),
        // MIL-STD-2525C symbols (Android's core-symbols): the presets the web pre-rendered, milsymbol itself in JavaScriptCore for the
        // rest, and the SVG drawn by SwiftDraw (owner-approved, docs/IOS_PLAN.md §4).
        .target(
            name: "CoreSymbols",
            dependencies: [.product(name: "SwiftDraw", package: "SwiftDraw"), .product(name: "CoreJS", package: "EZPZCore")],
            resources: [.copy("Symbols")]),
        // The files exports are built on: the web's AMPS mission, a copy held to it byte for byte.
        .target(name: "CoreTemplates", resources: [.copy("Templates")]),
        .testTarget(
            name: "CoreTemplatesTests",
            dependencies: ["CoreTemplates", .product(name: "CoreTesting", package: "EZPZCore")]),
        .testTarget(
            name: "CoreSymbolsTests",
            dependencies: [
                "CoreSymbols", .product(name: "CoreJS", package: "EZPZCore"), .product(name: "CoreTesting", package: "EZPZCore"),
            ]),
        .testTarget(
            name: "CoreDatabaseTests",
            dependencies: [
                "CoreDatabase", .product(name: "GRDB", package: "GRDB.swift"), .product(name: "CoreSync", package: "EZPZCore"),
                .product(name: "CoreSyncTesting", package: "EZPZCore"), .product(name: "CoreTesting", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"), .product(name: "CoreNetwork", package: "EZPZCore"),
                .product(name: "CoreFormats", package: "EZPZCore"), .product(name: "CoreModel", package: "EZPZCore"), "CoreTemplates",
                .product(name: "CoreMissionPacks", package: "EZPZCore"), .product(name: "CoreMissionPacksTesting", package: "EZPZCore"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
