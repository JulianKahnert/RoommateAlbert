import Foundation
import Models
import SQLiteData

/// Every meter with its registers and each register's latest reading, for the meters list.
public struct MeterListRequest: FetchKeyRequest {
    public struct Row: Equatable, Identifiable, Sendable {
        public var meter: Meter
        public var registers: [RegisterStatus]

        public var id: Meter.ID { meter.id }
    }

    public struct RegisterStatus: Equatable, Identifiable, Sendable {
        public var register: Register
        public var latestReading: Reading?
        /// Of the display the latest reading was taken from.
        public var fractionDigits = 0
        /// The unit of that display.
        public var displayScale: DisplayScale

        public var id: Register.ID { register.id }
    }

    public init() {}

    public func fetch(_ db: Database) throws -> [Row] {
        let registers = try Register.order(by: \.name).fetchAll(db)
        let allDevices = try MeterDevice.fetchAll(db)
        let devices = Dictionary(uniqueKeysWithValues: allDevices.map { ($0.id, $0) })
        let readings = try Reading.fetchAll(db)
        // As `Reading.fetchNewestFirst` sorts: at a swap's instant the new device's reading counts.
        let latest = Dictionary(grouping: readings, by: \.registerID).compactMapValues { readings in
            readings.max { ($0.readAt, devices[$0.deviceID]?.installedAt ?? .distantPast) < ($1.readAt, devices[$1.deviceID]?.installedAt ?? .distantPast) }
        }
        return try Meter.order(by: \.name).fetchAll(db).map { meter in
            // After a swap the list shows the registers of the device on the wall now.
            let current = allDevices.filter { $0.meterID == meter.id && $0.removedAt == nil }.max(by: MeterDevice.installedBefore)
            return Row(
                meter: meter,
                registers: (current.map { Register.shown(by: $0, registers: registers, readings: readings) } ?? registers.filter { $0.meterID == meter.id })
                    .map { register in
                        let reading = latest[register.id]
                        let device = reading.flatMap { devices[$0.deviceID] }
                        return RegisterStatus(
                            register: register,
                            latestReading: reading,
                            fractionDigits: device?.fractionDigits ?? 0,
                            displayScale: DisplayScale(of: device, for: [register])
                        )
                    }
            )
        }
    }
}

/// One meter with its devices, registers, history and tariffs, for the detail screen.
public struct MeterDetailRequest: FetchKeyRequest {
    public struct Value: Equatable, Sendable {
        public var meter: Meter?
        /// Newest installation first.
        public var devices: [MeterDevice] = []
        public var registers: [Register] = []
        /// Newest first, as `Reading.fetchNewestFirst(registerIDs:_:)` sorts them.
        public var readings: [Reading] = []
        /// The meter's tariffs with their prices, newest start first, so a tariff that starts in the future leads.
        public var tariffs: [PricedTariff] = []
        /// Other meters of the same kind, by name: the ones this meter can have replaced.
        public var mergeableMeters: [Meter] = []
        /// The current device's newest reference photo.
        public var currentReferenceImage: Data?
        public var currentReferenceCount = 0

        /// The device without a removal date; at most one exists per meter.
        public var currentDevice: MeterDevice? { devices.first { $0.removedAt == nil } }

        /// The unit tariff prices are typed and shown in, though stored per kWh or m³.
        var currentDisplayUnit: MeterDevice.DisplayUnit { currentDevice?.displayUnit ?? .kilowattHour }

        /// The decimal places of the display the reading was taken from.
        func fractionDigits(of reading: Reading) -> Int {
            device(of: reading)?.fractionDigits ?? 0
        }

        /// The unit of the display the reading was taken from.
        func displayScale(of reading: Reading) -> DisplayScale {
            DisplayScale(of: device(of: reading), for: registers)
        }

        private func device(of reading: Reading) -> MeterDevice? {
            devices.first { $0.id == reading.deviceID } ?? currentDevice
        }

        /// Readings of the current device below the one before them: a replacement nobody recorded.
        public var fallingReadings: [Reading] {
            guard let currentDevice else { return [] }
            return DeviceSwap.fallingReadings(readings).filter { $0.deviceID == currentDevice.id }
        }

        /// Up to two readings before and after a falling one on its device and register, oldest first.
        public func surroundings(of reading: Reading) -> [Surrounding] {
            let series = readings.reversed().filter { $0.registerID == reading.registerID && $0.deviceID == reading.deviceID }
            guard let index = series.firstIndex(where: { $0.id == reading.id }) else { return [] }
            return series.indices.filter { abs($0 - index) <= 2 }.map { position in
                guard position > 0 else { return Surrounding(reading: series[position]) }
                return Surrounding(reading: series[position], after: series[position - 1])
            }
        }

        /// When the device after `reading`'s was installed, for a reading the next newer one in its
        /// list does not share a device with; `nil` within one device.
        func replacement(after reading: Reading, in newestFirst: [Reading]) -> Date? {
            guard
                let index = newestFirst.firstIndex(where: { $0.id == reading.id }),
                index > newestFirst.startIndex
            else { return nil }
            let newer = newestFirst[newestFirst.index(before: index)]
            guard newer.deviceID != reading.deviceID else { return nil }
            return devices.first { $0.id == newer.deviceID }?.installedAt
        }

        public init() {}
    }

    public let meterID: Meter.ID

    public func fetch(_ db: Database) throws -> Value {
        var value = Value()
        value.meter = try Meter.find(meterID).fetchOne(db)
        value.devices = try MeterDevice
            .where { $0.meterID.eq(meterID) }
            .order { ($0.installedAt.desc(), $0.id.desc()) }
            .fetchAll(db)
        value.registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
        value.readings = try Reading.fetchNewestFirst(registerIDs: value.registers.map(\.id), db)
        let tariffs = try Tariff.where { $0.meterID.eq(meterID) }.fetchAll(db)
        let prices = Dictionary(grouping: try TariffPrice.where { $0.tariffID.in(tariffs.map(\.id)) }.fetchAll(db), by: \.tariffID)
        value.tariffs = Costs.sorted(tariffs.map { PricedTariff(tariff: $0, prices: prices[$0.id] ?? []) }).reversed()
        if let kind = value.meter?.kind {
            value.mergeableMeters = try Meter.where { $0.kind.eq(kind) && $0.id.neq(meterID) }.order(by: \.name).fetchAll(db)
        }
        if let current = value.currentDevice {
            let references = MeterReference.where { $0.deviceID.eq(current.id) }
            value.currentReferenceCount = try references.fetchCount(db)
            // A reference's rowid follows the order of insertion; older ones have no capture date.
            value.currentReferenceImage = try references.order { _ in #sql("rowid", as: Int.self).desc() }.select(\.image).fetchOne(db)
        }
        return value
    }
}

/// A reading next to a falling one, and how it changed from the reading before it.
public struct Surrounding: Equatable, Identifiable, Sendable {
    public enum Change: Equatable, Sendable {
        /// Below the reading before, by this much in the smallest unit.
        case fall(Int)
        /// The consumption since the reading before, per day in the smallest unit.
        case perDay(Int)
    }

    public var reading: Reading
    /// `nil` for the first reading of its series, or one taken at the same instant as the one before.
    public var change: Change?

    public var id: Reading.ID { reading.id }

    init(reading: Reading, after previous: Reading? = nil) {
        self.reading = reading
        guard let previous else { return }
        change = Change.between(previous.value, at: previous.readAt, and: reading.value, at: reading.readAt)
    }
}

extension Reading {
    /// Readings of the given registers, newest first.
    ///
    /// A device swap leaves two readings at the same instant; the new device's installation
    /// reading sorts before the old device's removal reading, so it counts as the latest.
    static func fetchNewestFirst(registerIDs: [Register.ID], _ db: Database) throws -> [Reading] {
        try Reading
            .where { $0.registerID.in(registerIDs) }
            .join(MeterDevice.all) { $0.deviceID.eq($1.id) }
            .order { readings, meterDevices in (readings.readAt.desc(), meterDevices.installedAt.desc()) }
            .select { readings, _ in readings }
            .fetchAll(db)
    }
}
