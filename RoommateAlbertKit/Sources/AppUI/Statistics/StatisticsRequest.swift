import Foundation
import Models
import SQLiteData

/// Consumption per register of every meter, computed from the readings with `Consumption`, and
/// what it costs at the meter's tariffs, computed with `Costs`.
public struct StatisticsRequest: FetchKeyRequest {
    public struct MeterStatistics: Equatable, Identifiable, Sendable {
        public var meter: Meter
        public var series: [RegisterSeries]
        /// Oldest installation first.
        public var devices: [MeterDevice]
        /// When a device replaced another; consumption never spans such a swap (ADR-002).
        public var deviceSwaps: [Date]
        /// The spans of any register that no device covers, oldest first; their days have no
        /// consumption and no costs.
        public var gaps: [DateInterval]
        /// Every year with consumption or a reading, ascending; empty while the meter has no
        /// consumption.
        public var years: [Int]
        /// The meter's tariffs with their prices, in the order they apply.
        public var tariffs: [PricedTariff]
        /// What the consumption costs per day and per month; empty while the meter has no tariff,
        /// and for days before its first one.
        public var dailyCosts: [CostValue]
        public var monthlyCosts: [CostValue]

        public var id: Meter.ID { meter.id }

        /// The decimal places in kWh or m³ that the display the reading was taken from resolves.
        func fractionDigits(of reading: Reading) -> Int {
            fractionDigits(of: devices.first { $0.id == reading.deviceID } ?? devices.last)
        }

        /// The decimal places in kWh or m³ of the newest device's display, for sums that may span a swap.
        var currentFractionDigits: Int { fractionDigits(of: devices.last) }

        private func fractionDigits(of device: MeterDevice?) -> Int {
            guard let device else { return 0 }
            let registers = series.map(\.register)
            return DisplayScale(of: device, for: registers).fractionDigits(device.fractionDigits, in: DisplayScale(of: nil, for: registers))
        }
    }

    public struct RegisterSeries: Equatable, Identifiable, Sendable {
        public var register: Register
        public var daily: [ConsumptionValue]
        public var monthly: [ConsumptionValue]
        public var readings: [Reading]
        public var gaps: [DateInterval]

        public var id: Register.ID { register.id }
    }

    /// Day and month boundaries, so the request follows the user's time zone.
    public let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    public func fetch(_ db: Database) throws -> [MeterStatistics] {
        let registers = Dictionary(grouping: try Register.order(by: \.name).fetchAll(db), by: \.meterID)
        let readings = Dictionary(grouping: try Reading.order(by: \.readAt).fetchAll(db), by: \.registerID)
        let devices = Dictionary(grouping: try MeterDevice.order(by: \.installedAt).fetchAll(db), by: \.meterID)
        let prices = Dictionary(grouping: try TariffPrice.all.fetchAll(db), by: \.tariffID)
        let tariffs = Dictionary(
            grouping: try Tariff.all.fetchAll(db).map { PricedTariff(tariff: $0, prices: prices[$0.id] ?? []) },
            by: \.tariff.meterID
        )
        return try Meter.order(by: \.name).fetchAll(db).map { meter in
            let series = (registers[meter.id] ?? []).map { register in
                let registerReadings = readings[register.id] ?? []
                return RegisterSeries(
                    register: register,
                    daily: Consumption.daily(registerReadings, calendar: calendar),
                    monthly: Consumption.monthly(registerReadings, calendar: calendar),
                    readings: registerReadings,
                    gaps: Consumption.gaps(registerReadings)
                )
            }
            var years = Set(series.flatMap(\.monthly).map { calendar.component(.year, from: $0.start) })
            // A reading at either end of the history can lie in a year without a full day of
            // consumption; without its year it could not be listed, edited or deleted here.
            if !years.isEmpty {
                years.formUnion(series.flatMap(\.readings).map { calendar.component(.year, from: $0.readAt) })
            }
            let meterTariffs = Costs.sorted(tariffs[meter.id] ?? [])
            let dailyCosts = Costs.daily(
                Dictionary(uniqueKeysWithValues: series.map { ($0.register.id, $0.daily) }),
                tariffs: meterTariffs,
                calendar: calendar
            )
            return MeterStatistics(
                meter: meter,
                series: series,
                devices: devices[meter.id] ?? [],
                deviceSwaps: (devices[meter.id] ?? []).dropFirst().map(\.installedAt),
                gaps: Set(series.flatMap(\.gaps)).sorted { ($0.start, $0.end) < ($1.start, $1.end) },
                years: years.sorted(),
                tariffs: meterTariffs,
                dailyCosts: dailyCosts,
                monthlyCosts: Costs.monthly(dailyCosts, calendar: calendar)
            )
        }
    }
}
