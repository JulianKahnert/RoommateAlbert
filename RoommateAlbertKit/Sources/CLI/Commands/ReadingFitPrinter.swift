import Foundation
import Models

/// Formats the fit of the reading selection's weights: each weight with the odds it stands for.
struct ReadingFitPrinter {
    var report: ReadingFitReport

    func print() {
        let calibrated = ReadingSelection.Weights.calibrated
        Swift.print("")
        Swift.print("Reading selection fit (conditional logit over every labeled photo's candidates, ridge 0.01)")
        Swift.print("  photos: \(report.photos), candidates: \(report.candidates), photos whose candidates miss the value: \(report.photosWithoutTheValue)")
        Swift.print("  weight          shipped   odds ×   fitted    odds ×")
        for (name, _, weight) in rows {
            let shipped = calibrated[keyPath: weight]
            let fitted = report.weights[keyPath: weight]
            Swift.print("  \(name.padding(toLength: 15, withPad: " ", startingAt: 0)) \(fixed(shipped, 3).padding(toLength: 9, withPad: " ", startingAt: 0)) \(fixed(exp(shipped), 2).padding(toLength: 8, withPad: " ", startingAt: 0)) \(fixed(fitted, 3).padding(toLength: 9, withPad: " ", startingAt: 0)) \(fixed(exp(fitted), 2))")
        }
        Swift.print("  right value chosen: shipped \(format(report.chosenWithCalibratedWeights)), fitted leave-one-meter-out \(format(report.chosenWithFittedWeights))")
        Swift.print("  photos where none is likelier than every candidate under the fitted weights: \(report.noneLikeliest)")
        Swift.print("  fitted, as every argument of Weights.calibrated but confidentProbability: \(rows.map { "\($0.argument): \(fixed(report.weights[keyPath: $0.weight], 3))" }.joined(separator: ", "))")
    }

    /// One line per set of photos the report was fitted to, so a set the fitted weights serve worse shows.
    func print(sets: [(name: String, outcomes: [PhotoOutcome])]) {
        Swift.print("")
        Swift.print("Per dump: right value chosen with the weights shipped, fitted leave-one-meter-out, and fitted to every photo")
        for set in sets {
            let choices = report.choices(in: set.outcomes)
            var line = "  \(set.name): \(set.outcomes.count) photos; shipped \(format(choices.calibrated)), fitted \(format(choices.leftOut)), every photo \(format(choices.fitted))"
            let skipped = set.outcomes.count { $0.meter == nil }
            if skipped > 0 {
                line += "; \(skipped) skipped, dumped without their label's reading and meter: run calibrate --dump again"
            }
            Swift.print(line)
        }
    }

    // The order and argument labels of `ReadingSelection.Weights.init`: the last line gives every argument but `confidentProbability`.
    private var rows: [(name: String, argument: String, weight: KeyPath<ReadingSelection.Weights, Double>)] {
        [
            ("text line", "text", \.text), ("digits style", "digitsStyle", \.digitsStyle), ("incomplete", "incomplete", \.incomplete),
            ("character size", "characterSize", \.characterSize), ("distance", "distance", \.distance), ("violation", "violation", \.violation),
            ("deviation", "deviation", \.deviation), ("agreement", "agreement", \.agreement), ("padding", "padding", \.padding), ("none", "none", \.none)
        ]
    }

    private func format(_ count: StageCount) -> String {
        "\(count.hits)/\(count.total) (\(count.rate.map { fixed($0 * 100, 1) + " %" } ?? "no photos"))"
    }

    private func fixed(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US_POSIX")))
    }
}
