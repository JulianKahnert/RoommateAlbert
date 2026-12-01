import Dependencies
import DependenciesMacros
import Foundation

/// The seam in front of the photo library (ADR-003): nothing above it imports Photos.
///
/// Live values: `.photoKit` and `.folder(_:)` in `PhotoLibrary`, registered by the composition
/// roots. `.demo` lives in `RecognitionDemo`.
@DependencyClient
public struct PhotoLibraryClient: Sendable {
    public var authorizationStatus: @Sendable () async throws -> PhotoLibraryAuthorization
    /// Shows the system's permission prompt while the status is `notDetermined`; afterwards it only
    /// returns the status.
    public var requestAuthorization: @Sendable () async throws -> PhotoLibraryAuthorization
    /// Photos taken or changed after `since`, newest first; `nil` lists the whole library.
    public var assets: @Sendable (_ since: Date?) async throws -> [PhotoAsset]
    /// The encoded image, scaled so its longer side is at most `maxPixelSize`.
    public var image: @Sendable (_ localIdentifier: String, _ maxPixelSize: Int) async throws -> Data
    /// The `PHCloudIdentifier` string that other devices can resolve, if the photo has one yet.
    public var cloudIdentifier: @Sendable (_ localIdentifier: String) async throws -> String?
    /// Resolves a stored cloud identifier back to this device's local identifier.
    public var localIdentifier: @Sendable (_ cloudIdentifier: String) async throws -> String?
    /// When the photo was taken: `PHAsset.creationDate` through PhotoKit, EXIF `DateTimeOriginal`
    /// (with `OffsetTimeOriginal` when present) from a folder.
    ///
    /// A photo without EXIF, such as one saved from a messenger, gets the date it entered the
    /// library through PhotoKit and `nil` from a folder.
    public var captureDate: @Sendable (_ localIdentifier: String) async throws -> Date?
    /// The cloud identifiers of many photos in one lookup, by local identifier; a photo without one
    /// is left out, never given a stand-in that only this device resolves.
    public var cloudIdentifiers: @Sendable (_ localIdentifiers: [String]) async throws -> [String: String]
    /// This library's photos for cloud identifiers another device stored, in one lookup, by cloud
    /// identifier; only photos that synced here, never a look-alike matched by content where the
    /// system can tell them apart.
    public var syncedLocalIdentifiers: @Sendable (_ cloudIdentifiers: [String]) async throws -> [String: String]
}

extension PhotoLibraryClient: TestDependencyKey {
    public static let testValue = Self()
}

/// What the app may see of the photo library.
public enum PhotoLibraryAuthorization: String, Hashable, Sendable {
    case notDetermined
    case denied
    /// Only the photos the user picked; the UI has to say so instead of quietly finding less.
    case limited
    case authorized
}

/// One photo's metadata, enough for the scan's prefilter.
public struct PhotoAsset: Identifiable, Hashable, Sendable {
    public var id: String { localIdentifier }
    public var localIdentifier: String
    /// Capture time as the library records it, cheap to read, for the scan's prefilter.
    ///
    /// A candidate's date comes from ``PhotoLibraryClient/captureDate`` instead.
    public var capturedAt: Date?
    public var modifiedAt: Date?
    public var location: GeoCoordinate?
    public var isScreenshot: Bool

    public init(
        localIdentifier: String,
        capturedAt: Date?,
        modifiedAt: Date? = nil,
        location: GeoCoordinate? = nil,
        isScreenshot: Bool = false
    ) {
        self.localIdentifier = localIdentifier
        self.capturedAt = capturedAt
        self.modifiedAt = modifiedAt
        self.location = location
        self.isScreenshot = isScreenshot
    }
}

/// A point on Earth, kept free of CoreLocation so `Models` stays framework-neutral.
public struct GeoCoordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}
