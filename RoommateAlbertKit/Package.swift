// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "RoommateAlbertKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Models", targets: ["Models"]),
        .library(name: "PhotoLibrary", targets: ["PhotoLibrary"]),
        .library(name: "MeterRecognition", targets: ["MeterRecognition"]),
        .library(name: "RecognitionDemo", targets: ["RecognitionDemo"]),
        .library(name: "LegacyImport", targets: ["LegacyImport"]),
        .library(name: "AppUI", targets: ["AppUI"]),
        .library(name: "AppDiagnostics", targets: ["AppDiagnostics"]),
        .executable(name: "roommate-albert", targets: ["CLI"])
    ],
    // Exact pins so every checkout resolves the same macro revisions; Renovate bumps them.
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
        .package(url: "https://github.com/apple/swift-log", exact: "1.15.1"),
        .package(url: "https://github.com/AvdLee/Diagnostics", exact: "7.0.3"),
        .package(url: "https://github.com/pointfreeco/sqlite-data", exact: "1.12.0"),
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture", exact: "1.26.2"),
        // Transitive through TCA and SQLiteData already, but `Models` declares its ports with
        // `DependenciesMacros` and the tests need `DependenciesTestSupport` directly.
        .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.17.1"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.6"),
        // Build-tool plugin only: `swift package generate-documentation`. Ships in no product.
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", exact: "1.5.0")
    ],
    targets: [
        // The domain: tables, the migration, the ports, consumption and plausibility (ADR-002,
        // ADR-003). Every other target builds on it, so it knows no framework above SQLiteData.
        .target(
            name: "Models",
            dependencies: [
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "DependenciesMacros", package: "swift-dependencies"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "SQLiteData", package: "sqlite-data")
            ],
            swiftSettings: .standard
        ),
        // The only target that imports Photos: `PhotoLibraryClient.photoKit` and `.folder(_:)`.
        .target(
            name: "PhotoLibrary",
            dependencies: [
                "Models",
                .product(name: "Logging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        // The only target that imports Vision: `MeterRecognizer.vision`.
        .target(
            name: "MeterRecognition",
            dependencies: ["Models"],
            swiftSettings: .standard
        ),
        // `.demo` values of every port plus the `PreviewCatalog`, for previews, snapshots and
        // reducer tests. Its code is DEBUG-only, so a release build ships nothing from here.
        // No `resources:`: SwiftPM bundles them in every configuration, Release included.
        .target(
            name: "RecognitionDemo",
            dependencies: ["Models"],
            swiftSettings: .standard
        ),
        // Reads the old app's exports and writes through `Models` (ADR-006). Deletable: the app
        // and the CLI each know it at one place.
        .target(
            name: "LegacyImport",
            dependencies: [
                "Models",
                .product(name: "Logging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        // Reducers and views. Never a live port: `import Photos` or `import Vision` here is a
        // build error by construction (ADR-001, ADR-005). `LegacyImport` is imported by
        // `Settings/LegacyImportFeature.swift` alone, so deleting the import stays three edits.
        .target(
            name: "AppUI",
            dependencies: [
                "LegacyImport",
                "Models",
                "RecognitionDemo",
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "Logging", package: "swift-log")
            ],
            resources: [.process("Resources")],
            swiftSettings: .standard
        ),
        // Logging's two backends (OSLog and the Diagnostics log file) and the support report.
        // The only target that imports Diagnostics; the app bootstraps it, AppUI never sees it.
        .target(
            name: "AppDiagnostics",
            dependencies: [
                "Models",
                .product(name: "Diagnostics", package: "Diagnostics"),
                .product(name: "Logging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        // The second composition root: the same pipeline on the Mac, without UI and without TCA.
        .executableTarget(
            name: "CLI",
            dependencies: [
                "LegacyImport",
                "MeterRecognition",
                "Models",
                "PhotoLibrary",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        // Helpers shared by the test targets; never linked into the app or the CLI.
        .target(
            name: "TestSupport",
            dependencies: ["Models"],
            swiftSettings: .standard
        ),
        .testTarget(
            name: "ModelsTests",
            dependencies: [
                "Models",
                "TestSupport",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "InMemoryLogging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        .testTarget(
            name: "MeterRecognitionTests",
            dependencies: [
                "MeterRecognition",
                "PhotoLibrary",
                "TestSupport",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies")
            ],
            swiftSettings: .standard
        ),
        // Fixtures ship in the test bundle: Xcode Cloud runs tests without the checkout.
        .testTarget(
            name: "LegacyImportTests",
            dependencies: [
                "LegacyImport",
                "RecognitionDemo",
                "TestSupport",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "InMemoryLogging", package: "swift-log")
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: .standard
        ),
        .testTarget(
            name: "AppDiagnosticsTests",
            dependencies: [
                "AppDiagnostics",
                "TestSupport",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies")
            ],
            swiftSettings: .standard
        ),
        .testTarget(
            name: "AppUITests",
            dependencies: [
                "AppUI",
                "RecognitionDemo",
                "TestSupport",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "InMemoryLogging", package: "swift-log")
            ],
            swiftSettings: .standard
        ),
        // iOS only: the file is wrapped in `#if os(iOS)`, so `swift test` on the Mac compiles it
        // to nothing. Reference images are read by `#filePath`, hence the exclude.
        .testTarget(
            name: "AppUISnapshotTests",
            dependencies: [
                "AppUI",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ],
            exclude: ["__Snapshots__"],
            swiftSettings: .standard
        )
    ],
    swiftLanguageModes: [.v6]
)

extension [SwiftSetting] {
    /// One concurrency profile for every target (see jk:swift-concurrency). Default isolation
    /// stays `nonisolated`; UI types are annotated `@MainActor` explicitly.
    static var standard: [SwiftSetting] {
        [
            // SE-0461: `nonisolated async` inherits the caller's actor instead of
            // hopping to the global executor. Opt into background with `@concurrent`.
            .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            // SE-0470: a `@MainActor` type conforming to a non-isolated protocol
            // gets an inferred isolated conformance instead of an error.
            .enableUpcomingFeature("InferIsolatedConformances")
        ]
    }
}
