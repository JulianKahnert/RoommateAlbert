import Foundation
import SQLiteData

/// Which register each Register Code belongs to on a device, as the user filed it (ADR-016).
///
/// Derived, never stored: the confirmed suggestions of this device that carry a code, paired with
/// the reading the confirmation wrote. Readings from the legacy import, entered by hand or
/// confirmed on another device have no confirmed suggestion here and do not count.
struct LearnedRegisterCodes: Sendable {
    private var registers: [MeterDevice.ID: [String: Register.ID]] = [:]

    init() {}

    init(_ db: Database) throws {
        let candidates = try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.confirmed) }.fetchAll(db)
        let readings = Dictionary(grouping: try Reading.where { $0.photoCloudIdentifier.isNot(nil) }.fetchAll(db)) { $0.photoCloudIdentifier ?? "" }
        var counts: [MeterDevice.ID: [String: [Register.ID: Int]]] = [:]
        for candidate in candidates {
            guard let deviceID = candidate.deviceID else { continue }
            let codes = candidate.readValues.compactMap(\.obisCode)
            let filed = (readings[candidate.photoCloudIdentifier] ?? []).filter { $0.deviceID == deviceID }
            // Several values on one photo cannot be paired with their readings without guessing.
            guard let code = codes.first, codes.count == 1, let reading = filed.first, filed.count == 1 else { continue }
            counts[deviceID, default: [:]][code, default: [:]][reading.registerID, default: 0] += 1
        }
        for (deviceID, byCode) in counts {
            for (code, byRegister) in byCode {
                // A tie names no register: ordering by ID would pick one silently.
                let ranked = byRegister.sorted { $0.value > $1.value }
                guard let best = ranked.first, ranked.dropFirst().first.map({ $0.value < best.value }) ?? true else { continue }
                registers[deviceID, default: [:]][code] = best.key
            }
        }
    }

    /// The register `code` belongs to on `deviceID`; `nil` where nothing was learned.
    func register(for code: String, on deviceID: MeterDevice.ID) -> Register.ID? {
        registers[deviceID]?[code]
    }

    func hasLearned(_ deviceID: MeterDevice.ID) -> Bool {
        registers[deviceID]?.isEmpty == false
    }
}
