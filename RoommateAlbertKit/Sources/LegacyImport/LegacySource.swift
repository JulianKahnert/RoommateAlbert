import Foundation

/// One of the old app's formats, read into a ``LegacyExport``.
///
/// Every format yields the same intermediate values, so the mapping onto the new model exists once,
/// in ``LegacyImporter`` (ADR-006).
public protocol LegacySource: Sendable {
    func read() throws -> LegacyExport
}

/// Why an export could not be read.
public enum LegacyImportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file or folder is none of the formats the old app wrote.
    case unsupportedFormat(path: String)
    /// The meters or tariffs file of an export folder, picked alone: it holds no readings.
    case partOfFolderExport(path: String)
    /// A CSV line without five fields, a date in none of the three spellings, or no number.
    case malformedCSVLine(number: Int, line: String)
    /// A Core Data row that lacks a value the old app always wrote.
    case incompleteRecord(table: String, primaryKey: Int)
    /// A meter unit other than `kwh` or `m3`.
    case unknownUnit(String)

    public var description: String {
        switch self {
        case let .unsupportedFormat(path):
            return "\(path) is no export of the old app (JSON backup, export folder or its datapoints file, CSV file or private.sqlite)"

        case let .partOfFolderExport(path):
            return "\(path) holds only the meters or tariffs of an export folder: import the whole folder, its RoommateAlbert-datapoints.json or a JSON backup"

        case let .malformedCSVLine(number, line):
            return "CSV line \(number) is not id,date,type,value,comment: \(line)"

        case let .incompleteRecord(table, primaryKey):
            return "Row \(primaryKey) of \(table) lacks a required value"

        case let .unknownUnit(unit):
            return "Unknown meter unit \(unit)"
        }
    }
}
