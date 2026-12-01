import Dependencies
import DependenciesTestSupport
import Models
import SQLiteData
import Testing

extension BaseSuite {
    @Suite struct RowCountsTests {
        @Dependency(\.defaultDatabase) var database

        @Test func countsTheRowsOfEveryTableButSQLitesAndGRDBs() async throws {
            try await database.write { db in
                try Meter.insert { ($0.name, $0.kind) } values: { ("Gas", Meter.Kind.gas) }.execute(db)
            }

            let counts = try await database.read { try $0.rowCounts() }

            #expect(counts["meters"] == 1)
            #expect(counts["readings"] == 0)
            #expect(counts.keys.contains { $0.hasPrefix("grdb_") || $0.hasPrefix("sqlite_") } == false)
        }
    }
}
