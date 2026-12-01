import Dependencies
import Foundation
import Logging
import SQLiteData

private let logger = Logger(label: "DeviceDetach")

/// Moves a device that a replacement put on the wrong meter into a meter of its own (ADR-002).
///
/// Nothing is deleted, so iCloud sync needs no care beyond the updated rows.
public enum DeviceDetach {
    public enum Failure: Error, Equatable {
        case deviceNotFound
        /// The meter's only device stays with it; the meter is that device already.
        case onlyDevice
    }

    /// Creates `newMeterID`, named `name`, of the device's kind and place, and moves the device there
    /// with its readings, their photos, its references and its suggestions.
    ///
    /// The readings go to copies of the registers they were read on, or of all the meter's registers
    /// while the device has none, which `uuid` names; tariffs stay. The device before it takes over
    /// its span, so detaching the current device makes that one current again.
    public static func detach(_ deviceID: MeterDevice.ID, into newMeterID: Meter.ID, named name: String, uuid: UUIDGenerator, _ db: Database) throws {
        guard let device = try MeterDevice.find(deviceID).fetchOne(db), let meter = try Meter.find(device.meterID).fetchOne(db) else {
            throw Failure.deviceNotFound
        }
        let siblings = try MeterDevice.where { $0.meterID.eq(meter.id) && $0.id.neq(deviceID) }.fetchAll(db)
        guard !siblings.isEmpty else { throw Failure.onlyDevice }

        try Meter.insert {
            Meter(id: newMeterID, name: name, kind: meter.kind, latitude: meter.latitude, longitude: meter.longitude)
        }
        .execute(db)
        let registers = try Register.where { $0.meterID.eq(meter.id) }.order(by: \.name).fetchAll(db)
        let readRegisterIDs = Set(try Reading.where { $0.deviceID.eq(deviceID) }.select(\.registerID).fetchAll(db))
        let copied = readRegisterIDs.isEmpty ? registers : registers.filter { readRegisterIDs.contains($0.id) }
        var targets: [Register.ID: Register.ID] = [:]
        let copies = copied.map { register in
            let copy = Register(id: uuid(), meterID: newMeterID, name: register.name, unit: register.unit)
            targets[register.id] = copy.id
            return copy
        }
        if !copies.isEmpty {
            try Register.insert { copies }.execute(db)
        }
        for (registerID, copyID) in targets {
            try Reading.where { $0.deviceID.eq(deviceID) && $0.registerID.eq(registerID) }.update { $0.registerID = copyID }.execute(db)
        }
        try PhotoCandidate.moveReadValues(onDevices: [deviceID], to: targets, db)

        if let previous = siblings.filter({ $0.installedAt < device.installedAt }).max(by: { $0.installedAt < $1.installedAt }) {
            try MeterDevice.find(previous.id).update { $0.removedAt = #bind(device.removedAt) }.execute(db)
        }
        // The new meter's only device, so it is the one on the wall.
        try MeterDevice.find(deviceID).update {
            $0.meterID = newMeterID
            $0.removedAt = #bind(nil)
        }
        .execute(db)
        try DeviceSwap.reconcile(db)
        logger.info("Moved a device to a meter of its own", metadata: ["meterID": "\(meter.id)", "newMeterID": "\(newMeterID)", "registers": "\(copies.count)"])
    }
}

extension PhotoCandidate {
    /// Points the read values of the suggestions on `deviceIDs` at the registers `targets` maps
    /// theirs to; a register missing there becomes `nil`, for the user to pick on confirmation.
    static func moveReadValues(onDevices deviceIDs: [MeterDevice.ID], to targets: [Register.ID: Register.ID], _ db: Database) throws {
        let candidates = try PhotoCandidate.where { $0.deviceID.in(deviceIDs.map(Optional.some)) }.fetchAll(db)
        for candidate in candidates {
            let readValues = candidate.readValues.map { readValue in
                var readValue = readValue
                readValue.registerID = readValue.registerID.flatMap { targets[$0] }
                return readValue
            }
            guard readValues != candidate.readValues else { continue }
            try PhotoCandidate.find(candidate.id).update { $0.readValues = #bind(readValues) }.execute(db)
        }
    }
}
