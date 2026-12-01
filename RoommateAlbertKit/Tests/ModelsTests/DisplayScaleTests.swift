import Foundation
import Models
import Testing

struct DisplayScaleTests {
    @Test func showsWattHoursInKilowattHours() {
        let scale = DisplayScale(.wattHour)
        #expect(scale.measurement(1_500) == Measurement(value: 1.5, unit: UnitEnergy.kilowattHours))
        #expect(scale.symbol == "kWh")
    }

    @Test func showsLitersInCubicMeters() {
        let scale = DisplayScale(.liter)
        #expect(scale.measurement(2_000) == Measurement(value: 2, unit: UnitVolume.cubicMeters))
        #expect(scale.symbol == "m³")
    }

    @Test func convertsBetweenTheDisplayAndTheStoredUnit() throws {
        let scale = DisplayScale(.wattHour)
        #expect(scale.storedValue(try #require(Decimal(string: "12345.6"))) == 12_345_600)
        #expect(scale.displayValue(12) == Decimal(string: "0.012"))
        #expect(scale.maximumFractionDigits == 3)
    }

    @Test func roundsHalfAwayFromZeroBeyondTheStoredUnit() throws {
        let scale = DisplayScale(.liter)
        #expect(scale.storedValue(try #require(Decimal(string: "1.0005"))) == 1_001)
        #expect(scale.storedValue(try #require(Decimal(string: "1.0004"))) == 1_000)
    }

    @Test func pricesPerKilowattHourOrCubicMeterShowAsStored() {
        #expect(DisplayScale(.wattHour).displayPrice(358_000) == 358_000)
        #expect(DisplayScale(.wattHour).storedPrice(358_000) == 358_000)
        #expect(DisplayScale(.liter).storedPrice(-50_000) == -50_000)
    }

    @Test func showsWattHoursInMegawattHours() throws {
        let scale = DisplayScale.megawattHours
        #expect(scale.measurement(12_345_000).value == 12.345)
        #expect(scale.measurement(12_345_000).unit.symbol == "MWh")
        #expect(scale.symbol == "MWh")
        #expect(scale.storedValue(try #require(Decimal(string: "12.345"))) == 12_345_000)
        #expect(scale.displayValue(12_345_678) == Decimal(string: "12.345678"))
        #expect(scale.maximumFractionDigits == 6)
    }

    @Test func aPricePerMegawattHourIsAThousandTimesThePricePerKilowattHour() {
        #expect(DisplayScale.megawattHours.displayPrice(98_765) == 98_765_000)
        #expect(DisplayScale.megawattHours.storedPrice(98_765_000) == 98_765)
        #expect(DisplayScale.megawattHours.storedPrice(98_765_500) == 98_766)
    }

    @Test func aCorruptPricePerMegawattHourHoldsAtTheLimitsOfInt() {
        #expect(DisplayScale.megawattHours.displayPrice(.max) == .max)
        #expect(DisplayScale.megawattHours.displayPrice(.min) == .min)
        #expect(DisplayScale.megawattHours.displayPrice(Int.max / 999) == .max)
    }

    @Test func aDeviceShowsItsMetersRegistersInTheirUsualUnit() {
        let device = MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .distantPast)
        #expect(device.displayUnit == .kilowattHour)
        #expect(DisplayScale(of: device, for: [register(.wattHour)]) == .kilowattHours)
        #expect(DisplayScale(of: device, for: [register(.liter)]) == .cubicMeters)
    }

    @Test func aDeviceShowingMegawattHoursShowsOnlyEnergyInThem() {
        let device = MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .distantPast, displayUnit: .megawattHour)
        #expect(DisplayScale(of: device, for: [register(.wattHour)]) == .megawattHours)
        #expect(DisplayScale(of: device, for: [register(.liter)]) == .cubicMeters)
        #expect(DisplayScale(of: device, for: []) == .megawattHours)
        #expect(DisplayScale(of: nil, for: [register(.wattHour)]) == .kilowattHours)
    }

    @Test func oneStepOfTheLastDigitInStoredUnits() {
        #expect(DisplayScale.kilowattHours.resolution(fractionDigits: 1) == 100)
        #expect(DisplayScale.megawattHours.resolution(fractionDigits: 3) == 1_000)
        #expect(DisplayScale.megawattHours.resolution(fractionDigits: 0) == 1_000_000)
        #expect(DisplayScale.cubicMeters.resolution(fractionDigits: 4) == 1)
    }

    @Test func theKilowattHourDecimalsAnMWhDisplayResolves() {
        #expect(DisplayScale.megawattHours.fractionDigits(3, in: .kilowattHours) == 0)
        #expect(DisplayScale.megawattHours.fractionDigits(5, in: .kilowattHours) == 2)
        #expect(DisplayScale.kilowattHours.fractionDigits(1, in: .kilowattHours) == 1)
        #expect(DisplayScale.kilowattHours.fractionDigits(1, in: .megawattHours) == 4)
    }

    @Test func aDisplayUnitIsNamedByItsSymbol() {
        #expect(MeterDevice.DisplayUnit.kilowattHour.symbol == "kWh")
        #expect(MeterDevice.DisplayUnit.megawattHour.symbol == "MWh")
    }

    private func register(_ unit: Register.Unit) -> Register {
        Register(id: UUID(-1), meterID: UUID(-1), name: "Total", unit: unit)
    }
}
