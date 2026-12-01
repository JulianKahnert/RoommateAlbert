import CustomDump
import Foundation
import InMemoryLogging
@testable import LegacyImport
import Logging
import Testing

extension BaseSuite {
    @Suite struct ImportLogTests {
        @Test func anImportLogsItsSourceAndFormatBeforeItStarts() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.folderExport)
            }

            let requested = try #require(entries.first)
            #expect(requested.message == "Import requested")
            #expect(requested.metadata["path"] == "\(Fixture.folderExport.path(percentEncoded: false))")
            #expect(requested.metadata["isFolder"] == "true")
            #expect(requested.metadata["files"] == "6")
            let detected = try #require(entries.first { $0.message == "Detected the format" })
            #expect(detected.metadata["format"] == "folder")
            let rows = try #require(entries.first { $0.message == "Rows before the import" })
            #expect(rows.metadata["readings"] == "0")
        }

        @Test func eachConsumptionTypeLogsTheRuleThatFoundItsMeter() async throws {
            _ = try await LegacyImporter.liveValue.importFile(url: Fixture.folderExport)

            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.csvExport)
            }

            let electricity = try #require(entries.first { $0.message == "Mapped a consumption type" && $0.metadata["consumptionType"] == "electricity" })
            #expect(electricity.level == .info)
            #expect(electricity.metadata["meterRule"] == "mostReadings")
            #expect(electricity.metadata["meterName"] == "Electricity")
            #expect(electricity.metadata["meterID"] == "\(UUID(4))")
            #expect(electricity.metadata["device"] == "reused")
            #expect(electricity.metadata["register"] == "reused")
            #expect(electricity.metadata["kindRule"] == "existing meter")
        }

        @Test func aNewMeterLogsTheInputsThatDecidedItsKindAndUnits() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.jsonBackup)
            }

            let heating = try #require(entries.first { $0.message == "Mapped a consumption type" && $0.metadata["consumptionType"] == "Heizung" })
            #expect(heating.metadata["kind"] == "heat")
            #expect(heating.metadata["kindRule"] == "symbol")
            #expect(heating.metadata["symbol"] == "sun.max")
            #expect(heating.metadata["unit"] == "kwh")
            #expect(heating.metadata["registerUnit"] == "wattHour")
            let water = try #require(entries.first { $0.message == "Mapped a consumption type" && $0.metadata["consumptionType"] == "water" })
            #expect(water.metadata["kind"] == "coldWater")
            #expect(water.metadata["kindRule"] == "type")
            #expect(water.metadata["unit"] == "m3")
            #expect(water.metadata["registerUnit"] == "liter")
        }

        @Test func aMeterKnownOnlyByItsTypeLogsTheNameDefaults() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.csvExport)
            }

            let electricity = try #require(entries.first { $0.message == "Mapped a consumption type" && $0.metadata["consumptionType"] == "electricity" })
            #expect(electricity.metadata["kindRule"] == "name defaults")
            #expect(electricity.metadata["symbol"] == "none")
        }

        @Test func everyDatapointLogsItsDecisionAtDebugLevel() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.jsonBackup)
            }

            let decisions = entries.filter { $0.message == "Mapped a datapoint" }
            #expect(decisions.count == 9)
            #expect(decisions.allSatisfy { $0.level == .debug })
            let swap = try #require(decisions.first { $0.metadata["id"] == "\(Fixture.datapoint(4))" })
            #expect(swap.metadata["decision"] == "inserted")
            #expect(swap.metadata["previousValue"] == "1200750")
            let typo = try #require(decisions.first { $0.metadata["id"] == "\(Fixture.datapoint(8))" })
            #expect(typo.metadata["decision"] == "skipped: outlier")
            #expect(typo.metadata["previousValue"] == "105500")
            #expect(typo.metadata["nextValue"] == "110250")
        }

        @Test func everyDatapointReadIsAccountedForPerTypeAndInTheSummary() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.jsonBackup)
            }

            let perType = entries.filter { $0.message == "Mapped the datapoints of a consumption type" }
            #expect(perType.map { $0.metadata["consumptionType"]?.description } == ["Heizung", "electricity", "water"])
            #expect(perType.allSatisfy { $0.level == .info })
            let finished = try #require(entries.first { $0.message == "Import finished" })
            #expect(finished.metadata["datapoints.read"] == "9")
            for entry in perType + [finished] {
                let accounting = Accounting(entry)
                let decided = try [accounting.inserted, accounting.knownUUID, accounting.sameValue, accounting.outliers].map { try #require($0) }
                #expect(accounting.read == decided.reduce(0, +), "\(entry.metadata["consumptionType"] ?? "summary")")
            }
            #expect(!entries.contains { $0.level >= .warning })
        }

        @Test func aSecondRunCountsEachDatapointUnderItsReasonPerTypeAndInTheSummary() async throws {
            // A water typo, and a water datapoint without UUID as a handwritten CSV row has one.
            let export = LegacyExport(datapoints: [
                LegacyDatapoint(id: UUID(-1), consumptionType: "electricity", date: .utc(2024, 1, 1), value: 1000, comment: ""),
                LegacyDatapoint(id: UUID(-2), consumptionType: "water", date: .utc(2024, 1, 1), value: 100, comment: ""),
                LegacyDatapoint(id: nil, consumptionType: "water", date: .utc(2024, 2, 1), value: 200, comment: ""),
                LegacyDatapoint(id: UUID(-3), consumptionType: "water", date: .utc(2024, 3, 1), value: 5, comment: ""),
                LegacyDatapoint(id: UUID(-4), consumptionType: "water", date: .utc(2024, 4, 1), value: 250, comment: "")
            ])

            let (_, first) = try await capturingImportLog {
                try await LegacyImporter.liveValue.run(source: InMemorySource(export: export))
            }
            let (_, second) = try await capturingImportLog {
                try await LegacyImporter.liveValue.run(source: InMemorySource(export: export))
            }

            expectNoDifference(
                accountingPerType(in: first),
                ["electricity": Accounting(read: 1, inserted: 1), "water": Accounting(read: 4, inserted: 3, outliers: 1)]
            )
            let firstSummary = try #require(first.first { $0.message == "Import finished" })
            expectNoDifference(Accounting(firstSummary), Accounting(read: 5, inserted: 4, outliers: 1))
            expectNoDifference(
                accountingPerType(in: second),
                ["electricity": Accounting(read: 1, knownUUID: 1), "water": Accounting(read: 4, knownUUID: 2, sameValue: 1, outliers: 1)]
            )
            let secondSummary = try #require(second.first { $0.message == "Import finished" })
            expectNoDifference(Accounting(secondSummary), Accounting(read: 5, knownUUID: 3, sameValue: 1, outliers: 1))
            #expect(secondSummary.metadata["readings.skipped"] == "4")
        }

        @Test func everyTariffLogsItsDecisionAtDebugLevel() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.jsonBackup)
            }
            let (_, secondRun) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.jsonBackup)
            }

            let decisions = entries.filter { $0.message == "Mapped a tariff" }
            #expect(decisions.count == 2)
            #expect(decisions.allSatisfy { $0.level == .debug && $0.metadata["decision"] == "inserted" })
            let later = try #require(decisions.first { $0.metadata["tariff"] == "\(Fixture.tariffTwo)" })
            #expect(later.metadata["validFrom"] == "2023-07-01T00:00:00Z")
            #expect(later.metadata["tariffID"] == "\(UUID.legacyTariff(Fixture.tariffTwo, meter: UUID(4)))")
            #expect(later.metadata["meterID"] == "\(UUID(4))")
            let skipped = secondRun.filter { $0.message == "Mapped a tariff" }
            #expect(skipped.count == 2)
            #expect(skipped.allSatisfy { $0.metadata["decision"] == "skipped: already imported" })
            #expect(!entries.contains { $0.message == "Old tariffs of a meter share a start" })
        }

        @Test func oldTariffsOfAMeterThatShareAStartAreLogged() async throws {
            let export = LegacyExport(
                meters: [Fixture.meters[0]],
                tariffs: [
                    LegacyTariff(id: UUID(-21), consumptionType: "electricity", pricePerUnit: 0.3, basePrice: 10),
                    LegacyTariff(id: UUID(-22), consumptionType: "electricity", pricePerUnit: 0.4, basePrice: 12)
                ]
            )

            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.run(source: InMemorySource(export: export))
            }

            let shared = try #require(entries.first { $0.message == "Old tariffs of a meter share a start" })
            #expect(shared.level == .info)
            #expect(shared.metadata["tariffs"] == "\([UUID(-21), UUID(-22)].map(\.uuidString).sorted().joined(separator: ", "))")
        }

        @Test func theTariffsOnlyImportSaysSoWhenItIsRequested() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importTariffs(url: Fixture.jsonBackup)
            }

            let requested = try #require(entries.first)
            #expect(requested.message == "Import requested")
            #expect(requested.metadata["onlyTariffs"] == "true")
            #expect(!entries.contains { $0.message == "Mapped a datapoint" })
        }

        @Test func theSummaryLogsEveryCountAndTheRowsAfterwards() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.folderExport)
            }

            let finished = try #require(entries.first { $0.message == "Import finished" })
            #expect(finished.level == .info)
            #expect(finished.metadata["meters.inserted"] == "3")
            #expect(finished.metadata["readings.inserted"] == "8")
            #expect(finished.metadata["readingPhotos.inserted"] == "3")
            #expect(finished.metadata["possibleDeviceSwaps"] == "1")
            #expect(finished.metadata["skippedOutliers"] == "1")
            #expect(finished.metadata["tariffs.inserted"] == "2")
            #expect(finished.metadata["tariffs.skipped"] == "0")
            #expect(finished.metadata["skippedTariffs"] == "0")
            #expect(finished.metadata["duration"] != nil)
            let rows = try #require(entries.last { $0.message == "Rows after the import" })
            #expect(rows.metadata["readings"] == "8")
        }

        @Test func theCoreDataStoreLogsItsRowsPerEntityAndItsExternalFiles() async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: Fixture.coreDataStore)
            }

            let read = try #require(entries.first { $0.message == "Read the Core Data store" })
            #expect(read.metadata["meters"] == "3")
            #expect(read.metadata["datapoints"] == "9")
            #expect(read.metadata["tariffs"] == "2")
            #expect(read.metadata["datapointsWithPhotos"] == "3")
            #expect(read.metadata["externalDataFiles"] == "1")
            #expect(read.metadata["missingExternalFiles"] == "0")
        }

        @Test(arguments: [
            (Fixture.jsonBackup, "Read a JSON file", "9"),
            (Fixture.csvExport, "Read the CSV file", "9"),
            (Fixture.folderExport, "Read an export folder", "9")
        ])
        func everyFormatLogsWhatItRead(url: URL, message: String, datapoints: String) async throws {
            let (_, entries) = try await capturingImportLog {
                try await LegacyImporter.liveValue.importFile(url: url)
            }

            let read = try #require(entries.first { "\($0.message)" == message })
            #expect(read.metadata["datapoints"].map { "\($0)" } == datapoints)
        }

        @Test func failingRowCountsAreLoggedAndTheImportStillSucceeds() async throws {
            struct CountFailure: Error {}

            let (report, entries) = try await capturingImportLog {
                try await importLegacyData(from: FolderExportSource(url: Fixture.folderExport)) { _ in throw CountFailure() }
            }

            #expect(report.readings == .init(inserted: 8))
            let failures = entries.filter { $0.message == "Counting rows failed" }
            #expect(failures.count == 2)
            #expect(failures.allSatisfy { $0.level == .warning && $0.error is CountFailure })
            #expect(!entries.contains { $0.message == "Import failed" })
        }

        @Test func aFailingImportLogsTheErrorBeforeItIsThrown() async throws {
            let file = try Fixture.loneFile("RoommateAlbert-meters.json")

            let (_, entries) = await capturingImportLog {
                await #expect(throws: LegacyImportError.self) {
                    try await LegacyImporter.liveValue.importFile(url: file)
                }
            }

            let failure = try #require(entries.last)
            #expect(failure.level == .error)
            #expect(failure.message == "Import failed")
            #expect(failure.error as? LegacyImportError == .partOfFolderExport(path: file.path(percentEncoded: false)))
            #expect(failure.metadata["description"] == "\(LegacyImportError.partOfFolderExport(path: file.path(percentEncoded: false)))")
        }
    }
}

/// Runs `operation` with the import logging into memory from debug level on, and returns what
/// it logged.
func capturingImportLog<T>(_ operation: () async throws -> T) async rethrows -> (T, [InMemoryLogHandler.Entry]) {
    let handler = InMemoryLogHandler()
    var logger = Logger(label: "LegacyImport") { _ in handler }
    logger.logLevel = .debug
    let result = try await LegacyImportLog.$logger.withValue(logger) {
        try await operation()
    }
    return (result, handler.entries)
}

/// What a log line says became of the datapoints read; `nil` for a key the line lacks.
private struct Accounting: Equatable {
    var read: Int?
    var inserted: Int? = 0
    var knownUUID: Int? = 0
    var sameValue: Int? = 0
    var outliers: Int? = 0
}

extension Accounting {
    init(_ entry: InMemoryLogHandler.Entry) {
        func number(_ key: String) -> Int? {
            entry.metadata[key].flatMap { Int($0.description) }
        }
        self.init(
            read: number("datapoints.read"),
            inserted: number("readings.inserted"),
            knownUUID: number("readings.skipped.knownUUID"),
            sameValue: number("readings.skipped.sameValue"),
            outliers: number("skippedOutliers")
        )
    }
}

/// Each consumption type's accounting line in `entries`, by type.
private func accountingPerType(in entries: [InMemoryLogHandler.Entry]) -> [String: Accounting] {
    let lines = entries.filter { $0.message == "Mapped the datapoints of a consumption type" }
    return Dictionary(lines.map { ("\($0.metadata["consumptionType"] ?? "")", Accounting($0)) }) { first, _ in first }
}
