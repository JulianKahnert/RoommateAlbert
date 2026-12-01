import SQLiteData

extension Database {
    /// The number of rows in each of this app's tables, by table name, for logs and the support
    /// report.
    ///
    /// Every table, so one a later migration adds shows up without a change here.
    public func rowCounts() throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for table in try appTableNames() {
            counts[table] = try Int.fetchOne(self, sql: "SELECT count(*) FROM \(table.quotedDatabaseIdentifier)") ?? 0
        }
        return counts
    }

    /// The tables the migrations created, without SQLite's and GRDB's own.
    func appTableNames() throws -> [String] {
        try String.fetchAll(
            self,
            sql: "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'"
        )
    }
}
