// swift-tools-version: 6.2
// The pure modules of the iOS app (docs/IOS_PLAN.md §5): Foundation only, so they build for macOS too and their tests run with
// `swift test` on the Mac, held to the same contracts/fixtures as the web and Android.

import PackageDescription

let package = Package(
    name: "EZPZCore",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "CoreJS", targets: ["CoreJS"]),
        .library(name: "CoreModel", targets: ["CoreModel"]),
        .library(name: "CoreGeo", targets: ["CoreGeo"]),
        .library(name: "CorePlanning", targets: ["CorePlanning"]),
        .library(name: "CoreMap", targets: ["CoreMap"]),
        .library(name: "DesignTokens", targets: ["DesignTokens"]),
        .library(name: "CoreNetwork", targets: ["CoreNetwork"]),
        .library(name: "CoreSync", targets: ["CoreSync"]),
        .library(name: "CoreAuth", targets: ["CoreAuth"]),
        .library(name: "CoreDocuments", targets: ["CoreDocuments"]),
        .library(name: "CoreFormats", targets: ["CoreFormats"]),
        .library(name: "ForeFlight", targets: ["ForeFlight"]),
        .library(name: "CoreMissionPacks", targets: ["CoreMissionPacks"]),
        .library(name: "CoreTesting", targets: ["CoreTesting"]),
        .library(name: "CoreSyncTesting", targets: ["CoreSyncTesting"]),
        .library(name: "CoreMissionPacksTesting", targets: ["CoreMissionPacksTesting"]),
    ],
    dependencies: [
        // Zip for `.msnx`, KMZ and content packs, on the plan's owner-approved list (docs/IOS_PLAN.md §4): pure Swift over Foundation,
        // so the pure modules still build and test on the Mac. One exact version.
        .package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.21")
    ],
    targets: [
        // What JavaScript does that every port has to do the same way: JSON as the web keeps it, its numbers' text, `Number()`,
        // `trim`, `Math.round`, `toFixed`, the order of an object's keys.
        .target(name: "CoreJS"),
        // Android's core-model: the domain types in the web's saved-JSON shape and what can be done to them.
        .target(name: "CoreModel", dependencies: ["CoreJS"]),
        // Android's core-geo: MGRS both ways, the grid over the map, reading what is typed as a place, sharing a grid.
        .target(name: "CoreGeo", dependencies: ["CoreModel", "CoreJS"]),
        // Android's core-planning: aircraft geometry, capacity, separation, the graphics' placement, routes planned, backstops.
        .target(name: "CorePlanning", dependencies: ["CoreModel", "CoreGeo", "CoreJS"]),
        // The map's plain arithmetic from android/feature-map: the base maps and their style documents, the camera and the readout,
        // the projection, and the MGRS grid fitted to what shows. Plain code, so it is tested on the Mac; FeatureMap draws it with MapLibre.
        .target(name: "CoreMap", dependencies: ["CoreGeo", "CoreModel", "CorePlanning", "CoreJS", "CoreFormats"]),
        // The design tokens, generated from contracts/tokens/tokens.json by contracts/scripts/tokens.py (as Android's Tokens.kt):
        // plain numbers, so the palettes are held to WCAG here on the Mac.
        .target(name: "DesignTokens"),
        // Android's core-network: one transport for every call (`ApiClient`), the session behind it with its refresh rules, the
        // priority gate, typed failures, the server's bodies and the routes the app calls, as in contracts/openapi.yaml.
        .target(name: "CoreNetwork", dependencies: ["CoreJS"]),
        // Android's core-sync: the outbox, a push in order, a pull by cursor, conflicts kept side by side. Its store is a protocol;
        // EZPZData's GRDB store is Room's twin.
        .target(name: "CoreSync", dependencies: ["CoreNetwork", "CoreJS"]),
        // The sign-in flow as plain logic (android/feature-auth's view models and checks) and the shell's gate rules, so `swift test`
        // holds them; FeatureAuth in EZPZFeatures draws them.
        .target(name: "CoreAuth", dependencies: ["CoreNetwork", "CoreSync"]),
        // Android's core-data documents, as plain code over CoreSync: the open LZ/PZ and its undo and autosave, the repository of
        // LZ/PZ records, the open set, analysis, weather and the aircraft profiles, so `swift test` holds them; the screens draw them.
        .target(
            name: "CoreDocuments",
            dependencies: [
                "CoreSync", "CoreNetwork", "CoreModel", "CoreGeo", "CorePlanning", "CoreMap", "CoreJS", "CoreFormats", "ForeFlight",
                "CoreMissionPacks",
            ]),
        // Android's core-formats: AMPS `.msnx` read, written and edited in place, `.LPS` and `.ths` read by our own SQLite reader, the
        // `.ths` export's rows, what a file is by its content, and a route handed to other apps as GPX or Garmin FPL. Every file is
        // hostile input.
        .target(
            name: "CoreFormats",
            dependencies: ["CoreModel", "CorePlanning", "CoreGeo", "CoreJS", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        // Sending to ForeFlight (docs/IOS_PLAN.md §3): the mission's layers as KML, its places as user waypoints and the content pack
        // that carries them, the web's feature/foreflight/ held byte for byte to contracts/fixtures/foreflight/.
        .target(
            name: "ForeFlight",
            dependencies: ["CoreModel", "CoreGeo", "CorePlanning", "CoreJS", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        // Mission packs (docs/MISSION_PACKS.md; Android's core-missionpacks): the web's feature/missionPacks ported file by file, then the
        // client that keeps an open pack in step with the server and the engine over every pack the device works on.
        .target(name: "CoreMissionPacks", dependencies: ["CoreNetwork", "CoreModel", "CorePlanning", "CoreJS"]),
        // Reads contracts/fixtures and compares JSON with a tolerance, and starts the real Flask server for the live tests. Test
        // support only.
        .target(name: "CoreTesting", dependencies: ["CoreJS"]),
        // The sync scenarios as plain functions, the fake server and a device: run on the fake, the real server and every store.
        .target(name: "CoreSyncTesting", dependencies: ["CoreSync", "CoreNetwork", "CoreJS", "CoreTesting"]),
        // A pack server in memory, people's devices and the scenarios between them, run on the fake, the real server and every store.
        .target(
            name: "CoreMissionPacksTesting",
            dependencies: ["CoreMissionPacks", "CoreNetwork", "CoreModel", "CoreJS", "CoreSyncTesting", "CoreTesting"]),
        .testTarget(name: "CoreJSTests", dependencies: ["CoreJS", "CoreTesting"]),
        .testTarget(name: "CoreModelTests", dependencies: ["CoreModel", "CoreJS", "CoreTesting"]),
        .testTarget(name: "CoreGeoTests", dependencies: ["CoreGeo", "CoreModel", "CoreJS", "CoreTesting"]),
        .testTarget(name: "CoreMapTests", dependencies: ["CoreMap", "CoreGeo", "CoreModel", "CorePlanning", "CoreJS", "CoreTesting"]),
        .testTarget(name: "DesignTokensTests", dependencies: ["DesignTokens"]),
        .testTarget(
            name: "ForeFlightTests",
            dependencies: ["ForeFlight", "CoreModel", "CoreJS", "CoreTesting", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "CoreNetworkTests", dependencies: ["CoreNetwork", "CoreJS", "CoreTesting"]),
        .testTarget(name: "CoreSyncTests", dependencies: ["CoreSync", "CoreSyncTesting", "CoreNetwork", "CoreJS", "CoreTesting"]),
        .testTarget(
            name: "CoreMissionPacksTests",
            dependencies: [
                "CoreMissionPacks", "CoreMissionPacksTesting", "CoreNetwork", "CoreModel", "CoreJS", "CoreSyncTesting", "CoreTesting",
            ]),
        .testTarget(name: "CoreAuthTests", dependencies: ["CoreAuth", "CoreNetwork", "CoreSync", "CoreTesting"]),
        .testTarget(
            name: "CoreDocumentsTests",
            dependencies: [
                "CoreDocuments", "CoreSync", "CoreNetwork", "CoreModel", "CoreJS", "CoreTesting", "CoreFormats", "ForeFlight",
                "CoreMissionPacks", "CoreMissionPacksTesting", "CoreSyncTesting",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]),
        .testTarget(
            name: "CoreFormatsTests",
            dependencies: [
                "CoreFormats", "CoreModel", "CorePlanning", "CoreJS", "CoreTesting",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]),
        .testTarget(name: "CorePlanningTests", dependencies: ["CorePlanning", "CoreGeo", "CoreModel", "CoreJS", "CoreTesting"]),
    ],
    swiftLanguageModes: [.v6]
)
