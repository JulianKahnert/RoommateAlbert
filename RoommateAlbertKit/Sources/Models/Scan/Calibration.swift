/// The feature-print distance between two labeled photos, and whether they show the same meter.
public struct DistanceSample: Hashable, Sendable {
    public var distance: Double
    public var isSameMeter: Bool

    public init(distance: Double, isSameMeter: Bool) {
        self.distance = distance
        self.isSameMeter = isSameMeter
    }
}

/// How a candidate threshold separates same-meter pairs from other-meter pairs.
public struct ThresholdMetrics: Hashable, Sendable {
    public var threshold: Double
    /// Same-meter pairs within the threshold.
    public var truePositives: Int
    /// Other-meter pairs within the threshold.
    public var falsePositives: Int
    /// Same-meter pairs beyond the threshold.
    public var falseNegatives: Int

    public init(threshold: Double, truePositives: Int, falsePositives: Int, falseNegatives: Int) {
        self.threshold = threshold
        self.truePositives = truePositives
        self.falsePositives = falsePositives
        self.falseNegatives = falseNegatives
    }

    public var precision: Double {
        truePositives + falsePositives == 0 ? 1 : Double(truePositives) / Double(truePositives + falsePositives)
    }

    public var recall: Double {
        truePositives + falseNegatives == 0 ? 0 : Double(truePositives) / Double(truePositives + falseNegatives)
    }

    /// F-beta with beta 2: recall counts twice, because a missed candidate is a reading nobody sees,
    /// while a wrong one costs an OCR pass and at worst one tap.
    public var recallWeightedScore: Double {
        let denominator = 4 * precision + recall
        return denominator == 0 ? 0 : 5 * precision * recall / denominator
    }
}

/// Picks the candidate threshold from labeled distances (ADR-004: calibrated on own photos).
public enum Calibration {
    /// Precision and recall of every threshold over the samples.
    public static func sweep(_ samples: [DistanceSample], thresholds: [Double]) -> [ThresholdMetrics] {
        thresholds.map { threshold in
            ThresholdMetrics(
                threshold: threshold,
                truePositives: samples.count { $0.isSameMeter && $0.distance <= threshold },
                falsePositives: samples.count { !$0.isSameMeter && $0.distance <= threshold },
                falseNegatives: samples.count { $0.isSameMeter && $0.distance > threshold }
            )
        }
    }

    /// The threshold with the best recall-weighted score; the smaller one on a tie.
    ///
    /// The score is ``ThresholdMetrics/recallWeightedScore``. `nil` when no same-meter pair exists,
    /// since then nothing can be recalled.
    public static func recommendedThreshold(_ sweep: [ThresholdMetrics]) -> Double? {
        guard sweep.contains(where: { $0.truePositives + $0.falseNegatives > 0 }) else { return nil }
        return sweep.max { lhs, rhs in
            lhs.recallWeightedScore < rhs.recallWeightedScore
                || (lhs.recallWeightedScore == rhs.recallWeightedScore && lhs.threshold > rhs.threshold)
        }?.threshold
    }
}

/// Minimum, quartiles and maximum of a set of distances.
public struct DistanceSummary: Hashable, Sendable {
    public var count: Int
    public var minimum: Double
    public var lowerQuartile: Double
    public var median: Double
    public var upperQuartile: Double
    public var maximum: Double

    public init(count: Int, minimum: Double, lowerQuartile: Double, median: Double, upperQuartile: Double, maximum: Double) {
        self.count = count
        self.minimum = minimum
        self.lowerQuartile = lowerQuartile
        self.median = median
        self.upperQuartile = upperQuartile
        self.maximum = maximum
    }

    /// Quartiles by linear interpolation between the closest ranks.
    public init(_ distances: [Double]) {
        let sorted = distances.sorted()
        func quantile(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let position = fraction * Double(sorted.count - 1)
            let lower = Int(position)
            let upper = min(lower + 1, sorted.count - 1)
            return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
        }
        self.init(
            count: sorted.count,
            minimum: sorted.first ?? 0,
            lowerQuartile: quantile(0.25),
            median: quantile(0.5),
            upperQuartile: quantile(0.75),
            maximum: sorted.last ?? 0
        )
    }
}
