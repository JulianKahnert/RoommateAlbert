import CoreGraphics
import Dependencies
import Foundation
import Models
import Testing
import TestSupport

extension BaseSuite {
    /// `roommate-albert calibrate`'s value reading, with and without what a device learns.
    @Suite struct ScanMeasurementTests {
        @Test(arguments: [(false, "00120"), (true, "00050")])
        func aColdStartReadsWithoutTheOtherPhotosHistory(isColdStart: Bool, expected: String) async throws {
            // The tall line wins without history; after the earlier photo's 100 m³ it runs back.
            let earlier = observed("IMG_1", reading: "00100", capturedAt: .utc(2025, 2, 1), texts: [])
            let later = observed("IMG_2", reading: "00120", capturedAt: .utc(2025, 3, 1), texts: [
                RecognizedText(string: "00050", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.3, width: 0.5, height: 0.08)),
                RecognizedText(string: "00120", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.02))
            ])
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                var measurement = PhotoMatchingMeasurement()
                measurement.isColdStart = isColdStart
                return try await measurement.outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.map(\.reading) == [nil, expected])
            // Both lines are text; only the tall `00050` runs back against the earlier 100 m³.
            #expect(outcomes[1].candidateFeatures.map(\.digits) == ["00050", "00120"])
            #expect(outcomes[1].candidateFeatures.map(\.features.isText) == [1, 1])
            #expect(outcomes[1].candidateFeatures.map(\.features.violates) == (isColdStart ? [0, 0] : [1, 0]))
        }

        @Test func eachOutcomeCarriesItsLabeledReadingAndMeter() async throws {
            // So a dump fits without its labels file: `fit` groups by the meter across sets.
            let photos = [
                observed("IMG_1", serial: "4krt-0291756208", reading: "002868", capturedAt: .utc(2025, 2, 1), texts: []),
                observed("IMG_2", reading: nil, capturedAt: .utc(2025, 3, 1), texts: [])
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.map(\.expectedReading) == ["002868", nil])
            #expect(outcomes.map(\.meter) == ["4KRT0291756208", "14305921"])
        }

        @Test func eachCandidateRecordsItsSourceFitScoreAndProbability() async throws {
            // The model's first answer misses the fraction, so it is asked again in the other style.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00200.000", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.2, height: 0.04))
            let photo = observed("IMG_1", reading: "00230.000", capturedAt: .utc(2025, 3, 1), texts: [serial, drums], aspectRatio: 0.75)

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, style in style == .digits ? "00230000" : "00230." }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            let candidates = try #require(outcomes.first?.candidateFeatures)
            #expect(candidates.map(\.digits) == ["00200000", "00230", "00230000"])
            #expect(candidates.map(\.source) == ["text", "model.wholeAndFraction", "model.digits"])
            #expect(candidates.map(\.fit) == ["complete", "wholeOnly", "complete"])
            let weights = ReadingSelection.Weights.calibrated
            #expect(candidates.map(\.score) == candidates.map { weights.score($0.features) })
            #expect(candidates.allSatisfy { $0.probability > 0 && $0.probability < 1 })
            // A softmax with the outside option: `none` relates to every candidate as its score does.
            let nones = candidates.map { $0.probability * exp(weights.none - $0.score) }
            let none = try #require(nones.first)
            #expect(nones.allSatisfy { abs($0 - none) < 1e-12 })
            #expect(abs(candidates.map(\.probability).reduce(none, +) - 1) < 1e-9)
        }

        @Test func theDeviceShowsTheWidestDisplayOfItsLabels() async throws {
            // The Engelmann WaterStar M of fotos-a blanks leading zeros: labeled `0004` and `12238`.
            let photos = [
                observed("IMG_1", reading: "0004", decimals: 3, capturedAt: .utc(2025, 2, 1), texts: []),
                observed("IMG_2", reading: "12238", decimals: 3, capturedAt: .utc(2025, 3, 1), texts: [])
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { image, _, _, _ in image == Data("IMG_1".utf8) ? "0.004" : "12.238" }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.map(\.reading) == ["00004", "12238"])
            #expect(zip(outcomes, photos).map { $0.readingScore(expected: $1.label.reading)?.accuracy } == [1, 1])
        }

        @Test func anAnswerThatIsAPieceOfTheSerialNumberIsNoReading() async throws {
            // Recorded on IMG_5795 of fotos-b: upside down, the model read a piece of the serial.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let photo = observed("IMG_1", reading: "00076.430", capturedAt: .utc(2025, 3, 1), texts: [serial])

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in "430592" }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.first?.modelAnswers == ["430592", "430592"])
            #expect(outcomes.first?.readingCandidates == [])
        }

        @Test func everyPhotoKeepsItsTextLinesEvenWithoutALabeledReading() async throws {
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00200.000", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.2, height: 0.04))
            let photo = observed("IMG_1", reading: nil, capturedAt: .utc(2025, 3, 1), texts: [serial, drums])

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.first?.textLines.map(\.string) == ["14305921", "00200.000"])
            #expect(outcomes.first?.textLines.map(\.characterSize) == [0.02, 0.04])
        }

        @Test(arguments: [(false, "00120"), (true, nil)] as [(Bool, String?)])
        func aColdStartAsksTheModelAboutTheWholePhoto(isColdStart: Bool, expected: String?) async throws {
            // The earlier photo shows its drums above the serial number; the later one only the serial.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00100", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            let earlier = observed("IMG_1", reading: "00100", capturedAt: .utc(2025, 2, 1), texts: [serial, drums], aspectRatio: 0.75)
            let later = observed("IMG_2", reading: "00120", capturedAt: .utc(2025, 3, 1), texts: [serial], aspectRatio: 0.75)
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                // The model only sees the drums when asked about the learned spot.
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? nil : "00120"
                }
            } operation: {
                var measurement = PhotoMatchingMeasurement()
                measurement.isColdStart = isColdStart
                return try await measurement.outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.last?.reading == expected)
        }

        @Test func photosThatWouldAskAboutANewMeterAreCountedWithAndWithoutTheirOwnNumber() async throws {
            let text = { (string: String) in RecognizedText(string: string, confidence: 1, boundingBox: .zero) }
            let photos = [
                // Drums shaped like the serial: no number either way.
                observed("IMG_1", reading: "43371.610", capturedAt: .utc(2025, 2, 1), texts: [text("14305921"), text("37265418")]),
                // A neighbour's barcode: the own number wins while it is legible.
                observed("IMG_2", reading: "43428.753", capturedAt: .utc(2025, 3, 1), texts: [text("14305921")], barcodes: ["98765432"]),
                observed("IMG_3", reading: "43463.724", capturedAt: .utc(2025, 4, 1), texts: [], barcodes: ["98765432"])
            ]
            let pairs = [
                PhotoPair(first: 0, second: 1, distance: 0.2, isSameMeter: true),
                PhotoPair(first: 0, second: 2, distance: 0.1, isSameMeter: true),
                PhotoPair(first: 1, second: 2, distance: 0.3, isSameMeter: true)
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: pairs, labels: photos.map(\.label))
            }

            #expect(outcomes.map(\.newDeviceNumbers) == [[], [], ["98765432"]])
            #expect(outcomes.map(\.newDeviceNumbersWithoutOwnNumber) == [[], ["98765432"], ["98765432"]])
        }

        @Test func withoutALearnedSpotTheModelReadsAroundTheLargestDigitLine() async throws {
            // Text recognition misreads the drums; the model reads them right once it sees only them.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00100", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.2, height: 0.04))
            let photo = observed("IMG_1", reading: "00120", capturedAt: .utc(2025, 3, 1), texts: [serial, drums], aspectRatio: 0.75)

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let box = region?.boundingBox ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                    return box.contains(CGPoint(x: 0.4, y: 0.62)) && !box.contains(CGPoint(x: 0.45, y: 0.21)) ? "00120" : nil
                }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.map(\.reading) == ["00120"])
        }

        @Test func whereTheModelReadsNothingAroundTheLineItReadsTheWholePhoto() async throws {
            // Recorded on IMG_3878: around the drums the model read the serial number printed beside them.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00100", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.2, height: 0.04))
            let photo = observed("IMG_1", reading: "00120.000", capturedAt: .utc(2025, 3, 1), texts: [serial, drums], aspectRatio: 0.75)

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? "00120.000" : "14305.921"
                }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.map(\.reading) == ["00120000"])
        }

        @Test func aLineSmallerThanTheSerialNumberIsNoDisplay() async throws {
            // A hotline under the serial number fits the display too; the model would read it.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.03))
            let hotline = RecognizedText(string: "08007", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.1, height: 0.01))
            let photo = observed("IMG_1", reading: "00120", capturedAt: .utc(2025, 3, 1), texts: [serial, hotline], aspectRatio: 0.75)

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? "00120" : "08007"
                }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.map(\.reading) == ["00120"])
        }

        @Test func anAddressIsNoDisplay() async throws {
            // Recorded on IMG_5796 of fotos-b: the maker's postcode, printed larger than the serial.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            // Cleaned, `D-31094 Olmenkamp` reads as `3109401`: seven digits, part of a 5 + 3 display.
            let address = RecognizedText(string: "D-31094 Olmenkamp", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.4, height: 0.04))
            let photo = observed("IMG_1", reading: "00076.430", capturedAt: .utc(2025, 3, 1), texts: [serial, address], aspectRatio: 0.75)

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? "00076.430" : "31094.010"
                }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.map(\.reading) == ["00076430"])
        }

        @Test func aMeterWithTwoRegistersTakesTheRegisterTheModelReads() async throws {
            // Each photo shows a value: without one the reader asks for no register.
            let photos = [
                observed("IMG_1", serial: "4KRT0291756208", register: "1.8.0", reading: "002868", capturedAt: .utc(2025, 2, 1), texts: [lcd("002868")]),
                observed("IMG_2", serial: "4KRT0291756208", register: "2.8.0", reading: "093398", capturedAt: .utc(2025, 3, 1), texts: [lcd("093398")])
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
                $0[MeterRecognizer.self].readRegister = { image, _ in image == Data("IMG_2".utf8) ? "2,8,0 kWh" : nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.map(\.register) == [nil, "2.8.0"])
            // The answer as the model gave it, for calibrate's details.
            #expect(outcomes.map(\.registerAnswer) == [nil, "2,8,0 kWh"])
        }

        @Test(arguments: [(true, 0.0), (false, 1.0)])
        func aRegisterCodeOnThePhotoJudgesTheValueByThatRegistersHistoryAlone(showsCode: Bool, violates: Double) async throws {
            // Recorded on IMG_5786 and IMG_5787 of fotos-b: one Itron meter, a photo of each register.
            let display = RecognizedText(string: "000000", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))
            let code = RecognizedText(string: "1.8.0", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.6, width: 0.1, height: 0.02))
            let photos = [
                observed("IMG_1", serial: "4KRT0291756208", register: "2.8.0", reading: "093398", capturedAt: .utc(2025, 2, 1), texts: []),
                observed("IMG_2", serial: "4KRT0291756208", register: "1.8.0", reading: "000000", capturedAt: .utc(2025, 3, 1), texts: showsCode ? [code, display] : [display])
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
                $0[MeterRecognizer.self].readRegister = { _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            // Without the code, the feed-in register's 93,398 kWh judges the consumption register's 0;
            // only afterwards the history names the register, since the 0 runs against that one alone.
            #expect(outcomes.last?.candidateFeatures.map(\.features.violates) == [violates])
            #expect(outcomes.last?.register == "1.8.0")
        }

        @Test(arguments: [("43371.61?", 0.0), ("43371.610", 1.0)])
        func aLabelWithAnIllegibleDrumStaysOutOfTheHistory(reading: String, violates: Double) async throws {
            // A `?` counts as 0: the value is a lower bound, and the next shot would run below it.
            let earlier = observed("IMG_1", reading: reading, value: 43_371_610, capturedAt: .utc(2025, 2, 1), texts: [])
            let later = observed("IMG_2", reading: "43300.000", capturedAt: .utc(2025, 3, 1), texts: [
                RecognizedText(string: "43300.000", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))
            ])
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.last?.candidateFeatures.map(\.features.violates) == [violates])
        }

        @Test func aShortAnswerSupportsTheTextLineItStarts() async throws {
            // Recorded on IMG_5818 of fotos-b: the model dropped the LCD's last digit in both styles.
            let display = RecognizedText(string: "13953", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))
            let photo = observed("IMG_1", reading: "13953", capturedAt: .utc(2025, 3, 1), texts: [display])

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: photo.label.file, capturedAt: photo.capturedAt)] }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in "1395" }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes([photo], pairs: [], labels: [photo.label])
            }

            #expect(outcomes.first?.reading == "13953")
            // Each style's `1395` also backs the other's, padded to `01395`.
            #expect(outcomes.first?.candidateFeatures.map(\.features.agreement) == [2, 1, 1])
        }

        @Test(arguments: [true, false])
        func aPieceOfAnotherMetersNumberIsAReading(readByText: Bool) async throws {
            // Recorded on IMG_5802 of fotos-b: the heat meter shows `3846`, the end of the gas meter's number.
            // The unit beside it does not hide the piece: only the digits are compared.
            let line = RecognizedText(string: "3846 kWh", confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))
            let photos = [
                observed("IMG_1", serial: "61827490", reading: "3846", capturedAt: .utc(2025, 3, 1), texts: readByText ? [line] : []),
                observed("IMG_2", serial: "5TLM4127003846", reading: "3846", capturedAt: .utc(2025, 3, 2), texts: readByText ? [line] : [])
            ]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { localIdentifier, _ in Data(localIdentifier.utf8) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in readByText ? nil : "3846 kWh" }
            } operation: {
                var measurement = PhotoMatchingMeasurement()
                measurement.isColdStart = true
                return try await measurement.outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            // On the gas meter itself the same digits are a piece of its own number.
            #expect(outcomes.map(\.reading) == ["3846", nil])
        }

        @Test func aBillingDateLabelStillTeachesWhereTheDisplayStands() async throws {
            // fotos-a: the WaterStar M shows its billing-date value, labeled without a value
            // ("B in display"), on the line where the other photos show the current one.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let billingDate = RecognizedText(string: "2.603", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            var earlier = observed("IMG_1", reading: "2603", decimals: 3, capturedAt: .utc(2025, 2, 1), texts: [serial, billingDate], aspectRatio: 0.75)
            earlier.label.value = nil
            let later = observed("IMG_2", reading: "12238", decimals: 3, capturedAt: .utc(2025, 3, 1), texts: [serial], aspectRatio: 0.75)
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                // The model only sees the LCD when asked about the learned spot.
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? nil : "12.238"
                }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.last?.reading == "12238")
        }

        @Test func anOutcomeNamesTheSpotItWasReadWithAndWhatItTeaches() async throws {
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let display = RecognizedText(string: "2.603", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            let earlier = observed("IMG_1", reading: "2603", decimals: 3, capturedAt: .utc(2025, 2, 1), texts: [serial, display], aspectRatio: 0.75)
            let later = observed("IMG_2", reading: "12238", decimals: 3, capturedAt: .utc(2025, 3, 1), texts: [serial], aspectRatio: 0.75)
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            let sample = DisplayLocation(serial: serial.quadrilateral, display: display.quadrilateral, aspectRatio: 0.75)
            #expect(outcomes.first?.displaySample == sample)
            #expect(outcomes.first?.displayLine == "2.603")
            #expect(outcomes.first?.spot == nil)
            #expect(outcomes.last?.spot == sample)
            #expect(outcomes.last?.displaySample == nil)
        }

        @Test func theRectanglesVisionDetectsReachTheRead() async throws {
            // Text recognition reads no LCD digits; the window beside the serial number shows them.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let window = Quadrilateral(CGRect(x: 0.3, y: 0.23, width: 0.3, height: 0.08))
            let label = GroundTruthLabel(file: "IMG_1", serial: "14305921", reading: "00120", decimals: 0, value: 120_000)

            let (photos, outcomes) = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: "IMG_1", capturedAt: .utc(2025, 3, 1))] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].featurePrint = { image in FeaturePrint(data: image, revision: 2) }
                $0[MeterRecognizer.self].text = { _ in [serial] }
                $0[MeterRecognizer.self].barcodes = { _ in [] }
                $0[MeterRecognizer.self].rectangles = { _ in [window] }
                $0[MeterRecognizer.self].readDisplay = { _, region, _, _ in
                    let isWholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                    return isWholePhoto ? nil : "00120"
                }
            } operation: {
                let measurement = PhotoMatchingMeasurement()
                let photos = try await measurement.observe([label])
                return (photos, try await measurement.outcomes(photos, pairs: [], labels: [label]))
            }

            #expect(photos.map(\.rectangles) == [[window]])
            #expect(outcomes.map(\.reading) == ["00120"])
        }

        @Test func withALearnedSpotTheReadSeesNoRectanglesAsInTheScan() async throws {
            // On the later photo the serial number stands at the top edge, so the spot above it lies
            // outside the photo; the scan asked for no rectangles, so the read finds no window either.
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = RecognizedText(string: "00100", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            let topSerial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.95, width: 0.3, height: 0.02))
            let earlier = observed("IMG_1", reading: "00100", capturedAt: .utc(2025, 2, 1), texts: [serial, drums], aspectRatio: 0.75)
            var later = observed("IMG_2", reading: "00120", capturedAt: .utc(2025, 3, 1), texts: [topSerial], aspectRatio: 0.75)
            later.rectangles = [Quadrilateral(CGRect(x: 0.3, y: 0.86, width: 0.3, height: 0.08))]
            let photos = [earlier, later]

            let outcomes = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in photos.map { PhotoAsset(localIdentifier: $0.label.file, capturedAt: $0.capturedAt) } }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in "00120" }
            } operation: {
                try await PhotoMatchingMeasurement().outcomes(photos, pairs: [], labels: photos.map(\.label))
            }

            #expect(outcomes.last?.spot != nil)
            #expect(outcomes.last?.modelRegion == "whole")
        }

        @Test func aFailingRectangleRequestObservesThePhotoWithoutRectangles() async throws {
            let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let label = GroundTruthLabel(file: "IMG_1", serial: "14305921", reading: "00120", decimals: 0, value: 120_000)

            let photos = try await withDependencies {
                $0[PhotoLibraryClient.self].assets = { _ in [PhotoAsset(localIdentifier: "IMG_1", capturedAt: .utc(2025, 3, 1))] }
                $0[PhotoLibraryClient.self].image = { _, _ in jpeg(width: 30, height: 40) }
                $0[MeterRecognizer.self].featurePrint = { image in FeaturePrint(data: image, revision: 2) }
                $0[MeterRecognizer.self].text = { _ in [serial] }
                $0[MeterRecognizer.self].barcodes = { _ in [] }
                $0[MeterRecognizer.self].rectangles = { _ in throw CocoaError(.featureUnsupported) }
            } operation: {
                try await PhotoMatchingMeasurement().observe([label])
            }

            #expect(photos.map(\.texts) == [[serial]])
            #expect(photos.map(\.rectangles) == [[]])
        }

        private func lcd(_ string: String) -> RecognizedText {
            RecognizedText(string: string, confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))
        }

        /// `decimals` places the decimal mark of a reading written without one, as in the labels file;
        /// `value` replaces the value the reading shows, in which an illegible drum counts as 0.
        private func observed(
            _ file: String,
            serial: String = "14305921",
            register: String? = nil,
            reading: String?,
            decimals: Int? = nil,
            value: Int? = nil,
            capturedAt: Date,
            texts: [RecognizedText],
            barcodes: [String] = [],
            aspectRatio: Double? = nil
        ) -> ObservedPhoto {
            var label = GroundTruthLabel(file: file, serial: serial, register: register, reading: reading, decimals: decimals, value: value)
            label.value = value ?? label.shownValue
            return ObservedPhoto(
                label: label,
                serial: serial,
                capturedAt: capturedAt,
                featurePrint: FeaturePrint(data: Data(file.utf8), revision: 2),
                texts: texts,
                barcodes: barcodes.map { RecognizedBarcode(payload: $0, symbology: "i2of5", boundingBox: .zero) },
                aspectRatio: aspectRatio
            )
        }
    }
}
