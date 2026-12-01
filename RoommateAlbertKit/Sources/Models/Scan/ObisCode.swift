/// OBIS register codes on an electronic meter's display, such as 1.8.0 for consumption.
public enum ObisCode {
    /// The energy register codes found in the texts, in the order Vision reported them.
    ///
    /// Only `1.8.x` (consumption) and `2.8.x` (feed-in): those are the registers a reading belongs
    /// to. Vision reads the dots as commas or colons now and then, so all three count as separators.
    public static func codes(in texts: [RecognizedText]) -> [String] {
        texts.flatMap { codes(in: $0.string) }
    }

    /// The first energy register code in the language model's answer, in `1.8.0` form; `nil` without one.
    ///
    /// Checked like a text line, see ``codes(in:)``: the answer is raw.
    public static func code(in answer: String) -> String? {
        codes(in: answer).first
    }

    private static func codes(in string: String) -> [String] {
        string.matches(of: /\b([12])[.,:]8[.,:]([0-9])\b/).map { "\($0.output.1).8.\($0.output.2)" }
    }
}
