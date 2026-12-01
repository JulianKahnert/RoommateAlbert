import ArgumentParser
import Foundation
import Models

/// Fits the reading selection's weights over the `--dump` files of several `calibrate` runs at
/// once, so leave-one-meter-out spans every photo set without measuring the photos again.
///
/// Output goes to standard output: it is this command's result, not a log.
struct FitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fit",
        abstract: "Fit the reading selection's weights to the photos of several calibrate --dump files and compare them with the shipped ones, leave-one-meter-out."
    )

    @Option(
        parsing: .upToNextOption,
        help: ArgumentHelp("JSON files calibrate --dump wrote, one per photo set.", valueName: "file"),
        transform: { URL(filePath: $0) }
    )
    var dumps: [URL]

    func run() throws {
        let sets = try dumps.map { url in
            do {
                return (name: url.lastPathComponent, outcomes: try PhotoOutcome.jsonDecoder.decode([PhotoOutcome].self, from: Data(contentsOf: url)))
            } catch {
                throw UnreadableDump(path: url.path(percentEncoded: false), underlying: error)
            }
        }
        let printer = ReadingFitPrinter(report: ReadingFitReport(outcomes: sets.flatMap(\.outcomes)))
        printer.print()
        printer.print(sets: sets)
    }
}

/// A dump that does not read as `[PhotoOutcome]`, with the file it came from.
private struct UnreadableDump: Error, CustomStringConvertible {
    var path: String
    var underlying: any Error

    var description: String {
        "\(path): \(underlying)"
    }
}
