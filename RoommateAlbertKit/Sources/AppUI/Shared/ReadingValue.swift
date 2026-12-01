import Foundation
import Models
import SwiftUI

/// Formats and parses readings as people read them off the meter's display; `DisplayScale` gives
/// the unit.
enum ReadingValue {
    /// The value typed in the display unit, in the smallest unit; `nil` for anything else.
    static func parse(_ text: String, scale: DisplayScale, locale: Locale) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // The lenient parser reads "1100,5" in English as 11005: a reading off by a factor of ten
        // is worse than a Save button that stays disabled, so grouping is refused.
        if let separator = locale.groupingSeparator, trimmed.contains(separator) {
            return nil
        }
        guard let decimal = try? Decimal(trimmed, format: .number.locale(locale)), decimal >= 0 else {
            return nil
        }
        return scale.storedValue(decimal)
    }

    /// How the display shows a value: the abbreviated unit and the display's decimal places.
    static func style(fractionDigits: Int) -> Measurement<Dimension>.FormatStyle {
        .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(fractionDigits)))
    }

    /// The value in the display unit without grouping, as a text field shows it for editing.
    static func text(_ value: Int, scale: DisplayScale, locale: Locale) -> String {
        scale.displayValue(value).formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...scale.maximumFractionDigits)))
    }
}

/// A reading in the display unit with as many decimals as the register's display has.
struct ReadingValueText: View {
    let value: Int
    let scale: DisplayScale
    let fractionDigits: Int

    var body: some View {
        Text(scale.measurement(value), format: ReadingValue.style(fractionDigits: fractionDigits))
            .monospacedDigit()
    }
}
