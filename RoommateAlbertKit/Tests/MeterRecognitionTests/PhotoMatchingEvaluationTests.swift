// Apple's Evaluations framework ships with Xcode 27; older toolchains skip the suite entirely.
#if canImport(Evaluations)
    import Evaluations
    import Foundation
    import FoundationModels
    import Models
    import Testing

    /// One labeled example photo: its label as the expectation, the stages' outcome as the subject.
    struct ExamplePhotoSample: SampleProtocol {
        var input: String
        var expected: ExamplePhoto?
    }

    /// Label fields on the expected side, the pipeline's outcome on the subject side; the framework
    /// wants one type for both.
    struct ExamplePhoto: Codable, Hashable, Sendable {
        var serial: String?
        var register: String?
        var reading: String?
        var outcome: PhotoOutcome?
    }

    /// Scores every pipeline stage on the labeled example photos with Apple's Evaluations
    /// framework. The per-photo rules are `PhotoOutcome`'s, the same as `roommate-albert calibrate`
    /// uses; the framework averages them per photo.
    @available(macOS 27, iOS 27, *)
    struct PhotoMatchingEvaluation: Evaluation {
        let threshold = PhotoScan.Configuration.calibrated.candidateThreshold

        let candidateRecall = Metric("Candidate recall")
        let otherMeterWithinThreshold = Metric("Another meter within threshold")
        let nearestIsOtherMeter = Metric("Nearest photo shows another meter")
        let serialRead = Metric("Serial read correctly")
        let wrongAssignment = Metric("Wrong assignment")
        let digitAccuracy = Metric("Reading digit accuracy")
        let exactReading = Metric("Every legible digit right")
        let askedTwice = Metric("Language model asked twice")
        let lastDrumWrong = Metric("Last legible drum wrong")
        let confusions = Metric("Digit confusions")
        let registerRead = Metric("OBIS register read correctly")

        var dataset: ArrayLoader<ExamplePhotoSample> {
            ArrayLoader(samples: ExampleImages.meterLabels.map { label in
                ExamplePhotoSample(
                    input: label.file,
                    expected: ExamplePhoto(serial: label.serial, register: label.register, reading: label.reading)
                )
            })
        }

        func subject(from sample: ExamplePhotoSample) async throws -> ModelSubject<ExamplePhoto> {
            ModelSubject(value: ExamplePhoto(outcome: try await ExampleOutcomes.shared.outcome(for: sample.input)))
        }

        var evaluators: Evaluators {
            Evaluator { (_: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let isCandidate = subject.value.outcome?.isCandidateForOwnMeter(threshold: threshold) else {
                    return candidateRecall.ignore(rationale: "no other shot of this meter")
                }
                return isCandidate ? candidateRecall.passing() : candidateRecall.failing()
            }
            Evaluator { (_: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                otherMeterWithinThreshold.scoring(subject.value.outcome?.isCandidateForAnotherMeter(threshold: threshold) == true ? 1 : 0)
            }
            Evaluator { (_: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let nearer = subject.value.outcome?.isNearerToAnotherMeter() else { return nearestIsOtherMeter.ignore() }
                return nearestIsOtherMeter.scoring(nearer ? 1 : 0)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                let identity = subject.value.outcome?.identity(expectedSerial: sample.expected?.serial) ?? .unread
                return identity == .correct ? serialRead.passing() : serialRead.failing(rationale: "\(identity)")
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                let identity = subject.value.outcome?.identity(expectedSerial: sample.expected?.serial) ?? .unread
                return wrongAssignment.scoring(identity == .wrong ? 1 : 0, rationale: subject.value.outcome?.serial)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let score = subject.value.outcome?.readingScore(expected: sample.expected?.reading) else { return digitAccuracy.ignore() }
                return digitAccuracy.scoring(score.accuracy, rationale: subject.value.outcome?.reading)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let score = subject.value.outcome?.readingScore(expected: sample.expected?.reading) else { return exactReading.ignore() }
                let answers = subject.value.outcome?.modelAnswers.joined(separator: " ") ?? ""
                return score.accuracy == 1 ? exactReading.passing() : exactReading.failing(rationale: "\(subject.value.outcome?.reading ?? "-"), model: \(answers)")
            }
            Evaluator { (_: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let answers = subject.value.outcome?.modelAnswers, !answers.isEmpty else { return askedTwice.ignore(rationale: "no language model") }
                return askedTwice.scoring(answers.count > 1 ? 1 : 0)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let score = subject.value.outcome?.readingScore(expected: sample.expected?.reading) else { return lastDrumWrong.ignore() }
                return lastDrumWrong.scoring(score.lastDigitWrong ? 1 : 0)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let score = subject.value.outcome?.readingScore(expected: sample.expected?.reading) else { return confusions.ignore() }
                let pairs = score.confusions.map { "\($0.expected)→\($0.read)" }.joined(separator: " ")
                return confusions.scoring(Double(score.confusions.count), rationale: pairs)
            }
            Evaluator { (sample: ExamplePhotoSample, subject: ModelSubject<ExamplePhoto>) in
                guard let isCorrect = subject.value.outcome?.isRegisterCorrect(expected: sample.expected?.register) else {
                    return registerRead.ignore()
                }
                return isCorrect ? registerRead.passing() : registerRead.failing(rationale: subject.value.outcome?.register)
            }
        }

        func aggregateMetrics(using aggregator: inout MetricsAggregator) {
            aggregator.group("Candidates") { group in
                group.computeMean(of: candidateRecall)
                group.computeMean(of: otherMeterWithinThreshold)
                group.computeMean(of: nearestIsOtherMeter)
            }
            aggregator.group("Identity") { group in
                group.computeMean(of: serialRead)
                group.computeMaximum(of: wrongAssignment)
            }
            aggregator.group("Reading") { group in
                group.computeMean(of: digitAccuracy)
                group.computeMean(of: exactReading)
                group.computeMean(of: askedTwice)
                group.computeMean(of: lastDrumWrong)
                group.computeMean(of: confusions)
                group.computeMean(of: registerRead)
            }
        }
    }

    @Suite(.enabled(if: ExampleImages.hasMeterLabels, "Needs rows with a serial in labels.csv of ROOMMATE_EXAMPLE_IMAGES"))
    struct PhotoMatchingEvaluationTests {
        @available(macOS 27, iOS 27, *)
        static let evaluation = PhotoMatchingEvaluation()

        @available(macOS 27, iOS 27, *)
        static let info = [
            "CandidateThreshold": "\(PhotoScan.Configuration.calibrated.candidateThreshold)",
            "FeaturePrintPixels": "\(PhotoScan.Configuration.calibrated.featurePrintPixelSize)",
            "RecognitionPixels": "\(PhotoScan.Configuration.calibrated.recognitionPixelSize)",
            "Labels": "rows of labels.csv with a serial",
            "Reading": "display spot and history leave-one-out from the other labeled photos",
            "LanguageModel": languageModelInfo
        ]

        @available(macOS 27, iOS 27, *)
        static var languageModelInfo: String {
            SystemLanguageModel.default.availability == .available && SystemLanguageModel.default.capabilities.contains(.vision)
                ? "on-device, reads images" : "not available"
        }

        // Each expectation is an optimization target, not a measured value:
        // - candidate recall 0.95: a photo missed here is a reading nobody ever sees
        // - nearest photo another meter at most 0.05: photos without a legible number are proposed
        //   for their nearest meter, so this is the rate of wrong probable proposals
        // - serial read 0.9: below that the queue fills with probable proposals that need a choice
        // - no wrong assignment: ADR-004, a wrong certain proposal is a wrong data point one tap away
        // - digit accuracy 0.9 and register 0.8: below that correcting the prefilled value costs more
        //   than typing it; on 2026-09-27 digits reached 0.91 with the language model on the learned
        //   display region, the register still misses at 0.13 (text recognition reads few OBIS codes)
        // "Another meter within threshold" has no target: it costs an OCR pass, the serial decides.
        @available(macOS 27, iOS 27, *)
        @Test(.evaluates(evaluation, info: info))
        func pipelineStagesMeetTheirTargets() {
            let result = EvaluationContext.current.result
            let evaluation = Self.evaluation

            #expect(result.aggregateValue(.mean(of: evaluation.candidateRecall)) >= 0.95)
            #expect(result.aggregateValue(.mean(of: evaluation.nearestIsOtherMeter)) <= 0.05)
            #expect(result.aggregateValue(.mean(of: evaluation.serialRead)) >= 0.9)
            #expect(result.aggregateValue(.maximum(of: evaluation.wrongAssignment)) == 0)
            #expect(result.aggregateValue(.mean(of: evaluation.digitAccuracy)) >= 0.9)
            #expect(result.aggregateValue(.mean(of: evaluation.registerRead)) >= 0.8)
        }
    }
#endif
