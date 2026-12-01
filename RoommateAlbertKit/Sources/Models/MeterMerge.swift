import Dependencies
import Foundation
import Logging
import SQLiteData

private let logger = Logger(label: "MeterMerge")

/// Joins a meter into the one that replaced it, for a replacement kept as a second meter, such as
/// a 1.x consumption type started for the new meter (ADR-002).
///
/// The other meter's devices come before this meter's, its registers go to the ones picked for
/// them or come over as new ones, both meters' tariffs stay, and the other meter is deleted last.
public enum MeterMerge {
    public enum Failure: Error, Equatable {
        /// One of the two meters no longer exists.
        case meterNotFound
        /// The two are one meter, or of different kinds.
        case notMergeable
        /// The register mapping names a register of neither meter.
        case unknownRegister
    }

    /// The other meter's registers that have a namesake here, ignoring case and surrounding spaces.
    public static func registersMatchedByName(_ other: [Register], to registers: [Register]) -> [Register.ID: Register.ID] {
        let byName = Dictionary(registers.map { (matchingKey($0.name), $0.id) }) { first, _ in first }
        return Dictionary(uniqueKeysWithValues: other.compactMap { register in byName[matchingKey(register.name)].map { (register.id, $0) } })
    }

    /// Moves the devices, readings, photos, references and tariffs of `otherID` to `meterID`, then
    /// deletes `otherID`.
    ///
    /// `registers` maps the other meter's registers to this meter's; each register left out comes
    /// over as a new register of this meter, which `uuid` names. The other meter's last device ends
    /// where this meter's first one starts, moved back to its earliest data.
    public static func merge(
        _ otherID: Meter.ID,
        into meterID: Meter.ID,
        registers mapping: [Register.ID: Register.ID],
        calendar: Calendar,
        uuid: UUIDGenerator,
        _ db: Database
    ) throws {
        guard let meter = try Meter.find(meterID).fetchOne(db), let other = try Meter.find(otherID).fetchOne(db) else {
            throw Failure.meterNotFound
        }
        guard meter.id != other.id, meter.kind == other.kind else { throw Failure.notMergeable }
        let registerIDs = Set(try Register.where { $0.meterID.eq(meterID) }.select(\.id).fetchAll(db))
        let otherRegisters = try Register.where { $0.meterID.eq(otherID) }.order(by: \.name).fetchAll(db)
        let otherRegisterIDs = Set(otherRegisters.map(\.id))
        guard mapping.allSatisfy({ otherRegisterIDs.contains($0.key) && registerIDs.contains($0.value) }) else {
            throw Failure.unknownRegister
        }

        // A register left out is copied rather than moved: then every reading and price of the other
        // meter changes its register, a field that uploads; see the cascade note below.
        var targets = mapping
        let copies = otherRegisters.filter { mapping[$0.id] == nil }.map { register in
            let copy = Register(id: uuid(), meterID: meterID, name: register.name, unit: register.unit)
            targets[register.id] = copy.id
            return copy
        }
        if !copies.isEmpty {
            try Register.insert { copies }.execute(db)
        }
        for register in otherRegisters {
            guard let target = targets[register.id] else { continue }
            try Reading.where { $0.registerID.eq(register.id) }.update { $0.registerID = target }.execute(db)
            // Two registers landing on one would give an old tariff two prices for it; the first stays.
            try TariffPrice
                .where { $0.registerID.eq(register.id) && $0.tariffID.in(TariffPrice.where { $0.registerID.eq(target) }.select(\.tariffID)) }
                .delete()
                .execute(db)
            try TariffPrice.where { $0.registerID.eq(register.id) }.update { $0.registerID = target }.execute(db)
        }
        let otherDeviceIDs = try MeterDevice.where { $0.meterID.eq(otherID) }.select(\.id).fetchAll(db)
        try PhotoCandidate.moveReadValues(onDevices: otherDeviceIDs, to: targets, db)

        // Another phone applies a fetched deletion before the modifications in its batch, so the
        // other meter's `ON DELETE CASCADE` there removes every descendant that uploads no change.
        // Readings and prices changed their register above; photos and references upload their
        // images again on any update, since SQLiteData writes a blob field without comparing it.
        try ReadingPhoto
            .where { $0.readingID.in(Reading.where { $0.deviceID.in(otherDeviceIDs) }.select(\.id)) }
            .update { $0.readingID = $0.readingID }
            .execute(db)
        try MeterReference.where { $0.deviceID.in(otherDeviceIDs) }.update { $0.deviceID = $0.deviceID }.execute(db)
        let ownTariffs = try Tariff.where { $0.meterID.eq(meterID) }.fetchAll(db)
        try Tariff.where { $0.meterID.eq(otherID) }.update { $0.meterID = meterID }.execute(db)
        if let start = try moveDevices(of: otherID, before: meterID, db) {
            // This meter's tariff that applied "from the beginning", or from a day before its first
            // data, would price the replaced meter's years too; it starts with this meter now, unless
            // another of its tariffs starts that day already.
            let day = calendar.startOfDay(for: start)
            let latest = ownTariffs
                .filter { ($0.validFrom ?? .distantPast) <= day }
                .max { ($0.validFrom ?? .distantPast, $0.id.uuidString) < ($1.validFrom ?? .distantPast, $1.id.uuidString) }
            if let latest, (latest.validFrom ?? .distantPast) < day {
                try Tariff.find(latest.id).update { $0.validFrom = #bind(day) }.execute(db)
            }
        }
        if meter.legacyID == nil, let legacyID = other.legacyID {
            try Meter.find(meterID).update { $0.legacyID = #bind(legacyID) }.execute(db)
        }
        try Meter.find(otherID).delete().execute(db)
        try DeviceSwap.reconcile(db)
        logger.info(
            "Merged a meter into the one that replaced it",
            metadata: ["meterID": "\(meterID)", "devices": "\(otherDeviceIDs.count)", "newRegisters": "\(copies.count)"]
        )
    }

    /// Puts `otherID`'s devices under `meterID`, each ending at or before the next one's start, the
    /// last at this meter's first device; a device starts no later than its earliest data there.
    /// Returns where this meter's first device starts now, `nil` for a meter without a device.
    @discardableResult
    private static func moveDevices(of otherID: Meter.ID, before meterID: Meter.ID, _ db: Database) throws -> Date? {
        let first = try MeterDevice.where { $0.meterID.eq(meterID) }.order(by: \.installedAt).fetchOne(db)
        let otherDevices = try MeterDevice.where { $0.meterID.eq(otherID) }.order(by: \.installedAt).fetchAll(db)
        var end: Date?
        if let first {
            let start = min(first.installedAt, try DeviceSwap.earliestData(of: first.id, before: first.installedAt, db) ?? first.installedAt)
            if start != first.installedAt {
                try MeterDevice.find(first.id).update { $0.installedAt = start }.execute(db)
            }
            end = start
        }
        let start = end
        for (offset, device) in otherDevices.enumerated().reversed() {
            var installedAt = device.installedAt
            var removedAt = device.removedAt
            if let end {
                let removal = offset == otherDevices.count - 1 ? end : min(device.removedAt ?? end, end)
                let earliest = try DeviceSwap.earliestData(of: device.id, before: removal, db)
                installedAt = min(device.installedAt, earliest ?? device.installedAt, removal.addingTimeInterval(-1))
                removedAt = removal
            }
            try MeterDevice.find(device.id).update {
                $0.meterID = meterID
                $0.installedAt = installedAt
                $0.removedAt = #bind(removedAt)
            }
            .execute(db)
            end = installedAt
        }
        return start
    }

    private static func matchingKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
