import Dependencies
import DependenciesTestSupport
import Foundation
@testable import LegacyImport
import Models
import RecognitionDemo
import SQLiteData
import Testing
import TestSupport

/// Import suites extend this one: a fresh in-memory database per test, incrementing UUIDs for the
/// rows the import inserts, the demo recognizer, UTC for CSV dates without a time and for the days
/// tariffs start on, and a clock that never waits.
@Suite(
    .dependencies {
        $0.calendar = .utcGregorian
        $0.uuid = .incrementing
        $0.continuousClock = ImmediateClock()
        $0.timeZone = .gmt
        $0.date.now = .utc(2026, 9, 26)
        $0[MeterRecognizer.self] = .demo
        try $0.bootstrapDatabase(at: ":memory:")
    }
)
struct BaseSuite {}

/// Every row of the eight tables an import writes, each ordered by ID.
struct Tables: Equatable {
    var meters: [Meter] = []
    var devices: [MeterDevice] = []
    var registers: [Register] = []
    var readings: [Reading] = []
    var readingPhotos: [ReadingPhoto] = []
    var references: [MeterReference] = []
    var tariffs: [Tariff] = []
    var tariffPrices: [TariffPrice] = []

    static func fetch() throws -> Tables {
        @Dependency(\.defaultDatabase) var database
        return try database.read { db in
            try Tables(
                meters: Meter.order(by: \.id).fetchAll(db),
                devices: MeterDevice.order(by: \.id).fetchAll(db),
                registers: Register.order(by: \.id).fetchAll(db),
                readings: Reading.order(by: \.id).fetchAll(db),
                readingPhotos: ReadingPhoto.order(by: \.id).fetchAll(db),
                references: MeterReference.order(by: \.id).fetchAll(db),
                tariffs: Tariff.order(by: \.id).fetchAll(db),
                tariffPrices: TariffPrice.order(by: \.id).fetchAll(db)
            )
        }
    }
}

func datapoint(_ id: Int, _ consumptionType: String, _ date: Date, _ value: Double, photo: LegacyPhoto? = nil) -> LegacyDatapoint {
    LegacyDatapoint(id: UUID(id), consumptionType: consumptionType, date: date, value: value, photo: photo, comment: "")
}

/// A source that hands out a fixed export, for cases no fixture file covers.
struct InMemorySource: LegacySource {
    var export: LegacyExport

    func read() -> LegacyExport {
        export
    }
}

/// The rows the synthetic data set becomes, before photos. Groups are imported in the order of
/// their `consumptionType`, so UUIDs count up through `Heizung`, `electricity`, `water`. The water
/// typo `Fixture.datapoint(8)` is left out.
enum Expected {
    static let demoPrint = Data(repeating: 0, count: 768)

    static var tables: Tables {
        Tables(
            meters: [
                Meter(id: UUID(0), name: "Heizung", kind: .heat, legacyID: Fixture.heating),
                Meter(id: UUID(4), name: "Electricity", kind: .electricity, latitude: 52.5000, longitude: 13.4000, legacyID: Fixture.electricity),
                Meter(id: UUID(11), name: "Water", kind: .coldWater, legacyID: Fixture.water)
            ],
            devices: [
                MeterDevice(id: UUID(1), meterID: UUID(0), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2023, 1, 15, hour: 12)),
                MeterDevice(id: UUID(5), meterID: UUID(4), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2023, 1, 1, hour: 8)),
                MeterDevice(id: UUID(12), meterID: UUID(11), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2023, 1, 1, hour: 8))
            ],
            registers: [
                Register(id: UUID(2), meterID: UUID(0), name: "Main", unit: .wattHour),
                Register(id: UUID(6), meterID: UUID(4), name: "Main", unit: .wattHour),
                Register(id: UUID(13), meterID: UUID(11), name: "Main", unit: .liter)
            ],
            readings: [
                Reading(id: UUID(3), registerID: UUID(2), deviceID: UUID(1), value: 5_000_000, readAt: .utc(2023, 1, 15, hour: 12), source: .import, legacyID: Fixture.datapoint(7)),
                Reading(id: UUID(7), registerID: UUID(6), deviceID: UUID(5), value: 1_000_500, readAt: .utc(2023, 1, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(1)),
                Reading(id: UUID(8), registerID: UUID(6), deviceID: UUID(5), value: 1_100_250, readAt: .utc(2023, 2, 1, hour: 8).addingTimeInterval(0.25), source: .import, legacyID: Fixture.datapoint(2)),
                Reading(id: UUID(9), registerID: UUID(6), deviceID: UUID(5), value: 1_200_750, readAt: .utc(2023, 3, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(3)),
                // Falls, and the old app has nothing after it: kept on the one device.
                Reading(id: UUID(10), registerID: UUID(6), deviceID: UUID(5), value: 20_500, readAt: .utc(2023, 4, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(4)),
                Reading(id: UUID(14), registerID: UUID(13), deviceID: UUID(12), value: 100_123, readAt: .utc(2023, 1, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(5)),
                Reading(id: UUID(15), registerID: UUID(13), deviceID: UUID(12), value: 105_500, readAt: .utc(2023, 2, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(6)),
                Reading(id: UUID(16), registerID: UUID(13), deviceID: UUID(12), value: 110_250, readAt: .utc(2023, 3, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(9))
            ],
            // Keyed by the old tariffs' UUIDs and the meter, so they take no incrementing ID.
            tariffs: [
                Tariff(id: .legacyTariff(Fixture.tariffOne, meter: UUID(4)), meterID: UUID(4), validFrom: .utc(2023, 1, 1), baseFeePerMonth: 12_500_000),
                Tariff(id: .legacyTariff(Fixture.tariffTwo, meter: UUID(4)), meterID: UUID(4), validFrom: .utc(2023, 7, 1), baseFeePerMonth: 13_000_000)
            ]
            .sorted { $0.id.uuidString < $1.id.uuidString },
            tariffPrices: [
                TariffPrice(
                    id: .legacyTariffPrice(Fixture.tariffOne, register: UUID(6)),
                    tariffID: .legacyTariff(Fixture.tariffOne, meter: UUID(4)),
                    registerID: UUID(6),
                    pricePerUnit: 320_000
                ),
                TariffPrice(
                    id: .legacyTariffPrice(Fixture.tariffTwo, register: UUID(6)),
                    tariffID: .legacyTariff(Fixture.tariffTwo, meter: UUID(4)),
                    registerID: UUID(6),
                    pricePerUnit: 350_000
                )
            ]
            .sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    /// The rows of a source without tariffs, such as a CSV.
    static var tablesWithoutTariffs: Tables {
        var tables = tables
        tables.tariffs = []
        tables.tariffPrices = []
        return tables
    }

    /// The same rows plus a reading photo for every photo, and a reference for each photo that is
    /// not on the falling datapoint.
    static var tablesWithPhotos: Tables {
        get throws {
            var tables = tables
            tables.readingPhotos = try [(Fixture.datapoint(1), UUID(7)), (Fixture.datapoint(3), UUID(9)), (Fixture.datapoint(4), UUID(10))]
                .map { datapoint, readingID in
                    try ReadingPhoto(id: .legacyReadingPhoto(datapoint), readingID: readingID, image: Fixture.photo(datapoint))
                }
                .sorted { $0.id.uuidString < $1.id.uuidString }
            // A reference keeps its datapoint's date, which is its reading's.
            tables.references = try [(Fixture.datapoint(1), UUID(7)), (Fixture.datapoint(3), UUID(9))]
                .map { datapoint, readingID in
                    try MeterReference(
                        id: .legacyReference(datapoint),
                        deviceID: UUID(5),
                        image: Fixture.photo(datapoint),
                        featurePrint: demoPrint,
                        visionRevision: 2,
                        capturedAt: tables.readings.first { $0.id == readingID }?.readAt
                    )
                }
                .sorted { $0.id.uuidString < $1.id.uuidString }
            return tables
        }
    }

    /// The electricity reading that falls from 1200.75 to 20.5 kWh.
    static let fallingReading = ImportReport.PossibleDeviceSwap(
        meterID: UUID(4),
        meterName: "Electricity",
        registerID: UUID(6),
        registerName: "Main",
        unit: .wattHour,
        readingID: UUID(10),
        legacyID: Fixture.datapoint(4),
        readAt: .utc(2023, 4, 1, hour: 8),
        value: 20_500
    )

    /// The water value with a dropped digit, 10.75 between 105.5 and 110.25 m³.
    static let waterTypo = ImportReport.SkippedOutlier(legacyID: Fixture.datapoint(8), consumptionType: "water", readAt: .utc(2023, 2, 15, hour: 8), value: 10_750)

    /// A source with photos keeps all three with their readings, and two become references.
    static func firstRun(photos: Int = 0, references: Int = 0, skippedReferences: [ImportReport.SkippedReference] = []) -> ImportReport {
        ImportReport(
            meters: .init(inserted: 3),
            meterDevices: .init(inserted: 3),
            registers: .init(inserted: 3),
            datapointsRead: 9,
            readings: .init(inserted: 8),
            readingPhotos: .init(inserted: photos),
            meterReferences: .init(inserted: references),
            possibleDeviceSwaps: [fallingReading],
            skippedOutliers: [waterTypo],
            skippedReferences: skippedReferences,
            tariffs: .init(inserted: 2)
        )
    }

    static func secondRun(photos: Int = 0, references: Int = 0, skippedReferences: [ImportReport.SkippedReference] = []) -> ImportReport {
        ImportReport(
            meters: .init(skipped: 3),
            meterDevices: .init(skipped: 3),
            registers: .init(skipped: 3),
            datapointsRead: 9,
            readings: .init(skipped: 8),
            readingsSkippedKnownUUID: 8,
            readingPhotos: .init(skipped: photos),
            meterReferences: .init(skipped: references),
            possibleDeviceSwaps: [fallingReading],
            skippedOutliers: [waterTypo],
            skippedReferences: skippedReferences,
            tariffs: .init(skipped: 2)
        )
    }

    /// Both fixture tariffs, left out for `reason`, by default because no meter of their type exists yet.
    static func skippedTariffs(_ reason: ImportReport.SkippedTariff.Reason = .noMeter) -> [ImportReport.SkippedTariff] {
        [Fixture.tariffOne, Fixture.tariffTwo].map {
            ImportReport.SkippedTariff(legacyID: $0, consumptionType: "electricity", reason: reason)
        }
    }

    static let swapPhotoSkipped = ImportReport.SkippedReference(legacyID: Fixture.datapoint(4), reason: .possibleDeviceSwap)
}
