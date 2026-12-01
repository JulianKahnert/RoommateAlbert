/// Which device a photo shows, decided by a barcode or the printed serial number (ADR-004).
///
/// Similarity only picks candidates; this decides identity. It stays conservative about
/// `foreign`, because a rejected photo disappears from the queue while a wrong `probable` costs
/// the user one tap.
public enum MeterIdentification: Hashable, Sendable {
    /// A barcode or the printed serial number of exactly one device.
    case device(MeterDevice.ID, serialNumber: String)
    /// No known number, but numbers shaped like the serial of the device the photo looks like:
    /// possibly a new device after a swap nobody recorded, or a neighbour's meter of that model.
    /// Normalized, barcodes first; several when the photo shows more than one.
    case newDevice(serialNumbers: [String])
    /// A barcode shaped like a known serial number that belongs to no known device: another meter.
    case foreign(serialNumber: String)
    /// Nothing legible decides it.
    case unreadable

    /// Matches recognized text and barcodes against the serial numbers and barcodes of the devices.
    ///
    /// A barcode beats printed text; among printed matches the fewest OCR edits win, and a tie
    /// between two devices decides nothing. Without a match, numbers shaped like the serial of
    /// `lookalike`, the device the photo looks like, make it a ``newDevice(serialNumbers:)``; see
    /// ``newNumbers(texts:barcodes:lookalike:excluding:)``. Other unknown printed numbers never
    /// count: on a meter they are as often a type approval or a misread reading as another serial.
    /// `knownNumbers` are the numbers of devices not in `devices`, such as one removed before the
    /// photo was taken; they never count as new.
    public static func identify(
        texts: [RecognizedText],
        barcodes: [RecognizedBarcode],
        devices: [MeterDevice],
        lookalike: MeterDevice? = nil,
        excluding knownNumbers: [String] = []
    ) -> Self {
        let payloads = barcodes.map { SerialNumber.normalized($0.payload) }
        var matches: [(device: MeterDevice, cost: Int)] = []
        for device in devices {
            let keys = device.numbers.map(SerialNumber.normalized).filter { !$0.isEmpty }
            if payloads.contains(where: keys.contains) {
                matches.append((device, -1))
            } else if let serial = device.serialNumber,
                let cost = texts.compactMap({ SerialNumber.distance(of: serial, in: $0.string) }).min() {
                matches.append((device, cost))
            }
        }

        if let best = matches.map(\.cost).min() {
            let winners = matches.filter { $0.cost == best }
            guard winners.count == 1, let winner = winners.first?.device else { return .unreadable }
            return .device(winner.id, serialNumber: winner.serialNumber ?? winner.barcode ?? "")
        }

        if let lookalike {
            let known = knownNumbers + devices.flatMap(\.numbers)
            let numbers = newNumbers(texts: texts.map(\.string), barcodes: barcodes.map(\.payload), lookalike: lookalike, excluding: known)
            if !numbers.isEmpty {
                return .newDevice(serialNumbers: numbers)
            }
        }

        let shapes = Set(devices.compactMap { $0.serialNumber.map { shape(of: SerialNumber.normalized($0)) } })
        if let foreign = payloads.first(where: { shapes.contains(shape(of: $0)) }) {
            return .foreign(serialNumber: foreign)
        }
        return .unreadable
    }

    /// The numbers shaped like `lookalike`'s serial: barcode payloads and text lines whose letters
    /// and digits are one such number, none of `knownNumbers`, each once, barcodes first.
    ///
    /// Two rules keep the counter out, since drums read as `37265418` have the shape of the
    /// eight-digit serial `14305921` (measured on the example photos, 2026-10-05):
    /// - a whole line only: runs inside a longer line join into such numbers by chance
    /// - no line a value of `lookalike`'s display could be read off: there the shape tells nothing
    public static func newNumbers(texts: [String], barcodes: [String], lookalike: MeterDevice, excluding knownNumbers: [String]) -> [String] {
        guard let serial = lookalike.serialNumber.map(SerialNumber.normalized), !serial.isEmpty else { return [] }
        // Whether a line could show a value depends on its digits alone, never on the unit.
        let layout = DisplayLayout(integerDigits: lookalike.integerDigits, fractionDigits: lookalike.fractionDigits, scale: .kilowattHours)
        let lines = texts.filter { !DisplayReading.couldShow($0, layout: layout) }.map(SerialNumber.normalized)
        var numbers: [String] = []
        for number in barcodes.map(SerialNumber.normalized) + lines where shape(of: number) == shape(of: serial) {
            // Within OCR's tolerance of one already found, it is that number read again.
            let isKnown = (knownNumbers + numbers).contains { SerialNumber.distance(of: $0, in: number) != nil }
            if !isKnown {
                numbers.append(number)
            }
        }
        return numbers
    }

    // `4KRT0291756208` has the shape `9AAA9999999999`; a gateway ID like `EXQT0731946205` does not.
    private static func shape(of normalized: String) -> String {
        String(normalized.map { $0.isNumber ? "9" : "A" })
    }
}
