import Dependencies
import Foundation
import Logging

/// The old app's CSV: `id,date,type,value,comment`, datapoints only, no photos.
///
/// Reads what the old importer read: dates in ISO 8601, `yyyy-MM-dd` or `dd.MM.yyyy` (midnight in
/// the device's time zone), and rows without an ID. The header line is skipped whatever it says.
public struct CSVSource: LegacySource {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() throws -> LegacyExport {
        @Dependency(\.timeZone) var timeZone
        let content = try String(contentsOf: url, encoding: .utf8)
        let dates = DateSpellings(timeZone: timeZone)
        var datapoints: [LegacyDatapoint] = []
        var emptyLines = 0
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated().dropFirst() {
            guard !line.isEmpty else {
                emptyLines += 1
                continue
            }
            let fields = Self.fields(of: line)
            guard
                fields.count == 5,
                !fields[2].isEmpty,
                let date = dates.date(from: fields[1]),
                let value = Double(fields[3])
            else { throw LegacyImportError.malformedCSVLine(number: index + 1, line: String(line)) }
            datapoints.append(LegacyDatapoint(id: UUID(uuidString: fields[0]), consumptionType: fields[2], date: date, value: value, comment: fields[4]))
        }
        LegacyImportLog.logger.info(
            "Read the CSV file",
            metadata: [
                "path": "\(url.path(percentEncoded: false))",
                "header": "\(lines.first ?? "")",
                "lines": "\(lines.count)",
                "emptyLines": "\(emptyLines)",
                "datapoints": "\(datapoints.count)",
                "datapointsWithoutID": "\(datapoints.count { $0.id == nil })"
            ]
        )
        return LegacyExport(datapoints: datapoints)
    }

    // Hand-rolled: TabularData keys column types by header name, which varies between old files.
    // The old export quotes a field containing a comma or a quote and doubles inner quotes.
    private static func fields(of line: Substring) -> [String] {
        var fields: [String] = []
        var field = ""
        var isQuoted = false
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if isQuoted, character == "\"" {
                if index + 1 < characters.count, characters[index + 1] == "\"" {
                    field.append("\"")
                    index += 1
                } else {
                    isQuoted = false
                }
            } else if character == "\"" {
                isQuoted = true
            } else if character == ",", !isQuoted {
                fields.append(field)
                field = ""
            } else {
                field.append(character)
            }
            index += 1
        }
        fields.append(field)
        return fields
    }
}

/// The three date spellings the old importer tried, in its order.
private struct DateSpellings {
    let iso8601 = ISO8601DateFormatter()
    let dayFormatters: [DateFormatter]

    init(timeZone: TimeZone) {
        dayFormatters = ["yyyy-MM-dd", "dd.MM.yyyy"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter
        }
    }

    func date(from string: String) -> Date? {
        iso8601.date(from: string) ?? dayFormatters.lazy.compactMap { $0.date(from: string) }.first
    }
}
