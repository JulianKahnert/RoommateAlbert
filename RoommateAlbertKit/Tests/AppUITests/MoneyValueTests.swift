@testable import AppUI
import Foundation
import Models
import Testing

struct MoneyValueTests {
    private let german = Locale(identifier: "de_DE")
    private let english = Locale(identifier: "en_US")

    @Test func parsesTheCurrencyUnitIntoMillionths() {
        #expect(MoneyValue.parse("0.3215", locale: english) == 321_500)
        #expect(MoneyValue.parse("12", locale: english) == 12_000_000)
        #expect(MoneyValue.parse(" 11.9 ", locale: english) == 11_900_000)
        #expect(MoneyValue.parse("0,3215", locale: german) == 321_500)
        #expect(MoneyValue.parse("0", locale: english) == 0)
    }

    @Test func roundsBeyondTheSixthDecimal() {
        #expect(MoneyValue.parse("0.0000004", locale: english) == 0)
        #expect(MoneyValue.parse("0.0000005", locale: english) == 1)
    }

    @Test func rejectsTextThatIsNoAmount() {
        #expect(MoneyValue.parse("", locale: english) == nil)
        #expect(MoneyValue.parse("abc", locale: english) == nil)
        #expect(MoneyValue.parse("-1", locale: english) == nil)
    }

    @Test func refusesGroupingAndTheOtherLocalesDecimalMark() {
        #expect(MoneyValue.parse("1,000", locale: english) == nil)
        #expect(MoneyValue.parse("0,32", locale: english) == nil)
        #expect(MoneyValue.parse("0.32", locale: german) == nil)
    }

    @Test func refusesAnAmountBeyondTheMaximum() {
        #expect(MoneyValue.parse("100000", locale: english) == Money.maximum)
        #expect(MoneyValue.parse("100000.000001", locale: english) == nil)
        #expect(MoneyValue.parse("99999999999999999999999", locale: english) == nil)
    }

    @Test func rendersAnAmountAsEditableText() {
        #expect(MoneyValue.text(321_500, locale: english) == "0.3215")
        #expect(MoneyValue.text(12_000_000, locale: english) == "12")
        #expect(MoneyValue.text(11_900_000, locale: german) == "11,9")
        #expect(MoneyValue.text(1_234_500_000, locale: english) == "1234.5")
        #expect(MoneyValue.text(0, locale: english) == "0")
    }

    @Test(arguments: [0, 1, 321_500, 11_900_000, 4_310_000, 99_999_999_999])
    func theTextParsesBackToTheSameAmount(amount: Int) {
        #expect(MoneyValue.parse(MoneyValue.text(amount, locale: english), locale: english) == amount)
        #expect(MoneyValue.parse(MoneyValue.text(amount, locale: german), locale: german) == amount)
    }

    @Test func formatsAnAmountInTheCurrencyOfTheRegion() {
        #expect(MoneyValue.formatted(320_000, locale: english) == "$0.32")
        #expect(MoneyValue.formatted(320_000, locale: german).contains("0,32"))
        #expect(MoneyValue.formatted(320_000, locale: german).contains("€"))
    }

    @Test func aUnitPriceShowsUpToFourDecimals() {
        #expect(MoneyValue.formatted(321_500, locale: english, fractionDigits: 2...4) == "$0.3215")
        #expect(MoneyValue.formatted(320_000, locale: english, fractionDigits: 2...4) == "$0.32")
        #expect(MoneyValue.formatted(321_500, locale: english) == "$0.32")
    }

    @Test func theCurrencyFollowsTheRegion() {
        #expect(MoneyValue.currencyCode(german) == "EUR")
        #expect(MoneyValue.currencyCode(english) == "USD")
        #expect(MoneyValue.currencyCode(Locale(identifier: "en_GB")) == "GBP")
    }

    @Test func aLocaleWithoutARegionFallsBackToEuro() {
        #expect(MoneyValue.currencyCode(Locale(identifier: "")) == "EUR")
        #expect(MoneyValue.currencySymbol(Locale(identifier: "en_001")) == "€")
    }

    @Test func theSymbolIsTheRegionsCurrencys() {
        #expect(MoneyValue.currencySymbol(english) == "$")
        #expect(MoneyValue.currencySymbol(german) == "€")
    }

    @Test func aTotalShowsTheDecimalsOfItsCurrency() {
        let yen = MoneyValue.formatted(1_234_000_000, locale: Locale(identifier: "ja_JP"))
        #expect(yen.hasSuffix("1,234"))
    }
}
