import ArgumentParser
import Dependencies
import Foundation
import LegacyImport
import Logging
import Models

/// Imports data of the old app; the CLI's one call site of `LegacyImport` (ADR-006).
///
/// Idempotent like the app's import: a second run of the same source reports every row as skipped.
/// A full run also adds back what the user deleted since; `--tariffs-only` adds nothing but tariffs.
struct ImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Import data of the old RoommateAlbert app."
    )

    @OptionGroup var options: DatabaseOptions

    @Option(help: "JSON backup, export folder or its datapoints file, CSV file or private.sqlite of the old app.", transform: { URL(filePath: $0) })
    var source: URL

    @Option(help: "The format of --source. Detected from the file extension or the folder's content when omitted.")
    var format: LegacyFormat?

    @Flag(help: "Add only the old tariffs, to the meters an earlier import made; meters, readings and photos stay as they are.")
    var tariffsOnly = false

    @Flag(help: "Log debug lines as well; info and above go to standard error either way.")
    var verbose = false

    func run() async throws {
        // One bootstrap per process, and a process runs one command.
        LoggingSystem.bootstrap { [verbose] label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = verbose ? .debug : .info
            return handler
        }
        try prepareLiveDependencies(database: options.database)
        @Dependency(LegacyImporter.self) var importer
        let report: ImportReport
        if let format {
            let legacySource = format.source(at: source)
            if tariffsOnly {
                report = try await importer.runTariffs(source: legacySource)
            } else {
                report = try await importer.run(source: legacySource)
            }
        } else if tariffsOnly {
            report = try await importer.importTariffs(url: source)
        } else {
            report = try await importer.importFile(url: source)
        }
        print(report.summary)
    }
}

extension LegacyFormat: ExpressibleByArgument {}

extension ImportReport {
    /// The report as the terminal shows it.
    var summary: String {
        var lines = [
            "meters            \(meters.summary)",
            "meter devices     \(meterDevices.summary)",
            "registers         \(registers.summary)",
            "readings          \(readings.summary)",
            "reading photos    \(readingPhotos.summary)",
            "meter references  \(meterReferences.summary)",
            "tariffs           \(tariffs.summary)"
        ]
        if !possibleDeviceSwaps.isEmpty {
            lines.append("Possible device swaps, imported below the reading before; record the replacement in the app:")
            for swap in possibleDeviceSwaps {
                lines.append(
                    "  \(swap.readAt.ISO8601Format())  \(swap.value) on \(swap.meterName) \(swap.registerName) (meter \(swap.meterID))  datapoint \(swap.legacyID?.uuidString ?? "without ID")"
                )
            }
        }
        if !skippedOutliers.isEmpty {
            lines.append("Single low values between higher ones, taken for typos and not imported:")
            for outlier in skippedOutliers {
                lines.append("  \(outlier.readAt.ISO8601Format())  \(outlier.value) of \(outlier.consumptionType)  datapoint \(outlier.legacyID?.uuidString ?? "without ID")")
            }
        }
        if !skippedReferences.isEmpty {
            lines.append("Photos that did not become a reference:")
            for skipped in skippedReferences {
                lines.append("  datapoint \(skipped.legacyID)  \(skipped.reason.summary)")
            }
        }
        if !failedReadingPhotos.isEmpty {
            lines.append("Photos not kept with their reading, retried on the next run:")
            for legacyID in failedReadingPhotos {
                lines.append("  datapoint \(legacyID)")
            }
        }
        if !skippedTariffs.isEmpty {
            lines.append("Tariffs not imported:")
            for skipped in skippedTariffs {
                lines.append("  tariff \(skipped.legacyID) of \(skipped.consumptionType)  \(skipped.reason.summary)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension ImportReport.Counts {
    var summary: String {
        "\(inserted) inserted, \(skipped) skipped"
    }
}

extension ImportReport.SkippedReference.Reason {
    var summary: String {
        switch self {
        case .possibleDeviceSwap:
            return "possible device swap: added to the new device once the replacement is recorded and the import runs again"

        case .unreadableImage:
            return "unreadable image"

        case let .featurePrintFailed(error):
            return "feature print failed, retried on the next run: \(error)"

        case let .storingFailed(error):
            return "storing failed, retried on the next run: \(error)"

        case .noReadingYet:
            return "no reading from its datapoint: import the datapoints, then this source again, unless the datapoint was a duplicate"
        }
    }
}

extension ImportReport.SkippedTariff.Reason {
    var summary: String {
        switch self {
        case .noMeter:
            return "no meter of its type yet: import the source with the readings, then this one again"

        case .meterRemoved:
            return "its meter was removed in the previous version"

        case .invalidPrice:
            return "its price or base price is negative, not a finite number, or above \(Money.maximum / Money.scale)"

        case .coveredByExistingTariffs:
            return "the meter's own tariffs apply from its start on or earlier"
        }
    }
}
