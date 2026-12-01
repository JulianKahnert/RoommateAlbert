import SQLiteData

/// Gives a device another display unit and keeps the digits read off its display, so the stored
/// values of its readings and suggestions change instead (ADR-002: readings stay in Wh).
public enum DisplayUnitChange {
    public enum Failure: Error, Equatable {
        case deviceNotFound
        /// A value in the new unit does not fit in `Int`, such as a serial number typed as a reading.
        case valueTooLarge
    }

    /// Sets `deviceID`'s display unit and rescales every reading of the device and every value its
    /// suggestions read, in every state, with ``DisplayScale/rescaled(_:from:)``.
    ///
    /// Tariff prices, boxes and photo geometries stay; a meter counting liters shows m³ in either
    /// unit, so only the column changes. Runs in the caller's transaction, which a thrown
    /// ``Failure/valueTooLarge`` rolls back.
    public static func apply(_ displayUnit: MeterDevice.DisplayUnit, to deviceID: MeterDevice.ID, _ db: Database) throws {
        guard let device = try MeterDevice.find(deviceID).fetchOne(db) else { throw Failure.deviceNotFound }
        guard device.displayUnit != displayUnit else { return }
        try MeterDevice.find(deviceID).update { $0.displayUnit = displayUnit }.execute(db)

        let registers = try Register.where { $0.meterID.eq(device.meterID) }.fetchAll(db)
        var changed = device
        changed.displayUnit = displayUnit
        let previous = DisplayScale(of: device, for: registers)
        let scale = DisplayScale(of: changed, for: registers)
        guard scale != previous else { return }
        func rescale(_ value: Int) throws -> Int {
            guard let value = scale.rescaled(value, from: previous) else { throw Failure.valueTooLarge }
            return value
        }
        for reading in try Reading.where({ $0.deviceID.eq(deviceID) }).fetchAll(db) {
            let value = try rescale(reading.value)
            try Reading.find(reading.id).update { $0.value = value }.execute(db)
        }
        // Left in the old unit, a confirmed suggestion would count as corrected and stop teaching
        // the display's spot until a launch relocates it, and an open one would propose the old digits.
        for candidate in try PhotoCandidate.where({ $0.deviceID.eq(deviceID) }).fetchAll(db) where !candidate.readValues.isEmpty {
            var values = candidate.readValues
            for index in values.indices {
                values[index].value = try rescale(values[index].value)
            }
            try PhotoCandidate.find(candidate.id).update { $0.readValues = #bind(values) }.execute(db)
        }
    }
}
