import CoreGraphics
import Dependencies
import Foundation
@testable import Models
import Testing
import TestSupport

/// What ``DisplayReader`` decides on one photo: the register, the histories that judge, and when it asks the model.
@Suite struct ScanDisplayReaderTests {
    let device = UUID(-1)
    let electricity = DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)

    @Test func theDecisionKeepsTheModelsRawRegisterAnswer() async throws {
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in "1,8,0 kWh" })

        let asked = try await read(["004512"], recognizer: recognizer)
        let notAsked = try await read(["004512"], asksRegister: false, recognizer: recognizer)

        #expect(asked.registerAnswer == "1,8,0 kWh")
        #expect(asked.register == "1.8.0")
        #expect(notAsked.registerAnswer == nil)
    }

    @Test(arguments: [
        (["1.8.0", "2.8.0"], [10_000_000, 11_000_000], [0, 0], "1.8.0"),
        (["1.8.0", "2.8.0"], [10_000_000, 11_000_000], [10_000_000, 11_000_000], nil),
        (["Bezug", "2.8.0"], [10_000_000, 11_000_000], [0, 0], nil),
        // A history that judges nothing is not run against, so the value runs against the feed-in register alone.
        (["1.8.0", "2.8.0"], [], [0, 0], "1.8.0")
    ] as [([String], [Int], [Int], String?)])
    func theOneRegisterTheValueDoesNotRunAgainstNamesItWhereNobodyReadTheCode(names: [String], consumption: [Int], feedIn: [Int], expected: String?) async throws {
        // Recorded on IMG_8562 of messungen: `010482` read, the code left of it not; the feed-in register stays at 0.
        let dates: [Date] = [.utc(2025, 2, 1), .utc(2025, 4, 1)]
        let consumption = zip(consumption, dates).map { reading($0, $1) }
        let feedIn = zip(feedIn, dates).map { reading($0, $1) }
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in "" })

        let decision = try await read(["010482"], histories: [consumption, feedIn], registerNames: names, recognizer: recognizer)

        #expect(decision.chosen?.reading.value == 10_482_000)
        #expect(decision.register == expected)
        // The register is only named: the value was chosen with every history.
        #expect(decision.histories == [consumption, feedIn])
    }

    @Test(arguments: [["1.8.0", "1.8.0"], ["1.8.0"]])
    func namesThatCannotTellTheRegistersApartLeaveEveryHistoryJudging(names: [String]) async throws {
        let consumption = [reading(10_000_000, .utc(2025, 2, 1))]
        let feedIn = [reading(0, .utc(2025, 2, 1))]
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in nil })

        let decision = try await read(["1.8.0", "004512"], histories: [consumption, feedIn], registerNames: names, recognizer: recognizer)

        #expect(decision.register == "1.8.0")
        #expect(decision.histories == [consumption, feedIn])
    }

    @Test func theCodeTextRecognitionReadJudgesTheModelsFirstAnswerAlready() async throws {
        // Recorded on IMG_5787 of fotos-b: the right `000000` ran back against the feed-in register.
        let asked = LockIsolated(0)
        let recognizer = fake(
            readDisplay: { _, _, _, _ in
                asked.withValue { $0 += 1 }
                return "000000"
            },
            readRegister: { _, _ in nil }
        )

        let decision = try await read(["1.8.0"], histories: [[], [reading(93_398_000, .utc(2025, 1, 1))]], recognizer: recognizer)

        #expect(decision.chosen?.reading.value == 0)
        #expect(asked.value == 1)
    }

    @Test func noRegisterQuestionAfterACounterQuestionThrew() async throws {
        let asked = LockIsolated(0)
        let recognizer = fake(
            readDisplay: { _, _, _, _ in throw CocoaError(.featureUnsupported) },
            readRegister: { _, _ in
                asked.withValue { $0 += 1 }
                return "1.8.0"
            }
        )

        let decision = try await read(["004512"], recognizer: recognizer)

        #expect(decision.chosen?.reading.value == 4_512_000)
        #expect(decision.modelFailed)
        #expect(asked.value == 0)
    }

    @Test func noRegisterQuestionWithoutAValueToFile() async throws {
        let asked = LockIsolated(0)
        let recognizer = fake(
            readDisplay: { _, _, _, _ in nil },
            readRegister: { _, _ in
                asked.withValue { $0 += 1 }
                return "1.8.0"
            }
        )

        let decision = try await read([], recognizer: recognizer)

        #expect(decision.chosen == nil)
        #expect(asked.value == 0)
    }

    @Test func aLineOfTheWholeUnitsAloneNeverPlacesTheModelsValue() async throws {
        // fotos-a: the model read 0.004 m³; a stray `0` would teach the display's spot.
        let lcd = DisplayLayout(integerDigits: 1, fractionDigits: 3, scale: .cubicMeters)
        let recognizer = fake(readDisplay: { _, _, _, _ in "0.004" }, readRegister: { _, _ in nil })

        let decision = try await read(["0"], layout: lcd, recognizer: recognizer)

        #expect(decision.chosen?.reading.value == 4)
        #expect(decision.chosen?.boundingBox == nil)
    }

    @Test(arguments: [("Nr. 3846/2019", "3846"), ("27OO3846", "27003846")])
    func aRunThatIsAPieceOfTheOwnNumberIsNoCandidate(line: String, piece: String) async throws {
        // The line's digits as a whole, `38462019` and `273846`, are no piece of the number.
        let layout = DisplayLayout(integerDigits: piece.count == 4 ? 4 : 5, fractionDigits: piece.count == 4 ? 0 : 3, scale: .kilowattHours)
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in nil })

        let decision = try await read([line], layout: layout, serialNumbers: ["5TLM4127003846"], recognizer: recognizer)

        #expect(!decision.candidates.contains { $0.rawDigits == piece })
    }

    // The boxes of IMG_1629 of fotos-a, normalized: the serial number's line and the LCD's
    // window Vision detects below it. The photo here is 4:3 landscape.
    let serialLine = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.320, y: 0.566, width: 0.285, height: 0.052))
    static let lcd = CGRect(x: 0.311, y: 0.398, width: 0.360, height: 0.178)
    // Wide enough to pass for a display, but around the serial number: the meter's housing.
    static let housing = CGRect(x: 0.200, y: 0.350, width: 0.550, height: 0.300)
    let waterStar = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters)
    let twoAndThree = DisplayLayout(integerDigits: 2, fractionDigits: 3, scale: .cubicMeters)

    @Test func withoutASpotTheModelReadsTheWideRectangleBesideTheSerialNumber() async throws {
        let tall = CGRect(x: 0.620, y: 0.300, width: 0.040, height: 0.450)
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                // Elsewhere the model reads the type label's `DE-24-MI001`.
                return Self.isWindow(region) ? "00048.881" : "00024.001"
            },
            readRegister: { _, _ in nil }
        )

        let decision = try await readBesideSerial(rectangles: [Self.housing, Self.lcd, tall].map(Quadrilateral.init), recognizer: recognizer)

        let firstRegion = try #require(regions.value.first)
        let asked = try #require(firstRegion).boundingBox
        #expect(asked.contains(CGPoint(x: Self.lcd.midX, y: Self.lcd.midY)))
        #expect(!asked.contains(CGPoint(x: Self.housing.minX, y: Self.housing.maxY)))
        #expect(decision.chosen?.reading.value == 48_881)
    }

    @Test func aRectangleTenTextHeightsAwayIsNoWindow() async throws {
        // Tall enough for a display; a line that read the counter would outrank it anyway, `0012` does not.
        let far = CGRect(x: 0.35, y: 0.02, width: 0.25, height: 0.08)
        let display = RecognizedText(string: "0012", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [display], rectangles: [Quadrilateral(far)], layout: twoAndThree, recognizer: recognizer)

        let aroundLine = DisplayLocation(serial: display.quadrilateral, display: display.quadrilateral, aspectRatio: 4.0 / 3.0)
        #expect(regions.value.first == aroundLine.region(from: display.quadrilateral, layout: twoAndThree, aspectRatio: 4.0 / 3.0))
    }

    @Test func theModelsAnswerReadInTheWindowStandsWhereTheWindowIs() async throws {
        let recognizer = fake(readDisplay: { _, region, _, _ in Self.isWindow(region) ? "00048.881" : nil }, readRegister: { _, _ in nil })

        let decision = try await readBesideSerial(rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        #expect(decision.chosen?.boundingBox == Quadrilateral(Self.lcd).boundingBox)
        // The window's height is no text height: a spot learned from it spans most of the photo.
        #expect(decision.geometry == nil)
    }

    @Test func aLineThatReadTheCounterOutsideTheWindowOutranksIt() async throws {
        // `0008673` on 5 + 3 drums: text recognition read all but one digit, away from the rectangle.
        let display = RecognizedText(string: "0008673", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [display], rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        let aroundLine = DisplayLocation(serial: display.quadrilateral, display: display.quadrilateral, aspectRatio: 4.0 / 3.0)
        #expect(regions.value.first == aroundLine.region(from: display.quadrilateral, layout: waterStar, aspectRatio: 4.0 / 3.0))
    }

    @Test func aLineThatReadTheCounterOutranksAWindowOverPartOfIt() async throws {
        // The gas meter of messungen: Vision's rectangle frames the red drums alone, the right third
        // of the line text recognition read, and the model answers `359.09` for 43749.359.
        let display = RecognizedText(string: "4374935", confidence: 1, boundingBox: CGRect(x: 0.30, y: 0.45, width: 0.30, height: 0.08))
        let fractionDrums = CGRect(x: 0.50, y: 0.44, width: 0.12, height: 0.10)
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [display], rectangles: [Quadrilateral(fractionDrums)], recognizer: recognizer)

        let aroundLine = DisplayLocation(serial: display.quadrilateral, display: display.quadrilateral, aspectRatio: 4.0 / 3.0)
        #expect(regions.value.first == aroundLine.region(from: display.quadrilateral, layout: waterStar, aspectRatio: 4.0 / 3.0))
    }

    @Test func aLineThatReadTheCounterInsideTheGrownWindowKeepsTheWindow() async throws {
        let display = RecognizedText(string: "43749359", confidence: 1, boundingBox: CGRect(x: 0.35, y: 0.44, width: 0.28, height: 0.07))
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [display], rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        #expect(regions.value.first == DisplayLocation.region(around: Quadrilateral(Self.lcd), from: serialLine.quadrilateral, aspectRatio: 4.0 / 3.0))
    }

    @Test func aLineOfTheBlackDrumsAloneReadTheCounter() async throws {
        // The Elster gas meter of messungen, cold: text recognition read `43749` on 23 of 53 photos,
        // and the model read a label in the window instead (`44444.0`, `00000.000`).
        let drums = RecognizedText(string: "43749", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [drums], rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        let aroundLine = DisplayLocation(serial: drums.quadrilateral, display: drums.quadrilateral, aspectRatio: 4.0 / 3.0)
        #expect(regions.value.first == aroundLine.region(from: drums.quadrilateral, layout: waterStar, aspectRatio: 4.0 / 3.0))
    }

    @Test(arguments: ["0102", "2025"])
    func aLineWithFewerDigitsNeverOutranksTheWindow(line: String) async throws {
        // Four digits read as 01.02 and 20.25 on 2 + 3, one short of the display.
        let short = RecognizedText(string: line, confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(lines: [short], rectangles: [Quadrilateral(Self.lcd)], layout: twoAndThree, recognizer: recognizer)

        #expect(Self.isWindow(try #require(regions.value.first)))
    }

    @Test func aLineThatReadTheCounterOutsideATiltedWindowOutranksItWithinItsUprightBox() async throws {
        // Turned by 20°: the drums stand under the window, inside the upright box around the grown window.
        let serial = turned(CGRect(x: 0.4725, y: 0.605, width: 0.15, height: 0.03), by: 20)
        let window = turned(CGRect(x: 0.45, y: 0.42, width: 0.30, height: 0.16), by: 20)
        let drums = turned(CGRect(x: 0.585, y: 0.335, width: 0.15, height: 0.05), by: 20)
        let texts = [
            RecognizedText(string: "14305921", confidence: 1, boundingBox: serial.boundingBox, quadrilateral: serial),
            RecognizedText(string: "4374935", confidence: 1, boundingBox: drums.boundingBox, quadrilateral: drums)
        ]
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await DisplayReader(recognizer: recognizer).read(
            image: jpeg(width: 40, height: 30),
            texts: texts,
            rectangles: [window],
            layout: waterStar,
            serialNumbers: ["14305921"],
            excluding: ["14305921"],
            location: nil,
            histories: [[]],
            deviceID: device,
            readAt: .utc(2025, 3, 1)
        )

        let aroundWindow = DisplayLocation.region(around: window, from: serial, aspectRatio: 4.0 / 3.0)
        #expect(aroundWindow.boundingBox.contains(drums.boundingBox))
        let aroundLine = DisplayLocation(serial: drums, display: drums, aspectRatio: 4.0 / 3.0)
        #expect(regions.value.first == aroundLine.region(from: drums, layout: waterStar, aspectRatio: 4.0 / 3.0))
    }

    @Test(arguments: [("43749", false), ("43749359", true)])
    func aChosenLineTeachesTheSpotOnlyWhereItStandsInForItsValue(line: String, teaches: Bool) async throws {
        // IMG_6978: a chosen `39324` of the whole units alone taught the spot `line(showing:)` refuses.
        let display = RecognizedText(string: line, confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in nil })

        let decision = try await readBesideSerial(lines: [display], rectangles: [], recognizer: recognizer)

        #expect(decision.chosen?.source == .text)
        #expect(decision.chosen?.boundingBox == display.boundingBox)
        #expect((decision.geometry != nil) == teaches)
    }

    @Test func aChosenLineThatDoesNotStandInTakesTheGeometryOfOneThatDoes() async throws {
        // `43749` of the whole units alone wins by its larger print; `4374935` read part of the fraction.
        let wholeUnits = RecognizedText(string: "43749", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.75, width: 0.4, height: 0.08))
        let withFraction = RecognizedText(string: "4374935", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.65, width: 0.4, height: 0.06))
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in nil })

        let decision = try await readBesideSerial(lines: [wholeUnits, withFraction], rectangles: [], recognizer: recognizer)

        #expect(decision.chosen?.reading.digits == "43749")
        #expect(decision.chosen?.boundingBox == wholeUnits.boundingBox)
        #expect(decision.geometry == PhotoCandidate.ReadingGeometry(serial: serialLine.quadrilateral, value: withFraction.quadrilateral, aspectRatio: 4.0 / 3.0))
    }

    @Test(arguments: [(true, "window"), (false, nil)] as [(Bool, String?)])
    func aCounterQuestionThatThrewStillSaysWhereTheModelWasAsked(throwing: Bool, lookedAt: String?) async throws {
        // Without a model nothing was asked; a rate-limited model was.
        let recognizer = fake(
            readDisplay: { _, _, _, _ in
                if throwing { throw CocoaError(.featureUnsupported) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        let decision = try await readBesideSerial(rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        #expect(decision.modelFailed == throwing)
        #expect(decision.lookedAt == lookedAt)
    }

    @Test func aLearnedSpotGoesBeforeTheWindow() async throws {
        // Three of the serial number's text heights below it, inside the photo.
        let spot = DisplayLocation(along: 0, across: -3, size: 1, length: 5)
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return nil
            },
            readRegister: { _, _ in nil }
        )

        _ = try await readBesideSerial(rectangles: [Quadrilateral(Self.lcd)], location: spot, recognizer: recognizer)

        #expect(regions.value.first == spot.region(from: serialLine.quadrilateral, layout: waterStar, aspectRatio: 4.0 / 3.0))
    }

    @Test func theGeometryMeasuresFromTheSerialNumbersOwnCharacters() async throws {
        // IMG_4455 of fotos-a: Vision reads the number and the model's name as one line.
        let serial = RecognizedText(string: "50864203 WaterStar M", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.36, height: 0.03))
        let display = RecognizedText(string: "00012.238", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.5, width: 0.3, height: 0.05))
        let recognizer = fake(readDisplay: { _, _, _, _ in nil }, readRegister: { _, _ in nil })

        let decision = try await DisplayReader(recognizer: recognizer).read(
            image: jpeg(width: 40, height: 30),
            texts: [serial, display],
            layout: waterStar,
            serialNumbers: ["50864203"],
            excluding: ["50864203"],
            location: nil,
            histories: [[]],
            deviceID: device,
            readAt: .utc(2025, 3, 1)
        )

        #expect(decision.chosen?.reading.value == 12_238)
        let width = try #require(decision.geometry?.serial.boundingBox.width)
        #expect(abs(width - 0.36 * 8 / 18) < 1e-9)
    }

    @Test func whereTheModelReadsNoCounterInTheWindowItReadsTheWholePhoto() async throws {
        // As around a line: in a window that shows no counter the model reads the serial number.
        let regions = LockIsolated<[Quadrilateral?]>([])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0.append(region) }
                return Self.isWindow(region) ? "14305921" : "00048.881"
            },
            readRegister: { _, _ in nil }
        )

        let decision = try await readBesideSerial(rectangles: [Quadrilateral(Self.lcd)], recognizer: recognizer)

        #expect(Self.isWindow(try #require(regions.value.first)))
        #expect(regions.value.last == Quadrilateral(CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(decision.chosen?.reading.value == 48_881)
        #expect(decision.geometry == nil)
    }

    @Test func theRegisterQuestionInTheWindowReachesFurtherBeforeTheCounter() async throws {
        let regions = LockIsolated<[String: Quadrilateral?]>([:])
        let recognizer = fake(
            readDisplay: { _, region, _, _ in
                regions.withValue { $0["counter"] = region }
                return Self.isWindow(region) ? "00048.881" : nil
            },
            readRegister: { _, region in
                regions.withValue { $0["register"] = region }
                return nil
            }
        )

        _ = try await readBesideSerial(rectangles: [Quadrilateral(Self.lcd)], asksRegister: true, recognizer: recognizer)

        let counterRegion = try #require(regions.value["counter"])
        let registerRegion = try #require(regions.value["register"])
        let counter = try #require(counterRegion).boundingBox
        let register = try #require(registerRegion).boundingBox
        // Four serial text heights, 0.052 of the photo's height each, on a photo 4:3 wide.
        #expect(abs(counter.minX - register.minX - 4 * 0.052 * 3 / 4) < 1e-9)
        #expect(abs(register.maxX - counter.maxX) < 1e-9)
        #expect(abs(register.height - counter.height) < 1e-9)
    }

    /// Whether the model was asked about the LCD's window: around its center, short of the housing's corner.
    private static func isWindow(_ region: Quadrilateral?) -> Bool {
        guard let box = region?.boundingBox else { return false }
        return box.contains(CGPoint(x: lcd.midX, y: lcd.midY)) && !box.contains(CGPoint(x: housing.minX, y: housing.maxY))
    }

    /// `rect` turned counterclockwise by `degrees` about the center of a 4:3 landscape photo.
    private func turned(_ rect: CGRect, by degrees: Double) -> Quadrilateral {
        let angle = degrees * .pi / 180
        func turn(_ point: CGPoint) -> CGPoint {
            let (x, y) = ((point.x - 0.5) * 4 / 3, point.y - 0.5)
            return CGPoint(x: (x * cos(angle) - y * sin(angle)) * 3 / 4 + 0.5, y: x * sin(angle) + y * cos(angle) + 0.5)
        }
        let upright = Quadrilateral(rect)
        return Quadrilateral(topLeft: turn(upright.topLeft), topRight: turn(upright.topRight), bottomRight: turn(upright.bottomRight), bottomLeft: turn(upright.bottomLeft))
    }

    private func readBesideSerial(
        lines: [RecognizedText] = [],
        rectangles: [Quadrilateral],
        location: DisplayLocation? = nil,
        layout: DisplayLayout? = nil,
        asksRegister: Bool = false,
        recognizer: MeterRecognizer
    ) async throws -> DisplayReader.Decision {
        try await DisplayReader(recognizer: recognizer).read(
            image: jpeg(width: 40, height: 30),
            texts: [serialLine] + lines,
            rectangles: rectangles,
            layout: layout ?? waterStar,
            serialNumbers: ["14305921"],
            excluding: ["14305921"],
            location: location,
            histories: [[], []],
            registerNames: ["1.8.0", "2.8.0"],
            asksRegister: asksRegister,
            deviceID: device,
            readAt: .utc(2025, 3, 1)
        )
    }

    private func read(
        _ lines: [String],
        layout: DisplayLayout? = nil,
        serialNumbers: [String] = ["4KRT0291756208"],
        histories: [[Reading]] = [[], []],
        registerNames: [String] = ["1.8.0", "2.8.0"],
        asksRegister: Bool = true,
        recognizer: MeterRecognizer
    ) async throws -> DisplayReader.Decision {
        try await DisplayReader(recognizer: recognizer).read(
            image: Data("IMG_1".utf8),
            texts: lines.map { RecognizedText(string: $0, confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05)) },
            layout: layout ?? electricity,
            serialNumbers: serialNumbers,
            excluding: [],
            location: nil,
            histories: histories,
            registerNames: registerNames,
            asksRegister: asksRegister,
            deviceID: device,
            readAt: .utc(2025, 3, 1)
        )
    }

    private func fake(
        readDisplay: @escaping @Sendable (Data, Quadrilateral?, DisplayLayout, DisplayReadingStyle) async throws -> String?,
        readRegister: @escaping @Sendable (Data, Quadrilateral?) async throws -> String?
    ) -> MeterRecognizer {
        var recognizer = MeterRecognizer()
        recognizer.readDisplay = readDisplay
        recognizer.readRegister = readRegister
        return recognizer
    }

    private func reading(_ value: Int, _ date: Date) -> Reading {
        Reading(id: UUID(), registerID: UUID(-1), deviceID: device, value: value, readAt: date, source: .manual)
    }
}
