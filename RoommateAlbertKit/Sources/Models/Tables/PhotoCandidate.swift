import CoreGraphics
import Foundation
import SQLiteData

/// A photo the scan proposes as a reading; nothing enters the history until the user confirms it.
///
/// Kept apart from ``Reading`` so a forgotten filter can never show OCR digits as data, and so a
/// dismissed photo is remembered and never proposed again (ADR-002, ADR-004).
@Table
public struct PhotoCandidate: Identifiable, Hashable, Sendable {
    /// How sure the scan is about the device (ADR-004).
    public enum Tier: String, CaseIterable, QueryBindable, Sendable {
        /// The serial number or barcode matched; only the value needs checking.
        case certain
        /// No number readable, but the image is very similar and the location fits.
        case probable
        /// A different readable number: another meter. Never shown in the queue.
        case rejected
        /// A photo like one of a meter's, but with another number of the same shape and not its
        /// own: possibly a new device after a swap. The review asks, it never confirms a reading.
        case newDevice
    }

    /// Where a candidate stands in the review queue.
    public enum State: String, CaseIterable, QueryBindable, Sendable {
        case open
        case confirmed
        case dismissed
    }

    /// A value read off the photo for one register.
    public struct ReadValue: Codable, Hashable, Sendable {
        /// `nil` when the register could not be told apart; the user picks it on confirmation.
        public var registerID: Register.ID?
        public var obisCode: String?
        /// In the register's smallest unit, like ``Reading/value``.
        public var value: Int
        /// Where the value stands in the photo, normalized with the origin bottom left; the review
        /// zooms to it. `nil` in candidates written before it was stored.
        public var boundingBox: CGRect?
        /// Where text recognition saw the serial number and the value; confirmed as proposed, it
        /// teaches the scan where the device's display stands. `nil` when either was not seen.
        public var geometry: ReadingGeometry?

        /// How the search chose ``registerID``; `nil` where it did not, as in candidates written
        /// before it was stored. Review says so on a card whose register the history chose.
        public var registerChoice: RegisterChoice?

        /// The register was filed by its history, not by a Register Code the photo showed (ADR-016).
        public var registerChosenByHistory: Bool { registerChoice == .history }

        public init(registerID: Register.ID? = nil, obisCode: String? = nil, value: Int, boundingBox: CGRect? = nil, registerChoice: RegisterChoice? = nil) {
            self.registerID = registerID
            self.obisCode = obisCode
            self.value = value
            self.boundingBox = boundingBox
            self.registerChoice = registerChoice
        }

        public init(registerID: Register.ID?, obisCode: String?, value: Int, boundingBox: CGRect?, geometry: ReadingGeometry?) {
            self.init(registerID: registerID, obisCode: obisCode, value: value, boundingBox: boundingBox)
            self.geometry = geometry
        }
    }

    /// What decided a value's register on a device with several (ADR-016).
    public enum RegisterChoice: String, Codable, Hashable, Sendable {
        /// The Register Code the photo shows, as the user filed it before.
        case code
        /// No code was read; the one register the value fits by its history.
        case history
    }

    /// The serial number's and the value's text lines in one photo, as ``DisplayLocation`` measures them.
    public struct ReadingGeometry: Codable, Hashable, Sendable {
        public var serial: Quadrilateral
        public var value: Quadrilateral
        /// The photo's width over its height, which normalized corners need to be measured.
        public var aspectRatio: Double

        public init(serial: Quadrilateral, value: Quadrilateral, aspectRatio: Double) {
            self.serial = serial
            self.value = value
            self.aspectRatio = aspectRatio
        }
    }

    public let id: UUID
    public var photoCloudIdentifier: String
    public var capturedAt: Date
    public var deviceID: MeterDevice.ID?
    /// Feature-print distance to the closest reference image of `deviceID`; `nil` on a probable
    /// photo picked by hand that no meter looked like.
    public var distance: Double?
    public var readSerialNumber: String?
    @Column(as: [ReadValue].JSONRepresentation.self)
    public var readValues: [ReadValue] = []
    public var tier: Tier
    public var state: State

    public init(
        id: UUID,
        photoCloudIdentifier: String,
        capturedAt: Date,
        deviceID: MeterDevice.ID? = nil,
        distance: Double? = nil,
        readSerialNumber: String? = nil,
        readValues: [ReadValue] = [],
        tier: Tier,
        state: State
    ) {
        self.id = id
        self.photoCloudIdentifier = photoCloudIdentifier
        self.capturedAt = capturedAt
        self.deviceID = deviceID
        self.distance = distance
        self.readSerialNumber = readSerialNumber
        self.readValues = readValues
        self.tier = tier
        self.state = state
    }
}
