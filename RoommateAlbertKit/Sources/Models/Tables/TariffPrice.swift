import Foundation
import SQLiteData

/// What one unit of a register costs under a ``Tariff``.
///
/// A table of its own, because a meter with HT and NT has two prices under one base fee. The register
/// belongs to the same meter as the tariff; code keeps that, like the device rule of ``MeterDevice``.
@Table
public struct TariffPrice: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var tariffID: Tariff.ID
    public var registerID: Register.ID
    /// Per kWh or m³, the unit the register's display shows, in millionths of the currency unit.
    public var pricePerUnit: Int

    public init(id: UUID, tariffID: Tariff.ID, registerID: Register.ID, pricePerUnit: Int) {
        self.id = id
        self.tariffID = tariffID
        self.registerID = registerID
        self.pricePerUnit = pricePerUnit
    }
}
