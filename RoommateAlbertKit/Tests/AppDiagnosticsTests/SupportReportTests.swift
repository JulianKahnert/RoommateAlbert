@testable import AppDiagnostics
import Dependencies
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing

@Suite struct SupportReportTests {
    @Test func namesVersionEnvironmentRowsAndThePreviousStore() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        FileManager.default.createFile(atPath: folder.appending(path: "private.sqlite").path(percentEncoded: false), contents: Data())

        let diagnostics = try await withDependencies {
            $0.uuid = .incrementing
            try $0.bootstrapDatabase(at: folder.appending(path: "RoommateAlbert.sqlite").path(percentEncoded: false))
        } operation: {
            @Dependency(\.defaultDatabase) var database
            try await database.write { db in
                try Meter.insert { ($0.name, $0.kind) } values: { ("Gas", Meter.Kind.gas) }.execute(db)
            }
            return await AppChapter(version: "2.0.0", build: "7", environment: .testFlight, applicationSupport: folder).diagnostics()
        }

        #expect(diagnostics["Version"] == "2.0.0 (7)")
        #expect(diagnostics["Build Environment"] == "TestFlight")
        #expect(diagnostics["Rows: meters"] == "1")
        #expect(diagnostics["Rows: readings"] == "0")
        #expect(diagnostics["Previous Version Store"] == "present")
        #expect(diagnostics["Database Size"]?.isEmpty == false)
        #expect(diagnostics.keys.contains { $0.hasPrefix("Rows: grdb") } == false)
    }

    @Test func aMissingPreviousStoreSaysSo() async throws {
        let diagnostics = try await withDependencies {
            try $0.bootstrapDatabase(at: ":memory:")
        } operation: {
            await AppChapter(version: "2.0.0", build: "7", environment: .appStore, applicationSupport: .temporaryDirectory.appending(path: UUID().uuidString))
                .diagnostics()
        }

        #expect(diagnostics["Previous Version Store"] == "absent")
    }

    @Test func theLegacyImportRevisionIsNoneUntilAnImportStoredOne() async throws {
        let defaults = try #require(UserDefaults(suiteName: "SupportReportTests-\(UUID().uuidString)"))
        let report = { () async throws -> String? in
            try await withDependencies {
                $0.defaultAppStorage = defaults
                try $0.bootstrapDatabase(at: ":memory:")
            } operation: {
                await AppChapter(version: "2.0.0", build: "7", environment: .appStore, applicationSupport: .temporaryDirectory.appending(path: UUID().uuidString))
                    .diagnostics()["Legacy Import Revision"]
            }
        }

        #expect(try await report() == "none")
        defaults.set(2, forKey: "legacyImportRevision")
        #expect(try await report() == "2")
    }

    @Test func theDatabaseSizeCountsTheWriteAheadLog() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let (reported, main, wal) = try await withDependencies {
            // In tests SQLiteData opens a temporary pool and ignores the path.
            try $0.bootstrapDatabase(at: folder.appending(path: "RoommateAlbert.sqlite").path(percentEncoded: false))
        } operation: {
            @Dependency(\.defaultDatabase) var database
            let path = database.path
            let diagnostics = await AppChapter(version: "2.0.0", build: "7", environment: .appStore, applicationSupport: folder).diagnostics()
            // Measured while the database is still open: closing it checkpoints the log away.
            let main = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64 ?? 0
            let wal = try FileManager.default.attributesOfItem(atPath: path + "-wal")[.size] as? Int64 ?? 0
            return (diagnostics["Database Size"], main, wal)
        }

        try #require(wal > 0)
        #expect(reported == (main + wal).formatted(.byteCount(style: .file)))
    }
}
