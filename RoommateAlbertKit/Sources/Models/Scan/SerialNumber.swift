/// Serial numbers as printed on a meter and as text recognition reads them.
public enum SerialNumber {
    /// The text with only uppercase ASCII letters and digits left.
    ///
    /// `6 HTL41 7788 2056` becomes `6HTL4177882056`.
    public static func normalized(_ string: String) -> String {
        String(string.uppercased().unicodeScalars.filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }.map(Character.init))
    }

    /// The fewest edits that turn the serial into some stretch of the text, or nil beyond the tolerance.
    ///
    /// Both sides are normalized first. The tolerance follows the serial's length:
    /// - under 6 characters: none, a short number would match too much by chance
    /// - 6 to 9 characters: one edit
    /// - 10 characters and more: two edits, since glare costs a digit or two on long numbers
    ///
    /// `0`/`O` and `1`/`I`/`L` count as the same character, the confusions Vision makes most.
    public static func distance(of serial: String, in text: String) -> Int? {
        match(of: serial, in: text)?.edits
    }

    /// Where the serial stands in the text: the matched stretch in indices of the normalized text,
    /// or nil beyond the tolerance of ``distance(of:in:)``.
    ///
    /// The stretch ends where the fewest edits do and is as long as the serial, cut at the text's start.
    public static func range(of serial: String, in text: String) -> Range<Int>? {
        match(of: serial, in: text).map { max(0, $0.end - normalized(serial).count)..<$0.end }
    }

    /// The fewest edits and the normalized index after the stretch they match: of equal neighbours the
    /// last, so a misread last character counts as substituted, not dropped (`14305925` keeps 8 of 8).
    private static func match(of serial: String, in text: String) -> (edits: Int, end: Int)? {
        let pattern = Array(normalized(serial))
        let text = Array(normalized(text))
        guard !pattern.isEmpty else { return nil }
        let tolerance: Int
        switch pattern.count {
        case ..<6: tolerance = 0
        case ..<10: tolerance = 1
        default: tolerance = 2
        }

        // Approximate substring matching (Sellers): the match may start and end anywhere in `text`.
        var previous = [Int](repeating: 0, count: text.count + 1)
        for (row, character) in pattern.enumerated() {
            var current = [row + 1] + [Int](repeating: 0, count: text.count)
            for column in text.indices {
                let substitution = previous[column] + (isSame(character, text[column]) ? 0 : 1)
                current[column + 1] = min(previous[column + 1] + 1, current[column] + 1, substitution)
            }
            previous = current
        }
        guard let first = previous.indices.min(by: { previous[$0] < previous[$1] }), previous[first] <= tolerance else { return nil }
        var end = first
        while end + 1 < previous.count, previous[end + 1] == previous[first] {
            end += 1
        }
        return (previous[first], end)
    }

    /// Whether the text is a piece of the serial: four characters at least, inside it but not all of it.
    ///
    /// Both sides are normalized. The scan checks it against the device's own numbers only: the
    /// model read `27003846` off `5TLM4127003846` on the upside-down IMG_5795 of fotos-b,
    /// while on IMG_5802 the heat meter's `3846` is its counter, a piece of another meter's number.
    /// Under four characters a run lies inside most serials by chance, and zeros alone are no
    /// piece: `0000` lies inside `100008027692`, and a counter at zero shows it.
    public static func isPart(_ text: String, of serial: String) -> Bool {
        let text = normalized(text)
        let serial = normalized(serial)
        return text.count >= 4 && text.contains { $0 != "0" } && text.count < serial.count && serial.contains(text)
    }

    private static func isSame(_ lhs: Character, _ rhs: Character) -> Bool {
        lhs == rhs || confusions.contains { $0.contains(lhs) && $0.contains(rhs) }
    }

    private static let confusions: [Set<Character>] = [["0", "O"], ["1", "I", "L"]]
}
