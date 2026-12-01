import Foundation
import SQLiteData

/// A reference photo this device has matched its searched photos against; stays on the device.
///
/// A reference that arrives through iCloud while the app is closed is missing here at the next
/// launch, which starts its re-match (``PhotoScan/rematch(against:)``).
@Table
public struct MatchedReference: Identifiable, Hashable, Sendable {
    public let id: MeterReference.ID

    public init(id: MeterReference.ID) {
        self.id = id
    }
}
