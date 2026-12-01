import Foundation
import Models

/// How an old `consumptionType` becomes a meter with its register.
enum MeterMapping {
    /// Unit and kind of a meter an export names only by its datapoints' type, like every CSV and a
    /// lone datapoints file.
    ///
    /// The old app's four suggested types and common German and English names decide, in any case;
    /// any other name gets kWh, as the old app's `ConsumptionService` gave it, and so electricity.
    static func defaults(for consumptionType: String) -> (unit: LegacyUnit, kind: Meter.Kind) {
        switch consumptionType.trimmingCharacters(in: .whitespaces).lowercased() {
        case "electricity", "strom":
            return (.kilowattHour, .electricity)

        case "gas":
            return (.cubicMeter, .gas)

        case "water", "cold water", "wasser", "kaltwasser":
            return (.cubicMeter, .coldWater)

        case "hotwater", "hot water", "warmwasser":
            return (.cubicMeter, .hotWater)

        case "heat", "heating", "wärme", "heizung":
            return (.kilowattHour, .heat)

        default:
            return (.kilowattHour, .electricity)
        }
    }

    /// Which input decided a new meter's kind; the import log names it.
    enum KindRule: String {
        /// One of the four types the old app suggested.
        case type
        /// The symbol the user picked for a freely named type.
        case symbol
        /// Neither type nor symbol known: the unit.
        case unitFallback = "unit fallback"
        /// An export without its own meter: the type's name, see ``defaults(for:)``.
        case nameDefaults = "name defaults"
    }

    /// The kind of an export's own meter, with the rule that decided it. The four types the old
    /// app suggested decide alone; a freely named type goes by the symbol the user picked for it,
    /// then by its unit.
    static func kind(for consumptionType: String, symbol: String, unit: LegacyUnit) -> (kind: Meter.Kind, rule: KindRule) {
        switch consumptionType {
        case "electricity":
            return (.electricity, .type)

        case "gas":
            return (.gas, .type)

        case "water":
            return (.coldWater, .type)

        case "hotWater":
            return (.hotWater, .type)

        default:
            break
        }
        switch symbol {
        case "bolt":
            return (.electricity, .symbol)

        case "flame":
            return (.gas, .symbol)

        case "drop":
            return (.coldWater, .symbol)

        case "sun.max":
            return (.heat, .symbol)

        default:
            return (unit == .cubicMeter ? .coldWater : .electricity, .unitFallback)
        }
    }

    /// The four suggested types get an English name; a freely named type keeps what the user typed.
    static func name(for consumptionType: String) -> String {
        switch consumptionType {
        case "electricity":
            return "Electricity"

        case "gas":
            return "Gas"

        case "water":
            return "Water"

        case "hotWater":
            return "Hot water"

        default:
            return consumptionType
        }
    }

    /// The one register an imported meter gets.
    static func register(id: Register.ID, meterID: Meter.ID, unit: LegacyUnit) -> Register {
        switch unit {
        case .kilowattHour:
            return Register(id: id, meterID: meterID, name: "Main", unit: .wattHour)

        case .cubicMeter:
            return Register(id: id, meterID: meterID, name: "Main", unit: .liter)
        }
    }

    /// The device an imported meter gets. The old app knew no digits; these are the usual displays
    /// of an electricity meter and a water meter.
    static func device(id: MeterDevice.ID, meterID: Meter.ID, unit: LegacyUnit, installedAt: Date) -> MeterDevice {
        switch unit {
        case .kilowattHour:
            return MeterDevice(id: id, meterID: meterID, integerDigits: 6, fractionDigits: 1, installedAt: installedAt)

        case .cubicMeter:
            return MeterDevice(id: id, meterID: meterID, integerDigits: 5, fractionDigits: 3, installedAt: installedAt)
        }
    }
}
