import ArgumentParser
import Foundation
import Models

/// Measures every stage of the pipeline on labeled meter photos and recommends the candidate
/// threshold (ADR-004: thresholds come from own photos, never from blog posts).
///
/// Uses the same ports and image sizes as the pipeline, so the distances are the ones the app
/// compares. Output goes to standard output: it is this command's result, not a log.
struct CalibrateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "calibrate",
        abstract: "Measure distances, precision and recall per threshold, and read accuracy on labeled meter photos."
    )

    @Option(help: "Folder with the meter photos.", transform: { URL(filePath: $0) })
    var images: URL

    @Option(help: "labels.csv with the columns file,serial,register,reading,decimals,value,note.", transform: { URL(filePath: $0) })
    var labels: URL

    @Option(help: "Candidate threshold the stage metrics are measured at; defaults to the pipeline's calibrated value.")
    var threshold: Double?

    @Option(help: "Longer side in pixels for feature prints instead of the pipeline's.")
    var printSize: Int?

    @Option(help: "Longer side in pixels for text and barcodes instead of the pipeline's.")
    var recognitionSize: Int?

    @Flag(help: "Also list every photo with what each stage read on it.")
    var details = false

    @Flag(help: "Read the displays with text recognition alone, as on a device without the language model.")
    var withoutModel = false

    @Flag(help: "Read every value without learned display spot and without history, as the first search for a new meter does.")
    var coldStart = false

    @Flag(help: "Fit the reading selection's weights to the labeled photos and compare them with the shipped ones, leave-one-meter-out.")
    var fit = false

    @Option(help: "Write every photo's outcome as JSON to this file, for analysis without re-running.", transform: { URL(filePath: $0) })
    var dump: URL?

    func run() async throws {
        // Nothing is written; the pipeline's ports only need some database to exist.
        try prepareLiveDependencies(database: ":memory:", photos: images, languageModel: !withoutModel)
        let labels = try GroundTruthLabel.parse(Data(contentsOf: labels))
        var measurement = PhotoMatchingMeasurement()
        measurement.configuration.featurePrintPixelSize = printSize ?? measurement.configuration.featurePrintPixelSize
        measurement.configuration.recognitionPixelSize = recognitionSize ?? measurement.configuration.recognitionPixelSize
        measurement.isColdStart = coldStart
        let photos = try await measurement.observe(labels)
        let pairs = try await measurement.pairs(photos)
        let outcomes = try await measurement.outcomes(photos, pairs: pairs, labels: labels)
        let threshold = threshold ?? measurement.configuration.candidateThreshold

        CalibrationPrinter(
            labels: labels,
            photos: photos,
            pairs: pairs,
            outcomes: outcomes,
            report: PhotoMatchingReport(outcomes: outcomes, labels: labels, threshold: threshold),
            isColdStart: coldStart,
            configuration: measurement.configuration
        )
        .print(details: details)
        if fit {
            ReadingFitPrinter(report: ReadingFitReport(outcomes: outcomes, labels: labels)).print()
        }
        if let dump {
            try PhotoOutcome.jsonEncoder.encode(outcomes).write(to: dump)
        }
    }
}

/// Formats the calibration as plain text, one section per pipeline stage.
private struct CalibrationPrinter {
    var labels: [GroundTruthLabel]
    var photos: [ObservedPhoto]
    var pairs: [PhotoPair]
    var outcomes: [PhotoOutcome]
    var report: PhotoMatchingReport
    var isColdStart: Bool
    var configuration: PhotoScan.Configuration

    func print(details: Bool) {
        let meters = Set(photos.map { SerialNumber.normalized($0.serial) }).count
        Swift.print("Labels: \(labels.count) rows, \(labels.count { $0.serial != nil }) with a serial")
        Swift.print("Photos measured: \(photos.count) of \(meters) meters; pairs: \(pairs.count), copies of one shot left out")
        guard !photos.isEmpty else {
            Swift.print("Nothing to measure: no row with a serial whose photo is in the folder.")
            return
        }

        let samples = pairs.map { DistanceSample(distance: $0.distance, isSameMeter: $0.isSameMeter) }
        let sweep = Calibration.sweep(samples, thresholds: (1...40).map { Double($0) / 40 })
        Swift.print("")
        Swift.print("Feature-print distance (Vision revision 2, squared Euclidean, \(configuration.featurePrintPixelSize) px)")
        Swift.print("  same meter:  \(format(DistanceSummary(pairs.filter(\.isSameMeter).map(\.distance))))")
        Swift.print("  other meter: \(format(DistanceSummary(pairs.filter { !$0.isSameMeter }.map(\.distance))))")
        Swift.print("  threshold  precision  recall   F2     same  other")
        for metrics in sweep {
            Swift.print(
                "  \(fixed(metrics.threshold, 3))      \(fixed(metrics.precision, 3))    \(fixed(metrics.recall, 3))    \(fixed(metrics.recallWeightedScore, 3))  \(pad(metrics.truePositives, 5))  \(pad(metrics.falsePositives, 5))"
            )
        }
        Swift.print("  recommended threshold (best F2): \(Calibration.recommendedThreshold(sweep).map { fixed($0, 3) } ?? "none"), pipeline uses \(fixed(configuration.candidateThreshold, 3))")

        Swift.print("")
        Swift.print("Candidates at threshold \(fixed(report.threshold, 3)), every other labeled shot as reference")
        Swift.print("  recall: \(format(report.candidates))")
        Swift.print("  another meter within threshold: \(format(report.falseCandidates))")
        Swift.print("  nearest photo shows another meter: \(format(report.nearerToAnotherMeter))")
        if let pairwise = Calibration.sweep(samples, thresholds: [report.threshold]).first {
            let otherPairs = pairwise.falsePositives + samples.count { !$0.isSameMeter && $0.distance > report.threshold }
            Swift.print("  pairs: recall \(fixed(pairwise.recall, 3)), precision \(fixed(pairwise.precision, 3)), other-meter pairs within threshold \(format(StageCount(hits: pairwise.falsePositives, total: otherPairs)))")
        }

        Swift.print("")
        Swift.print("Identity (barcode or serial on the \(configuration.recognitionPixelSize) px image)")
        Swift.print("  serial read correctly: \(format(report.serialsRead))")
        Swift.print("  wrong assignments: \(report.wrongAssignments.count)\(report.wrongAssignments.isEmpty ? "" : " " + report.wrongAssignments.joined(separator: ", "))")
        for (serial, count) in perMeter(\.serialsRead) {
            Swift.print("    \(serial): \(format(count))")
        }

        Swift.print("")
        Swift.print("New-meter questions (another number shaped like the serial of the meter a photo looks like)")
        Swift.print("  with every meter enrolled: \(report.newDeviceQuestions.count)\(report.newDeviceQuestions.isEmpty ? "" : " " + report.newDeviceQuestions.joined(separator: ", "))")
        Swift.print("  with the photo's own number hidden: \(format(report.newDeviceQuestionsWithoutOwnNumber))")

        Swift.print("")
        Swift.print("Reading (the value the scan proposes against the labeled drums, `?` drums left out)")
        if isColdStart {
            Swift.print("  cold start: no display spot and no history, as the first search for a new meter")
        } else {
            Swift.print("  display spot and history leave-one-out from the other labeled photos")
        }
        let asked = outcomes.filter { !$0.modelAnswers.isEmpty }
        Swift.print("  language model: answered on \(asked.count) of \(outcomes.count) photos, asked twice on \(asked.count { $0.modelAnswers.count > 1 })")
        Swift.print("  digits correct: \(format(report.readingDigits))")
        Swift.print("  readings with every legible digit right: \(format(report.exactReadings))")
        Swift.print("  right value among the candidates: \(format(report.exactAmongCandidates))")
        Swift.print("  last legible drum wrong or missing: \(format(report.lastDigitErrors))")
        let confusions = report.confusions.sorted { ($1.value, "\($0.key.expected)\($0.key.read)") < ($0.value, "\($1.key.expected)\($1.key.read)") }
        Swift.print("  confusions (label → read): \(confusions.isEmpty ? "none" : confusions.prefix(10).map { "\($0.key.expected)→\($0.key.read) ×\($0.value)" }.joined(separator: ", "))")
        for (serial, count) in perMeter(\.readingDigits) {
            Swift.print("    \(serial): \(format(count))")
        }
        Swift.print("  OBIS register read correctly: \(format(report.registers))")
        guard details else { return }

        Swift.print("")
        Swift.print("Per photo: file | label serial, register, reading | read serial, register, reading | candidates | model answers | register answer | own, other distance")
        for (photo, outcome) in zip(photos, outcomes) {
            let label = photo.label
            Swift.print([
                label.file,
                "\(photo.serial) \(label.register ?? "-") \(label.reading ?? "-")",
                "\(outcome.serial ?? "-") \(outcome.register ?? "-") \(outcome.reading ?? "-")",
                outcome.readingCandidates.prefix(5).joined(separator: " "),
                outcome.modelAnswers.isEmpty ? "-" : outcome.modelAnswers.joined(separator: " "),
                // Quoted: an empty answer, a display without code, differs from a question not asked.
                outcome.registerAnswer.map { "register \"\($0)\"" } ?? "-",
                "\(outcome.ownMeterDistance.map { fixed($0, 3) } ?? "-") \(outcome.otherMeterDistance.map { fixed($0, 3) } ?? "-")"
            ].joined(separator: " | "))
            if let region = outcome.modelRegion {
                Swift.print("    model read \(region)")
            }
            if let spot = outcome.spot {
                Swift.print("    spot \(format(spot))")
            }
            if let sample = outcome.displaySample {
                Swift.print("    teaches \(format(sample)) from \"\(outcome.displayLine ?? "")\"")
            }
            for line in outcome.textLines {
                Swift.print("    text \"\(line.string)\" size \(fixed(line.characterSize, 4))")
            }
            for candidate in outcome.candidateFeatures {
                Swift.print("    \(format(candidate, expected: label.reading))")
            }
        }
    }

    private func format(_ location: DisplayLocation) -> String {
        "along \(fixed(location.along, 2)) across \(fixed(location.across, 2)) size \(fixed(location.size, 2)) length \(fixed(location.length, 2))"
    }

    private func format(_ candidate: CandidateFeatures, expected: String?) -> String {
        var verdict = "-"
        if let expected, !expected.isEmpty {
            verdict = ReadingScore(read: candidate.digits, expected: expected).accuracy == 1 ? "ok" : "wrong"
        }
        let features = candidate.features
        return "cand \(candidate.digits) \(candidate.source) \(candidate.fit) \(verdict) score \(fixed(candidate.score, 2)) p \(fixed(candidate.probability, 3))"
            + " | text \(Int(features.isText)) digits \(Int(features.isDigitsStyle)) inc \(Int(features.isIncomplete))"
            + " size \(fixed(features.logRelativeSize, 2)) dist \(fixed(features.distanceFromSpot, 2)) viol \(Int(features.violates))"
            + " dev \(fixed(features.logDeviation, 2)) agree \(Int(features.agreement)) pad \(Int(features.paddedZeros))"
    }

    /// One stage's count per meter, recomputed from the photos of that serial alone.
    private func perMeter(_ stage: KeyPath<PhotoMatchingReport, StageCount>) -> [(String, StageCount)] {
        Dictionary(grouping: zip(photos, outcomes), by: { SerialNumber.normalized($0.0.serial) })
            .map { serial, group in
                (serial, PhotoMatchingReport(outcomes: group.map(\.1), labels: labels, threshold: report.threshold)[keyPath: stage])
            }
            .sorted { $0.0 < $1.0 }
    }

    private func format(_ count: StageCount) -> String {
        "\(count.hits)/\(count.total) (\(count.rate.map { fixed($0 * 100, 1) + " %" } ?? "no photos"))"
    }

    private func format(_ summary: DistanceSummary) -> String {
        "n=\(summary.count)  min \(fixed(summary.minimum, 3))  q1 \(fixed(summary.lowerQuartile, 3))  median \(fixed(summary.median, 3))  q3 \(fixed(summary.upperQuartile, 3))  max \(fixed(summary.maximum, 3))"
    }

    private func fixed(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US_POSIX")))
    }

    private func pad(_ value: Int, _ width: Int) -> String {
        String(repeating: " ", count: max(0, width - String(value).count)) + String(value)
    }
}
