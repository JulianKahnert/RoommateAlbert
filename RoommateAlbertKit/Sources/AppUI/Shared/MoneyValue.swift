import Foundation
import Models
import SwiftUI

/// Converts between an amount of money and what people type and read.
///
/// Amounts are integers in millionths of the currency unit (``Money``). The currency is the one of
/// the device's region, as in the previous version; no amount is stored with one.
enum MoneyValue {
    /// The ISO code of the currency of `locale`'s region, EUR where it names none.
    static func currencyCode(_ locale: Locale) -> String {
        locale.currency?.identifier ?? "EUR"
    }

    /// The symbol of ``currencyCode(_:)``, such as "€", also where `locale` names no currency and
    /// its own symbol is the placeholder "¤".
    static func currencySymbol(_ locale: Locale) -> String {
        var components = Locale.Components(locale: locale)
        components.currency = Locale.Currency(currencyCode(locale))
        return Locale(components: components).currencySymbol ?? currencyCode(locale)
    }

    /// The amount typed in the currency unit, in millionths; `nil` for anything else, a negative
    /// amount or one beyond `maximum`.
    static func parse(_ text: String, locale: Locale, maximum: Int = Money.maximum) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // As with readings: the lenient parser reads "1,5" in English as 15, so grouping is refused.
        if let separator = locale.groupingSeparator, trimmed.contains(separator) {
            return nil
        }
        guard let decimal = try? Decimal(trimmed, format: .number.locale(locale)), decimal >= 0 else {
            return nil
        }
        var scaled = decimal * Decimal(Money.scale)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded <= Decimal(maximum) else { return nil }
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// The amount in the currency unit without grouping, as a text field shows it for editing.
    static func text(_ amount: Int, locale: Locale) -> String {
        (Decimal(amount) / Decimal(Money.scale)).formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...6)))
    }

    /// The amount as currency, such as "€0.32", with the currency's own decimals, none for yen;
    /// `fractionDigits` bounds them instead.
    static func formatted(_ amount: Int, locale: Locale, fractionDigits: ClosedRange<Int>? = nil) -> String {
        let value = Decimal(amount) / Decimal(Money.scale)
        let style: Decimal.FormatStyle.Currency = .currency(code: currencyCode(locale)).locale(locale)
        guard let fractionDigits else { return value.formatted(style) }
        return value.formatted(style.precision(.fractionLength(fractionDigits)))
    }
}

/// An amount in the currency of the device's region, in digits of one width so columns line up.
struct MoneyText: View {
    let amount: Int
    /// `nil` shows the currency's own decimals; a price per unit shows up to four (`2...4`).
    var fractionDigits: ClosedRange<Int>?
    @Environment(\.locale) private var locale

    var body: some View {
        Text(verbatim: MoneyValue.formatted(amount, locale: locale, fractionDigits: fractionDigits))
            .monospacedDigit()
    }
}
