import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import LegacyImport
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// How old tariffs come in: the day each starts, the meter each belongs to, the tariffs the user
    /// entered, and the import that adds nothing but tariffs.
    @Suite struct TariffImportTests {
        @Dependency(\.defaultDatabase) var database
        let importer = LegacyImporter.liveValue

        // MARK: Starts

        @Test func aTariffWithOnlyAnEndIsTheFirstAndADatelessOneStartsTheDayAfter() async throws {
            // The old app's usual history: the intro's tariff got an end, the next one no dates.
            let starts = try await importedStarts([
                LegacyTariff(id: UUID(-21), consumptionType: "electricity", endDate: .utc(2023, 6, 30, hour: 15), pricePerUnit: 0.3, basePrice: 10),
                LegacyTariff(id: UUID(-22), consumptionType: "electricity", pricePerUnit: 0.4, basePrice: 12)
            ])

            expectNoDifference(starts, [UUID(-21): nil, UUID(-22): .utc(2023, 7, 1)])
        }

        @Test func aDatelessTariffStartsTheDayAfterTheEndOfADatedOne() async throws {
            let starts = try await importedStarts([
                LegacyTariff(id: UUID(-21), consumptionType: "electricity", startDate: .utc(2023, 1, 1), endDate: .utc(2023, 12, 31), pricePerUnit: 0.3, basePrice: 10),
                LegacyTariff(id: UUID(-22), consumptionType: "electricity", pricePerUnit: 0.4, basePrice: 12)
            ])

            expectNoDifference(starts, [UUID(-21): .utc(2023, 1, 1), UUID(-22): .utc(2024, 1, 1)])
        }

        @Test func tariffsWithOnlyAStartFollowADatelessFirstOne() async throws {
            let starts = try await importedStarts([
                LegacyTariff(id: UUID(-21), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: 10),
                LegacyTariff(id: UUID(-22), consumptionType: "electricity", startDate: .utc(2023, 1, 1, hour: 15), pricePerUnit: 0.4, basePrice: 11),
                LegacyTariff(id: UUID(-23), consumptionType: "electricity", startDate: .utc(2024, 3, 1), pricePerUnit: 0.5, basePrice: 12)
            ])

            expectNoDifference(starts, [UUID(-21): nil, UUID(-22): .utc(2023, 1, 1), UUID(-23): .utc(2024, 3, 1)])
        }

        @Test func datelessTariffsApplyFromTheBeginning() async throws {
            // Two of them share the start; the log says so, and their IDs decide which applies.
            let starts = try await importedStarts([
                LegacyTariff(id: UUID(-21), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: 10),
                LegacyTariff(id: UUID(-22), consumptionType: "electricity", pricePerUnit: 0.4, basePrice: 12)
            ])

            expectNoDifference(starts, [UUID(-21): nil, UUID(-22): nil])
        }

        @Test func aTariffWithoutAStartBeginsTheDayAfterTheEndOfThePredecessorItNames() async throws {
            let starts = try await importedStarts([
                LegacyTariff(id: UUID(-21), consumptionType: "electricity", startDate: .utc(2023, 1, 1), endDate: .utc(2023, 3, 31), pricePerUnit: 0.3, basePrice: 10),
                LegacyTariff(id: UUID(-22), consumptionType: "electricity", startDate: .utc(2023, 4, 1), endDate: .utc(2023, 6, 30), pricePerUnit: 0.4, basePrice: 11),
                LegacyTariff(id: UUID(-23), consumptionType: "electricity", pricePerUnit: 0.5, basePrice: 12, previous: UUID(-21))
            ])

            // `previous` goes before the latest end, though no version of the old app wrote it.
            expectNoDifference(starts, [UUID(-21): .utc(2023, 1, 1), UUID(-22): .utc(2023, 4, 1), UUID(-23): .utc(2023, 4, 1)])
        }

        // MARK: Tariffs only

        @Test func theTariffsOnlyImportChangesNoOtherTableAndBringsBackNothingTheUserDeleted() async throws {
            let source = JSONBackupSource(url: Fixture.jsonBackup)
            _ = try await importer.run(source: source)
            // What a build without tariffs left, after the user deleted a reading and the heating
            // meter and entered an electricity tariff from May on.
            try await database.write { db in
                try Tariff.delete().execute(db)
                try Reading.find(UUID(8)).delete().execute(db)
                try Meter.find(UUID(0)).delete().execute(db)
                try Tariff.insert { Tariff(id: UUID(-1), meterID: UUID(4), validFrom: .utc(2023, 5, 1), baseFeePerMonth: 15_000_000) }.execute(db)
                try TariffPrice.insert { TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(6), pricePerUnit: 400_000) }.execute(db)
            }
            let before = try Tables.fetch()

            let report = try await importer.runTariffs(source: source)

            // The first old tariff fills the time before the user's own; the second starts after it.
            let covered = ImportReport.SkippedTariff(legacyID: Fixture.tariffTwo, consumptionType: "electricity", reason: .coveredByExistingTariffs)
            expectNoDifference(report, ImportReport(tariffs: .init(inserted: 1), skippedTariffs: [covered]))
            let imported = try #require(Expected.tables.tariffs.first { $0.id == .legacyTariff(Fixture.tariffOne, meter: UUID(4)) })
            let importedPrice = try #require(Expected.tables.tariffPrices.first { $0.tariffID == imported.id })
            var expected = before
            expected.tariffs = (before.tariffs + [imported]).sorted { $0.id.uuidString < $1.id.uuidString }
            expected.tariffPrices = (before.tariffPrices + [importedPrice]).sorted { $0.id.uuidString < $1.id.uuidString }
            expectNoDifference(try Tables.fetch(), expected)

            let again = try await importer.runTariffs(source: source)

            expectNoDifference(again, ImportReport(tariffs: .init(skipped: 1), skippedTariffs: [covered]))
            expectNoDifference(try Tables.fetch(), expected)
        }

        @Test func theTariffsOnlyImportOfAFileAddsNeitherPhotosNorReferences() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            try await database.write { db in try Tariff.delete().execute(db) }

            let report = try await importer.importTariffs(url: Fixture.folderExport)

            expectNoDifference(report, ImportReport(tariffs: .init(inserted: 2)))
            expectNoDifference(try Tables.fetch(), Expected.tables)
        }

        @Test func theTariffsOnlyImportMakesNoMeterAndLeavesTheTariffsForLater() async throws {
            let report = try await importer.runTariffs(source: JSONBackupSource(url: Fixture.jsonBackup))

            expectNoDifference(report, ImportReport(skippedTariffs: Expected.skippedTariffs()))
            expectNoDifference(try Tables.fetch(), Tables())
        }

        // MARK: The user's own tariffs

        @Test func aTariffTheUserEnteredFromTheBeginningKeepsEveryOldOneOut() async throws {
            let source = JSONBackupSource(url: Fixture.jsonBackup)
            _ = try await importer.run(source: source)
            let manual = Tariff(id: UUID(-1), meterID: UUID(4), baseFeePerMonth: 15_000_000)
            try await database.write { db in
                try Tariff.delete().execute(db)
                try Tariff.insert { manual }.execute(db)
            }

            let report = try await importer.run(source: source)

            #expect(report.tariffs == .init())
            expectNoDifference(report.skippedTariffs, Expected.skippedTariffs(.coveredByExistingTariffs))
            expectNoDifference(try Tables.fetch().tariffs, [manual])
        }

        @Test func aTariffTheUserEnteredForAnotherMeterKeepsNoOldOneOut() async throws {
            try await database.write { db in
                try Meter.insert { Meter(id: UUID(-1), name: "Water", kind: .coldWater, legacyID: Fixture.water) }.execute(db)
                try Tariff.insert { Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 3_000_000) }.execute(db)
            }

            let report = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))

            #expect(report.tariffs == .init(inserted: 2))
            #expect(report.skippedTariffs.isEmpty)
        }

        // MARK: Meters

        @Test func aTariffWhoseMeterThePreviousVersionRemovedIsReportedAsSuchOnEveryRun() async throws {
            let export = LegacyExport(
                meters: [Fixture.meters[0]],
                datapoints: [Fixture.datapoints[0]],
                tariffs: [LegacyTariff(id: UUID(-71), consumptionType: "gas", pricePerUnit: 1, basePrice: 1)]
            )
            let removed = [ImportReport.SkippedTariff(legacyID: UUID(-71), consumptionType: "gas", reason: .meterRemoved)]

            let first = try await importer.run(source: InMemorySource(export: export))
            let second = try await importer.run(source: InMemorySource(export: export))

            expectNoDifference(first.skippedTariffs, removed)
            expectNoDifference(second.skippedTariffs, removed)
            #expect(try Tables.fetch().tariffs.isEmpty)
        }

        @Test func tariffsOfARenamedTypeFindTheOneMeter() async throws {
            // The meters list from before a rename, the datapoints and a tariff from after it.
            let export = LegacyExport(
                meters: [Fixture.meters[0]],
                datapoints: [LegacyDatapoint(id: UUID(-61), consumptionType: "Strom", date: .utc(2023, 1, 1, hour: 8), value: 1_000, comment: "")],
                tariffs: [
                    LegacyTariff(id: UUID(-62), consumptionType: "electricity", endDate: .utc(2023, 12, 31), pricePerUnit: 0.3, basePrice: 10),
                    LegacyTariff(id: UUID(-63), consumptionType: "Strom", startDate: .utc(2024, 1, 1), pricePerUnit: 0.4, basePrice: 11)
                ]
            )

            let report = try await importer.run(source: InMemorySource(export: export))

            #expect(report.tariffs == .init(inserted: 2))
            let tables = try Tables.fetch()
            #expect(tables.meters.map(\.name) == ["Electricity"])
            #expect(tables.tariffs.map(\.meterID) == [UUID(0), UUID(0)])
        }

        // MARK: Two devices

        @Test func aBackupOfAnotherDevicesImportKeepsEveryPriceOnItsTariffsMeter() async throws {
            _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))
            let backup = FileManager.default.temporaryDirectory.appending(path: "tariffs-\(UUID().uuidString).sqlite")
            try await database.writeBackup(to: backup)

            // The second device imports the same old data into meters of its own.
            try await withDependencies {
                $0.uuid = UUIDGenerator { UUID() }
                try $0.bootstrapDatabase(at: ":memory:")
            } operation: {
                @Dependency(\.defaultDatabase) var other
                _ = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))

                let report = try await other.importBackup(from: backup)

                #expect(report.tariffs == .init(inserted: 2))
                #expect(report.tariffPrices == .init(inserted: 2))
                let (tariffs, prices, registers) = try await other.read { db in
                    try (Tariff.all.fetchAll(db), TariffPrice.all.fetchAll(db), Register.all.fetchAll(db))
                }
                let meterOfRegister = Dictionary(uniqueKeysWithValues: registers.map { ($0.id, $0.meterID) })
                let meterOfTariff = Dictionary(uniqueKeysWithValues: tariffs.map { ($0.id, $0.meterID) })
                #expect(prices.count == 4)
                #expect(prices.allSatisfy { meterOfRegister[$0.registerID] == meterOfTariff[$0.tariffID] })
                // Both electricity meters keep their two tariffs.
                #expect(Dictionary(grouping: tariffs, by: \.meterID).values.map(\.count) == [2, 2])
            }
        }

        /// The day each of `tariffs` starts on, imported for the electricity meter, the only one the
        /// export knows, which the import makes `UUID(0)`.
        private func importedStarts(_ tariffs: [LegacyTariff]) async throws -> [UUID: Date?] {
            let report = try await importer.run(source: InMemorySource(export: LegacyExport(meters: [Fixture.meters[0]], tariffs: tariffs)))
            #expect(report.tariffs == .init(inserted: tariffs.count))
            let stored = try Tables.fetch().tariffs
            return Dictionary(
                uniqueKeysWithValues: tariffs.compactMap { tariff in
                    stored.first { $0.id == .legacyTariff(tariff.id, meter: UUID(0)) }.map { (tariff.id, $0.validFrom) }
                }
            )
        }
    }
}
