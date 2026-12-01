import Foundation
import TabularData

/// One row of the labels file: the ground truth for one example photo of the calibration folder.
///
/// The file is `labels.csv` next to the photos. Every row is checked by hand, so every row counts.
public struct GroundTruthLabel: Hashable, Sendable {
    public var file: String
    /// The meter's serial; `nil` when the photo shows no meter (`none` in the file) or no serial.
    public var serial: String?
    /// The OBIS code on the display, empty for meters with one register.
    ///
    /// Such as `1.8.0`.
    public var register: String?
    /// The display as read by a person, one character per drum or digit.
    ///
    /// Such as `43371.61?`, with `?` for an illegible drum. The decimal mark may be left out, as
    /// in `0004`: ``decimals`` places it.
    public var reading: String?
    /// How many characters of ``reading`` stand after the display's decimal mark, such as `3` for a
    /// `0004` showing 0.004 m³; `nil` without a reading.
    public var decimals: Int?
    /// The labeled value in the register's smallest unit, thousandths of the kWh or m³ it shows.
    ///
    /// Taken from the file rather than from `reading`, which can lack the decimal mark the
    /// display's unit implies (`0004` showing 0.004 m³). An illegible drum, `?`, counts as 0.
    public var value: Int?
    public var note: String?

    public init(
        file: String,
        serial: String? = nil,
        register: String? = nil,
        reading: String? = nil,
        decimals: Int? = nil,
        value: Int? = nil,
        note: String? = nil
    ) {
        self.file = file
        self.serial = serial
        self.register = register
        self.reading = reading
        self.decimals = decimals
        self.value = value
        self.note = note
    }

    /// The digits before and after the decimal mark: ``decimals`` after it, the rest of the reading
    /// before. A label built without ``decimals`` takes them from the reading's decimal mark.
    public var displayLayout: DisplayLayout? {
        guard let reading, !reading.isEmpty else { return nil }
        let parts = reading.split(separator: ".", omittingEmptySubsequences: false)
        // Every label shows kWh or m³, which read alike.
        guard let decimals else {
            return DisplayLayout(integerDigits: parts[0].count, fractionDigits: parts.count > 1 ? parts[1].count : 0, scale: .kilowattHours)
        }
        return DisplayLayout(integerDigits: parts.joined().count - decimals, fractionDigits: decimals, scale: .kilowattHours)
    }

    /// The value ``reading`` shows, its decimal mark placed as ``displayLayout`` places it; an
    /// illegible drum, `?`, counts as 0. `nil` without a reading or for one that is no number.
    public var shownValue: Int? {
        guard
            let reading,
            let layout = displayLayout,
            reading.count(where: { $0 == "." }) <= 1,
            let digits = Double(reading.filter { $0 != "." }.replacing("?", with: "0"))
        else { return nil }
        return layout.scale.storedValue(Decimal(digits) / pow(Decimal(10), layout.fractionDigits))
    }

    /// Reads the rows of a labels file.
    ///
    /// The header is `file,serial,register,reading,decimals,value,note`. Errors:
    /// - ``GroundTruthError/missingColumn(_:)``: a column is missing
    /// - ``GroundTruthError/invalidDecimals(file:)``: a row with a reading has no `decimals`, or
    ///   ones that do not fit the reading or its decimal mark
    /// - ``GroundTruthError/invalidValue(file:)``: a `value` is no number
    public static func parse(_ data: Data) throws -> [Self] {
        let columns = ["file", "serial", "register", "reading", "decimals", "value", "note"]
        // Every column is text: serials and readings are digit strings whose leading zeros matter.
        let frame = try DataFrame(csvData: data, types: Dictionary(uniqueKeysWithValues: columns.map { ($0, CSVType.string) }))
        for column in columns where !frame.columns.map(\.name).contains(column) {
            throw GroundTruthError.missingColumn(column)
        }
        return try frame.rows.compactMap { row in
            guard let file = row["file", String.self] else { return nil }
            var value: Int?
            if let text = row["value", String.self] {
                // The value column is a reading whose decimal mark is always written.
                guard let number = Self(file: file, reading: text).shownValue else { throw GroundTruthError.invalidValue(file: file) }
                value = number
            }
            let reading = row["reading", String.self]
            var decimals: Int?
            if let reading {
                // A decimal mark in the reading has to agree, so a typo in either column shows.
                let parts = reading.split(separator: ".", omittingEmptySubsequences: false)
                guard
                    let count = row["decimals", String.self].flatMap({ Int($0) }),
                    (0...parts.joined().count).contains(count),
                    parts.count == 1 || parts.count == 2 && parts[1].count == count
                else { throw GroundTruthError.invalidDecimals(file: file) }
                decimals = count
            }
            let serial = row["serial", String.self]
            return Self(
                file: file,
                serial: serial == "none" ? nil : serial,
                register: row["register", String.self],
                reading: reading,
                decimals: decimals,
                value: value,
                note: row["note", String.self]
            )
        }
    }
}

public enum GroundTruthError: Error, Hashable {
    case missingColumn(String)
    case invalidDecimals(file: String)
    case invalidValue(file: String)
}

/// How many digits a register's display shows before and after its decimal mark, and in which unit.
public struct DisplayLayout: Hashable, Sendable {
    public var integerDigits: Int
    public var fractionDigits: Int
    public var scale: DisplayScale

    public init(integerDigits: Int, fractionDigits: Int, scale: DisplayScale) {
        self.integerDigits = integerDigits
        self.fractionDigits = fractionDigits
        self.scale = scale
    }

    /// The stored value of one step of the last digit (``DisplayScale/resolution(fractionDigits:)``).
    public var resolution: Int {
        scale.resolution(fractionDigits: fractionDigits)
    }
}

/// How well a read value matches the labeled display, digit by digit.
public struct ReadingScore: Hashable, Sendable {
    public var correctDigits: Int
    /// Positions that count: every legible drum of the label, read or not.
    public var scoredDigits: Int
    public var confusions: [DigitConfusion]
    /// Whether the last legible drum was misread or missing, the half-turned drum's usual failure.
    public var lastDigitWrong: Bool

    public init(correctDigits: Int, scoredDigits: Int, confusions: [DigitConfusion], lastDigitWrong: Bool) {
        self.correctDigits = correctDigits
        self.scoredDigits = scoredDigits
        self.confusions = confusions
        self.lastDigitWrong = lastDigitWrong
    }

    /// Compares read digits with a label reading, drum by drum.
    ///
    /// `read` holds the digits of a ``DisplayReading``, `expected` a label reading like `43371.61?`.
    /// Zeros `read` has in front of every labeled digit do not count: a display that blanks leading
    /// zeros is labeled `0004`, and read with the device's five digits it is `00004`.
    public init(read: String?, expected: String) {
        let expected = Array(expected.filter { $0 != "." })
        var read = Array(read ?? "")
        let extra = read.count - expected.count
        if extra > 0, read.prefix(extra).allSatisfy({ $0 == "0" }) {
            read.removeFirst(extra)
        }
        var correct = 0
        var scored = 0
        var confusions: [DigitConfusion] = []
        var lastWrong = false
        for (index, digit) in expected.enumerated() where digit != "?" {
            scored += 1
            let readDigit = index < read.count ? read[index] : nil
            lastWrong = readDigit != digit
            if readDigit == digit {
                correct += 1
            } else if let readDigit {
                confusions.append(DigitConfusion(expected: digit, read: readDigit))
            }
        }
        self.init(correctDigits: correct, scoredDigits: scored, confusions: confusions, lastDigitWrong: lastWrong)
    }

    public var accuracy: Double {
        scoredDigits == 0 ? 0 : Double(correctDigits) / Double(scoredDigits)
    }
}

/// A drum read as another digit, such as a 6 read as 9.
public struct DigitConfusion: Hashable, Sendable {
    public var expected: Character
    public var read: Character

    public init(expected: Character, read: Character) {
        self.expected = expected
        self.read = read
    }
}
