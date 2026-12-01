/// How one photo's identification compares with its label.
public enum IdentityResult: Hashable, Sendable {
    case correct
    /// Another meter's serial: the error ADR-004 exists to prevent.
    case wrong
    /// Nothing decided it; the photo stays probable.
    case unread
}

// The per-photo scoring rules; the calibration report and the example-photo evaluation both use
// these, so the two can never disagree about what a hit is.
extension PhotoOutcome {
    /// Whether a photo of the same meter lies within the threshold, or nil without one to compare.
    public func isCandidateForOwnMeter(threshold: Double) -> Bool? {
        ownMeterDistance.map { $0 <= threshold }
    }

    /// Whether a photo of another meter lies within the threshold, which would make it a candidate too.
    public func isCandidateForAnotherMeter(threshold: Double) -> Bool {
        otherMeterDistance.map { $0 <= threshold } ?? false
    }

    /// Whether the nearest photo shows another meter, so a photo without a legible number would be
    /// proposed for the wrong one; `nil` when either distance is missing.
    public func isNearerToAnotherMeter() -> Bool? {
        guard let ownMeterDistance, let otherMeterDistance else { return nil }
        return otherMeterDistance < ownMeterDistance
    }

    public func identity(expectedSerial: String?) -> IdentityResult {
        guard let serial else { return .unread }
        return SerialNumber.normalized(serial) == expectedSerial.map(SerialNumber.normalized) ? .correct : .wrong
    }

    /// Whether the read OBIS code matches the label, or nil when the label names no register.
    public func isRegisterCorrect(expected: String?) -> Bool? {
        guard let expected, !expected.isEmpty else { return nil }
        return register == expected
    }

    /// The digit-by-digit score of the read value, or nil when the label has no reading.
    public func readingScore(expected: String?) -> ReadingScore? {
        guard let expected, !expected.isEmpty else { return nil }
        return ReadingScore(read: reading, expected: expected)
    }

    /// Whether any reading candidate has every legible digit right, so a better ranking would find it.
    public func hasExactCandidate(expected: String?) -> Bool? {
        guard let expected, !expected.isEmpty else { return nil }
        return readingCandidates.contains { ReadingScore(read: $0, expected: expected).accuracy == 1 }
    }

    /// Each candidate's evidence with whether it has every legible digit right, or nil when the
    /// label has no reading.
    public func readingSamples(expected: String?) -> [ReadingSample]? {
        guard let expected, !expected.isEmpty else { return nil }
        return candidateFeatures.map { ReadingSample(features: $0.features, isCorrect: ReadingScore(read: $0.digits, expected: expected).accuracy == 1) }
    }

    /// The same against the outcome's own ``expectedReading``.
    public func readingSamples() -> [ReadingSample]? {
        readingSamples(expected: expectedReading)
    }
}

/// Hits out of the photos a stage applies to.
public struct StageCount: Hashable, Sendable {
    public var hits: Int
    public var total: Int

    public init(hits: Int, total: Int) {
        self.hits = hits
        self.total = total
    }

    /// The share of hits, or nil when no photo applied.
    public var rate: Double? {
        total == 0 ? nil : Double(hits) / Double(total)
    }
}

/// Every stage's metric over a set of labeled photos, at one candidate threshold.
public struct PhotoMatchingReport: Hashable, Sendable {
    public var photos: Int
    public var threshold: Double
    /// Photos with a photo of their own meter within the threshold.
    public var candidates: StageCount
    /// Photos with a photo of another meter within the threshold.
    public var falseCandidates: StageCount
    /// Photos whose nearest photo shows another meter.
    public var nearerToAnotherMeter: StageCount
    public var serialsRead: StageCount
    /// Files identified as another meter; ADR-004 requires none.
    public var wrongAssignments: [String]
    public var readingDigits: StageCount
    public var exactReadings: StageCount
    public var exactAmongCandidates: StageCount
    /// Readings whose last legible drum was wrong or missing.
    public var lastDigitErrors: StageCount
    public var confusions: [DigitConfusion: Int]
    public var registers: StageCount
    /// Files that would ask about a new meter; with every meter enrolled, ADR-004 requires none.
    public var newDeviceQuestions: [String]
    /// Photos that would still ask with their own number hidden: a counter or other print that
    /// passes for another serial number.
    public var newDeviceQuestionsWithoutOwnNumber: StageCount

    /// Scores each outcome against the label of the same file.
    public init(outcomes: [PhotoOutcome], labels: [GroundTruthLabel], threshold: Double) {
        let labels = Dictionary(labels.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first })
        let scored = outcomes.compactMap { outcome in labels[outcome.file].map { (outcome, $0) } }
        let candidateResults = scored.compactMap { $0.0.isCandidateForOwnMeter(threshold: threshold) }
        let nearer = scored.compactMap { $0.0.isNearerToAnotherMeter() }
        let identities = scored.map { ($0.0.file, $0.0.identity(expectedSerial: $0.1.serial)) }
        let readings = scored.compactMap { $0.0.readingScore(expected: $0.1.reading) }
        let exactCandidates = scored.compactMap { $0.0.hasExactCandidate(expected: $0.1.reading) }
        let registerResults = scored.compactMap { $0.0.isRegisterCorrect(expected: $0.1.register) }

        photos = scored.count
        self.threshold = threshold
        candidates = StageCount(hits: candidateResults.count { $0 }, total: candidateResults.count)
        falseCandidates = StageCount(hits: scored.count { $0.0.isCandidateForAnotherMeter(threshold: threshold) }, total: scored.count)
        nearerToAnotherMeter = StageCount(hits: nearer.count { $0 }, total: nearer.count)
        serialsRead = StageCount(hits: identities.count { $0.1 == .correct }, total: identities.count)
        wrongAssignments = identities.filter { $0.1 == .wrong }.map(\.0)
        readingDigits = StageCount(hits: readings.map(\.correctDigits).reduce(0, +), total: readings.map(\.scoredDigits).reduce(0, +))
        exactReadings = StageCount(hits: readings.count { $0.accuracy == 1 }, total: readings.count)
        exactAmongCandidates = StageCount(hits: exactCandidates.count { $0 }, total: exactCandidates.count)
        lastDigitErrors = StageCount(hits: readings.count(where: \.lastDigitWrong), total: readings.count)
        confusions = readings.flatMap(\.confusions).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        registers = StageCount(hits: registerResults.count { $0 }, total: registerResults.count)
        newDeviceQuestions = scored.filter { !$0.0.newDeviceNumbers.isEmpty }.map(\.0.file)
        newDeviceQuestionsWithoutOwnNumber = StageCount(hits: scored.count { !$0.0.newDeviceNumbersWithoutOwnNumber.isEmpty }, total: scored.count)
    }
}
