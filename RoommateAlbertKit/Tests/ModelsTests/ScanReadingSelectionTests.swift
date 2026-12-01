import Foundation
import Models
import Testing
import TestSupport

@Suite struct ScanReadingSelectionTests {
    let device = UUID(-1)
    let register = UUID(-1)
    /// One step of a display showing whole kWh or m³.
    let resolution = 1_000

    var history: [Reading] {
        [
            Reading(id: UUID(-1), registerID: register, deviceID: device, value: 43_000_000, readAt: .utc(2025, 1, 1), source: .manual),
            Reading(id: UUID(-2), registerID: register, deviceID: device, value: 43_100_000, readAt: .utc(2025, 2, 1), source: .manual)
        ]
    }

    @Test func aValueBetweenThePreviousAndTheNextReadingBeatsALargerPrint() {
        // Recorded on the electricity meter: `13 4000` on the label outranked the LCD by size.
        let candidates = [
            text("134000", value: 134_000_000, size: 0.05),
            text("043050", value: 43_050_000, size: 0.02)
        ]

        let chosen = choose(candidates, at: .utc(2025, 1, 16))

        #expect(chosen?.reading.value == 43_050_000)
    }

    @Test func theValueNearestTheExpectedOneWins() {
        // Half way between the readings a value around 43,050 m³ is expected.
        let candidates = [text("43099000", value: 43_099_000, size: 0.03), text("43052000", value: 43_052_000, size: 0.03)]

        #expect(choose(candidates, at: .utc(2025, 1, 16))?.reading.value == 43_052_000)
    }

    @Test func withoutHistoryTheLargerPrintWins() {
        let candidates = [text("12345", value: 12_345_000, size: 0.01), text("00294", value: 294_000, size: 0.06)]

        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.value == 294_000)
    }

    @Test func aTextLineAtTheDisplaysLearnedSpotBeatsOneElsewhere() {
        let candidates = [
            text("12345", value: 12_345_000, size: 0.03, distance: 8),
            text("00294", value: 294_000, size: 0.03, distance: 0.5)
        ]

        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.value == 294_000)
    }

    @Test func twoSourcesThatAgreeBeatOne() {
        let candidates = [
            model("43060000", value: 43_060_000, style: .wholeAndFraction),
            model("43050000", value: 43_050_000, style: .digits),
            text("43050000", value: 43_050_000, size: 0.03)
        ]

        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.value == 43_050_000)
    }

    @Test func aSourceThatReadFewerDigitsSupportsTheReadingTheyStart() {
        // Recorded on IMG_5818 of fotos-b: the model answered `1395` in both styles for the LCD's `13953`.
        let line = ReadingCandidate(reading: DisplayReading(digits: "13953", value: 13_953_000), fit: .complete, source: .text, characterSize: 0.03, rawDigits: "13953")
        let answers = [DisplayReadingStyle.wholeAndFraction, .digits].map { style in
            ReadingCandidate(reading: DisplayReading(digits: "01395", value: 1_395_000), fit: .leadingZeros, source: .model(style), paddedZeros: 1, rawDigits: "1395")
        }
        let candidates = [line] + answers

        let features = candidates.map { ReadingSelection.features(of: $0, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution) }

        // Each style's `1395` backs the line and, without its padded zero, the other style's answer.
        #expect(features.map(\.agreement) == [2, 1, 1])
        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.digits == "13953")
    }

    @Test func aReadingDerivedFromAnotherRunSupportsNothing() {
        // Recorded on IMG_5807 of fotos-b: text recognition read the drum window's edge, `111425`,
        // for the drums `11425|1`; its `11425` without that edge was never read, so it supports no answer.
        let line = ReadingCandidate(reading: DisplayReading(digits: "11425", value: 11_425_000), fit: .wholeOnly, source: .text, characterSize: 0.03, rawDigits: "111425")
        let complete = model("114251", value: 11_425_100, style: .wholeAndFraction)
        let withoutOne = ReadingCandidate(reading: DisplayReading(digits: "11425", value: 11_425_000), fit: .extraOne, source: .model(.wholeAndFraction), rawDigits: "114251")
        let candidates = [line, complete, withoutOne]

        let features = ReadingSelection.features(of: complete, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)

        #expect(features.agreement == 0)
        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.digits == "114251")
    }

    @Test func moreDigitsNeverSupportAShorterReading() {
        // Both answers start with the drums text recognition read; the short line must not collect their votes.
        let line = ReadingCandidate(reading: DisplayReading(digits: "43371", value: 43_371_000), fit: .wholeOnly, source: .text, characterSize: 0.03, rawDigits: "43371")
        let whole = model("4337161", value: 43_371_610, style: .wholeAndFraction, fit: .partialFraction)
        let digits = model("4337151", value: 43_371_510, style: .digits, fit: .partialFraction)
        let candidates = [line, whole, digits]

        let features = candidates.map { ReadingSelection.features(of: $0, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution) }

        #expect(features.map(\.agreement) == [0, 1, 1])
        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.digits == "4337161")
    }

    @Test func aPaddedGuessLessLikelyThanNoneIsNoProposal() {
        // The model answered `7` for a meter at about 16,000 kWh: five zeros nobody read.
        let history = [
            Reading(id: UUID(-1), registerID: register, deviceID: device, value: 16_000_000, readAt: .utc(2025, 1, 1), source: .manual),
            Reading(id: UUID(-2), registerID: register, deviceID: device, value: 16_100_000, readAt: .utc(2025, 2, 1), source: .manual)
        ]

        #expect(choose([padded("000007", value: 7_000, raw: "7")], at: .utc(2025, 1, 16), history: history) == nil)
    }

    @Test func aPaddedReadingThatFitsTheHistoryIsStillProposed() {
        // Recorded on IMG_5816 of fotos-b: `3626` for the LCD's `003620`, between its neighbours.
        let history = [
            Reading(id: UUID(-1), registerID: register, deviceID: device, value: 3_600_000, readAt: .utc(2025, 1, 1), source: .manual),
            Reading(id: UUID(-2), registerID: register, deviceID: device, value: 3_650_000, readAt: .utc(2025, 2, 1), source: .manual)
        ]

        #expect(choose([padded("003626", value: 3_626_000, raw: "3626")], at: .utc(2025, 1, 16), history: history)?.reading.digits == "003626")
    }

    @Test func belowNoneAPaddedGuessGivesWayToTheBestUnpaddedReading() {
        // The text line runs back below the last reading, yet it was read; the padded guess was not.
        let history = [Reading(id: UUID(-1), registerID: register, deviceID: device, value: 5_000, readAt: .utc(2025, 1, 1), source: .manual)]
        let line = text("000004", value: 4_000, size: 0.03)
        let guess = padded("000007", value: 7_000, raw: "7")

        #expect(choose([line, guess], at: .utc(2025, 1, 16), history: history)?.reading.digits == "000004")
    }

    @Test func fromThreePaddedZerosOnALoneAnswerIsNoProposal() {
        // -0.3 for the missing digits and -1.5 for the zeros put it just below `none`'s -1.79.
        let answer = padded("00043368", value: 43_368, raw: "43368")

        #expect(choose([answer], at: .utc(2025, 1, 16), history: []) == nil)
    }

    @Test func aSourceThatReadTheZerosLiftsThreePaddedZerosBackAboveNone() {
        // The other style answered every digit; its `00043368` starts the padded reading, which gains 0.7.
        let short = padded("00043368", value: 43_368, raw: "43368")
        let candidates = [short, model("00043368", value: 43_368, style: .digits)]
        let weights = ReadingSelection.Weights.calibrated

        let features = ReadingSelection.features(of: short, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)

        #expect(features.agreement == 1)
        #expect(weights.score(features) > weights.none)
    }

    @Test func twoStylesThatAnsweredTheSameShortDigitsProposeTheirThreePaddedZeros() {
        // The zeros were read by neither, the `43368` by both: each gains 0.7 and rises above `none`.
        let answers = [padded("00043368", value: 43_368, raw: "43368"), padded("00043368", value: 43_368, raw: "43368", style: .digits)]

        let features = answers.map { ReadingSelection.features(of: $0, among: answers, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution) }

        #expect(features.map(\.agreement) == [1, 1])
        #expect(choose(answers, at: .utc(2025, 1, 16), history: [])?.reading.digits == "00043368")
    }

    @Test func aRunOfFewerThanFourDigitsBacksNothing() {
        // `0` and `00`, padded to the display, would back each other; a `7` every value starting with it.
        let zeros = [padded("000000", value: 0, raw: "0"), padded("000000", value: 0, raw: "00", style: .digits)]
        let line = text("712345", value: 712_345_000, size: 0.03)
        let seven = padded("000007", value: 7_000, raw: "7")
        let agreement = { (candidate: ReadingCandidate, candidates: [ReadingCandidate]) in
            ReadingSelection.features(of: candidate, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution).agreement
        }

        #expect(zeros.map { agreement($0, zeros) } == [0, 0])
        #expect(agreement(line, [line, seven]) == 0)
    }

    @Test func theAnswerWithoutItsRegisterCodeAndTheTextLineWithItBackEachOther() {
        // Recorded on IMG_5787 of fotos-b: text recognition read `1.8.0 000000`, the model `1800000`.
        let line = text("000000", value: 0, size: 0.03)
        let answer = ReadingCandidate(reading: DisplayReading(digits: "000000", value: 0), fit: .truncated, source: .model(.wholeAndFraction), paddedZeros: 2, rawDigits: "0000")
        let candidates = [line, answer]

        let features = candidates.map { ReadingSelection.features(of: $0, among: candidates, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution) }

        #expect(features.map(\.agreement) == [1, 1])
    }

    @Test func eachZeroPaddedInFrontLowersTheScore() {
        let unpadded = model("003626", value: 3_626_000, style: .digits, fit: .leadingZeros)
        var padded = unpadded
        padded.paddedZeros = 2
        let weights = ReadingSelection.Weights.calibrated
        let features = { (candidate: ReadingCandidate) in
            ReadingSelection.features(of: candidate, among: [candidate], histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)
        }

        #expect(features(padded).paddedZeros == 2)
        #expect(abs(weights.score(features(unpadded)) - weights.score(features(padded)) - 0.5 * 2) < 1e-12)
    }

    @Test func theModelOutranksTextRecognitionOnTheSameDisplay() {
        // On the example photos the model's reading was right three times as often.
        let candidates = [text("43050000", value: 43_050_000, size: 0.05), model("43060000", value: 43_060_000, style: .wholeAndFraction)]

        #expect(choose(candidates, at: .utc(2025, 1, 16), history: [])?.reading.value == 43_060_000)
    }

    @Test func withoutARateTheModelIsNotPulledTowardsTheLastReading() {
        // A year after the only reading, a misread line near it must not beat the model.
        let candidates = [text("43100000", value: 43_100_000, size: 0.03), model("43600000", value: 43_600_000, style: .wholeAndFraction)]
        let single = [history[0]]

        #expect(choose(candidates, at: .utc(2025, 12, 1), history: single)?.reading.value == 43_600_000)
    }

    @Test func nothingToChooseFrom() {
        #expect(choose([], at: .utc(2025, 1, 16)) == nil)
    }

    @Test func theScoreIsTheLogOddsOfEachCandidateAgainstNoneOfThem() throws {
        // A lone complete answer without history scores 0; the outside option scores ln(1/6).
        let fitting = model("43050000", value: 43_050_000, style: .wholeAndFraction)

        let probabilities = ReadingSelection.probabilities([fitting], histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)

        #expect(try abs(#require(probabilities.first) - 6.0 / 7) < 1e-9)
    }

    @Test func theProbabilitiesOfAllCandidatesAndNoneOfThemAddUpToOne() {
        let candidates = [text("43050000", value: 43_050_000, size: 0.05), model("43060000", value: 43_060_000, style: .wholeAndFraction)]
        let weights = ReadingSelection.Weights.calibrated

        let probabilities = ReadingSelection.probabilities(candidates, histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution, weights: weights)
        let none = 1 - probabilities.reduce(0, +)

        #expect(probabilities.allSatisfy { $0 > 0 && $0 < 1 })
        #expect(none > 0 && none < 1)
        #expect(probabilities[1] > probabilities[0])
    }

    @Test func aTextLineReadingAnotherValueMakesTheModelsAnswerLessCertain() {
        let answer = model("43050000", value: 43_050_000, style: .wholeAndFraction)
        let disagreeing = text("43052000", value: 43_052_000, size: 0.05)

        let alone = ReadingSelection.probabilities([answer], histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)[0]
        let contested = ReadingSelection.probabilities([disagreeing, answer], histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution)[1]

        #expect(contested < alone)
        #expect(ReadingSelection.isConfident(answer, among: [disagreeing, answer], histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution))
    }

    @Test func aCompleteReadingThatFitsTheHistoryNeedsNoSecondOpinion() {
        let fitting = model("43050000", value: 43_050_000, style: .wholeAndFraction)

        #expect(ReadingSelection.isConfident(fitting, histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution))
        #expect(ReadingSelection.isConfident(fitting, histories: [], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution))
    }

    @Test func aPartialDecreasingOrFarReadingAsksForASecondOpinion() {
        let partial = model("4305000", value: 43_050_000, style: .wholeAndFraction, fit: .partialFraction)
        let decreasing = model("42000000", value: 42_000_000, style: .wholeAndFraction)
        let far = model("43100000", value: 43_100_000, style: .wholeAndFraction)
        // A day after the last reading 90 m³ more is far from the 0.3 m³ its rate expects.
        let afterwards = [history[0], Reading(id: UUID(-2), registerID: register, deviceID: device, value: 43_010_000, readAt: .utc(2025, 2, 1), source: .manual)]

        #expect(!ReadingSelection.isConfident(partial, histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution))
        #expect(!ReadingSelection.isConfident(decreasing, histories: [history], deviceID: device, readAt: .utc(2025, 1, 16), resolution: resolution))
        #expect(!ReadingSelection.isConfident(far, histories: [afterwards], deviceID: device, readAt: .utc(2025, 2, 2), resolution: resolution))
    }

    @Test func anMWhDevicesReadingFitsTheKWhHistoryOfTheDeviceItReplaced() {
        let candidates = [text("00002900", value: 2_900_000, size: 0.05), model("00000800", value: 800_000, style: .wholeAndFraction)]

        let chosen = ReadingSelection.choose(candidates, histories: [swapHistory], deviceID: device, readAt: .utc(2025, 2, 11), resolution: heat.resolution)

        #expect(chosen?.reading.value == 800_000)
        #expect(ReadingSelection.isConfident(candidates[1], histories: [swapHistory], deviceID: device, readAt: .utc(2025, 2, 11), resolution: heat.resolution))
    }

    @Test func aWrongReadingOfAnMWhDeviceStillAsksForASecondOpinion() {
        // 2,400 kWh more where ten days at 30 kWh a day bring 300 kWh, and one below the installation.
        let far = model("00002900", value: 2_900_000, style: .wholeAndFraction)
        let decreasing = model("00000080", value: 80_000, style: .wholeAndFraction)

        #expect(!ReadingSelection.isConfident(far, histories: [swapHistory], deviceID: device, readAt: .utc(2025, 2, 11), resolution: heat.resolution))
        #expect(!ReadingSelection.isConfident(decreasing, histories: [swapHistory], deviceID: device, readAt: .utc(2025, 2, 11), resolution: heat.resolution))
    }

    /// A heat meter's kWh device counted 30 kWh a day; its MWh replacement went in at 0.500 MWh.
    private var swapHistory: [Reading] {
        let replaced = UUID(-2)
        return [
            Reading(id: UUID(-11), registerID: register, deviceID: replaced, value: 40_000_000, readAt: .utc(2025, 1, 1), source: .manual),
            Reading(id: UUID(-12), registerID: register, deviceID: replaced, value: 40_300_000, readAt: .utc(2025, 1, 11), source: .manual),
            Reading(id: UUID(-13), registerID: register, deviceID: device, value: 500_000, readAt: .utc(2025, 2, 1), source: .manual)
        ]
    }

    private let heat = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .megawattHours)

    private func choose(_ candidates: [ReadingCandidate], at date: Date, history: [Reading]? = nil) -> ReadingCandidate? {
        ReadingSelection.choose(candidates, histories: [history ?? self.history], deviceID: device, readAt: date, resolution: resolution)
    }

    private func text(_ digits: String, value: Int, size: Double, distance: Double? = nil) -> ReadingCandidate {
        ReadingCandidate(reading: DisplayReading(digits: digits, value: value), fit: .complete, source: .text, characterSize: size, distanceFromSpot: distance, rawDigits: digits)
    }

    private func model(_ digits: String, value: Int, style: DisplayReadingStyle, fit: DisplayReading.Fit = .complete) -> ReadingCandidate {
        ReadingCandidate(reading: DisplayReading(digits: digits, value: value), fit: fit, source: .model(style), rawDigits: digits)
    }

    private func padded(_ digits: String, value: Int, raw: String, style: DisplayReadingStyle = .wholeAndFraction) -> ReadingCandidate {
        ReadingCandidate(
            reading: DisplayReading(digits: digits, value: value),
            fit: .leadingZeros,
            source: .model(style),
            paddedZeros: digits.count - raw.count,
            rawDigits: raw
        )
    }
}

@Suite struct ScanHistoryFitTests {
    let device = UUID(-1)
    let other = UUID(-2)
    let register = UUID(-1)
    /// One step of a display showing whole kWh or m³.
    let resolution = 1_000

    @Test func betweenTwoReadingsTheExpectedValueIsInterpolated() {
        let history = [reading(1_000_000, .utc(2025, 1, 1)), reading(1_300_000, .utc(2025, 1, 31))]

        let fit = HistoryFit(value: 1_100_000, readAt: .utc(2025, 1, 11), deviceID: device, history: history, resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation.map { abs($0) < 1e-9 } == true)
    }

    @Test func afterTheLastReadingTheDailyRateExtrapolates() throws {
        // 10 m³ a day, so 20 m³ more after two days; 40 m³ more is one expected change too far.
        let history = [reading(1_000_000, .utc(2025, 1, 1)), reading(1_100_000, .utc(2025, 1, 11))]

        let fit = HistoryFit(value: 1_140_000, readAt: .utc(2025, 1, 13), deviceID: device, history: history, resolution: resolution)

        #expect(!fit.violates)
        #expect(try abs(#require(fit.deviation) - 1) < 1e-9)
    }

    @Test func belowThePreviousOrAboveTheNextReadingViolates() {
        let history = [reading(1_000_000, .utc(2025, 1, 1)), reading(1_100_000, .utc(2025, 1, 11))]

        #expect(HistoryFit(value: 999_000, readAt: .utc(2025, 1, 5), deviceID: device, history: history, resolution: resolution).violates)
        #expect(HistoryFit(value: 1_101_000, readAt: .utc(2025, 1, 5), deviceID: device, history: history, resolution: resolution).violates)
    }

    @Test func anotherDevicesReadingsOnlyGiveTheRate() {
        // The replaced device counted 10 m³ a day; the new one started at zero.
        let history = [reading(5_000_000, .utc(2024, 1, 1), device: other), reading(5_100_000, .utc(2024, 1, 11), device: other), reading(0, .utc(2025, 1, 1))]

        let fit = HistoryFit(value: 20_000, readAt: .utc(2025, 1, 3), deviceID: device, history: history, resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation.map { abs($0) < 1e-9 } == true)
    }

    @Test func oneReadingWithoutARateExpectsNoValue() {
        // Right after a meter's first confirmation nothing tells how much it counts a day.
        let fit = HistoryFit(value: 43_600_000, readAt: .utc(2025, 12, 1), deviceID: device, history: [reading(43_000_000, .utc(2025, 1, 1))], resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation == nil)
    }

    @Test func aHistoryThatRunsBackCannotJudge() {
        // Recorded on the iPhone: a first reading dated at the meter's creation, from an older photo.
        let history = [reading(24_998_000, .utc(2026, 8, 3)), reading(14_740_000, .utc(2026, 9, 26))]

        let fit = HistoryFit(value: 25_227_000, readAt: .utc(2026, 9, 2), deviceID: device, history: history, resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation == nil)
    }

    @Test func theBestFittingRegisterJudgesWhenTheRegisterIsUnknown() {
        // Consumption and feed-in of one electricity meter, and a photo of the feed-in register.
        let consumption = [reading(20_000_000, .utc(2025, 1, 1)), reading(21_000_000, .utc(2025, 2, 1))]
        let feedIn = [reading(150_000, .utc(2025, 1, 1)), reading(160_000, .utc(2025, 2, 1))]

        let fit = HistoryFit(value: 155_000, readAt: .utc(2025, 1, 16), deviceID: device, histories: [consumption, feedIn], resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation.map { $0 < 0.1 } == true)
        #expect(HistoryFit(value: 155_000, readAt: .utc(2025, 1, 16), deviceID: device, histories: [], resolution: resolution).deviation == nil)
    }

    @Test func withoutReadingsNothingIsExpected() {
        let fit = HistoryFit(value: 1_000, readAt: .utc(2025, 1, 3), deviceID: device, history: [], resolution: resolution)

        #expect(!fit.violates)
        #expect(fit.deviation == nil)
    }

    @Test func anMWhDisplayWithThreeDecimalsIsJudgedAsStrictlyAsAKWhDisplay() throws {
        // A meter at rest: 2 kWh more is two expected changes off on a display that resolves 1 kWh.
        let wholeKilowattHours = DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)
        let megawattHours = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .megawattHours)

        let kilowattFit = HistoryFit(value: 12_347_000, readAt: .utc(2025, 1, 13), deviceID: device, history: atRest, resolution: wholeKilowattHours.resolution)
        let megawattFit = HistoryFit(value: 12_347_000, readAt: .utc(2025, 1, 13), deviceID: device, history: atRest, resolution: megawattHours.resolution)

        #expect(try abs(#require(kilowattFit.deviation) - 2) < 1e-9)
        #expect(megawattFit.deviation == kilowattFit.deviation)
    }

    @Test func theExpectedChangeIsNeverUnderAKilowattHourOrCubicMeter() throws {
        // The weights were calibrated with that floor; a decimal on the display leaves it alone.
        let tenths = DisplayLayout(integerDigits: 6, fractionDigits: 1, scale: .kilowattHours)

        let fit = HistoryFit(value: 12_347_000, readAt: .utc(2025, 1, 13), deviceID: device, history: atRest, resolution: tenths.resolution)

        #expect(try abs(#require(fit.deviation) - 2) < 1e-9)
    }

    @Test func aDisplayCoarserThanAKilowattHourIsJudgedByItsLastDigit() throws {
        // Whole MWh only: one step on from a meter at rest is one expected change off.
        let wholeMegawattHours = DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .megawattHours)
        let history = [reading(12_000_000, .utc(2025, 1, 1)), reading(12_000_000, .utc(2025, 1, 11))]

        let fit = HistoryFit(value: 13_000_000, readAt: .utc(2025, 1, 13), deviceID: device, history: history, resolution: wholeMegawattHours.resolution)

        #expect(try abs(#require(fit.deviation) - 1) < 1e-9)
    }

    private var atRest: [Reading] {
        [reading(12_345_000, .utc(2025, 1, 1)), reading(12_345_000, .utc(2025, 1, 11))]
    }

    private func reading(_ value: Int, _ date: Date, device: UUID? = nil) -> Reading {
        Reading(id: UUID(), registerID: register, deviceID: device ?? self.device, value: value, readAt: date, source: .manual)
    }
}
