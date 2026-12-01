import Foundation
import Logging
import Models

/// What one import run did, table by table, and what it left for the user to decide.
///
/// A second run of the same export reports every row as skipped; the possible device swaps, the
/// skipped outliers, references and tariffs come back on every run until the user resolves them.
public struct ImportReport: Equatable, Sendable {
    /// Rows written, and rows that were already there from an earlier run or another format.
    public struct Counts: Equatable, Sendable {
        public var inserted: Int
        public var skipped: Int

        public init(inserted: Int = 0, skipped: Int = 0) {
            self.inserted = inserted
            self.skipped = skipped
        }
    }

    /// A reading made from a datapoint that lies below the one before it on its device. The old
    /// app knew no device swaps, so it is imported onto the one device and shown, for the user to
    /// record the swap with it as the new device's first reading (ADR-006).
    public struct PossibleDeviceSwap: Equatable, Sendable {
        public var meterID: Meter.ID
        public var meterName: String
        public var registerID: Register.ID
        public var registerName: String
        public var unit: Register.Unit
        /// The reading this run or an earlier one made from the datapoint.
        public var readingID: Reading.ID
        /// The old datapoint's UUID; `nil` for a CSV row without one.
        public var legacyID: UUID?
        public var readAt: Date
        /// In the register's smallest unit, like ``Reading/value``.
        public var value: Int

        public init(
            meterID: Meter.ID,
            meterName: String,
            registerID: Register.ID,
            registerName: String,
            unit: Register.Unit,
            readingID: Reading.ID,
            legacyID: UUID?,
            readAt: Date,
            value: Int
        ) {
            self.meterID = meterID
            self.meterName = meterName
            self.registerID = registerID
            self.registerName = registerName
            self.unit = unit
            self.readingID = readingID
            self.legacyID = legacyID
            self.readAt = readAt
            self.value = value
        }
    }

    /// A datapoint below the one before it on its device, while the next datapoint of its type is
    /// back at that value or above: a typo in the old data, left out with its photo.
    public struct SkippedOutlier: Equatable, Sendable {
        /// The old datapoint's UUID; `nil` for a CSV row without one.
        public var legacyID: UUID?
        /// The type the old app named the datapoint's meter by.
        public var consumptionType: String
        public var readAt: Date
        /// In the smallest unit, like ``Reading/value``.
        public var value: Int

        public init(legacyID: UUID?, consumptionType: String, readAt: Date, value: Int) {
            self.legacyID = legacyID
            self.consumptionType = consumptionType
            self.readAt = readAt
            self.value = value
        }
    }

    /// An old photo that did not become a ``MeterReference`` in this run.
    public struct SkippedReference: Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            /// Its datapoint is a ``PossibleDeviceSwap``; the photo likely shows the new device. Once
            /// the swap is recorded, the next run adds it to the device its reading is on.
            case possibleDeviceSwap
            /// The file is missing or holds no image.
            case unreadableImage
            /// The recognizer failed; a later run tries again.
            case featurePrintFailed(String)
            /// Writing it to the database failed; a later run tries again.
            case storingFailed(String)
            /// No reading carries the photo's datapoint UUID. Either the datapoint is not imported
            /// yet, and importing it and then this export again adds the photo, or the import took
            /// the datapoint for a duplicate of another reading.
            case noReadingYet
        }

        /// The UUID of the datapoint the photo belongs to.
        public var legacyID: UUID
        public var reason: Reason

        public init(legacyID: UUID, reason: Reason) {
            self.legacyID = legacyID
            self.reason = reason
        }
    }

    /// An old tariff that did not become a ``Tariff`` in this run.
    public struct SkippedTariff: Equatable, Sendable {
        public enum Reason: CaseIterable, Hashable, Sendable {
            /// No meter of the tariff's type exists yet. Importing the export with its readings,
            /// and then this one again, adds it.
            case noMeter
            /// The export has readings or meters, but none of the tariff's type: the previous
            /// version kept the tariffs of a meter the user removed. No run imports it.
            case meterRemoved
            /// The price or the base price is negative, no finite number, or larger than
            /// ``Money/maximum``.
            case invalidPrice
            /// The meter has tariffs this import did not make, such as ones the user entered, and
            /// one of them applies from the tariff's start or earlier. Those win: an old tariff
            /// only fills the time before them.
            case coveredByExistingTariffs
        }

        /// The UUID of the old tariff.
        public var legacyID: UUID
        /// The type the old tariff names its meter by.
        public var consumptionType: String
        public var reason: Reason

        public init(legacyID: UUID, consumptionType: String, reason: Reason) {
            self.legacyID = legacyID
            self.consumptionType = consumptionType
            self.reason = reason
        }
    }

    public var meters: Counts
    public var meterDevices: Counts
    public var registers: Counts
    /// The source's datapoints this run mapped; each one is also counted in `readings` or in
    /// `skippedOutliers`. A tariffs-only run maps none.
    public var datapointsRead: Int
    public var readings: Counts
    /// The part of `readings.skipped` whose datapoint UUID a reading carries: an earlier run imported it.
    public var readingsSkippedKnownUUID: Int
    /// The rest of `readings.skipped`: datapoints without a known UUID whose meter has a reading of
    /// the same value within a second.
    public var readingsSkippedSameValue: Int
    /// Old photos kept with the reading made from their datapoint.
    public var readingPhotos: Counts
    public var meterReferences: Counts
    public var possibleDeviceSwaps: [PossibleDeviceSwap]
    public var skippedOutliers: [SkippedOutlier]
    public var skippedReferences: [SkippedReference]
    /// The datapoints whose photo was due as their reading's ``ReadingPhoto`` but could not be
    /// read or stored; a later run tries again, and the log names the error.
    public var failedReadingPhotos: [UUID]
    /// Old tariffs, each with one price per register of its meter.
    public var tariffs: Counts
    /// The old tariffs that were not imported, with the reason; nothing was written for them.
    public var skippedTariffs: [SkippedTariff]

    public init(
        meters: Counts = Counts(),
        meterDevices: Counts = Counts(),
        registers: Counts = Counts(),
        datapointsRead: Int = 0,
        readings: Counts = Counts(),
        readingsSkippedKnownUUID: Int = 0,
        readingsSkippedSameValue: Int = 0,
        readingPhotos: Counts = Counts(),
        meterReferences: Counts = Counts(),
        possibleDeviceSwaps: [PossibleDeviceSwap] = [],
        skippedOutliers: [SkippedOutlier] = [],
        skippedReferences: [SkippedReference] = [],
        failedReadingPhotos: [UUID] = [],
        tariffs: Counts = Counts(),
        skippedTariffs: [SkippedTariff] = []
    ) {
        self.meters = meters
        self.meterDevices = meterDevices
        self.registers = registers
        self.datapointsRead = datapointsRead
        self.readings = readings
        self.readingsSkippedKnownUUID = readingsSkippedKnownUUID
        self.readingsSkippedSameValue = readingsSkippedSameValue
        self.readingPhotos = readingPhotos
        self.meterReferences = meterReferences
        self.possibleDeviceSwaps = possibleDeviceSwaps
        self.skippedOutliers = skippedOutliers
        self.skippedReferences = skippedReferences
        self.failedReadingPhotos = failedReadingPhotos
        self.tariffs = tariffs
        self.skippedTariffs = skippedTariffs
    }
}

extension ImportReport {
    /// Every count, as `<table>.inserted` and `<table>.skipped`, plus the lists' lengths, the
    /// datapoints read and the two reasons behind `readings.skipped`.
    var logMetadata: Logger.Metadata {
        let tables: [(String, Counts)] = [
            ("meters", meters),
            ("meterDevices", meterDevices),
            ("registers", registers),
            ("readings", readings),
            ("readingPhotos", readingPhotos),
            ("meterReferences", meterReferences),
            ("tariffs", tariffs)
        ]
        var metadata: Logger.Metadata = [
            "datapoints.read": "\(datapointsRead)",
            "readings.skipped.knownUUID": "\(readingsSkippedKnownUUID)",
            "readings.skipped.sameValue": "\(readingsSkippedSameValue)",
            "possibleDeviceSwaps": "\(possibleDeviceSwaps.count)",
            "skippedOutliers": "\(skippedOutliers.count)",
            "skippedReferences": "\(skippedReferences.count)",
            "failedReadingPhotos": "\(failedReadingPhotos.count)",
            "skippedTariffs": "\(skippedTariffs.count)"
        ]
        for (table, counts) in tables {
            metadata["\(table).inserted"] = "\(counts.inserted)"
            metadata["\(table).skipped"] = "\(counts.skipped)"
        }
        return metadata
    }
}
