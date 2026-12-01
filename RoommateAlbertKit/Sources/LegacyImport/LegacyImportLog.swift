import Logging

/// Where the import logs; a test binds a logger that records.
///
/// Read once per run and passed on: database closures run outside the task that bound it.
enum LegacyImportLog {
    @TaskLocal static var logger = Logger(label: "LegacyImport")
}

/// The error's description and its localized one, for the metadata of a failure's log line.
func errorMetadata(_ error: any Error) -> Logger.Metadata {
    ["description": "\(String(describing: error))", "localizedDescription": "\(error.localizedDescription)"]
}
