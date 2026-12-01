import SQLiteData

/// Each device's ``DisplayScale``, for comparing values in the unit of the display they were read off.
public struct DisplayScales: Sendable {
    private let scales: [MeterDevice.ID: DisplayScale]

    public init(_ scales: [MeterDevice.ID: DisplayScale]) {
        self.scales = scales
    }

    /// Every device's scale, from its meter's registers.
    public static func fetch(_ db: Database) throws -> Self {
        let registers = Dictionary(grouping: try Register.fetchAll(db), by: \.meterID)
        return Self(
            Dictionary(uniqueKeysWithValues: try MeterDevice.fetchAll(db).map { ($0.id, DisplayScale(of: $0, for: registers[$0.meterID] ?? [])) })
        )
    }

    /// kWh for a device missing here, such as one added since; m³ would compare the same.
    public subscript(deviceID: MeterDevice.ID) -> DisplayScale {
        scales[deviceID] ?? .kilowattHours
    }
}
