import Dependencies
import DependenciesTestSupport
import Foundation
import InMemoryLogging
import Logging
@testable import Models
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct BackupLogTests {
        @Test(.dependencies {
            $0.date.now = .utc(2025, 7, 10)
            $0.timeZone = .gmt
        })
        func creatingABackupLogsItsPathAndSize() async throws {
            let (backup, entries) = try await capturingBackupLog {
                try await BackupClient.liveValue.create()
            }

            let created = try #require(entries.first { $0.message == "Created a backup" })
            #expect(created.level == .info)
            #expect(created.metadata["path"] == "\(backup.path(percentEncoded: false))")
            #expect(created.metadata["size"].map { "\($0)" }?.isEmpty == false)
            #expect(created.metadata["duration"] != nil)
        }

        @Test func aFailedImportLogsTheError() async throws {
            let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite")
            try Data("no database".utf8).write(to: file)

            let (_, entries) = await capturingBackupLog {
                await #expect(throws: BackupError.notABackup) {
                    try await BackupClient.liveValue.importFile(file)
                }
            }

            #expect(entries.first?.message == "Importing a backup")
            #expect(entries.first?.metadata["path"] == "\(file.path(percentEncoded: false))")
            let failure = try #require(entries.last)
            #expect(failure.level == .error)
            #expect(failure.message == "Importing a backup failed")
            #expect(failure.error as? BackupError == .notABackup)
        }
    }
}

/// Runs `operation` with `BackupClient` logging into memory, and returns what it logged.
private func capturingBackupLog<T>(_ operation: () async throws -> T) async rethrows -> (T, [InMemoryLogHandler.Entry]) {
    let handler = InMemoryLogHandler()
    var logger = Logger(label: "Backup") { _ in handler }
    logger.logLevel = .debug
    let result = try await BackupLog.$logger.withValue(logger) {
        try await operation()
    }
    return (result, handler.entries)
}
