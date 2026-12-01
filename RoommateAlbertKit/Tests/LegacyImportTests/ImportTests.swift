import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import ImageIO
@testable import LegacyImport
import Models
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct ImportTests {
        let importer = LegacyImporter.liveValue

        @Test func jsonBackupBecomesOneMeterDeviceAndRegisterPerConsumptionType() async throws {
            let source = JSONBackupSource(url: Fixture.jsonBackup)

            let first = try await importer.run(source: source)
            expectNoDifference(first, Expected.firstRun())
            expectNoDifference(try Tables.fetch(), Expected.tables)

            let second = try await importer.run(source: source)
            expectNoDifference(second, Expected.secondRun())
            expectNoDifference(try Tables.fetch(), Expected.tables)
        }

        @Test func folderExportAlsoTurnsEveryPhotoIntoAReferenceOfItsDevice() async throws {
            let source = FolderExportSource(url: Fixture.folderExport)

            let first = try await importer.run(source: source)
            expectNoDifference(first, Expected.firstRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)

            let second = try await importer.run(source: source)
            expectNoDifference(second, Expected.secondRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func coreDataStoreImportsLikeTheFolderExport() async throws {
            let source = CoreDataStoreSource(url: Fixture.coreDataStore)

            let first = try await importer.run(source: source)
            expectNoDifference(first, Expected.firstRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)

            let second = try await importer.run(source: source)
            expectNoDifference(second, Expected.secondRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func csvExportCreatesMetersFromTheOldDefaultsOfEachType() async throws {
            let source = CSVSource(url: Fixture.csvExport)

            let first = try await importer.run(source: source)
            expectNoDifference(first, Expected.firstRun().withTariffs(.init()))
            // No meters in a CSV: the type's name decides the kind, no meter knows its location,
            // and the type keys the meter. The export also drops sub-seconds.
            var expected = Expected.tablesWithoutTariffs
            expected.meters[1].latitude = nil
            expected.meters[1].longitude = nil
            expected.meters[0].legacyID = .legacyMeter("Heizung")
            expected.meters[1].legacyID = .legacyMeter("electricity")
            expected.meters[2].legacyID = .legacyMeter("water")
            expected.readings[2].readAt = .utc(2023, 2, 1, hour: 8)
            expectNoDifference(try Tables.fetch(), expected)

            let second = try await importer.run(source: source)
            expectNoDifference(second, Expected.secondRun().withTariffs(.init()))
            expectNoDifference(try Tables.fetch(), expected)
        }

        @Test func handwrittenCSVWithoutIDsIsRecognizedByTimeAndValueOnTheSecondRun() async throws {
            let source = CSVSource(url: Fixture.handwrittenCSV)

            let first = try await importer.run(source: source)
            let tables = try Tables.fetch()
            let second = try await importer.run(source: source)

            #expect(first.readings == .init(inserted: 4))
            #expect(second.readings == .init(skipped: 4))
            expectNoDifference(try Tables.fetch(), tables)
            expectNoDifference(tables.meters, [Meter(id: UUID(0), name: "Gas", kind: .gas, legacyID: .legacyMeter("gas"))])
            expectNoDifference(tables.registers, [Register(id: UUID(2), meterID: UUID(0), name: "Main", unit: .liter)])
            expectNoDifference(
                tables.readings.map { [$0.value, $0.legacyID == nil ? 0 : 1] },
                [[4_711_250, 0], [4_750_500, 0], [4_801_000, 0], [4_850_000, 1]]
            )
        }

        @Test func jsonBackupThenFolderExportOfTheSameDataAddsOnlyThePhotos() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            let report = try await importer.run(source: FolderExportSource(url: Fixture.folderExport))

            #expect(report.readings == .init(skipped: 8))
            #expect(report.tariffs == .init(skipped: 2))
            #expect(report.readingPhotos == .init(inserted: 3))
            #expect(report.meterReferences == .init(inserted: 2))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func readingsAnEarlierRunImportedGetTheirPhotosOnTheNextRun() async throws {
            @Dependency(\.defaultDatabase) var database
            let source = FolderExportSource(url: Fixture.folderExport)
            _ = try await importer.run(source: source)
            // What an import before reading photos existed left behind.
            try await database.write { db in try ReadingPhoto.delete().execute(db) }

            let report = try await importer.run(source: source)

            #expect(report.readingPhotos == .init(inserted: 3))
            #expect(report.meterReferences == .init(skipped: 2))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func unreadablePhotoOfAReadingWithoutItsPhotoCountsAsAFailedReadingPhoto() async throws {
            @Dependency(\.defaultDatabase) var database
            _ = try await importer.run(source: FolderExportSource(url: Fixture.folderExport))
            try await database.write { db in try ReadingPhoto.delete().execute(db) }
            // The same export, its photo files gone since.
            var export = try FolderExportSource(url: Fixture.folderExport).read()
            let missing = LegacyPhoto.file(FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpeg"))
            for index in export.datapoints.indices where export.datapoints[index].photo != nil {
                export.datapoints[index].photo = missing
            }
            export.unattachedPhotos = export.unattachedPhotos.mapValues { _ in missing }

            let report = try await importer.run(source: InMemorySource(export: export))

            expectNoDifference(report.skippedReferences, [Expected.swapPhotoSkipped])
            #expect(report.meterReferences == .init(skipped: 2))
            #expect(report.readingPhotos == .init())
            #expect(report.failedReadingPhotos == [Fixture.datapoint(1), Fixture.datapoint(3), Fixture.datapoint(4)])
        }

        @Test func photoAnEarlierRunKeptWithAnotherReadingIsSkippedAndTheRestStored() async throws {
            let image = try Fixture.photo(Fixture.datapoint(1))
            // A CSV reading an earlier run matched to the datapoint by value, and edited since.
            try await seedGasMeter(readings: [(UUID(-4), legacyID: nil, value: 9_000, photoOf: UUID(-10))])
            let export = LegacyExport(datapoints: [
                LegacyDatapoint(id: UUID(-10), consumptionType: "gas", date: .utc(2024, 1, 1), value: 10, photo: .data(image), comment: ""),
                LegacyDatapoint(id: UUID(-11), consumptionType: "gas", date: .utc(2024, 2, 1), value: 11, photo: .data(image), comment: "")
            ])

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.readings == .init(inserted: 2))
            #expect(report.readingPhotos == .init(inserted: 1, skipped: 1))
            #expect(report.meterReferences == .init(inserted: 2))
            let tables = try Tables.fetch()
            let reading = try #require(tables.readings.first { $0.legacyID == UUID(-11) })
            expectNoDifference(
                Set(tables.readingPhotos.map { [$0.id, $0.readingID] }),
                [[.legacyReadingPhoto(UUID(-10)), UUID(-4)], [.legacyReadingPhoto(UUID(-11)), reading.id]]
            )
        }

        @Test func photoKeptWithOneOfTwoReadingsOfTheSameDatapointIsSkipped() async throws {
            let image = try Fixture.photo(Fixture.datapoint(1))
            // Two devices imported the same old data and merged a backup; the later row has no photo.
            try await seedGasMeter(readings: [
                (UUID(-4), legacyID: UUID(-10), value: 10_000, photoOf: UUID(-10)),
                (UUID(-5), legacyID: UUID(-10), value: 10_000, photoOf: nil)
            ])
            let export = LegacyExport(datapoints: [
                LegacyDatapoint(id: UUID(-10), consumptionType: "gas", date: .utc(2024, 1, 1), value: 10, photo: .data(image), comment: ""),
                LegacyDatapoint(id: UUID(-11), consumptionType: "gas", date: .utc(2024, 2, 1), value: 11, photo: .data(image), comment: "")
            ])

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.readings == .init(inserted: 1, skipped: 1))
            #expect(report.readingPhotos == .init(inserted: 1, skipped: 1))
            #expect(Set(try Tables.fetch().readingPhotos.map(\.id)) == [.legacyReadingPhoto(UUID(-10)), .legacyReadingPhoto(UUID(-11))])
        }

        @Test func photoThatFailsToBeStoredIsReportedAndTheRestStored() async throws {
            @Dependency(\.defaultDatabase) var database
            let image = try Fixture.photo(Fixture.datapoint(1))
            try await database.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER "failingPhoto" BEFORE INSERT ON "readingPhotos"
                    WHEN NEW."readingID" IN (SELECT "id" FROM "readings" WHERE "value" = 10000)
                    BEGIN SELECT RAISE(ABORT, 'injected'); END
                    """)
            }
            let source = InMemorySource(export: LegacyExport(datapoints: [
                LegacyDatapoint(id: UUID(-10), consumptionType: "gas", date: .utc(2024, 1, 1), value: 10, photo: .data(image), comment: ""),
                LegacyDatapoint(id: UUID(-11), consumptionType: "gas", date: .utc(2024, 2, 1), value: 11, photo: .data(image), comment: "")
            ]))

            let first = try await importer.run(source: source)

            #expect(first.readings == .init(inserted: 2))
            #expect(first.readingPhotos == .init(inserted: 1))
            #expect(first.meterReferences == .init(inserted: 1))
            #expect(first.failedReadingPhotos == [UUID(-10)])
            #expect(first.skippedReferences.map(\.legacyID) == [UUID(-10)])
            let skipped = try #require(first.skippedReferences.first)
            guard case .storingFailed = skipped.reason else {
                Issue.record("Expected storingFailed, got \(skipped.reason)")
                return
            }

            try await database.write { db in try db.execute(sql: #"DROP TRIGGER "failingPhoto""#) }
            let second = try await importer.run(source: source)

            #expect(second.readingPhotos == .init(inserted: 1, skipped: 1))
            #expect(second.meterReferences == .init(inserted: 1, skipped: 1))
        }

        @Test func everyRegisterOfTheMeterGetsTheOldPrice() async throws {
            @Dependency(\.defaultDatabase) var database
            try await database.write { db in
                try Meter.insert { Meter(id: UUID(-1), name: "Electricity", kind: .electricity, legacyID: Fixture.electricity) }.execute(db)
                try Register.insert {
                    Register(id: UUID(-2), meterID: UUID(-1), name: "HT", unit: .wattHour)
                }
                .execute(db)
                try Register.insert {
                    Register(id: UUID(-3), meterID: UUID(-1), name: "NT", unit: .wattHour)
                }
                .execute(db)
            }
            let export = LegacyExport(tariffs: [Fixture.tariffs[0]], tariffMeters: [Fixture.meters[0]])

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.tariffs == .init(inserted: 1))
            let prices = try Tables.fetch().tariffPrices
            expectNoDifference(Set(prices.map(\.registerID)), [UUID(-2), UUID(-3)])
            #expect(prices.allSatisfy { $0.pricePerUnit == 320_000 && $0.tariffID == .legacyTariff(Fixture.tariffOne, meter: UUID(-1)) })
        }

        @Test func tariffsAnEarlierRunLeftOutComeInWithoutTouchingAnyOtherRow() async throws {
            @Dependency(\.defaultDatabase) var database
            let source = FolderExportSource(url: Fixture.folderExport)
            _ = try await importer.run(source: source)
            let complete = try Tables.fetch()
            expectNoDifference(complete, try Expected.tablesWithPhotos)
            // What a build without tariffs left behind: the prices go with their tariffs.
            try await database.write { db in try Tariff.delete().execute(db) }
            #expect(try Tables.fetch().tariffPrices.isEmpty)

            let report = try await importer.run(source: source)

            expectNoDifference(
                report,
                Expected.secondRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]).withTariffs(.init(inserted: 2))
            )
            expectNoDifference(try Tables.fetch(), complete)
        }

        @Test func tariffsFindTheirMeterThroughTheMetersFileOfAFolderWithoutDatapoints() async throws {
            @Dependency(\.defaultDatabase) var database
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            try await database.write { db in try Tariff.delete().execute(db) }
            let source = try FolderExportSource(url: Fixture.folderExportWithoutDatapoints())

            let report = try await importer.run(source: source)

            #expect(report.tariffs == .init(inserted: 2))
            #expect(report.skippedTariffs.isEmpty)
            let tables = try Tables.fetch()
            expectNoDifference(tables.tariffs, Expected.tables.tariffs)
            expectNoDifference(tables.tariffPrices, Expected.tables.tariffPrices)
        }

        @Test func tariffsWaitForTheirMeterAndComeInWithTheReadingsImport() async throws {
            let folder = try FolderExportSource(url: Fixture.folderExportWithoutDatapoints())

            let before = try await importer.run(source: folder)

            #expect(before.tariffs == .init())
            expectNoDifference(before.skippedTariffs, Expected.skippedTariffs())
            expectNoDifference(try Tables.fetch(), Tables())

            let backup = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))

            #expect(backup.tariffs == .init(inserted: 2))
            #expect(backup.skippedTariffs.isEmpty)
            expectNoDifference(try Tables.fetch(), Expected.tables)
        }

        @Test func aTariffStartsOnTheDayItsStartDateFallsOnInTheDevicesCalendar() async throws {
            var berlin = Calendar(identifier: .gregorian)
            berlin.timeZone = Fixture.berlin
            let export = LegacyExport(meters: [Fixture.meters[0]], tariffs: [Fixture.tariffs[1]])

            _ = try await withDependencies {
                $0.calendar = berlin
            } operation: {
                try await importer.run(source: InMemorySource(export: export))
            }

            // 2023-07-01 00:00 UTC is 02:00 in Berlin, whose day began two hours earlier.
            #expect(try Tables.fetch().tariffs.map(\.validFrom) == [.utc(2023, 6, 30, hour: 22)])
        }

        @Test func tariffWithAPriceThatIsNoNumberNegativeOrAbsurdlyLargeIsSkippedAndTheRestImported() async throws {
            let export = LegacyExport(
                meters: [Fixture.meters[0]],
                tariffs: [
                    LegacyTariff(id: UUID(-21), consumptionType: "electricity", pricePerUnit: .nan, basePrice: 10),
                    LegacyTariff(id: UUID(-22), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: .infinity),
                    LegacyTariff(id: UUID(-23), consumptionType: "electricity", pricePerUnit: 1e300, basePrice: 10),
                    LegacyTariff(id: UUID(-24), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: 10),
                    LegacyTariff(id: UUID(-25), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: 100_000.5),
                    LegacyTariff(id: UUID(-26), consumptionType: "electricity", pricePerUnit: -0.3, basePrice: 10),
                    LegacyTariff(id: UUID(-27), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: -10)
                ]
            )

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.tariffs == .init(inserted: 1))
            expectNoDifference(
                report.skippedTariffs,
                [UUID(-21), UUID(-22), UUID(-23), UUID(-25), UUID(-26), UUID(-27)]
                    .sorted { $0.uuidString < $1.uuidString }
                    .map { ImportReport.SkippedTariff(legacyID: $0, consumptionType: "electricity", reason: .invalidPrice) }
            )
            #expect(try Tables.fetch().tariffs.map(\.id) == [.legacyTariff(UUID(-24), meter: UUID(0))])
        }

        @Test func csvExportAfterTheBackupAddsNothing() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            let report = try await importer.run(source: CSVSource(url: Fixture.csvExport))

            #expect(report.meters == .init(skipped: 3))
            #expect(report.readings == .init(skipped: 8))
            expectNoDifference(try Tables.fetch(), Expected.tables)
        }

        @Test func datapointsFileAloneImportsLikeTheCSVButKeepsSubSeconds() async throws {
            let source = try JSONBackupSource(url: Fixture.loneFile("RoommateAlbert-datapoints.json"))

            let first = try await importer.run(source: source)
            expectNoDifference(first, Expected.firstRun().withTariffs(.init()))
            var expected = Expected.tablesWithoutTariffs
            expected.meters[1].latitude = nil
            expected.meters[1].longitude = nil
            expected.meters[0].legacyID = .legacyMeter("Heizung")
            expected.meters[1].legacyID = .legacyMeter("electricity")
            expected.meters[2].legacyID = .legacyMeter("water")
            expectNoDifference(try Tables.fetch(), expected)

            let second = try await importer.run(source: source)
            expectNoDifference(second, Expected.secondRun().withTariffs(.init()))
            expectNoDifference(try Tables.fetch(), expected)
        }

        @Test func typeNamedInGermanOrEnglishDecidesKindAndUnitWithoutAMeterList() async throws {
            let types = ["Strom", "GAS", "Wasser", "Warmwasser", "hot water", "Wärme", "Heizung", "Garten"]
            let datapoints = types.enumerated().map { index, type in
                LegacyDatapoint(id: UUID(-index - 1), consumptionType: type, date: .utc(2024, 1, 1), value: 1, comment: "")
            }

            _ = try await importer.run(source: JSONBackupSource(url: Fixture.datapointsFile(datapoints)))

            let tables = try Tables.fetch()
            let kinds = Dictionary(uniqueKeysWithValues: tables.meters.map { ($0.name, $0.kind) })
            let units = Dictionary(uniqueKeysWithValues: tables.registers.map { register in
                (tables.meters.first { $0.id == register.meterID }?.name ?? "", register.unit)
            })
            expectNoDifference(
                kinds,
                [
                    "Strom": .electricity, "GAS": .gas, "Wasser": .coldWater, "Warmwasser": .hotWater, "hot water": .hotWater,
                    "Wärme": .heat, "Heizung": .heat, "Garten": .electricity
                ]
            )
            expectNoDifference(
                units,
                [
                    "Strom": .wattHour, "GAS": .liter, "Wasser": .liter, "Warmwasser": .liter, "hot water": .liter,
                    "Wärme": .wattHour, "Heizung": .wattHour, "Garten": .wattHour
                ]
            )
        }

        @Test func olderDatapointsFileAfterTheBackupAddsOnlyItsMissingReadingsToTheMeterHoldingTheRest() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            // Water typed "Wasser", as before a rename, plus one datapoint the backup lacks.
            var datapoints = Fixture.datapoints.filter { $0.consumptionType == "water" }
            datapoints.append(LegacyDatapoint(id: Fixture.datapoint(10), consumptionType: "water", date: .utc(2023, 4, 1, hour: 8), value: 115, comment: ""))
            for index in datapoints.indices {
                datapoints[index].consumptionType = "Wasser"
            }

            let report = try await importer.run(source: JSONBackupSource(url: Fixture.datapointsFile(datapoints)))

            #expect(report.meters == .init(skipped: 1))
            #expect(report.readings == .init(inserted: 1, skipped: 3))
            var expected = Expected.tables
            expected.readings.append(
                Reading(id: UUID(17), registerID: UUID(13), deviceID: UUID(12), value: 115_000, readAt: .utc(2023, 4, 1, hour: 8), source: .import, legacyID: Fixture.datapoint(10))
            )
            expectNoDifference(try Tables.fetch(), expected)
        }

        @Test func photosOfAFolderWithoutDatapointsWaitForTheirReadings() async throws {
            let source = try FolderExportSource(url: Fixture.folderExportWithoutDatapoints())
            let waiting = Fixture.datapointsWithPhotos.map { ImportReport.SkippedReference(legacyID: $0, reason: .noReadingYet) }

            let before = try await importer.run(source: source)
            expectNoDifference(before, ImportReport(skippedReferences: waiting, skippedTariffs: Expected.skippedTariffs()))
            expectNoDifference(try Tables.fetch(), Tables())

            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            let after = try await importer.run(source: source)
            let again = try await importer.run(source: source)

            // The falling datapoint's photo stays with its reading, and becomes no reference.
            let swapPhoto = [Expected.swapPhotoSkipped]
            expectNoDifference(
                after,
                ImportReport(readingPhotos: .init(inserted: 3), meterReferences: .init(inserted: 2), skippedReferences: swapPhoto, tariffs: .init(skipped: 2))
            )
            expectNoDifference(
                again,
                ImportReport(readingPhotos: .init(skipped: 3), meterReferences: .init(skipped: 2), skippedReferences: swapPhoto, tariffs: .init(skipped: 2))
            )
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func datapointWithAKnownUUIDIsSkippedEvenAfterItWasEdited() async throws {
            let original = LegacyDatapoint(id: UUID(-1), consumptionType: "gas", date: .utc(2024, 1, 1), value: 10, comment: "")
            var edited = original
            edited.date = .utc(2024, 1, 2)
            edited.value = 11

            _ = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: [original])))
            let report = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: [edited])))

            #expect(report.readings == .init(skipped: 1))
            #expect(try Tables.fetch().readings.map(\.value) == [10_000])
        }

        @Test func aFallingSeriesIsImportedOntoTheOneDeviceAndItsFirstLowReadingReportedOnEveryRun() async throws {
            let export = LegacyExport(datapoints: [
                datapoint(-1, "water", .utc(2024, 1, 1), 100),
                datapoint(-2, "water", .utc(2024, 2, 1), 200),
                datapoint(-3, "water", .utc(2024, 3, 1), 5),
                datapoint(-4, "water", .utc(2024, 4, 1), 60)
            ])

            let first = try await importer.run(source: InMemorySource(export: export))
            let second = try await importer.run(source: InMemorySource(export: export))

            let falling = ImportReport.PossibleDeviceSwap(
                meterID: UUID(0),
                meterName: "Water",
                registerID: UUID(2),
                registerName: "Main",
                unit: .liter,
                readingID: UUID(5),
                legacyID: UUID(-3),
                readAt: .utc(2024, 3, 1),
                value: 5_000
            )
            #expect(first.readings == .init(inserted: 4))
            expectNoDifference(first.possibleDeviceSwaps, [falling])
            #expect(second.readings == .init(skipped: 4))
            expectNoDifference(second.possibleDeviceSwaps, [falling])
            let tables = try Tables.fetch()
            #expect(tables.devices.map(\.id) == [UUID(1)])
            #expect(tables.readings.map(\.value) == [100_000, 200_000, 5_000, 60_000])
        }

        @Test(arguments: [250.0, 200])
        func aSingleLowReadingIsSkippedWithItsPhotoWhenTheNextOneIsBackAtTheOneBefore(next: Double) async throws {
            let image = try Fixture.photo(Fixture.datapoint(1))
            let export = LegacyExport(datapoints: [
                datapoint(-1, "water", .utc(2024, 1, 1), 100),
                datapoint(-2, "water", .utc(2024, 2, 1), 200),
                datapoint(-3, "water", .utc(2024, 3, 1), 5, photo: .data(image)),
                datapoint(-4, "water", .utc(2024, 4, 1), next)
            ])

            let first = try await importer.run(source: InMemorySource(export: export))
            let second = try await importer.run(source: InMemorySource(export: export))

            let typo = ImportReport.SkippedOutlier(legacyID: UUID(-3), consumptionType: "water", readAt: .utc(2024, 3, 1), value: 5_000)
            expectNoDifference(
                first,
                ImportReport(meters: .init(inserted: 1), meterDevices: .init(inserted: 1), registers: .init(inserted: 1), datapointsRead: 4, readings: .init(inserted: 3), skippedOutliers: [typo])
            )
            expectNoDifference(
                second,
                ImportReport(
                    meters: .init(skipped: 1),
                    meterDevices: .init(skipped: 1),
                    registers: .init(skipped: 1),
                    datapointsRead: 4,
                    readings: .init(skipped: 3),
                    readingsSkippedKnownUUID: 3,
                    skippedOutliers: [typo]
                )
            )
            #expect(try Tables.fetch().readings.map(\.legacyID) == [UUID(-1), UUID(-2), UUID(-4)])
        }

        @Test(arguments: [199.0, nil])
        func aLowReadingIsImportedWhenTheNextOneStaysBelowTheOneBeforeOrNoneFollows(next: Double?) async throws {
            var datapoints = [
                datapoint(-1, "water", .utc(2024, 1, 1), 100),
                datapoint(-2, "water", .utc(2024, 2, 1), 200),
                datapoint(-3, "water", .utc(2024, 3, 1), 5)
            ]
            if let next {
                datapoints.append(datapoint(-4, "water", .utc(2024, 4, 1), next))
            }

            let report = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: datapoints)))

            #expect(report.skippedOutliers.isEmpty)
            #expect(report.readings == .init(inserted: datapoints.count))
            #expect(report.possibleDeviceSwaps.map(\.legacyID) == [UUID(-3)])
        }

        @Test func aReRunAfterTheRecordedSwapReportsNoSwapAndAddsTheFallingPhotoAsTheNewDevicesReference() async throws {
            let source = FolderExportSource(url: Fixture.folderExport)
            _ = try await importer.run(source: source)
            try await recordElectricitySwapAtTheFallingReading()
            let recorded = try Tables.fetch()

            let report = try await importer.run(source: source)

            expectNoDifference(report.possibleDeviceSwaps, [])
            expectNoDifference(report.skippedReferences, [])
            #expect(report.readings == .init(skipped: 8))
            #expect(report.meterReferences == .init(inserted: 1, skipped: 2))
            var expected = recorded
            expected.references.append(
                MeterReference(
                    id: .legacyReference(Fixture.datapoint(4)),
                    deviceID: UUID(-1),
                    image: try Fixture.photo(Fixture.datapoint(4)),
                    featurePrint: Expected.demoPrint,
                    visionRevision: 2,
                    capturedAt: Expected.fallingReading.readAt
                )
            )
            expected.references.sort { $0.id.uuidString < $1.id.uuidString }
            expectNoDifference(try Tables.fetch(), expected)
        }

        @Test func datapointsALaterRunAddsGoToTheDeviceInstalledAtTheirDate() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            try await recordElectricitySwapAtTheFallingReading()
            let later = LegacyExport(
                meters: [Fixture.meters[0]],
                datapoints: [
                    datapoint(-10, "electricity", .utc(2023, 3, 15, hour: 8), 1250),
                    datapoint(-11, "electricity", .utc(2023, 5, 1, hour: 8), 120.5)
                ]
            )

            let report = try await importer.run(source: InMemorySource(export: later))

            #expect(report.readings == .init(inserted: 2))
            expectNoDifference(report.possibleDeviceSwaps, [])
            let readings = try Tables.fetch().readings
            #expect(readings.first { $0.legacyID == UUID(-10) }?.deviceID == UUID(5))
            #expect(readings.first { $0.legacyID == UUID(-11) }?.deviceID == UUID(-1))
        }

        @Test func aLaterRunWritesToTheRegisterTheImportedReadingsAreOnRatherThanOneAddedBeforeIt() async throws {
            @Dependency(\.defaultDatabase) var database
            // "Feed-in" comes first by row and by name, as a swap that brought it can leave it.
            try await database.write { db in
                try Meter.insert { Meter(id: UUID(-1), name: "Electricity", kind: .electricity, legacyID: .legacyMeter("electricity")) }.execute(db)
                try MeterDevice.insert { MeterDevice(id: UUID(-2), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2024, 1, 1)) }.execute(db)
                try Register.insert { Register(id: UUID(-3), meterID: UUID(-1), name: "Feed-in", unit: .wattHour) }.execute(db)
                try Register.insert { Register(id: UUID(-4), meterID: UUID(-1), name: "Main", unit: .wattHour) }.execute(db)
                try Reading.insert {
                    Reading(id: UUID(-5), registerID: UUID(-4), deviceID: UUID(-2), value: 10_000, readAt: .utc(2024, 1, 1), source: .import, legacyID: UUID(-10))
                }
                .execute(db)
            }
            let export = LegacyExport(datapoints: [
                datapoint(-10, "electricity", .utc(2024, 1, 1), 10),
                datapoint(-11, "electricity", .utc(2024, 2, 1), 11)
            ])

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.readings == .init(inserted: 1, skipped: 1))
            #expect(try Tables.fetch().readings.first { $0.legacyID == UUID(-11) }?.registerID == UUID(-4))
        }

        @Test func referencePrintsComeFromTheScansPrintSize() async throws {
            let longerSides = LockIsolated<[Int]>([])
            _ = try await withDependencies {
                $0[MeterRecognizer.self].featurePrint = { image in
                    let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
                    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                    let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
                    let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
                    longerSides.withValue { $0.append(max(width, height)) }
                    return FeaturePrint(data: Expected.demoPrint, revision: 2)
                }
            } operation: {
                try await importer.run(source: FolderExportSource(url: Fixture.folderExport))
            }

            #expect(!longerSides.value.isEmpty)
            #expect(longerSides.value.allSatisfy { $0 <= PhotoScan.Configuration.calibrated.featurePrintPixelSize })
        }

        @Test func failingFeaturePrintSkipsThePhotoAndALaterRunAddsIt() async throws {
            let source = FolderExportSource(url: Fixture.folderExport)
            let first = try await withDependencies {
                $0[MeterRecognizer.self].featurePrint = { _ in throw NotImplemented("featurePrint") }
            } operation: {
                try await importer.run(source: source)
            }

            #expect(first.meterReferences == .init())
            expectNoDifference(
                first.skippedReferences,
                [
                    Expected.swapPhotoSkipped,
                    ImportReport.SkippedReference(legacyID: Fixture.datapoint(1), reason: .featurePrintFailed("featurePrint is not implemented yet")),
                    ImportReport.SkippedReference(legacyID: Fixture.datapoint(3), reason: .featurePrintFailed("featurePrint is not implemented yet"))
                ]
            )
            #expect(try Tables.fetch().references.isEmpty)
            // The photos need no print to be kept with their readings.
            #expect(first.readingPhotos == .init(inserted: 3))

            let second = try await importer.run(source: source)

            #expect(second.readingPhotos == .init(skipped: 3))
            #expect(second.meterReferences == .init(inserted: 2))
            #expect(second.readings == .init(skipped: 8))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func photoThatIsNoImageIsSkippedWithItsReason() async throws {
            let export = LegacyExport(datapoints: [
                LegacyDatapoint(id: UUID(-1), consumptionType: "gas", date: .utc(2024, 1, 1), value: 1, photo: .data(Data("no image".utf8)), comment: "")
            ])

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.readings == .init(inserted: 1))
            #expect(report.skippedReferences.map(\.legacyID) == [UUID(-1)])
            #expect(report.skippedReferences.first?.reason == .unreadableImage)
        }
    }
}

/// What "Record Meter Replacement" on the falling fixture reading writes: device `UUID(-1)` from
/// its date on, with the reading as its first.
private func recordElectricitySwapAtTheFallingReading() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.uuid) var uuid
    let falling = Expected.fallingReading
    let swap = DeviceSwap.Swap(
        meterID: falling.meterID,
        date: falling.readAt,
        newDevice: MeterDevice(id: UUID(-1), meterID: falling.meterID, integerDigits: 6, fractionDigits: 2, installedAt: falling.readAt)
    )
    try await database.write { db in try DeviceSwap.record(swap, uuid: uuid, db) }
}

/// A gas meter with one device and one register, as the import finds it by its type, holding
/// `readings` from 2024-01-01; `photoOf` names the datapoint whose ``ReadingPhoto`` a reading keeps.
private func seedGasMeter(readings: [(id: Reading.ID, legacyID: UUID?, value: Int, photoOf: UUID?)]) async throws {
    @Dependency(\.defaultDatabase) var database
    let image = try Fixture.photo(Fixture.datapoint(1))
    try await database.write { db in
        try Meter.insert { Meter(id: UUID(-1), name: "Gas", kind: .gas, legacyID: .legacyMeter("gas")) }.execute(db)
        try MeterDevice.insert { MeterDevice(id: UUID(-2), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1)) }.execute(db)
        try Register.insert {
            Register(id: UUID(-3), meterID: UUID(-1), name: "Main", unit: .liter)
        }
        .execute(db)
        for reading in readings {
            try Reading.insert {
                Reading(
                    id: reading.id,
                    registerID: UUID(-3),
                    deviceID: UUID(-2),
                    value: reading.value,
                    readAt: .utc(2024, 1, 1),
                    source: .import,
                    legacyID: reading.legacyID
                )
            }
            .execute(db)
            if let datapoint = reading.photoOf {
                try ReadingPhoto.insert { ReadingPhoto(id: .legacyReadingPhoto(datapoint), readingID: reading.id, image: image) }.execute(db)
            }
        }
    }
}

extension ImportReport {
    func withTariffs(_ tariffs: Counts) -> Self {
        var report = self
        report.tariffs = tariffs
        return report
    }
}
