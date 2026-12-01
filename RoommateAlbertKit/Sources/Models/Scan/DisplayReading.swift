import CoreGraphics

/// A value read off a register's display: drums of a mechanical meter or the digits of an LCD.
public struct DisplayReading: Hashable, Sendable {
    /// The digits as read, integer part then fraction, without the decimal mark.
    ///
    /// Such as `00076243`, and shorter than the display when the fraction drums were not legible.
    public var digits: String
    /// The value in the register's smallest unit; unread fraction digits count as 0.
    ///
    /// The same unit as ``Reading/value``.
    public var value: Int

    public init(digits: String, value: Int) {
        self.digits = digits
        self.value = value
    }

    /// How a run of digits became a reading of the display, the most direct first.
    ///
    /// ``ReadingSelection`` weighs each kind differently.
    public enum Fit: Int, CaseIterable, Comparable, Hashable, Sendable {
        /// Every digit of the display.
        case complete
        /// The integer digits and part of the fraction.
        case partialFraction
        /// The integer digits alone.
        case wholeOnly
        /// Fewer digits than the display, filled with leading zeros: an LCD that blanks them, or the
        /// model that dropped them.
        case leadingZeros
        /// One `1` too many, dropped: the dark edge of a drum window, or a divider the model read.
        case extraOne
        /// A `1` between every two digits, dropped: the dividers between drum windows.
        case dividers
        /// Too many digits, cut to the display: the language model ran on into the next line.
        case truncated

        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// A reading in a line of recognized text.
    public struct Located: Hashable, Sendable {
        public var reading: DisplayReading
        public var fit: Fit
        public var text: RecognizedText
        /// The run of digits on the line the reading came from, integer and fraction digits joined.
        public var rawDigits: String

        public init(reading: DisplayReading, fit: Fit, text: RecognizedText, rawDigits: String) {
            self.reading = reading
            self.fit = fit
            self.text = text
            self.rawDigits = rawDigits
        }
    }

    /// Every reading the texts allow for the display, in the order of the texts; unranked.
    ///
    /// Lines that show one of `serialNumbers` are skipped: an eight-digit serial fits a 5 + 3 display.
    /// So are lines with more letters than digits: the maker's `42097 Solingen` fits five drums. A
    /// line that is a piece of a number stays: only the device's own number rules it out, which the
    /// reader knows (``SerialNumber/isPart(_:of:)``).
    public static func readings(in texts: [RecognizedText], layout: DisplayLayout, excluding serialNumbers: [String]) -> [Located] {
        let display = Display(layout)
        return texts
            .filter { text in !serialNumbers.contains { SerialNumber.distance(of: $0, in: text.string) != nil } }
            .filter { text in isMostlyDigits(text.string) }
            .flatMap { text in values(on: text.string, of: display).map { Located(reading: $0.reading, fit: $0.fit, text: text, rawDigits: $0.rawDigits) } }
    }

    /// Whether ``readings(in:layout:excluding:)`` would read a value of the display off `line`.
    static func couldShow(_ line: String, layout: DisplayLayout) -> Bool {
        isMostlyDigits(line) && !values(on: line, of: Display(layout)).isEmpty
    }

    private static func values(on line: String, of display: Display) -> [(reading: DisplayReading, fit: Fit, rawDigits: String)] {
        cleaned(line).matches(of: /([0-9]+)(?:[.,]([0-9]+))?/).flatMap { match in
            let integer = String(match.output.1)
            let fraction = match.output.2.map(String.init)
            return display.readings(integer: integer, fraction: fraction).map { ($0.reading, $0.fit, integer + (fraction ?? "")) }
        }
    }

    /// The readings in the texts that fit the display's digit layout, most likely first.
    ///
    /// See ``readings(in:layout:excluding:)``. Ranking: larger characters first, since drums and LCD
    /// digits are the biggest print on a meter, then the more direct ``Fit``.
    public static func candidates(in texts: [RecognizedText], layout: DisplayLayout, excluding serialNumbers: [String]) -> [DisplayReading] {
        var seen: Set<String> = []
        return readings(in: texts, layout: layout, excluding: serialNumbers)
            .sorted { ($1.text.characterSize, $0.fit) < ($0.text.characterSize, $1.fit) }
            .map(\.reading)
            .filter { seen.insert($0.digits).inserted }
    }

    /// The readings the language model's answer allows for the display, the most direct first.
    ///
    /// The answer is `whole.fraction` or a run of digits (``DisplayReadingStyle``). `paddedZeros`
    /// counts the zeros a reading put in front of a short answer, 0 where it read every digit;
    /// `rawDigits` are the answer's digits as given, whole and fraction joined, after a register
    /// code the reading left out.
    public static func readings(inAnswer answer: String, layout: DisplayLayout) -> [(reading: DisplayReading, fit: Fit, paddedZeros: Int, rawDigits: String)] {
        let parts = answer.split(separator: /[.,]/, maxSplits: 1, omittingEmptySubsequences: false)
        let asciiDigits = { (part: Substring) in String(part.filter { $0.isASCII && $0.isNumber }) }
        let whole = parts.first.map(asciiDigits) ?? ""
        let fraction = parts.count > 1 ? asciiDigits(parts[1]) : ""
        var seen: Set<String> = []
        return Display(layout)
            .answerReadings(whole: whole, fraction: fraction.isEmpty ? nil : fraction, hasDecimalMark: parts.count > 1)
            .filter { seen.insert($0.reading.digits).inserted }
            .map { ($0.reading, $0.fit, $0.paddedZeros, $0.rawDigits) }
    }

    // In this order:
    // - Vision's usual slips on digits become digits, Cyrillic look-alikes included
    // - a register code in front of the value goes: an LCD's `1.8.0 002868` reads as `180 002868`
    // - digits glued to a letter go: `M24`, `SD87` are markings, never drums
    // - spaces between digits go: drums read as `4 3 3 7 1`
    private static func cleaned(_ string: String) -> String {
        let mapped = String(string.map { character in lookalikes.first { $0.characters.contains(character) }?.digit ?? character })
        return mapped
            .replacing(/^\s*[12][.,:]?8[.,:]?[0-9]\s+(?=[0-9])/, with: "")
            .replacing(/([A-Za-z])[0-9]+/) { $0.output.1 }
            .replacing(/([0-9])\s+(?=[0-9])/) { $0.output.1 }
    }

    // A look-alike is a digit beside a digit and a letter elsewhere: `O16 4l3 kWh` is a display,
    // `47306 Olmenkamp, Tel. 0 5 5118` an address.
    private static func isMostlyDigits(_ string: String) -> Bool {
        let characters = Array(string)
        var digits = 0
        var letters = 0
        for (index, character) in characters.enumerated() {
            let besideDigit = [index - 1, index + 1].contains { characters.indices.contains($0) && characters[$0].isNumber }
            if character.isNumber || besideDigit && lookalikes.contains(where: { $0.characters.contains(character) }) {
                digits += 1
            } else if character.isLetter {
                letters += 1
            }
        }
        return digits > letters
    }

    /// Vision's usual slips on digits, Cyrillic look-alikes included, with the digit each stands for.
    private static let lookalikes: [(characters: String, digit: Character)] = [("OoQDОоÕ", "0"), ("Il|", "1"), ("зЗ", "3"), ("б", "6")]
}

extension RecognizedText {
    /// The height of the line's characters: rotated text has a tall, narrow box, so the smaller side.
    var characterSize: Double {
        min(boundingBox.width, boundingBox.height)
    }
}

private struct Display {
    var integerDigits: Int
    var fractionDigits: Int
    var scale: DisplayScale

    init(_ layout: DisplayLayout) {
        integerDigits = layout.integerDigits
        fractionDigits = layout.fractionDigits
        scale = layout.scale
    }

    /// Every reading a run of digits in recognized text can stand for.
    func readings(integer: String, fraction: String?) -> [(reading: DisplayReading, fit: DisplayReading.Fit)] {
        var readings = [readAsIs(integer: integer, fraction: fraction)].compactMap(\.self)
        // The dark edge of a drum window often reads as a `1` in front of the first drum.
        if integer.hasPrefix("1"), let reading = readAsIs(integer: String(integer.dropFirst()), fraction: fraction) {
            readings.append((reading.reading, .extraOne))
        }
        if fraction == nil, let drums = Self.withoutDividers(integer), let reading = readAsIs(integer: drums, fraction: nil) {
            readings.append((reading.reading, .dividers))
        }
        return readings
    }

    /// Every reading the language model's answer can stand for, with the zeros it put in front and
    /// the digits it was read from.
    ///
    /// With `hasDecimalMark` the answer's whole part fills the integer digits (`43368.` stays
    /// 43368); without it the run fills the whole display (`43368` may be 00043.368).
    func answerReadings(whole: String, fraction: String?, hasDecimalMark: Bool) -> [(reading: DisplayReading, fit: DisplayReading.Fit, paddedZeros: Int, rawDigits: String)] {
        let width = hasDecimalMark ? integerDigits : integerDigits + fractionDigits
        let answered = whole + (fraction ?? "")
        var readings = [readAsIs(integer: whole, fraction: fraction)].compactMap(\.self).map { ($0.reading, $0.fit, 0, answered) }
        // Recorded on IMG_5816 of fotos-b: `3626` for the LCD's `003620`.
        if let padded = filled(whole, fraction: fraction, to: width), padded.zeros > 0 {
            readings.append((padded.reading, .leadingZeros, padded.zeros, answered))
        }
        // The model reads a divider as a digit anywhere in the row, not only in front of it.
        for index in whole.indices where whole[index] == "1" {
            var shorter = whole
            shorter.remove(at: index)
            if let reading = readAsIs(integer: shorter, fraction: fraction) {
                readings.append((reading.reading, .extraOne, 0, answered))
            }
        }
        if let fraction, whole.count == integerDigits, fraction.count > fractionDigits,
            let reading = reading(integer: whole, fraction: String(fraction.prefix(fractionDigits)), fit: .truncated) {
            readings.append((reading.reading, reading.fit, 0, answered))
        }
        if fraction == nil, whole.count > integerDigits + fractionDigits,
            let reading = reading(integer: String(whole.prefix(integerDigits)), fraction: String(whole.dropFirst(integerDigits).prefix(fractionDigits)), fit: .truncated) {
            readings.append((reading.reading, reading.fit, 0, answered))
        }
        // The model runs an LCD's register code into the value, `1.8.0 000000` as `1800000` on
        // IMG_5787 of fotos-b: the code `DisplayReading.cleaned` drops from text lines, digits only.
        // The digits after the code are what it read, so it and the text line back each other.
        if let code = whole.prefixMatch(of: /[12]8[0-9]/) {
            let rest = String(whole[code.range.upperBound...])
            if let filled = filled(rest, fraction: fraction, to: width) {
                readings.append((filled.reading, .truncated, filled.zeros, rest + (fraction ?? "")))
            }
        }
        return readings
    }

    /// `digits` with zeros in front up to `width`, and how many it took; `nil` for an empty or longer run.
    private func filled(_ digits: String, fraction: String?, to width: Int) -> (reading: DisplayReading, zeros: Int)? {
        let zeros = width - digits.count
        guard !digits.isEmpty, zeros >= 0 else { return nil }
        return readAsIs(integer: String(repeating: "0", count: zeros) + digits, fraction: fraction).map { ($0.reading, zeros) }
    }

    private func readAsIs(integer: String, fraction: String?) -> (reading: DisplayReading, fit: DisplayReading.Fit)? {
        if let fraction {
            guard integer.count == integerDigits else { return nil }
            guard fractionDigits > 0 else { return reading(integer: integer, fraction: "", fit: .wholeOnly) }
            guard fraction.count <= fractionDigits else { return nil }
            return reading(integer: integer, fraction: fraction, fit: fraction.count == fractionDigits ? .complete : .partialFraction)
        }
        let split = (integer: String(integer.prefix(integerDigits)), fraction: String(integer.dropFirst(integerDigits)))
        if integer.count == integerDigits + fractionDigits {
            return reading(integer: split.integer, fraction: split.fraction, fit: .complete)
        }
        if integer.count == integerDigits {
            return reading(integer: integer, fraction: "", fit: .wholeOnly)
        }
        // The last red drums are often lost, and a lost decimal mark with them.
        if integer.count > integerDigits, integer.count < integerDigits + fractionDigits {
            return reading(integer: split.integer, fraction: split.fraction, fit: .partialFraction)
        }
        return nil
    }

    private func reading(integer: String, fraction: String, fit: DisplayReading.Fit) -> (reading: DisplayReading, fit: DisplayReading.Fit)? {
        guard let whole = Int(integer), let value = scale.value(whole: whole, fraction: fraction) else { return nil }
        return (DisplayReading(digits: integer + fraction, value: value), fit)
    }

    /// `010101519171613` without its dividers: `00059763`, every other digit a `1` between drums.
    private static func withoutDividers(_ run: String) -> String? {
        let characters = Array(run)
        guard characters.count >= 5, characters.count.isMultiple(of: 2) == false,
            stride(from: 1, to: characters.count, by: 2).allSatisfy({ characters[$0] == "1" })
        else { return nil }
        return String(stride(from: 0, to: characters.count, by: 2).map { characters[$0] })
    }
}
