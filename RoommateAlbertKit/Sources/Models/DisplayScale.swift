import Foundation

/// The unit a device's display shows a register's values in, and the factor to the stored unit.
///
/// Readings are integers in Wh or liters (ADR-002) and prices are stored per kWh or m³
/// (``TariffPrice/pricePerUnit``); every value and price that is shown, typed or read off a photo
/// goes through this type.
public enum DisplayScale: Hashable, Sendable {
    case kilowattHours
    case megawattHours
    case cubicMeters

    /// kWh for a register counting Wh, m³ for one counting liters.
    public init(_ unit: Register.Unit) {
        switch unit {
        case .wattHour: self = .kilowattHours
        case .liter: self = .cubicMeters
        }
    }

    /// `displayUnit` for a register counting Wh, m³ for one counting liters.
    public init(_ unit: Register.Unit, displayUnit: MeterDevice.DisplayUnit) {
        switch (unit, displayUnit) {
        case (.wattHour, .megawattHour): self = .megawattHours
        case (.wattHour, .kilowattHour), (.liter, _): self.init(unit)
        }
    }

    /// How `device`'s display shows the values of `registers`, which share one unit on a meter: the
    /// plain kWh or m³ without a device, kWh or MWh for a meter without registers.
    public init(of device: MeterDevice?, for registers: [Register]) {
        self.init(registers.first?.unit ?? .wattHour, displayUnit: device?.displayUnit ?? .kilowattHour)
    }

    /// Stored units per display unit as a power of ten: 10³ for kWh and m³, 10⁶ for MWh.
    private var exponent: Int {
        switch self {
        case .kilowattHours, .cubicMeters: return 3
        case .megawattHours: return 6
        }
    }

    /// Stored units per display unit.
    var factor: Int {
        Self.powerOfTen(exponent)
    }

    /// The decimals of the display unit that the stored unit still resolves.
    public var maximumFractionDigits: Int {
        exponent
    }

    /// The stored value of one step of the last digit of a display with `fractionDigits` decimals:
    /// 100 Wh for kWh with one decimal, 1,000 Wh for MWh with three; 1 for digits finer than that.
    public func resolution(fractionDigits: Int) -> Int {
        Self.powerOfTen(max(0, exponent - fractionDigits))
    }

    /// The decimals `other` needs for what `fractionDigits` decimals of this display resolve: an MWh
    /// display with three decimals resolves 1 kWh, no decimal in kWh.
    public func fractionDigits(_ fractionDigits: Int, in other: DisplayScale) -> Int {
        max(0, min(fractionDigits, exponent) - exponent + other.exponent)
    }

    public var symbol: String {
        dimension.symbol
    }

    private var dimension: Dimension {
        switch self {
        case .kilowattHours: return UnitEnergy.kilowattHours
        case .megawattHours: return Self.megawattHourUnit
        case .cubicMeters: return UnitVolume.cubicMeters
        }
    }

    // Foundation has no MWh; the converter's base is the joule.
    private static let megawattHourUnit = UnitEnergy(symbol: "MWh", converter: UnitConverterLinear(coefficient: 3_600_000_000))

    /// `value`, stored, as a measurement in the display unit.
    public func measurement(_ value: Int) -> Measurement<Dimension> {
        Measurement(value: Double(value) / Double(factor), unit: dimension)
    }

    /// `value`, stored, in the display unit without loss.
    public func displayValue(_ value: Int) -> Decimal {
        Decimal(value) / Decimal(factor)
    }

    /// A value in the display unit as stored, rounded half away from zero.
    public func storedValue(_ displayValue: Decimal) -> Int {
        Self.rounded(displayValue * Decimal(factor))
    }

    /// The stored value whose digits in this unit are those `value` shows in `previous`: a
    /// thousandfold from kWh to MWh, a thousandth back, rounded half away from zero; `nil` when
    /// it does not fit in `Int`.
    public func rescaled(_ value: Int, from previous: DisplayScale) -> Int? {
        guard factor < previous.factor else {
            let (product, overflow) = value.multipliedReportingOverflow(by: factor / previous.factor)
            return overflow ? nil : product
        }
        let divisor = previous.factor / factor
        let (quotient, remainder) = value.quotientAndRemainder(dividingBy: divisor)
        return abs(remainder) * 2 >= divisor ? quotient + remainder.signum() : quotient
    }

    /// A price per kWh or m³, as stored, per display unit; both in millionths of the currency.
    ///
    /// Held at `Int.min` or `Int.max` instead of trapping, so a corrupt row cannot crash a screen.
    public func displayPrice(_ storedPrice: Int) -> Int {
        let (price, overflow) = storedPrice.multipliedReportingOverflow(by: priceUnits)
        guard overflow else { return price }
        return storedPrice > 0 ? .max : .min
    }

    /// A price per display unit as stored, per kWh or m³, rounded half away from zero.
    public func storedPrice(_ displayPrice: Int) -> Int {
        Self.rounded(Decimal(displayPrice) / Decimal(priceUnits))
    }

    /// The stored value of a display's digits: `whole` display units, then the digits after the
    /// decimal mark, of which those finer than the stored unit are cut off; `nil` for a fraction
    /// that is no digits.
    func value(whole: Int, fraction: String) -> Int? {
        let padded = fraction + String(repeating: "0", count: maximumFractionDigits)
        guard let finer = Int(padded.prefix(maximumFractionDigits)) else { return nil }
        return whole * factor + finer
    }

    // A price is stored per kWh or m³.
    private var priceUnits: Int {
        factor / Self.kilowattHours.factor
    }

    private static func powerOfTen(_ exponent: Int) -> Int {
        (0..<exponent).reduce(1) { power, _ in power * 10 }
    }

    private static func rounded(_ decimal: Decimal) -> Int {
        var decimal = decimal
        var rounded = Decimal()
        NSDecimalRound(&rounded, &decimal, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }
}

extension MeterDevice.DisplayUnit {
    /// "kWh" or "MWh", as the picker and the warning name the unit.
    public var symbol: String {
        DisplayScale(.wattHour, displayUnit: self).symbol
    }
}
