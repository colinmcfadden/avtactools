// swift-tools-version: 6.2
import PackageDescription

// The app's database: GRDB (owner-approved, docs/IOS_PLAN.md §4), the twin of Android's Room database. Its own package so the pure
// packages stay free of it; it builds and tests on the Mac like EZPZCore.
let package = Package(
    name: "EZPZData",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "CoreDatabase", targets: ["CoreDatabase"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
        .package(path: "../EZPZCore"),
    ],
    targets: [
        .target(
            name: "CoreDatabase",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"), .product(name: "CoreSync", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"),
            ]),
        .testTarget(
            name: "CoreDatabaseTests",
            dependencies: [
                "CoreDatabase", .product(name: "GRDB", package: "GRDB.swift"), .product(name: "CoreSync", package: "EZPZCore"),
                .product(name: "CoreSyncTesting", package: "EZPZCore"), .product(name: "CoreTesting", package: "EZPZCore"),
                .product(name: "CoreJS", package: "EZPZCore"), .product(name: "CoreNetwork", package: "EZPZCore"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
