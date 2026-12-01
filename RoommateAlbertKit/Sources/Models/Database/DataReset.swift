import SQLiteData

extension Database {
    /// Deletes every row of every table of this app; the tables and the applied migrations stay.
    ///
    /// Every table, so one a later migration adds is emptied without a change here. Rows of synced
    /// tables leave through the sync engine's triggers, as any other delete does.
    public func deleteAllData() throws {
        for table in try appTableNames() {
            try execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
        }
    }
}
