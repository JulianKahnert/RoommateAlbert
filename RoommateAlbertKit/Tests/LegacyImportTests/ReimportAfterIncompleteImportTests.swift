import CustomDump
import Foundation
@testable import LegacyImport
import Models
import Testing
import TestSupport

extension BaseSuite {
    /// 2.0.0 skipped every datapoint below the meter's highest one, so after a meter replacement it
    /// left out the new counter's readings. Importing the same data again brings them back (#45).
    @Suite struct ReimportAfterIncompleteImportTests {
        let importer = LegacyImporter.liveValue

        @Test func aReRunAddsTheReadingsAfterAMeterReplacementThatAnEarlierImportLeftOut() async throws {
            let beforeReplacement = [
                datapoint(-1, "water", .utc(2024, 1, 1), 100),
                datapoint(-2, "water", .utc(2024, 2, 1), 200),
                datapoint(-3, "water", .utc(2024, 3, 1), 300)
            ]
            let afterReplacement = [
                datapoint(-4, "water", .utc(2024, 4, 1), 5),
                datapoint(-5, "water", .utc(2024, 5, 1), 60),
                datapoint(-6, "water", .utc(2024, 6, 1), 120),
                datapoint(-7, "water", .utc(2024, 7, 1), 250)
            ]
            // What 2.0.0 left: the datapoints before the first fall.
            _ = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: beforeReplacement)))

            let report = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: beforeReplacement + afterReplacement)))

            #expect(report.readings == .init(inserted: 4, skipped: 3))
            #expect(report.readingsSkippedKnownUUID == 3)
            #expect(report.skippedOutliers.isEmpty)
            #expect(report.possibleDeviceSwaps.map(\.legacyID) == [UUID(-4)])
            let readings = try Tables.fetch().readings.sorted { $0.readAt < $1.readAt }
            expectNoDifference(readings.map(\.legacyID), (1...7).map { UUID(-$0) })
            expectNoDifference(readings.map(\.value), [100_000, 200_000, 300_000, 5_000, 60_000, 120_000, 250_000])
        }
    }
}
