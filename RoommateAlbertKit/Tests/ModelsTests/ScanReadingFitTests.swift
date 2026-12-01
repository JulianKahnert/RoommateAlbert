import Foundation
import Models
import Testing

@Suite struct ScanReadingFitTests {
    /// No evidence counts, so every fitted weight is learned, not inherited.
    let neutral = ReadingSelection.Weights(text: 0, digitsStyle: 0, incomplete: 0, characterSize: 0, distance: 0, violation: 0, deviation: 0, agreement: 0, none: 0, confidentProbability: 0.5)

    @Test func theFitLearnsThatAValueAgainstTheHistoryIsWrong() {
        // Every photo: a value that runs back, never right, and one that fits, always right.
        let photos = Array(repeating: [sample(violates: true), sample(isCorrect: true)], count: 20)

        let weights = ReadingSelection.Weights.fitted(to: photos, startingFrom: neutral)

        #expect(weights.violation < -1)
    }

    @Test func theFitLearnsThatPaddedZerosMarkAWrongValue() {
        let photos = Array(repeating: [sample(paddedZeros: 1), sample(isCorrect: true)], count: 20)

        let weights = ReadingSelection.Weights.fitted(to: photos, startingFrom: neutral)

        #expect(weights.padding < 0)
    }

    @Test func theFitLearnsWhichSourceReadsRight() {
        let modelRight = Array(repeating: [sample(isText: true), sample(isCorrect: true)], count: 20)
        let textRight = Array(repeating: [sample(isText: true, isCorrect: true), sample()], count: 20)

        #expect(ReadingSelection.Weights.fitted(to: modelRight, startingFrom: neutral).text < -0.5)
        #expect(ReadingSelection.Weights.fitted(to: textRight, startingFrom: neutral).text > 0.5)
    }

    @Test func photosWhoseCandidatesAllMissTheValueRaiseTheOutsideOption() {
        let photos = Array(repeating: [sample(), sample(isText: true)], count: 20)

        let weights = ReadingSelection.Weights.fitted(to: photos, startingFrom: neutral)

        #expect(weights.none > 1)
    }

    @Test func aFitWithoutPhotosKeepsTheStartingWeights() {
        #expect(ReadingSelection.Weights.fitted(to: []) == .calibrated)
    }

    @Test func theReportCountsThePhotosWhoseValueEachWeightingChooses() {
        // Two meters, so one can be left out while the other is fitted.
        let labels = [
            GroundTruthLabel(file: "gas-1", serial: "14305921", reading: "00100"),
            GroundTruthLabel(file: "gas-2", serial: "14305921", reading: "00120"),
            GroundTruthLabel(file: "water-1", serial: "4017093105", reading: "00294"),
            GroundTruthLabel(file: "water-2", serial: "4017093105", reading: "00300")
        ]
        // Text recognition reads a wrong value against the history, the model the right one.
        func outcome(_ file: String, wrong: String, right: String) -> PhotoOutcome {
            var outcome = PhotoOutcome(file: file)
            outcome.candidateFeatures = [
                CandidateFeatures(digits: wrong, features: ReadingSelection.Features(isText: 1, violates: 1)),
                CandidateFeatures(digits: right, features: ReadingSelection.Features())
            ]
            return outcome
        }
        let outcomes = [
            outcome("gas-1", wrong: "00090", right: "00100"),
            outcome("gas-2", wrong: "00110", right: "00120"),
            outcome("water-1", wrong: "00290", right: "00294"),
            outcome("water-2", wrong: "00280", right: "00300")
        ]

        let report = ReadingFitReport(outcomes: outcomes, labels: labels)

        #expect(report.photos == 4)
        #expect(report.candidates == 8)
        #expect(report.photosWithoutTheValue == 0)
        #expect(report.chosenWithCalibratedWeights == StageCount(hits: 4, total: 4))
        #expect(report.chosenWithFittedWeights == StageCount(hits: 4, total: 4))
        #expect(report.noneLikeliest == 0)
    }

    @Test func outcomesThatCarryTheirLabelCountAsTheLabelsDo() {
        let gas = [
            outcome("gas-1", meter: "14305921", expected: "00100", wrong: "00090", right: "00100"),
            outcome("gas-2", meter: "14305921", expected: "00120", wrong: "00110", right: "00120")
        ]
        let water = [
            outcome("water-1", meter: "4017093105", expected: "00294", wrong: "00290", right: "00294"),
            outcome("water-2", meter: "4017093105", expected: "00300", wrong: "00280", right: "00300")
        ]
        let labels = (gas + water).map { GroundTruthLabel(file: $0.file, serial: $0.meter, reading: $0.expectedReading) }
        let unlabeled = (gas + water).map { outcome in
            var outcome = outcome
            outcome.expectedReading = nil
            outcome.meter = nil
            return outcome
        }

        // One set per meter, as two calibrate runs would dump them.
        let report = ReadingFitReport(outcomes: gas + water)

        #expect(report == ReadingFitReport(outcomes: unlabeled, labels: labels))
        #expect(report.photos == 4)
        #expect(report.candidates == 8)
        #expect(report.chosenWithFittedWeights == StageCount(hits: 4, total: 4))
    }

    @Test func leaveOneMeterOutLeavesEachMeterOutWhicheverSetItComesFrom() {
        // The sets disagree: on the first meter text recognition reads right, on the second the model.
        let first = (1...2).map { outcome("a-\($0)", meter: "14305921", expected: "00100", textIsRight: true) }
        let second = (1...6).map { outcome("b-\($0)", meter: "4017093105", expected: "00100", textIsRight: false) }

        let report = ReadingFitReport(outcomes: first + second, weights: neutral)

        // Left out photo by photo instead, the second meter's own photos would teach it the model.
        #expect(report.chosenWithFittedWeights == StageCount(hits: 0, total: 8))
        let firstSet = report.choices(in: first)
        // A tie goes to the earlier candidate, the text line.
        #expect(firstSet.calibrated == StageCount(hits: 2, total: 2))
        #expect(firstSet.fitted == StageCount(hits: 0, total: 2))
        #expect(firstSet.leftOut == StageCount(hits: 0, total: 2))
        let secondSet = report.choices(in: second)
        #expect(secondSet.calibrated == StageCount(hits: 0, total: 6))
        #expect(secondSet.fitted == StageCount(hits: 6, total: 6))
        #expect(secondSet.leftOut == StageCount(hits: 0, total: 6))
    }

    @Test func aPaddedGuessBelowNoneGivesWayInTheCountAsInTheChoice() {
        // The padded answer scores highest but below `none`, so the text line is what the app proposes.
        var photo = PhotoOutcome(file: "gas-1")
        photo.meter = "14305921"
        photo.expectedReading = "000004"
        photo.candidateFeatures = [
            CandidateFeatures(digits: "000007", features: ReadingSelection.Features(isIncomplete: 1, paddedZeros: 5)),
            CandidateFeatures(digits: "000004", features: ReadingSelection.Features(isText: 1, violates: 1))
        ]

        #expect(ReadingFitReport(outcomes: [photo]).chosenWithCalibratedWeights == StageCount(hits: 1, total: 1))
    }

    @Test func aDumpReadsBackWithItsNonFiniteNumbers() throws {
        var written = outcome("IMG_1", meter: "14305921", expected: "00100", wrong: "00090", right: "00100")
        written.candidateFeatures[0].features.logDeviation = .nan
        written.candidateFeatures[0].score = -.infinity

        let read = try PhotoOutcome.jsonDecoder.decode([PhotoOutcome].self, from: PhotoOutcome.jsonEncoder.encode([written]))

        let candidate = try #require(read.first?.candidateFeatures.first)
        #expect(candidate.features.logDeviation.isNaN)
        #expect(candidate.score == -.infinity)
        #expect(read.first?.expectedReading == "00100")
        #expect(read.first?.meter == "14305921")
    }

    @Test func aDumpWrittenBeforeOutcomesCarriedTheirLabelReadsButFitsNothing() throws {
        // Trimmed from IMG_1629 of fotos-a, dumped on 2026-10-15.
        let json = """
        [{"candidateFeatures": [{"digits": "24", "features": {"agreement": 2, "distanceFromSpot": 0.62, "isDigitsStyle": 0, "isIncomplete": 1, "isText": 1, "logDeviation": 2.69, "logRelativeSize": 0, "paddedZeros": 0, "violates": 1}, "fit": "wholeOnly", "probability": 0.018, "score": -5.28, "source": "text"}], "file": "IMG_1629.jpeg", "modelAnswers": ["24"], "newDeviceNumbers": [], "newDeviceNumbersWithoutOwnNumber": [], "reading": "00024", "readingCandidates": ["24"], "serial": "50899607", "textLines": []}]
        """

        let outcomes = try PhotoOutcome.jsonDecoder.decode([PhotoOutcome].self, from: Data(json.utf8))

        #expect(outcomes.map(\.meter) == [nil])
        #expect(ReadingFitReport(outcomes: outcomes).photos == 0)
    }

    @Test func aPhotoWithoutALabeledReadingHasNoSamples() {
        var outcome = PhotoOutcome(file: "gas-1")
        outcome.candidateFeatures = [CandidateFeatures(digits: "00100", features: ReadingSelection.Features())]

        #expect(outcome.readingSamples(expected: nil) == nil)
        #expect(outcome.readingSamples(expected: "001?0") == [ReadingSample(features: ReadingSelection.Features(), isCorrect: true)])
        #expect(outcome.readingSamples(expected: "00200") == [ReadingSample(features: ReadingSelection.Features(), isCorrect: false)])
    }

    /// A photo whose text line reads `wrong` against the history and whose model answer reads `right`.
    private func outcome(_ file: String, meter: String, expected: String, wrong: String, right: String) -> PhotoOutcome {
        var outcome = PhotoOutcome(file: file)
        outcome.meter = meter
        outcome.expectedReading = expected
        outcome.candidateFeatures = [
            CandidateFeatures(digits: wrong, features: ReadingSelection.Features(isText: 1, violates: 1)),
            CandidateFeatures(digits: right, features: ReadingSelection.Features())
        ]
        return outcome
    }

    /// A photo with a text line and a model answer, no other evidence, one of them showing `expected`.
    private func outcome(_ file: String, meter: String, expected: String, textIsRight: Bool) -> PhotoOutcome {
        var outcome = PhotoOutcome(file: file)
        outcome.meter = meter
        outcome.expectedReading = expected
        outcome.candidateFeatures = [
            CandidateFeatures(digits: textIsRight ? expected : "99999", features: ReadingSelection.Features(isText: 1)),
            CandidateFeatures(digits: textIsRight ? "99999" : expected, features: ReadingSelection.Features())
        ]
        return outcome
    }

    private func sample(isText: Bool = false, violates: Bool = false, paddedZeros: Double = 0, isCorrect: Bool = false) -> ReadingSample {
        ReadingSample(features: ReadingSelection.Features(isText: isText ? 1 : 0, violates: violates ? 1 : 0, paddedZeros: paddedZeros), isCorrect: isCorrect)
    }
}
