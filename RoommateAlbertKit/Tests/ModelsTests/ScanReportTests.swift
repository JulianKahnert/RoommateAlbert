import Foundation
import Models
import Testing

@Suite struct ScanReportTests {
    let labels = [
        GroundTruthLabel(file: "gas-1", serial: "14305921", reading: "43371.61?"),
        GroundTruthLabel(file: "gas-2", serial: "14305921", reading: "43428.75?"),
        GroundTruthLabel(file: "power", serial: "4KRT0291756208", register: "1.8.0", reading: "016413"),
        GroundTruthLabel(file: "water", serial: "6HTL4177882056", reading: "00294")
    ]
    let outcomes = [
        PhotoOutcome(file: "gas-1", serial: "14305921", reading: "4337191", readingCandidates: ["4337191", "4337161"], ownMeterDistance: 0.1, otherMeterDistance: 0.5),
        PhotoOutcome(file: "gas-2", serial: nil, reading: "4342875", readingCandidates: ["4342875"], ownMeterDistance: 0.3, otherMeterDistance: 0.2),
        // Read as the gas meter: the one error the pipeline must never make.
        PhotoOutcome(file: "power", serial: "14305921", register: "1.8.0", ownMeterDistance: nil, otherMeterDistance: 0.6),
        PhotoOutcome(file: "water", serial: "6 HTL41 7788 2056", register: "2.8.0", reading: "00294", readingCandidates: ["00294"], ownMeterDistance: 0.25, otherMeterDistance: 0.7)
    ]

    @Test func scoresEachStagePerPhoto() {
        #expect(outcomes.map { $0.isCandidateForOwnMeter(threshold: 0.25) } == [true, false, nil, true])
        #expect(outcomes.map { $0.isCandidateForAnotherMeter(threshold: 0.25) } == [false, true, false, false])
        #expect(outcomes.map { $0.isNearerToAnotherMeter() } == [false, true, nil, false])
        #expect(zip(outcomes, labels).map { $0.identity(expectedSerial: $1.serial) } == [.correct, .unread, .wrong, .correct])
        #expect(zip(outcomes, labels).map { $0.isRegisterCorrect(expected: $1.register) } == [nil, nil, true, nil])
        #expect(zip(outcomes, labels).map { $0.readingScore(expected: $1.reading)?.accuracy } == [6.0 / 7, 1, 0, 1])
        #expect(zip(outcomes, labels).map { $0.hasExactCandidate(expected: $1.reading) } == [true, true, false, true])
    }

    @Test func aggregatesTheStagesOverAllPhotos() {
        let report = PhotoMatchingReport(outcomes: outcomes, labels: labels, threshold: 0.25)

        #expect(report.photos == 4)
        #expect(report.candidates == StageCount(hits: 2, total: 3))
        #expect(report.falseCandidates == StageCount(hits: 1, total: 4))
        #expect(report.nearerToAnotherMeter == StageCount(hits: 1, total: 3))
        #expect(report.serialsRead == StageCount(hits: 2, total: 4))
        #expect(report.wrongAssignments == ["power"])
        #expect(report.readingDigits == StageCount(hits: 6 + 7 + 0 + 5, total: 7 + 7 + 6 + 5))
        #expect(report.exactReadings == StageCount(hits: 2, total: 4))
        #expect(report.exactAmongCandidates == StageCount(hits: 3, total: 4))
        // Only `power`, whose display was not read at all; gas-1's slip is in the fifth drum.
        #expect(report.lastDigitErrors == StageCount(hits: 1, total: 4))
        #expect(report.confusions == [DigitConfusion(expected: "6", read: "9"): 1])
        #expect(report.registers == StageCount(hits: 1, total: 1))
    }

    @Test func countsThePhotosThatWouldAskAboutANewMeter() {
        var outcomes = outcomes
        outcomes[1].newDeviceNumbersWithoutOwnNumber = ["98765432"]
        outcomes[3].newDeviceNumbers = ["8XYZ0000000000"]
        outcomes[3].newDeviceNumbersWithoutOwnNumber = ["8XYZ0000000000"]

        let report = PhotoMatchingReport(outcomes: outcomes, labels: labels, threshold: 0.25)

        #expect(report.newDeviceQuestions == ["water"])
        #expect(report.newDeviceQuestionsWithoutOwnNumber == StageCount(hits: 2, total: 4))
    }

    @Test func aStageWithoutPhotosHasNoRate() {
        #expect(StageCount(hits: 0, total: 0).rate == nil)
        #expect(StageCount(hits: 1, total: 4).rate == 0.25)
    }
}
