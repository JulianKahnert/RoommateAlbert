import Foundation

/// One candidate of a labeled photo: its evidence, and whether its digits are the label's.
public struct ReadingSample: Codable, Hashable, Sendable {
    public var features: ReadingSelection.Features
    public var isCorrect: Bool

    public init(features: ReadingSelection.Features, isCorrect: Bool) {
        self.features = features
        self.isCorrect = isCorrect
    }
}

/// A reading candidate as the measurement records it: the digits it read, where they came from,
/// its evidence, and what the reader's weights make of it.
public struct CandidateFeatures: Codable, Hashable, Sendable {
    public var digits: String
    public var features: ReadingSelection.Features
    /// `text`, `model.wholeAndFraction` or `model.digits`.
    public var source: String
    /// The ``DisplayReading/Fit`` case, such as `complete`.
    public var fit: String
    /// The log-odds under the reader's weights.
    public var score: Double
    /// The probability among the photo's candidates and the outside option `none`.
    public var probability: Double

    public init(digits: String, features: ReadingSelection.Features, source: String = "", fit: String = "", score: Double = 0, probability: Double = 0) {
        self.digits = digits
        self.features = features
        self.source = source
        self.fit = fit
        self.score = score
        self.probability = probability
    }
}

extension ReadingSelection.Weights {
    /// The weights under which the labeled values are most probable over `photos`, each photo's
    /// candidates as one choice (a conditional logit with ``none`` as the outside option).
    ///
    /// Gradient ascent on the mean log-likelihood with a ridge penalty, which keeps a weight
    /// finite where the photos separate perfectly; `confidentProbability` is a choice, not fitted.
    /// Hand-written: CreateML's classifiers rate rows on their own, not one choice among a photo's
    /// candidates, and Accelerate has no optimizer.
    public static func fitted(to photos: [[ReadingSample]], startingFrom start: Self = .calibrated, ridge: Double = 0.01, iterations: Int = 2_000) -> Self {
        let photos = photos.filter { !$0.isEmpty }
        guard !photos.isEmpty else { return start }
        var vector = start.vector
        var none = start.none
        var step = 1.0
        var objective = Self.objective(vector: vector, none: none, photos: photos, ridge: ridge)
        for _ in 0..<iterations {
            let (gradient, noneGradient) = Self.gradient(vector: vector, none: none, photos: photos, ridge: ridge)
            // Backtracking: halve the step until the objective improves, then try a longer one next time.
            var improved = false
            while step > 1e-9 {
                let next = zip(vector, gradient).map { $0 + step * $1 }
                let nextNone = none + step * noneGradient
                let nextObjective = Self.objective(vector: next, none: nextNone, photos: photos, ridge: ridge)
                if nextObjective > objective {
                    vector = next
                    none = nextNone
                    objective = nextObjective
                    improved = true
                    step *= 2
                    break
                }
                step /= 2
            }
            if !improved { break }
        }
        return Self(vector: vector, none: none, confidentProbability: start.confidentProbability)
    }

    // The mean log-likelihood of the labeled choices minus the ridge penalty.
    private static func objective(vector: [Double], none: Double, photos: [[ReadingSample]], ridge: Double) -> Double {
        let weights = Self(vector: vector, none: none, confidentProbability: 0)
        var total = 0.0
        for photo in photos {
            let probabilities = weights.probabilities(photo.map(\.features))
            let correct = zip(photo, probabilities).filter(\.0.isCorrect).map(\.1).reduce(0, +)
            let probability = photo.contains(where: \.isCorrect) ? correct : 1 - probabilities.reduce(0, +)
            total += log(max(probability, 1e-300))
        }
        let penalty = (vector + [none]).reduce(0) { $0 + $1 * $1 } * ridge / 2
        return total / Double(photos.count) - penalty
    }

    private static func gradient(vector: [Double], none: Double, photos: [[ReadingSample]], ridge: Double) -> ([Double], Double) {
        let weights = Self(vector: vector, none: none, confidentProbability: 0)
        var gradient = [Double](repeating: 0, count: vector.count)
        var noneGradient = 0.0
        for photo in photos {
            let features = photo.map(\.features.vector)
            let probabilities = weights.probabilities(photo.map(\.features))
            let noneProbability = 1 - probabilities.reduce(0, +)
            let correct = zip(photo, probabilities).filter(\.0.isCorrect).map(\.1).reduce(0, +)
            for (index, sample) in photo.enumerated() {
                // The label's share of the probability mass pulls, every candidate's probability pushes.
                let pull = sample.isCorrect && correct > 0 ? probabilities[index] / correct : 0
                let weight = pull - probabilities[index]
                for component in gradient.indices {
                    gradient[component] += weight * features[index][component]
                }
            }
            noneGradient += (photo.contains(where: \.isCorrect) ? 0 : 1) - noneProbability
        }
        let count = Double(photos.count)
        return (
            zip(gradient, vector).map { $0 / count - ridge * $1 },
            noneGradient / count - ridge * none
        )
    }

    /// Whether the candidate the weights choose among `photo` is a correct one, chosen as
    /// ``ReadingSelection/choose(_:histories:deviceID:readAt:weights:)`` chooses.
    func choosesCorrectly(in photo: [ReadingSample]) -> Bool {
        choice(among: photo.map(\.features)).map { photo[$0].isCorrect } ?? false
    }
}

/// How the weights, shipped and fitted, choose among the candidates of the labeled photos.
public struct ReadingFitReport: Hashable, Sendable {
    /// Photos with a labeled reading and at least one candidate.
    public var photos: Int
    public var candidates: Int
    /// Photos none of whose candidates has every legible digit right.
    public var photosWithoutTheValue: Int
    /// The weights fitted to every photo.
    public var weights: ReadingSelection.Weights
    /// Photos whose chosen candidate is right, with the shipped weights.
    public var chosenWithCalibratedWeights: StageCount
    /// The same with the weights fitted to the other meters' photos (leave-one-meter-out).
    public var chosenWithFittedWeights: StageCount
    /// Photos where, under the fitted weights, no candidate is likelier than the outside option.
    public var noneLikeliest: Int
    private var calibrated: ReadingSelection.Weights
    /// The weights fitted without each meter's photos, by ``PhotoOutcome/meter``.
    private var folds: [String: ReadingSelection.Weights]

    /// Labels the candidates of each outcome by the label of the same file.
    public init(outcomes: [PhotoOutcome], labels: [GroundTruthLabel], weights calibrated: ReadingSelection.Weights = .calibrated) {
        let labels = Dictionary(labels.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first })
        let labeled = outcomes.compactMap { outcome -> PhotoOutcome? in
            guard let label = labels[outcome.file] else { return nil }
            var outcome = outcome
            outcome.expectedReading = label.reading
            outcome.meter = label.serial.map(SerialNumber.normalized)
            return outcome
        }
        self.init(outcomes: labeled, weights: calibrated)
    }

    /// Fits the outcomes that carry their ``PhotoOutcome/expectedReading`` and
    /// ``PhotoOutcome/meter``, such as the dumps of several photo sets at once; others are left out.
    public init(outcomes: [PhotoOutcome], weights calibrated: ReadingSelection.Weights = .calibrated) {
        let labeled = Self.labeled(outcomes)
        photos = labeled.count
        candidates = labeled.map(\.samples.count).reduce(0, +)
        photosWithoutTheValue = labeled.count { !$0.samples.contains(where: \.isCorrect) }
        let fitted = ReadingSelection.Weights.fitted(to: labeled.map(\.samples), startingFrom: calibrated)
        weights = fitted
        self.calibrated = calibrated
        let folds = Dictionary(uniqueKeysWithValues: Set(labeled.map(\.meter)).map { meter in
            (meter, ReadingSelection.Weights.fitted(to: labeled.filter { $0.meter != meter }.map(\.samples), startingFrom: calibrated))
        })
        self.folds = folds
        let choices = Self.choices(in: labeled, calibrated: calibrated, fitted: fitted, folds: folds)
        chosenWithCalibratedWeights = choices.calibrated
        chosenWithFittedWeights = choices.leftOut
        noneLikeliest = labeled.count { photo in
            let probabilities = fitted.probabilities(photo.samples.map(\.features))
            return (probabilities.max() ?? 0) <= 1 - probabilities.reduce(0, +)
        }
    }

    /// How the weights choose on some of the photos the report was fitted to, such as one set.
    public func choices(in outcomes: [PhotoOutcome]) -> Choices {
        Self.choices(in: Self.labeled(outcomes), calibrated: calibrated, fitted: weights, folds: folds)
    }

    /// Photos whose chosen candidate is right, under each weighting.
    public struct Choices: Hashable, Sendable {
        /// With the shipped weights.
        public var calibrated: StageCount
        /// With ``ReadingFitReport/weights``, fitted to every photo, these included.
        public var fitted: StageCount
        /// With the weights fitted to the other meters' photos (leave-one-meter-out).
        public var leftOut: StageCount
    }

    private static func labeled(_ outcomes: [PhotoOutcome]) -> [(meter: String, samples: [ReadingSample])] {
        outcomes.compactMap { outcome in
            guard let meter = outcome.meter, let samples = outcome.readingSamples(), !samples.isEmpty else { return nil }
            return (meter, samples)
        }
    }

    private static func choices(
        in labeled: [(meter: String, samples: [ReadingSample])],
        calibrated: ReadingSelection.Weights,
        fitted: ReadingSelection.Weights,
        folds: [String: ReadingSelection.Weights]
    ) -> Choices {
        Choices(
            calibrated: StageCount(hits: labeled.count { calibrated.choosesCorrectly(in: $0.samples) }, total: labeled.count),
            fitted: StageCount(hits: labeled.count { fitted.choosesCorrectly(in: $0.samples) }, total: labeled.count),
            // A meter without a fold was not fitted to, so the fit over every photo left it out already.
            leftOut: StageCount(hits: labeled.count { (folds[$0.meter] ?? fitted).choosesCorrectly(in: $0.samples) }, total: labeled.count)
        )
    }
}
