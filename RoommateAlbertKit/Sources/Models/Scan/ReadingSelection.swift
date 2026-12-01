import CoreGraphics
import Foundation

/// A value a photo may show, from one source, with what ``ReadingSelection`` weighs.
public struct ReadingCandidate: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// A line of text recognition.
        case text
        /// The language model, asked in the given style.
        case model(DisplayReadingStyle)
    }

    public var reading: DisplayReading
    public var fit: DisplayReading.Fit
    public var source: Source
    /// Where the value stands: a text line's corners, or where the model's region expects the display.
    public var quadrilateral: Quadrilateral?
    /// The same place as an upright box, as text recognition reported it.
    public var boundingBox: CGRect?
    /// A text line's character height, normalized like its box; `nil` for the model.
    public var characterSize: Double?
    /// A text line's distance from the display's learned spot, in serial text heights.
    public var distanceFromSpot: Double?
    /// The zeros the reading put in front of the model's short answer; 0 where it read every digit.
    public var paddedZeros = 0
    /// The digits the source read before any reading was derived from them: a text line's run of
    /// digits, or the model's answer without a register code it ran into the value.
    public var rawDigits: String

    public init(
        reading: DisplayReading,
        fit: DisplayReading.Fit,
        source: Source,
        quadrilateral: Quadrilateral? = nil,
        boundingBox: CGRect? = nil,
        characterSize: Double? = nil,
        distanceFromSpot: Double? = nil,
        paddedZeros: Int = 0,
        rawDigits: String
    ) {
        self.reading = reading
        self.fit = fit
        self.source = source
        self.quadrilateral = quadrilateral
        self.boundingBox = boundingBox ?? quadrilateral?.boundingBox
        self.characterSize = characterSize
        self.distanceFromSpot = distanceFromSpot
        self.paddedZeros = paddedZeros
        self.rawDigits = rawDigits
    }
}

/// Chooses the value a photo shows among the candidates of text recognition and the language model
/// (ADR-004): every candidate scores, the best one is proposed.
///
/// The score is a log-odds: each term is the log of a likelihood ratio, the evidence for a
/// candidate being the display's value against it being a misread, and the terms add as if
/// independent (naive Bayes). The odds are measured against ``Weights/none``, the outside option
/// that no candidate shows the value, so ``probabilities(_:histories:deviceID:readAt:resolution:weights:)``
/// is a softmax over the candidates and that option. The evidence, see ``Features``:
/// - its source and ``DisplayReading/Fit``: the model reads the display better than text recognition
/// - a text line's character size against the largest candidate's: counters are the biggest print
/// - a text line's distance from the display's learned spot (``DisplayLocation``)
/// - the register's history: a meter never runs back, and the value expected at the photo's date
/// - agreement: every other source whose own reading is these digits or a prefix of them
/// - zeros put in front of a short answer: each is a digit nobody read
public enum ReadingSelection {
    /// What the score weighs about one candidate, as numbers; the weights multiply them.
    public struct Features: Codable, Hashable, Sendable {
        /// 1 for a line of text recognition.
        public var isText: Double
        /// 1 for the model's answer in ``DisplayReadingStyle/digits``.
        public var isDigitsStyle: Double
        /// 1 unless every digit of the display was read.
        public var isIncomplete: Double
        /// The log of the character size relative to the largest text candidate's; 0 for the model.
        public var logRelativeSize: Double
        /// The distance from the learned spot in serial text heights, capped at 10; 0 without a spot.
        public var distanceFromSpot: Double
        /// 1 below the previous or above the next reading of the same device.
        public var violates: Double
        /// `log(1 + d)`, `d` the distance from the expected value in expected changes; 0 without one.
        public var logDeviation: Double
        /// How many other sources read these digits or a prefix of them themselves, compared by
        /// ``ReadingCandidate/rawDigits`` with these digits and with them without their padded zeros:
        /// the zeros padded in front of a short answer back nothing, the digits it answered still do,
        /// so two sources that answered the same short digits back each other; a run under four
        /// digits backs nothing, and more digits never back a shorter reading.
        public var agreement: Double
        /// How many zeros the reading put in front of the model's short answer.
        public var paddedZeros: Double

        public init(
            isText: Double = 0,
            isDigitsStyle: Double = 0,
            isIncomplete: Double = 0,
            logRelativeSize: Double = 0,
            distanceFromSpot: Double = 0,
            violates: Double = 0,
            logDeviation: Double = 0,
            agreement: Double = 0,
            paddedZeros: Double = 0
        ) {
            self.isText = isText
            self.isDigitsStyle = isDigitsStyle
            self.isIncomplete = isIncomplete
            self.logRelativeSize = logRelativeSize
            self.distanceFromSpot = distanceFromSpot
            self.violates = violates
            self.logDeviation = logDeviation
            self.agreement = agreement
            self.paddedZeros = paddedZeros
        }

        /// The features in the order of ``Weights/vector``.
        var vector: [Double] {
            [isText, isDigitsStyle, isIncomplete, logRelativeSize, distanceFromSpot, violates, logDeviation, agreement, paddedZeros]
        }
    }

    /// The weights of the score, each the log of a likelihood ratio; ``calibrated`` is what the app ships.
    public struct Weights: Codable, Hashable, Sendable {
        public var text: Double
        public var digitsStyle: Double
        public var incomplete: Double
        public var characterSize: Double
        public var distance: Double
        public var violation: Double
        public var deviation: Double
        public var agreement: Double
        public var padding: Double
        /// The log-odds of none of the candidates showing the value, which the probabilities are
        /// measured against.
        public var none: Double
        /// Below this probability the model's first answer gets a second question.
        public var confidentProbability: Double

        public init(
            text: Double,
            digitsStyle: Double,
            incomplete: Double,
            characterSize: Double,
            distance: Double,
            violation: Double,
            deviation: Double,
            agreement: Double,
            padding: Double = 0,
            none: Double,
            confidentProbability: Double
        ) {
            self.text = text
            self.digitsStyle = digitsStyle
            self.incomplete = incomplete
            self.characterSize = characterSize
            self.distance = distance
            self.violation = violation
            self.deviation = deviation
            self.agreement = agreement
            self.padding = padding
            self.none = none
            self.confidentProbability = confidentProbability
        }

        /// Checked on the example photos (2026-09-27): coordinate ascent over every weight, with and
        /// without history, model and learned spot, found no change that held when one meter was
        /// left out of the climb, so these stay. `none` is `ln(1/6)`: at probability 1/2 a lone
        /// complete answer is confident up to a deviation of 5, the rule it replaced. `padding`
        /// came later (2026-10-15) and is set by hand, not checked that way yet.
        /// `roommate-albert calibrate --fit` estimates them from the labeled photos.
        public static let calibrated = Self(
            text: -0.5,
            digitsStyle: -0.05,
            incomplete: -0.3,
            characterSize: 1,
            distance: -0.3,
            violation: -3,
            deviation: -1,
            agreement: 0.7,
            padding: -0.5,
            none: -log(6),
            confidentProbability: 0.5
        )

        /// The weights in the order of ``Features/vector``.
        var vector: [Double] {
            [text, digitsStyle, incomplete, characterSize, distance, violation, deviation, agreement, padding]
        }

        /// The index of the candidate these weights choose among `features`, `nil` without one; the
        /// earlier wins a tie. Shared by ``ReadingSelection/choose(_:histories:deviceID:readAt:resolution:weights:)``
        /// and the fit's count, so both choose alike.
        func choice(among features: [Features]) -> Int? {
            let scores = features.map(score)
            guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return nil }
            // Padding makes candidates of answers that fit no display, such as `7` on six digits: a
            // guess below `none` is no proposal. Probabilities share one denominator, so scores compare.
            guard features[best].paddedZeros > 0, scores[best] < none else { return best }
            return scores.indices.filter { features[$0].paddedZeros == 0 }.max { scores[$0] < scores[$1] }
        }

        init(vector: [Double], none: Double, confidentProbability: Double) {
            self.init(
                text: vector[0],
                digitsStyle: vector[1],
                incomplete: vector[2],
                characterSize: vector[3],
                distance: vector[4],
                violation: vector[5],
                deviation: vector[6],
                agreement: vector[7],
                padding: vector[8],
                none: none,
                confidentProbability: confidentProbability
            )
        }

        /// The log-odds of a candidate with these features.
        public func score(_ features: Features) -> Double {
            zip(vector, features.vector).reduce(0) { $0 + $1.0 * $1.1 }
        }

        /// The probability of each candidate against the others and ``none``.
        public func probabilities(_ features: [Features]) -> [Double] {
            let scores = features.map(score)
            // Softmax from the largest score, so the exponentials cannot overflow.
            let largest = (scores + [none]).max() ?? 0
            let weights = scores.map { exp($0 - largest) }
            let total = weights.reduce(exp(none - largest), +)
            return weights.map { $0 / total }
        }
    }

    /// The best candidate, `nil` without any.
    ///
    /// `histories` holds the readings of each register the photo may show, one when the register
    /// is known; `deviceID` and `readAt` place the photo in them, `resolution` is the display's
    /// (``DisplayLayout/resolution``). A padded candidate less probable than ``Weights/none`` gives
    /// way to the best unpadded one, or to `nil` without one. With the shipped weights a lone answer
    /// three zeros short scores −0.3 −1.5 and stays below `none`'s −1.79 unless another source backs it.
    public static func choose(
        _ candidates: [ReadingCandidate],
        histories: [[Reading]],
        deviceID: MeterDevice.ID,
        readAt: Date,
        resolution: Int,
        weights: Weights = .calibrated
    ) -> ReadingCandidate? {
        let evidence = candidates.map {
            features(of: $0, among: candidates, histories: histories, deviceID: deviceID, readAt: readAt, resolution: resolution)
        }
        // On equal scores the earlier candidate wins: text lines in reading order, then the model's answers.
        return weights.choice(among: evidence).map { candidates[$0] }
    }

    /// The probability of each candidate being the display's value; what is left to 1 is the
    /// probability that none of them is.
    public static func probabilities(
        _ candidates: [ReadingCandidate],
        histories: [[Reading]],
        deviceID: MeterDevice.ID,
        readAt: Date,
        resolution: Int,
        weights: Weights = .calibrated
    ) -> [Double] {
        weights.probabilities(candidates.map {
            features(of: $0, among: candidates, histories: histories, deviceID: deviceID, readAt: readAt, resolution: resolution)
        })
    }

    /// Whether a model reading can stand without a second one: every digit, and probable enough
    /// among `candidates`, the text lines read so far, and the outside option.
    ///
    /// An incomplete reading always asks: the second question in the other style completes it
    /// more often than not.
    public static func isConfident(
        _ candidate: ReadingCandidate,
        among candidates: [ReadingCandidate] = [],
        histories: [[Reading]],
        deviceID: MeterDevice.ID,
        readAt: Date,
        resolution: Int,
        weights: Weights = .calibrated
    ) -> Bool {
        guard candidate.fit == .complete else { return false }
        var candidates = candidates
        var index = candidates.firstIndex(of: candidate)
        if index == nil {
            candidates.append(candidate)
            index = candidates.count - 1
        }
        guard let index else { return false }
        let probability = probabilities(candidates, histories: histories, deviceID: deviceID, readAt: readAt, resolution: resolution, weights: weights)[index]
        return probability >= weights.confidentProbability
    }

    /// The evidence of one candidate among `candidates`, the others it is compared with.
    public static func features(
        of candidate: ReadingCandidate,
        among candidates: [ReadingCandidate],
        histories: [[Reading]],
        deviceID: MeterDevice.ID,
        readAt: Date,
        resolution: Int
    ) -> Features {
        var features = Features()
        features.isIncomplete = candidate.fit == .complete ? 0 : 1
        switch candidate.source {
        case .text: features.isText = 1
        case .model(.digits): features.isDigitsStyle = 1
        case .model(.wholeAndFraction): break
        }
        let largest = candidates.compactMap(\.characterSize).max() ?? 0
        if let size = candidate.characterSize, size > 0, largest > 0 {
            features.logRelativeSize = log(size / largest)
        }
        if let distance = candidate.distanceFromSpot {
            // Beyond ten text heights a line is simply elsewhere; farther tells nothing more.
            features.distanceFromSpot = min(distance, 10)
        }
        let fit = HistoryFit(value: candidate.reading.value, readAt: readAt, deviceID: deviceID, histories: histories, resolution: resolution)
        features.violates = fit.violates ? 1 : 0
        if let deviation = fit.deviation {
            features.logDeviation = log1p(deviation)
        }
        // Only digits a source read itself back, and fewer of them the longer reading:
        // - zeros padded in front back nothing, so a padded reading is also compared without them
        // - on IMG_5818 of fotos-b each style's `1395` backs `13953` and the other style's `01395`
        // - under four digits a run backs nothing: a raw `0` or `7` starts too many readings
        let digits = candidate.reading.digits
        let answered = digits.dropFirst(candidate.paddedZeros)
        let backing = candidates.filter { other in
            other.source != candidate.source && other.rawDigits.count >= 4 && (digits.hasPrefix(other.rawDigits) || answered.hasPrefix(other.rawDigits))
        }
        features.agreement = Double(Set(backing.map(\.source)).count)
        features.paddedZeros = Double(candidate.paddedZeros)
        return features
    }
}

/// How a value fits a register's history at a date: the same rules as ``Plausibility``, as numbers.
public struct HistoryFit: Hashable, Sendable {
    /// Below the device's previous reading or above its next one.
    public var violates: Bool
    /// How far the value lies from the one expected at the date, in units of the change expected
    /// since the nearest reading; `nil` when the history expects no value.
    public var deviation: Double?

    /// Readings of other devices of the register count only for the daily rate, as in ``Plausibility``,
    /// whatever their display unit: values compare as stored. `resolution` is the display's
    /// (``DisplayLayout/resolution``).
    ///
    /// The history judges nothing where it runs back itself around the date: one of its readings is
    /// wrong, and which one is unknown. Recorded on the iPhone: a first reading dated at the meter's
    /// creation although its value came from an older photo.
    public init(value: Int, readAt: Date, deviceID: MeterDevice.ID, history: [Reading], resolution: Int) {
        self = Self.fit(value: value, readAt: readAt, deviceID: deviceID, history: history, resolution: resolution) ?? Self(violates: false, deviation: nil)
    }

    /// The fit with the register that fits the value best, for a photo whose register is unknown.
    ///
    /// Registers whose history judges nothing are left out, so an empty one cannot excuse a value.
    public init(value: Int, readAt: Date, deviceID: MeterDevice.ID, histories: [[Reading]], resolution: Int) {
        let fits = histories.compactMap { Self.fit(value: value, readAt: readAt, deviceID: deviceID, history: $0, resolution: resolution) }
        self = fits.min { ($0.violates ? 1 : 0, $0.deviation ?? 0) < ($1.violates ? 1 : 0, $1.deviation ?? 0) } ?? Self(violates: false, deviation: nil)
    }

    private init(violates: Bool, deviation: Double?) {
        self.violates = violates
        self.deviation = deviation
    }

    /// `nil` where the history judges nothing: no reading of the device, or one that runs back.
    private static func fit(value: Int, readAt: Date, deviceID: MeterDevice.ID, history: [Reading], resolution: Int) -> Self? {
        let devices = Dictionary(grouping: history, by: \.deviceID).mapValues { $0.sorted { $0.readAt < $1.readAt } }
        let own = devices[deviceID] ?? []
        let previous = own.last { $0.readAt <= readAt }
        let next = own.first { $0.readAt > readAt }
        if let previous, let next, previous.value > next.value {
            return nil
        }
        let violates = previous.map { value < $0.value } == true || next.map { value > $0.value } == true

        // Spans under an hour say nothing about a rate, as for Plausibility.
        let rates = devices.values.flatMap { readings in
            zip(readings, readings.dropFirst()).compactMap { earlier, later -> Double? in
                let days = later.readAt.timeIntervalSince(earlier.readAt) / 86_400
                return days >= 1.0 / 24 && later.value >= earlier.value ? Double(later.value - earlier.value) / days : nil
            }
        }
        let rate = rates.sorted().dropFirst(rates.count / 2).first
        let expected: Double
        let change: Double
        switch (previous, next, rate) {
        case let (previous?, next?, _):
            let span = next.readAt.timeIntervalSince(previous.readAt)
            let share = span > 0 ? readAt.timeIntervalSince(previous.readAt) / span : 0.5
            expected = Double(previous.value) + share * Double(next.value - previous.value)
            change = Double(next.value - previous.value)

        case let (previous?, nil, rate?):
            let days = readAt.timeIntervalSince(previous.readAt) / 86_400
            expected = Double(previous.value) + rate * days
            change = rate * days

        case let (nil, next?, rate?):
            let days = next.readAt.timeIntervalSince(readAt) / 86_400
            expected = Double(next.value) - rate * days
            change = rate * days

        case (nil, nil, _):
            return nil

        case (_, _, nil):
            // One reading and no rate: the meter may have counted anything since.
            return Self(violates: violates, deviation: nil)
        }
        // At least one step of the display's last digit and never under a kWh or m³, the floor the
        // weights were calibrated with: a meter at rest would put every other value infinitely far.
        return Self(violates: violates, deviation: abs(Double(value) - expected) / max(change, Double(resolution), 1_000))
    }
}
