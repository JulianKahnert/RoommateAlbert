import CryptoKit
import Foundation
import Models

extension UUID {
    /// The `legacyID` of a meter imported for an old `consumptionType` that has no meter of its
    /// own in the export, such as every type of a CSV.
    ///
    /// Imports before the old meter UUID became the key used it for every meter, so the lookup
    /// still tries it.
    static func legacyMeter(_ consumptionType: String) -> UUID {
        nameBased("meter:\(consumptionType)")
    }

    /// The primary key of the ``MeterReference`` made from an old datapoint's photo, so a second
    /// run recognizes it without a `legacyID` column on the table.
    static func legacyReference(_ datapoint: UUID) -> UUID {
        nameBased("reference:\(datapoint.uuidString)")
    }

    /// The primary key of the ``ReadingPhoto`` made from an old datapoint's photo.
    static func legacyReadingPhoto(_ datapoint: UUID) -> UUID {
        nameBased("reading-photo:\(datapoint.uuidString)")
    }

    /// The primary key of the ``Tariff`` made from an old tariff for `meter`, so a second run finds
    /// it.
    ///
    /// The meter is part of the key: each device's import makes its own meters, and a backup merge
    /// must not attach one device's prices to the tariff of another's meter.
    static func legacyTariff(_ tariff: UUID, meter: Meter.ID) -> UUID {
        nameBased("tariff:\(tariff.uuidString):\(meter.uuidString)")
    }

    /// The primary key of the ``TariffPrice`` of a register made from an old tariff; the register
    /// ties it to one meter.
    static func legacyTariffPrice(_ tariff: UUID, register: Register.ID) -> UUID {
        nameBased("tariff-price:\(tariff.uuidString):\(register.uuidString)")
    }

    // RFC 9562 version 5; Foundation only generates random UUIDs.
    private static func nameBased(_ name: String) -> UUID {
        // A fixed random namespace for the RoommateAlbert legacy import; changing it re-imports
        // every meter and reference as new rows.
        let namespace: uuid_t = (0x6B, 0x1D, 0x4E, 0x2F, 0x9A, 0x3C, 0x4B, 0x71, 0x8E, 0x05, 0xD2, 0x7F, 0x61, 0xA4, 0x3B, 0xC9)
        let digest = Insecure.SHA1.hash(data: withUnsafeBytes(of: namespace) { Data($0) } + Data(name.utf8))
        var bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }
}
