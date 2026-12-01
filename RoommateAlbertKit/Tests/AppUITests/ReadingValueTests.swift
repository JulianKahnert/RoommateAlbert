@testable import AppUI
import Foundation
import Models
import Testing

struct ReadingValueTests {
    private let german = Locale(identifier: "de_DE")
    private let english = Locale(identifier: "en_US")

    @Test func parsesTheDisplayUnitIntoTheSmallestUnit() {
        #expect(ReadingValue.parse("12345,6", scale: .kilowattHours, locale: german) == 12_345_600)
        #expect(ReadingValue.parse(" 12345.678 ", scale: .kilowattHours, locale: english) == 12_345_678)
        #expect(ReadingValue.parse("0", scale: .kilowattHours, locale: english) == 0)
    }

    @Test func roundsBeyondTheSmallestUnit() {
        #expect(ReadingValue.parse("1.0006", scale: .kilowattHours, locale: english) == 1_001)
    }

    @Test func rejectsTextThatIsNoReading() {
        #expect(ReadingValue.parse("", scale: .kilowattHours, locale: english) == nil)
        #expect(ReadingValue.parse("abc", scale: .kilowattHours, locale: english) == nil)
        #expect(ReadingValue.parse("-5", scale: .kilowattHours, locale: english) == nil)
    }

    @Test func refusesTheOtherLocalesDecimalMark() {
        #expect(ReadingValue.parse("1100,5", scale: .kilowattHours, locale: english) == nil)
        #expect(ReadingValue.parse("1100.5", scale: .kilowattHours, locale: german) == nil)
    }

    @Test func rendersAValueAsEditableText() {
        #expect(ReadingValue.text(12_345_600, scale: .kilowattHours, locale: german) == "12345,6")
        #expect(ReadingValue.text(361_200, scale: .kilowattHours, locale: english) == "361.2")
        #expect(ReadingValue.text(12, scale: .kilowattHours, locale: english) == "0.012")
    }

    @Test func parsesAndRendersMegawattHours() {
        #expect(ReadingValue.parse("12.345", scale: .megawattHours, locale: english) == 12_345_000)
        #expect(ReadingValue.parse("12,345", scale: .megawattHours, locale: german) == 12_345_000)
        #expect(ReadingValue.text(12_345_000, scale: .megawattHours, locale: english) == "12.345")
        #expect(ReadingValue.text(12_345_678, scale: .megawattHours, locale: german) == "12,345678")
    }

    @Test func showsAReadingWithTheDisplaysDecimalsInItsUnit() {
        let english = ReadingValue.style(fractionDigits: 3).locale(english)
        #expect(DisplayScale.megawattHours.measurement(12_345_000).formatted(english) == "12.345 MWh")
        #expect(DisplayScale.kilowattHours.measurement(12_345_600).formatted(ReadingValue.style(fractionDigits: 1).locale(german)) == "12.345,6 kWh")
    }
}
