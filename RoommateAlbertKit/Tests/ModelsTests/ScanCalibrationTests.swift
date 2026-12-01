import CustomDump
import Foundation
import Models
import Testing

@Suite struct ScanGroundTruthTests {
    let csv = """
        file,serial,register,reading,decimals,value,note
        IMG_0038.jpeg,14305921,,43371.61?,3,43371.61,"serial from barcode (i2of5); reading visual"
        IMG_0124 (1).jpeg,4017093105,,00076.243,3,76.243,
        IMG_0123.jpeg,4KRT0291756208,1.8.0,016413,0,16413,"OCR"
        IMG_1629.jpeg,50899607,,0004,3,0.004,display shows m³
        IMG_5778.jpeg,6HTL4177882056,,00527.16?,3,527.16?,
        IMG_9999.jpeg,none,,,,,a photo of the stairs
        """

    @Test func parsesEveryRowWithEmptyCellsAsNil() throws {
        let labels = try GroundTruthLabel.parse(Data(csv.utf8))

        expectNoDifference(labels, [
            GroundTruthLabel(file: "IMG_0038.jpeg", serial: "14305921", reading: "43371.61?", decimals: 3, value: 43_371_610, note: "serial from barcode (i2of5); reading visual"),
            GroundTruthLabel(file: "IMG_0124 (1).jpeg", serial: "4017093105", reading: "00076.243", decimals: 3, value: 76_243),
            GroundTruthLabel(file: "IMG_0123.jpeg", serial: "4KRT0291756208", register: "1.8.0", reading: "016413", decimals: 0, value: 16_413_000, note: "OCR"),
            GroundTruthLabel(file: "IMG_1629.jpeg", serial: "50899607", reading: "0004", decimals: 3, value: 4, note: "display shows m³"),
            GroundTruthLabel(file: "IMG_5778.jpeg", serial: "6HTL4177882056", reading: "00527.16?", decimals: 3, value: 527_160),
            GroundTruthLabel(file: "IMG_9999.jpeg", note: "a photo of the stairs")
        ])
    }

    @Test func aMissingColumnIsAnError() {
        #expect(throws: GroundTruthError.missingColumn("register")) {
            try GroundTruthLabel.parse(Data("file,serial\nIMG_1.jpeg,1\n".utf8))
        }
    }

    @Test func labelsWithoutTheDecimalsColumnAreRejected() {
        #expect(throws: GroundTruthError.missingColumn("decimals")) {
            try GroundTruthLabel.parse(Data("file,serial,register,reading,value,note\nIMG_1.jpeg,1,,0004,0.004,\n".utf8))
        }
    }

    @Test func aValueThatIsNoNumberIsAnError() {
        #expect(throws: GroundTruthError.invalidValue(file: "IMG_1.jpeg")) {
            try GroundTruthLabel.parse(Data("file,serial,register,reading,decimals,value,note\nIMG_1.jpeg,1,,0004,3,abc,\n".utf8))
        }
    }

    // Missing, no number, negative, more than the reading has, and disagreeing with its decimal mark.
    @Test(arguments: [("0004", ""), ("0004", "x"), ("0004", "-1"), ("0004", "5"), ("0.004", "2")])
    func decimalsThatDoNotFitTheReadingAreAnError(reading: String, decimals: String) {
        #expect(throws: GroundTruthError.invalidDecimals(file: "IMG_1.jpeg")) {
            try GroundTruthLabel.parse(Data("file,serial,register,reading,decimals,value,note\nIMG_1.jpeg,1,,\(reading),\(decimals),0.004,\n".utf8))
        }
    }

    @Test func decimalsSplitTheReadingIntoTheDisplayLayout() {
        #expect(GroundTruthLabel(file: "a", reading: "0004", decimals: 3).displayLayout == DisplayLayout(integerDigits: 1, fractionDigits: 3, scale: .kilowattHours))
        #expect(GroundTruthLabel(file: "a", reading: "4888?", decimals: 3).displayLayout == DisplayLayout(integerDigits: 2, fractionDigits: 3, scale: .kilowattHours))
        #expect(GroundTruthLabel(file: "a", reading: "43371.61?", decimals: 3).displayLayout == DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .kilowattHours))
        #expect(GroundTruthLabel(file: "a", reading: "016413", decimals: 0).displayLayout == DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours))
    }

    @Test func theShownValuePlacesTheReadingsDecimalMark() {
        #expect(GroundTruthLabel(file: "a", reading: "0004", decimals: 3).shownValue == 4)
        #expect(GroundTruthLabel(file: "a", reading: "43371.61?", decimals: 3).shownValue == 43_371_610)
        #expect(GroundTruthLabel(file: "a", reading: "016413", decimals: 0).shownValue == 16_413_000)
        #expect(GroundTruthLabel(file: "a", reading: "12.238").shownValue == 12_238)
        #expect(GroundTruthLabel(file: "a", reading: "abc").shownValue == nil)
        #expect(GroundTruthLabel(file: "a").shownValue == nil)
    }

    @Test func withoutDecimalsTheDecimalMarkDescribesTheDisplayLayout() {
        #expect(GroundTruthLabel(file: "a", reading: "43371.61?").displayLayout == DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .kilowattHours))
        #expect(GroundTruthLabel(file: "a", reading: "005741").displayLayout == DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours))
        #expect(GroundTruthLabel(file: "a").displayLayout == nil)
    }
}

@Suite struct ScanReadingScoreTests {
    @Test func comparesDigitByDigitAndSkipsIllegibleDrums() {
        // The last drum is `?`: seven positions count, the sixth is wrong.
        let score = ReadingScore(read: "4337191", expected: "43371.61?")

        #expect(score == ReadingScore(correctDigits: 6, scoredDigits: 7, confusions: [DigitConfusion(expected: "6", read: "9")], lastDigitWrong: false))
    }

    @Test func missingDigitsCountAsWrong() {
        let score = ReadingScore(read: "00076", expected: "00076.243")

        #expect(score.correctDigits == 5)
        #expect(score.scoredDigits == 8)
        #expect(score.lastDigitWrong)
    }

    @Test func leadingZerosTheLabelLacksAreNoError() {
        // An LCD that blanks leading zeros is labeled `0004`; read on the device's five digits it is `00004`.
        #expect(ReadingScore(read: "00004", expected: "0004").accuracy == 1)
        #expect(ReadingScore(read: "10004", expected: "0004").accuracy < 1)
        let short = ReadingScore(read: "004", expected: "0004")
        #expect(short == ReadingScore(correctDigits: 2, scoredDigits: 4, confusions: [DigitConfusion(expected: "0", read: "4")], lastDigitWrong: true))
    }

    @Test func nothingReadScoresNothingCorrect() {
        let score = ReadingScore(read: nil, expected: "00294")

        #expect(score.correctDigits == 0)
        #expect(score.scoredDigits == 5)
        #expect(score.accuracy == 0)
    }
}

@Suite struct ScanCalibrationTests {
    let samples = [
        DistanceSample(distance: 0.05, isSameMeter: true),
        DistanceSample(distance: 0.10, isSameMeter: true),
        DistanceSample(distance: 0.30, isSameMeter: true),
        DistanceSample(distance: 0.20, isSameMeter: false),
        DistanceSample(distance: 0.60, isSameMeter: false),
        DistanceSample(distance: 0.70, isSameMeter: false)
    ]

    @Test func precisionAndRecallPerThreshold() {
        let sweep = Calibration.sweep(samples, thresholds: [0.1, 0.25, 0.3, 0.65])

        expectNoDifference(sweep, [
            ThresholdMetrics(threshold: 0.1, truePositives: 2, falsePositives: 0, falseNegatives: 1),
            ThresholdMetrics(threshold: 0.25, truePositives: 2, falsePositives: 1, falseNegatives: 1),
            ThresholdMetrics(threshold: 0.3, truePositives: 3, falsePositives: 1, falseNegatives: 0),
            ThresholdMetrics(threshold: 0.65, truePositives: 3, falsePositives: 2, falseNegatives: 0)
        ])
        #expect(sweep[2].precision == 0.75)
        #expect(sweep[2].recall == 1)
    }

    @Test func theRecommendationWeighsRecallTwiceAsMuchAsPrecision() {
        let sweep = Calibration.sweep(samples, thresholds: [0.1, 0.25, 0.3, 0.65])

        // F2: 0.1 → 0.71, 0.25 → 0.67, 0.3 → 0.94, 0.65 → 0.88.
        #expect(Calibration.recommendedThreshold(sweep) == 0.3)
    }

    @Test func withoutAnySameMeterPairThereIsNoRecommendation() {
        let sweep = Calibration.sweep([DistanceSample(distance: 0.2, isSameMeter: false)], thresholds: [0.1, 0.5])

        #expect(Calibration.recommendedThreshold(sweep) == nil)
    }

    @Test func summarizesADistribution() {
        let summary = DistanceSummary([0.4, 0.1, 0.3, 0.2, 0.5])

        #expect(summary == DistanceSummary(count: 5, minimum: 0.1, lowerQuartile: 0.2, median: 0.3, upperQuartile: 0.4, maximum: 0.5))
        #expect(DistanceSummary([]) == DistanceSummary(count: 0, minimum: 0, lowerQuartile: 0, median: 0, upperQuartile: 0, maximum: 0))
    }
}
