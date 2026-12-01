import CryptoKit
import Foundation
import SQLiteData

/// A photo a device's library search has looked at without finding an open suggestion; syncs, so
/// another device skips it instead of searching it again.
///
/// The primary key comes from the photo's identity (``id(for:)``), so two devices marking one photo
/// write one row. Deleted when the photo becomes an open suggestion, which makes every other device
/// search it again (its ``ScannedAsset`` goes with the marker).
@Table
public struct SearchedPhoto: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// The cloud identifier as the marking device stored it, resolved on another device by PhotoKit.
    public var photoCloudIdentifier: String

    public init(id: UUID, photoCloudIdentifier: String) {
        self.id = id
        self.photoCloudIdentifier = photoCloudIdentifier
    }

    /// The marker's key for a stored photo identifier; `nil` for a `local:` one no other device resolves.
    ///
    /// A cloud identifier reads `<asset GUID>:<code>:<hash>`; PhotoKit's equality ignores the hash, so
    /// the key does too. Identifiers of another shape (`folder:`) count as a whole.
    public static func id(for cloudIdentifier: String) -> UUID? {
        guard !cloudIdentifier.hasPrefix("local:") else { return nil }
        let parts = cloudIdentifier.split(separator: ":", omittingEmptySubsequences: false)
        let identity = parts.count >= 2 && UUID(uuidString: String(parts[0])) != nil ? parts.prefix(2).joined(separator: ":") : cloudIdentifier
        return nameBased(identity)
    }

    // RFC 9562 version 5; Foundation only generates random UUIDs.
    private static func nameBased(_ name: String) -> UUID {
        // Fixed for searched photos; changing it orphans every marker already in iCloud.
        let namespace: uuid_t = (0x3E, 0x91, 0x0C, 0x5B, 0x7F, 0x24, 0x4A, 0x8D, 0xB6, 0x13, 0x58, 0xE2, 0x9F, 0x47, 0x0A, 0xC1)
        let digest = Insecure.SHA1.hash(data: withUnsafeBytes(of: namespace) { Data($0) } + Data(name.utf8))
        var bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }
}

/// A marker this device looked up without finding a photo to link it to; stays on the device.
///
/// The next search waits a day after the first miss, two after the second, up to 32, instead of
/// asking PhotoKit in every pass about a photo that may never sync here.
@Table
public struct SearchedPhotoLookup: Identifiable, Hashable, Sendable {
    public let id: SearchedPhoto.ID
    public var lookedUpAt: Date
    public var attempts = 1

    public init(id: SearchedPhoto.ID, lookedUpAt: Date, attempts: Int = 1) {
        self.id = id
        self.lookedUpAt = lookedUpAt
        self.attempts = attempts
    }
}
