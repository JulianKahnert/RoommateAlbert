import Foundation
import Models
import SQLiteData
import TestSupport

/// The registers and tariffs the tariff tests share, on the seed of `AppUISuite`.
enum TariffFixtures {
    static let highTariff = Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
    static let lowTariff = Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
    static let water = Register(id: UUID(-3), meterID: UUID(-2), name: "Water", unit: .liter)

    /// Electricity's first tariff, from the beginning: base fee 11.90, HT 0.342 and NT 0.271 per kWh.
    static let beginning = PricedTariff(
        tariff: Tariff(id: UUID(-11), meterID: UUID(-1), baseFeePerMonth: 11_900_000),
        prices: [
            TariffPrice(id: UUID(-21), tariffID: UUID(-11), registerID: UUID(-1), pricePerUnit: 342_000),
            TariffPrice(id: UUID(-22), tariffID: UUID(-11), registerID: UUID(-2), pricePerUnit: 271_000)
        ]
    )

    /// Electricity's second tariff, from 1 January 2025: base fee 13.90, HT 0.358 and NT 0.283 per kWh.
    static let dearer = PricedTariff(
        tariff: Tariff(id: UUID(-12), meterID: UUID(-1), validFrom: .utc(2025, 1, 1), baseFeePerMonth: 13_900_000),
        prices: [
            TariffPrice(id: UUID(-23), tariffID: UUID(-12), registerID: UUID(-1), pricePerUnit: 358_000),
            TariffPrice(id: UUID(-24), tariffID: UUID(-12), registerID: UUID(-2), pricePerUnit: 283_000)
        ]
    )

    /// Electricity's tariff for a device showing MWh, from the beginning: HT 98.765 and NT 76.5 per
    /// MWh, stored as 98,765 and 76,500 millionths per kWh.
    static let perMegawattHour = PricedTariff(
        tariff: Tariff(id: UUID(-13), meterID: UUID(-1), baseFeePerMonth: 0),
        prices: [
            TariffPrice(id: UUID(-25), tariffID: UUID(-13), registerID: UUID(-1), pricePerUnit: 98_765),
            TariffPrice(id: UUID(-26), tariffID: UUID(-13), registerID: UUID(-2), pricePerUnit: 76_500)
        ]
    )

    /// Stores `tariffs` with their prices.
    static func seed(_ tariffs: [PricedTariff], _ db: Database) throws {
        try Tariff.insert { tariffs.map(\.tariff) }.execute(db)
        try TariffPrice.insert { tariffs.flatMap(\.prices) }.execute(db)
    }

    /// Lets the seeded electricity device `UUID(-1)` show MWh.
    static func showMegawattHours(_ db: Database) throws {
        try MeterDevice.find(UUID(-1)).update { $0.displayUnit = MeterDevice.DisplayUnit.megawattHour }.execute(db)
    }
}
