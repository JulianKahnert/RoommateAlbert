#if DEBUG
    import CoreGraphics
    import Dependencies
    import Foundation
    import Models
    import SQLiteData

    extension DependencyValues {
        /// An in-memory database filled with the preview catalog, plus the demo ports.
        ///
        /// Shared by `#Preview`s and snapshot tests, so both render the same content:
        /// - Electricity with HT and NT, thirteen readings each from June 2024 to June 2025; the
        ///   latest HT reading keeps its photo
        /// - Cold water whose device was replaced on 14 February 2025, with a reading on each side
        /// - tariffs: electricity has one from the beginning and a dearer one from 1 January 2025,
        ///   each with a price for HT and NT; water has one from the beginning
        /// - three open candidates: HT and water are plausible, the NT value reads too low
        public mutating func bootstrapPreviewCatalog() throws {
            try bootstrapDatabase(at: ":memory:")
            try defaultDatabase.write { db in
                try db.seed {
                    Meter(id: UUID(1), name: "Electricity", kind: .electricity, latitude: 52.5200, longitude: 13.4050)
                    MeterDevice(
                        id: UUID(1),
                        meterID: UUID(1),
                        serialNumber: "1ESY1160123456",
                        integerDigits: 6,
                        fractionDigits: 1,
                        installedAt: Catalog.date(2024, 1, 1)
                    )
                    Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour)
                    Register(id: UUID(2), meterID: UUID(1), name: "NT", unit: .wattHour)

                    Meter(id: UUID(2), name: "Cold water", kind: .coldWater)
                    MeterDevice(
                        id: UUID(3),
                        meterID: UUID(2),
                        serialNumber: "W-17004221",
                        integerDigits: 5,
                        fractionDigits: 3,
                        installedAt: Catalog.date(2017, 5, 2),
                        removedAt: Catalog.waterSwap
                    )
                    MeterDevice(
                        id: UUID(2),
                        meterID: UUID(2),
                        serialNumber: "W-20231187",
                        integerDigits: 5,
                        fractionDigits: 3,
                        installedAt: Catalog.waterSwap
                    )
                    Register(id: UUID(3), meterID: UUID(2), name: "Water", unit: .liter)

                    Tariff(id: UUID(1), meterID: UUID(1), baseFeePerMonth: 11_900_000)
                    TariffPrice(id: UUID(1), tariffID: UUID(1), registerID: UUID(1), pricePerUnit: 342_000)
                    TariffPrice(id: UUID(2), tariffID: UUID(1), registerID: UUID(2), pricePerUnit: 271_000)
                    Tariff(id: UUID(2), meterID: UUID(1), validFrom: Catalog.day(2025, 1, 1), baseFeePerMonth: 13_900_000)
                    TariffPrice(id: UUID(3), tariffID: UUID(2), registerID: UUID(1), pricePerUnit: 358_000)
                    TariffPrice(id: UUID(4), tariffID: UUID(2), registerID: UUID(2), pricePerUnit: 283_000)
                    // Per m³, which is what the register's display counts in.
                    Tariff(id: UUID(3), meterID: UUID(2), baseFeePerMonth: 8_500_000)
                    TariffPrice(id: UUID(5), tariffID: UUID(3), registerID: UUID(3), pricePerUnit: 4_310_000)
                }
                try Reading.insert { Catalog.readings }.execute(db)
                let latest = try Reading.where { $0.registerID.eq(UUID(1)) }.order { $0.readAt.desc() }.select(\.id).fetchOne(db)
                if let latest {
                    let photo = ReadingPhoto(
                        id: UUID(1),
                        readingID: latest,
                        image: try DemoPhoto.electricity.imageData,
                        // Where the demo recognizer reads the value.
                        boundingBox: CGRect(x: 0.3, y: 0.55, width: 0.4, height: 0.08)
                    )
                    try ReadingPhoto.insert { photo }.execute(db)
                }
                try db.seed {
                    PhotoCandidate(
                        id: UUID(1),
                        photoCloudIdentifier: DemoPhoto.electricity.cloudIdentifier,
                        capturedAt: Date(timeIntervalSince1970: 1_751_356_800),
                        deviceID: UUID(1),
                        distance: 0.25,
                        readSerialNumber: "1ESY1160123456",
                        readValues: [
                            PhotoCandidate.ReadValue(registerID: UUID(1), obisCode: "1.8.1", value: Catalog.latest(Catalog.highTariff) + 29 * 4_600)
                        ],
                        tier: .certain,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(2),
                        photoCloudIdentifier: DemoPhoto.water.cloudIdentifier,
                        capturedAt: Date(timeIntervalSince1970: 1_751_443_200),
                        deviceID: UUID(2),
                        distance: 0.41,
                        readValues: [PhotoCandidate.ReadValue(value: Catalog.latest(Catalog.newWaterDevice) + 20 * 130)],
                        tier: .probable,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(3),
                        photoCloudIdentifier: DemoPhoto.electricityNight.cloudIdentifier,
                        capturedAt: Catalog.date(2025, 6, 28),
                        deviceID: UUID(1),
                        distance: 0.31,
                        readSerialNumber: "1ESY1160123456",
                        readValues: [
                            PhotoCandidate.ReadValue(registerID: UUID(2), obisCode: "1.8.2", value: Catalog.latest(Catalog.lowTariff) - 45_000)
                        ],
                        tier: .certain,
                        state: .open
                    )
                }
            }
            self[PhotoLibraryClient.self] = .demo
            self[MeterRecognizer.self] = .demo
            self[PhotoScanClient.self] = .demo
        }
    }

    /// The catalog's readings, derived from a daily rate per calendar month so they look seasonal.
    private enum Catalog {
        static let electricityDates = [
            date(2024, 6, 3), date(2024, 7, 5), date(2024, 8, 2), date(2024, 9, 4), date(2024, 10, 6),
            date(2024, 11, 3), date(2024, 12, 5), date(2025, 1, 7), date(2025, 2, 4), date(2025, 3, 6),
            date(2025, 4, 3), date(2025, 5, 5), date(2025, 6, 2)
        ]
        static let oldWaterDeviceDates = [
            date(2024, 6, 10), date(2024, 7, 12), date(2024, 8, 9), date(2024, 9, 10), date(2024, 10, 11),
            date(2024, 11, 12), date(2024, 12, 10), date(2025, 1, 12), waterSwap
        ]
        static let newWaterDeviceDates = [waterSwap, date(2025, 3, 11), date(2025, 4, 13), date(2025, 5, 10), date(2025, 6, 12)]
        static let waterSwap = date(2025, 2, 14)

        // Wh per day, January first: more light and heating in winter.
        static let highTariff = values(from: 11_800_000, on: electricityDates) {
            [7_600, 7_200, 6_400, 5_600, 5_000, 4_600, 4_400, 4_500, 5_000, 5_800, 6_800, 7_800][$0 - 1]
        }
        static let lowTariff = values(from: 4_300_000, on: electricityDates) {
            [3_800, 3_600, 3_200, 2_800, 2_500, 2_300, 2_200, 2_250, 2_500, 2_900, 3_400, 3_900][$0 - 1]
        }
        static let oldWaterDevice = values(from: 1_234_567, on: oldWaterDeviceDates, dailyWater)
        static let newWaterDevice = values(from: 12, on: newWaterDeviceDates, dailyWater)

        static var readings: [Reading] {
            let electricity = zip(electricityDates, zip(highTariff, lowTariff)).flatMap { readAt, values in
                [
                    Reading(id: UUID(), registerID: UUID(1), deviceID: UUID(1), value: values.0, readAt: readAt, source: .photo),
                    Reading(id: UUID(), registerID: UUID(2), deviceID: UUID(1), value: values.1, readAt: readAt, source: .photo)
                ]
            }
            let oldWater = zip(oldWaterDeviceDates, oldWaterDevice).map { readAt, value in
                Reading(id: UUID(), registerID: UUID(3), deviceID: UUID(3), value: value, readAt: readAt, source: .manual)
            }
            let newWater = zip(newWaterDeviceDates, newWaterDevice).map { readAt, value in
                Reading(id: UUID(), registerID: UUID(3), deviceID: UUID(2), value: value, readAt: readAt, source: .photo)
            }
            return electricity + oldWater + newWater
        }

        static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else {
                preconditionFailure("Invalid catalog date \(year)-\(month)-\(day)")
            }
            return date
        }

        /// The start of a day, where ``date(_:_:_:)`` is its noon: a tariff starts on a whole day.
        static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
                preconditionFailure("Invalid catalog day \(year)-\(month)-\(day)")
            }
            return date
        }

        /// The last value of a series `values(from:on:_:)` built, which is never empty.
        static func latest(_ values: [Int]) -> Int {
            values[values.count - 1]
        }

        private static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return calendar
        }()

        // Liters per day, January first: more watering in summer.
        private static func dailyWater(_ month: Int) -> Int {
            [105, 100, 105, 110, 120, 130, 135, 130, 120, 110, 105, 110][month - 1]
        }

        /// Each value adds the daily rate of the previous reading's month for every day since.
        private static func values(from start: Int, on dates: [Date], _ dailyRate: (Int) -> Int) -> [Int] {
            var values = [start]
            for (previous, next) in zip(dates, dates.dropFirst()) {
                let days = calendar.dateComponents([.day], from: previous, to: next).day ?? 0
                values.append((values.last ?? start) + days * dailyRate(calendar.component(.month, from: previous)))
            }
            return values
        }
    }
#endif
