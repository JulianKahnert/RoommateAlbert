import CoreGraphics
import Foundation
import Models
import Testing
import TestSupport

@Suite struct ScanDisplayLocationTests {
    // A square photo: normalized and pixel geometry agree.
    let serial = Quadrilateral(CGRect(x: 0.4, y: 0.40, width: 0.2, height: 0.02))
    let display = Quadrilateral(CGRect(x: 0.45, y: 0.49, width: 0.1, height: 0.04))

    @Test func aSampleMeasuresTheDisplayInTheSerialNumbersTextHeights() {
        let location = DisplayLocation(serial: serial, display: display, aspectRatio: 1)

        #expect(location.along.isAbout(0))
        #expect(location.across.isAbout(5))
        #expect(location.size.isAbout(2))
        #expect(location.length.isAbout(5))
    }

    @Test func theDisplayFollowsTheSerialNumberThroughRotationAndZoom() {
        let location = DisplayLocation(serial: serial, display: display, aspectRatio: 1)
        // The meter turned by a quarter counterclockwise and photographed from twice as far.
        let turned = serial.transformed { point in CGPoint(x: 0.5 - (point.y - 0.5) / 2, y: 0.5 + (point.x - 0.5) / 2) }

        let predicted = location.display(from: turned, aspectRatio: 1)

        // The display's center (0.5, 0.51) lands at (0.495, 0.5).
        #expect(predicted.center.x.isAbout(0.495))
        #expect(predicted.center.y.isAbout(0.5))
    }

    @Test func aPortraitPhotoTeachesALandscapeOne() {
        // The same meter, 100 px tall serial print 300 px below the display, in two photo shapes.
        func photo(width: Double, height: Double) -> (serial: Quadrilateral, display: Quadrilateral) {
            func normalized(_ rect: CGRect) -> Quadrilateral {
                Quadrilateral(CGRect(x: rect.minX / width, y: rect.minY / height, width: rect.width / width, height: rect.height / height))
            }
            return (normalized(CGRect(x: 500, y: 400, width: 800, height: 100)), normalized(CGRect(x: 600, y: 700, width: 600, height: 150)))
        }
        let portrait = photo(width: 1_536, height: 2_048)
        let landscape = photo(width: 2_048, height: 1_536)
        let location = DisplayLocation(serial: portrait.serial, display: portrait.display, aspectRatio: 1_536.0 / 2_048)

        let predicted = location.display(from: landscape.serial, aspectRatio: 2_048.0 / 1_536)

        #expect(predicted.center.x.isAbout(landscape.display.center.x))
        #expect(predicted.center.y.isAbout(landscape.display.center.y))
    }

    @Test func oneMisreadPhotoCannotMoveTheLearnedSpot() throws {
        let samples = [
            DisplayLocation(along: 0.5, across: 5.2, size: 0.9, length: 4),
            DisplayLocation(along: 0.4, across: 5.0, size: 0.8, length: 5),
            DisplayLocation(along: -11, across: 2.7, size: 3.8, length: 20)
        ]

        let learned = try #require(DisplayLocation(median: samples))

        #expect(learned == DisplayLocation(along: 0.4, across: 5.0, size: 0.9, length: 5))
        #expect(DisplayLocation(median: []) == nil)
    }

    @Test func theRegionHoldsEveryDigitOfTheDisplay() {
        // Text recognition read only the five black drums; the red ones stand to their right.
        let location = DisplayLocation(along: 0, across: 5, size: 2, length: 5)

        let region = location.region(from: serial, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), aspectRatio: 1).boundingBox

        // Eight digits of 2.5 text heights with a margin: 26 serial heights of 0.02 wide.
        #expect(region.width.isAbout(0.52))
        #expect(region.height.isAbout(0.1))
        #expect(region.midX.isAbout(0.5))
        #expect(region.midY.isAbout(0.51))
    }

    @Test func theRegionTurnsWithTheSerialNumber() {
        // The meter on its side: the serial number reads from top to bottom.
        let location = DisplayLocation(along: 0, across: 5, size: 2, length: 5)
        let turned = Quadrilateral(topLeft: CGPoint(x: 0.42, y: 0.6), topRight: CGPoint(x: 0.42, y: 0.4), bottomRight: CGPoint(x: 0.4, y: 0.4), bottomLeft: CGPoint(x: 0.4, y: 0.6))

        let region = location.region(from: turned, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), aspectRatio: 1)

        // Its top edge runs downwards too, on the right of the serial number.
        #expect(region.topLeft.y > region.topRight.y)
        #expect(region.topLeft.x.isAbout(region.topRight.x))
        #expect(region.boundingBox.midX.isAbout(0.51))
    }

    @Test func theRegisterRegionReachesFourTextHeightsFurtherBeforeTheCounter() {
        // An LCD shows the register code left of the digits, outside the counter's region.
        let location = DisplayLocation(along: 0, across: 5, size: 2, length: 5)
        let layout = DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)

        let counter = location.region(from: serial, layout: layout, aspectRatio: 1).boundingBox
        let register = location.registerRegion(from: serial, layout: layout, aspectRatio: 1).boundingBox

        // Four of the serial number's text heights of 0.02.
        #expect(register.minX.isAbout(counter.minX - 0.08))
        #expect(register.maxX.isAbout(counter.maxX))
        #expect(register.minY.isAbout(counter.minY))
        #expect(register.maxY.isAbout(counter.maxY))
    }

    @Test func theRegisterRegionReachesBackAgainstTheReadingDirection() {
        // The serial number reads from top to bottom, so the code stands above the counter.
        let location = DisplayLocation(along: 0, across: 5, size: 2, length: 5)
        let turned = Quadrilateral(topLeft: CGPoint(x: 0.42, y: 0.6), topRight: CGPoint(x: 0.42, y: 0.4), bottomRight: CGPoint(x: 0.4, y: 0.4), bottomLeft: CGPoint(x: 0.4, y: 0.6))
        let layout = DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)

        let counter = location.region(from: turned, layout: layout, aspectRatio: 1)
        let register = location.registerRegion(from: turned, layout: layout, aspectRatio: 1)

        #expect(register.topRight.x.isAbout(counter.topRight.x) && register.topRight.y.isAbout(counter.topRight.y))
        #expect(register.bottomRight.x.isAbout(counter.bottomRight.x) && register.bottomRight.y.isAbout(counter.bottomRight.y))
        #expect(register.topLeft.x.isAbout(counter.topLeft.x) && register.topLeft.y.isAbout(counter.topLeft.y + 0.08))
        #expect(register.bottomLeft.x.isAbout(counter.bottomLeft.x) && register.bottomLeft.y.isAbout(counter.bottomLeft.y + 0.08))
    }

    @Test(arguments: [
        (upward: CGPoint(x: 0, y: 1), topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1)),
        (upward: CGPoint(x: 1, y: 0), topLeft: CGPoint(x: 1, y: 1), topRight: CGPoint(x: 1, y: 0)),
        (upward: CGPoint(x: 0, y: -1), topLeft: CGPoint(x: 1, y: 0), topRight: CGPoint.zero),
        (upward: CGPoint(x: -1, y: 0), topLeft: CGPoint.zero, topRight: CGPoint(x: 0, y: 1))
    ])
    func theWholePhotoReadsLikeTheSerialNumberToAQuarterTurn(upward: CGPoint, topLeft: CGPoint, topRight: CGPoint) {
        // A line whose text tops point `upward`, tilted by a few degrees.
        let along = CGPoint(x: upward.y + upward.x * 0.1, y: -upward.x + upward.y * 0.1)
        let line = Quadrilateral(
            topLeft: CGPoint(x: 0.5 + upward.x * 0.02, y: 0.5 + upward.y * 0.02),
            topRight: CGPoint(x: 0.5 + along.x * 0.2 + upward.x * 0.02, y: 0.5 + along.y * 0.2 + upward.y * 0.02),
            bottomRight: CGPoint(x: 0.5 + along.x * 0.2, y: 0.5 + along.y * 0.2),
            bottomLeft: CGPoint(x: 0.5, y: 0.5)
        )

        let photo = DisplayLocation.wholePhoto(readingLike: line, aspectRatio: 0.75)

        #expect(photo.topLeft == topLeft)
        #expect(photo.topRight == topRight)
        #expect(photo.boundingBox == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func distanceFromTheLearnedSpotIsInSerialTextHeights() {
        let location = DisplayLocation(serial: serial, display: display, aspectRatio: 1)
        let beside = Quadrilateral(CGRect(x: 0.51, y: 0.49, width: 0.1, height: 0.04))

        #expect(location.distance(of: display, from: serial, aspectRatio: 1).isAbout(0))
        #expect(location.distance(of: beside, from: serial, aspectRatio: 1).isAbout(3))
    }

    @Test func theTallestLineShowingTheSerialNumberIsMeasuredFrom() {
        // The gas meter prints its number twice: large above the drums, small beside them.
        let texts = [
            RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.542, y: 0.360, width: 0.075, height: 0.013)),
            RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.424, y: 0.484, width: 0.193, height: 0.030)),
            RecognizedText(string: "4 3 3 7 1,9 1E", confidence: 1, boundingBox: CGRect(x: 0.176, y: 0.365, width: 0.373, height: 0.055))
        ]

        let line = DisplayLocation.serialLine(in: texts, serialNumber: "14305921", aspectRatio: 0.75)

        #expect(line == texts[1])
        #expect(DisplayLocation.serialLine(in: texts, serialNumber: "4017093105", aspectRatio: 0.75) == nil)
    }

    @Test func theSerialLineIsCutToTheNumbersOwnCharacters() throws {
        // `50864203 WaterStar M`: the number is 8 of the line's 18 letters and digits.
        let withName = RecognizedText(string: "50864203 WaterStar M", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.40, width: 0.2, height: 0.02))
        let alone = RecognizedText(string: "50864203", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.40, width: 0.2 * 8 / 18, height: 0.02))

        let cut = try #require(DisplayLocation.serialLine(in: [withName], serialNumber: "50864203", aspectRatio: 1))
        let other = try #require(DisplayLocation.serialLine(in: [alone], serialNumber: "50864203", aspectRatio: 1))

        #expect(cut.boundingBox.minX.isAbout(0.3))
        #expect(cut.boundingBox.maxX.isAbout(0.3 + 0.2 * 8 / 18))
        #expect(cut.quadrilateral.boundingBox == cut.boundingBox)
        // Another photo that reads the number alone measures the same display spot.
        let fromCut = DisplayLocation(serial: cut.quadrilateral, display: display, aspectRatio: 1)
        let fromOther = DisplayLocation(serial: other.quadrilateral, display: display, aspectRatio: 1)
        #expect(abs(fromCut.along - fromOther.along) < 0.05)
        #expect(abs(fromCut.across - fromOther.across) < 0.05)
    }

    @Test func aLineThatIsMostlyTheNumberGoesBeforeATallerOneWithOtherWords() {
        // IMG_2183 of fotos-a: the housing's `61948305`, and a paper label's taller
        // `Serien-Nr.: 61948305` that IMG_4459 of the same meter does not show.
        let housing = RecognizedText(string: "61948305", confidence: 1, boundingBox: CGRect(x: 0.049, y: 0.560, width: 0.150, height: 0.030))
        let label = RecognizedText(string: "Serien-Nr.: 61948305", confidence: 1, boundingBox: CGRect(x: 0.761, y: 0.703, width: 0.222, height: 0.044))

        #expect(DisplayLocation.serialLine(in: [label, housing], serialNumber: "61948305", aspectRatio: 0.75) == housing)
    }

    @Test func aWideWindowTouchingTheSerialLineIsBesideItWhereverItsCenterLies() {
        // fotos-b's drum water meters: the window, 7 times as wide as tall, starts right under
        // the small serial line, its center 7 of the line's text heights away.
        let touching = CGRect(x: 0.50, y: 0.36, width: 0.28, height: 0.04)

        #expect(DisplayLocation.displayWindow(among: [Quadrilateral(touching)], beside: serial, aspectRatio: 1) == Quadrilateral(touching))
    }

    @Test func aWindowTwoTextHeightsFromTheSerialLineIsNotBesideIt() {
        // IMG_0449 of messungen: a label's box two text heights under the gas meter's serial number,
        // where the model answers `44444.0`; the LCDs of fotos-a touch their serial line.
        let below = CGRect(x: 0.45, y: 0.32, width: 0.10, height: 0.035)

        #expect(DisplayLocation.displayWindow(among: [Quadrilateral(below)], beside: serial, aspectRatio: 1) == nil)
    }

    @Test func aWindowShorterThanTheSerialNumbersTextIsALabel() {
        // IMG_0154 of messungen: a wide box right under the water meter's serial number, three
        // quarters of its text height tall; a display's digits are larger than the serial number's print.
        let label = CGRect(x: 0.42, y: 0.385, width: 0.10, height: 0.015)
        let display = CGRect(x: 0.42, y: 0.37, width: 0.10, height: 0.03)

        #expect(DisplayLocation.displayWindow(among: [Quadrilateral(label)], beside: serial, aspectRatio: 1) == nil)
        #expect(DisplayLocation.displayWindow(among: [Quadrilateral(display)], beside: serial, aspectRatio: 1) == Quadrilateral(display))
    }

    @Test func ofTwoWindowsTouchingTheSerialLineTheNearerCenterWins() {
        let far = CGRect(x: 0.50, y: 0.36, width: 0.28, height: 0.04)
        let near = CGRect(x: 0.40, y: 0.36, width: 0.20, height: 0.04)

        #expect(DisplayLocation.displayWindow(among: [far, near].map(Quadrilateral.init), beside: serial, aspectRatio: 1) == Quadrilateral(near))
    }

    @Test func aRectangleAroundTheSerialNumbersCenterIsNoWindow() {
        // A printed frame around the number: wide and near, but not the display.
        let frame = CGRect(x: 0.45, y: 0.38, width: 0.30, height: 0.06)

        #expect(DisplayLocation.displayWindow(among: [Quadrilateral(frame)], beside: serial, aspectRatio: 1) == nil)
    }

    @Test func aTiltedWindowIsBesideTheSerialNumberWhoseCenterItsUprightBoxContains() {
        // IMG_1629 of fotos-a, a 4:3 landscape photo, turned by 10°: the LCD's upright box
        // grows over the serial number's center, which stays above the LCD itself.
        let serial = turned(CGRect(x: 0.320, y: 0.566, width: 0.285, height: 0.052), by: 10)
        let lcd = turned(CGRect(x: 0.311, y: 0.398, width: 0.360, height: 0.178), by: 10)
        let housing = turned(CGRect(x: 0.200, y: 0.350, width: 0.550, height: 0.300), by: 10)

        #expect(lcd.boundingBox.contains(serial.center))
        #expect(DisplayLocation.displayWindow(among: [lcd], beside: serial, aspectRatio: 4.0 / 3.0) == lcd)
        #expect(DisplayLocation.displayWindow(among: [housing], beside: serial, aspectRatio: 4.0 / 3.0) == nil)
    }

    @Test func aSpotLearnedOnOnePhotoFindsTheLCDWhereTextRecognitionReadNothing() {
        // Recorded: IMG_7918 read `008065` on the LCD; on IMG_8562 only the serial number below it.
        let taught = DisplayLocation(
            serial: Quadrilateral(topLeft: CGPoint(x: 0.4334, y: 0.4028), topRight: CGPoint(x: 0.5968, y: 0.4191), bottomRight: CGPoint(x: 0.6005, y: 0.3984), bottomLeft: CGPoint(x: 0.4371, y: 0.3820)),
            display: Quadrilateral(topLeft: CGPoint(x: 0.4197, y: 0.5057), topRight: CGPoint(x: 0.5684, y: 0.5125), bottomRight: CGPoint(x: 0.5711, y: 0.4797), bottomLeft: CGPoint(x: 0.4224, y: 0.4730)),
            aspectRatio: 0.75
        )
        let serialOnLaterPhoto = Quadrilateral(CGRect(x: 0.4028, y: 0.4208, width: 0.2583, height: 0.0229))

        let region = taught.region(from: serialOnLaterPhoto, layout: DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours), aspectRatio: 0.75).boundingBox

        // The digits `010482` stand around (0.50, 0.557) on IMG_8562.
        #expect(region.contains(CGPoint(x: 0.40, y: 0.557)))
        #expect(region.contains(CGPoint(x: 0.60, y: 0.557)))
    }

    @Test func theSmallestGapToTheSerialLineGoesBeforeTheNearerCenter() {
        // Touching the line below, its center 7.2 serial text heights away; one text height above
        // the line, its center 3 away.
        let touching = CGRect(x: 0.50, y: 0.36, width: 0.28, height: 0.04)
        let near = CGRect(x: 0.40, y: 0.44, width: 0.20, height: 0.06)

        let window = DisplayLocation.displayWindow(among: [near, touching].map(Quadrilateral.init), beside: serial, aspectRatio: 1)

        #expect(window == Quadrilateral(touching))
    }

    @Test func aWindowTurnsWithTheSerialNumber() {
        // A meter on its side: the serial number reads from bottom to top, and Vision reports the
        // window's corners as the photo stands, its long side upright.
        let serial = Quadrilateral(
            topLeft: CGPoint(x: 0.38, y: 0.40),
            topRight: CGPoint(x: 0.38, y: 0.60),
            bottomRight: CGPoint(x: 0.40, y: 0.60),
            bottomLeft: CGPoint(x: 0.40, y: 0.40)
        )

        let upright = CGRect(x: 0.42, y: 0.38, width: 0.07, height: 0.24)

        let window = DisplayLocation.displayWindow(among: [Quadrilateral(upright)], beside: serial, aspectRatio: 1)

        // The top edge on the left, as the serial number's, and the long side along its baseline.
        #expect(window == Quadrilateral(
            topLeft: CGPoint(x: upright.minX, y: upright.minY),
            topRight: CGPoint(x: upright.minX, y: upright.maxY),
            bottomRight: CGPoint(x: upright.maxX, y: upright.maxY),
            bottomLeft: CGPoint(x: upright.maxX, y: upright.minY)
        ))
    }

    /// `rect` turned counterclockwise by `degrees` about the center of a 4:3 landscape photo.
    private func turned(_ rect: CGRect, by degrees: Double) -> Quadrilateral {
        let angle = degrees * .pi / 180
        return Quadrilateral(rect).transformed { point in
            let (x, y) = ((point.x - 0.5) * 4 / 3, point.y - 0.5)
            return CGPoint(x: (x * cos(angle) - y * sin(angle)) * 3 / 4 + 0.5, y: x * sin(angle) + y * cos(angle) + 0.5)
        }
    }
}

@Suite struct ScanValueLineTests {
    let layout = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters)
    let serial = RecognizedText(string: "14305921", confidence: 1, boundingBox: CGRect(x: 0.4, y: 0.40, width: 0.2, height: 0.02))
    let drums = RecognizedText(string: "43371,613", confidence: 1, boundingBox: CGRect(x: 0.45, y: 0.49, width: 0.1, height: 0.04))
    // Printed next to the serial number: the line a wrong proposal read.
    let typeLabel = RecognizedText(string: "20975", confidence: 1, boundingBox: CGRect(x: 0.4, y: 0.30, width: 0.1, height: 0.05))

    @Test func findsTheLineThatShowsTheConfirmedValue() throws {
        let line = try #require(locate(43_371_613, in: [serial, typeLabel, drums]))

        #expect(line.text == drums)
        #expect(line.geometry == PhotoCandidate.ReadingGeometry(serial: serial.quadrilateral, value: drums.quadrilateral, aspectRatio: 1))
    }

    @Test func theSameValueWinsOverLargerDigitsOneDigitOff() throws {
        let misread = RecognizedText(string: "43871613", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.6, width: 0.4, height: 0.08))

        #expect(try #require(locate(43_371_613, in: [misread, drums])).text == drums)
        // Without a line of the same value, the largest one digit off shows the display.
        #expect(try #require(locate(43_371_613, in: [misread, typeLabel])).text == misread)
    }

    @Test func aLineShowingTheSerialNumberNeverCounts() {
        #expect(locate(12_736_124, in: [serial, drums]) == nil)
    }

    @Test func noLineShowingTheValueLocatesNothing() {
        #expect(locate(51_000_000, in: [serial, typeLabel, drums]) == nil)
    }

    @Test func withoutTheSerialNumberTheLineHasNoGeometry() throws {
        let line = try #require(locate(43_371_613, in: [typeLabel, drums]))

        #expect(line.text == drums)
        #expect(line.geometry == nil)
    }

    @Test func aPieceOfTheSerialNumberNeverCounts() {
        #expect(locate(27_361_000, in: [serial, text("27361", y: 0.6)]) == nil)
    }

    @Test(arguments: ["Nr. 3846/2019", "27OO3846"])
    func aPieceOfTheSerialNumberCountsByTheRunTheValueCameFrom(line: String) {
        // The line's digits as a whole, `38462019` and `273846`, are no piece of the number.
        let value = line.hasPrefix("Nr.") ? 1_594_000 : 16_001_594
        let layout = line.hasPrefix("Nr.") ? DisplayLayout(integerDigits: 4, fractionDigits: 0, scale: .kilowattHours) : DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters)

        let located = DisplayLocation.line(showing: value, in: [text(line, y: 0.6)], layout: layout, serialNumbers: ["5TLM4127003846"], excluding: [], aspectRatio: 1)

        #expect(located == nil)
    }

    @Test func aLineOfTheWholeUnitsAloneNeverStandsInOneUnitOff() {
        // fotos-a: 0.004 m³ on an LCD, where every stray `0` reads as the display's whole units.
        #expect(locate(4, in: [serial, text("0", y: 0.6)], layout: lcd) == nil)
    }

    @Test func aLineThatReadTheFractionStillStandsInOneUnitOff() throws {
        let line = text("49.88", y: 0.6)

        #expect(try #require(locate(48_881, in: [serial, line], layout: DisplayLayout(integerDigits: 2, fractionDigits: 3, scale: .cubicMeters))).text == line)
    }

    @Test func belowOneUnitOnlyTheExactValueStandsIn() throws {
        // fotos-a: the WaterStar M's marking `110`, read as 1.10, is one unit off 0.004 m³.
        let exact = text("0.004", y: 0.7)

        #expect(locate(4, in: [serial, text("110", y: 0.6)], layout: lcd) == nil)
        #expect(try #require(locate(4, in: [serial, text("110", y: 0.6), exact], layout: lcd)).text == exact)
    }

    @Test func belowOneUnitALineMissingDigitsNeverStandsIn() {
        // IMG_1719 of fotos-a: a stray `-00` on a pipe's label reads as 0 and taught the
        // WaterStar M a spot 29 text heights off its display showing 0.000.
        #expect(locate(0, in: [serial, text("-00", y: 0.6)], layout: lcd) == nil)
        // `004` reads as 0.040, the fraction's last digit missing.
        #expect(locate(40, in: [serial, text("004", y: 0.6)], layout: lcd) == nil)
    }

    @Test func aLineOfTheWholeUnitsAloneNeverShowsADisplayWithAFraction() throws {
        // IMG_1630 and IMG_1719 of fotos-a: a type label's stray `0` is the exact value of 0.000.
        let digits = text("0000", y: 0.7)

        #expect(locate(0, in: [serial, text("0", y: 0.6)], layout: lcd) == nil)
        #expect(try #require(locate(0, in: [serial, text("0", y: 0.6), digits], layout: lcd)).text == digits)
    }

    @Test func aLineWithTheEdgeOfADrumWindowStandsInWhereItReadEveryDigit() throws {
        // The 6HTL water meter reads `100294m` for 00294 m³, the window's edge as a `1`.
        let line = text("100294m", y: 0.6)

        #expect(try #require(locate(294_000, in: [serial, line], layout: DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters))).text == line)
    }

    @Test func aLineWithDividersBetweenTheDrumsStandsInWhereItReadEveryDigit() throws {
        // Recorded on IMG_9150 of messungen: every divider of the drums 00059.763 read as a `1`.
        let line = text("010101519171613", y: 0.6)
        let readings = DisplayReading.readings(in: [line], layout: layout, excluding: [])
        #expect(readings.map(\.fit) == [.dividers])
        #expect(readings.map(\.reading.digits) == ["00059763"])

        #expect(try #require(locate(59_763, in: [serial, line])).text == line)
    }

    @Test func aDroppedOneLeavingTheWholeUnitsAloneNeverStandsInBelowOneUnit() {
        // `10` on 1 + 3 reads as 0 without its `1`: one digit, none of the fraction.
        #expect(locate(0, in: [serial, text("10", y: 0.6)], layout: lcd) == nil)
    }

    @Test(arguments: ["143749", "413171419"])
    func aDroppedOneLeavingTheWholeUnitsAloneNeverStandsInAboveOneUnit(line: String) {
        // Without their `1`s both read 43749, none of the fraction; `143749` as 14374.9 is far off.
        #expect(locate(43_749_359, in: [serial, text(line, y: 0.6)]) == nil)
    }

    @Test func aLineOfTheWholeUnitsReadsEveryDigitOfADisplayWithoutFraction() throws {
        // A decimal mark makes `00294,5` the whole units alone, which on 5 + 0 are every digit.
        let noFraction = DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters)
        let line = text("00294,5", y: 0.6)
        #expect(DisplayReading.readings(in: [line], layout: noFraction, excluding: []).map(\.fit) == [.wholeOnly])

        #expect(try #require(locate(294_000, in: [serial, line], layout: noFraction)).text == line)
    }

    @Test func anMWhLineWithMisreadRedDrumsStandsInForItsWholeMegawattHours() throws {
        // 12.345 MWh read as 12.999: the whole MWh match; read as kWh the line is another display.
        let line = text("00012.999", y: 0.6)

        #expect(try #require(locate(12_345_000, in: [serial, line], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .megawattHours))).text == line)
        #expect(locate(12_345_000, in: [serial, line], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .kilowattHours)) == nil)
    }

    private let lcd = DisplayLayout(integerDigits: 1, fractionDigits: 3, scale: .cubicMeters)

    private func text(_ string: String, y: Double) -> RecognizedText {
        RecognizedText(string: string, confidence: 1, boundingBox: CGRect(x: 0.4, y: y, width: 0.1, height: 0.04))
    }

    private func locate(_ value: Int, in texts: [RecognizedText], layout: DisplayLayout? = nil) -> DisplayLocation.ValueLine? {
        DisplayLocation.line(showing: value, in: texts, layout: layout ?? self.layout, serialNumbers: ["14305921"], excluding: ["14305921"], aspectRatio: 1)
    }
}

@Suite struct ScanDisplayLearningTests {
    let device = UUID(-1)
    let register = UUID(-1)
    /// Both devices of these tests show kWh.
    let scales = DisplayScales([UUID(-1): .kilowattHours, UUID(-2): .kilowattHours])
    let serial = Quadrilateral(CGRect(x: 0.4, y: 0.40, width: 0.2, height: 0.02))
    let display = Quadrilateral(CGRect(x: 0.45, y: 0.49, width: 0.1, height: 0.04))

    @Test func aCandidateConfirmedAsProposedTeachesItsDevice() {
        let candidates = [candidate("IMG_1", proposed: 43_050_000)]
        let readings = [reading("IMG_1", 43_050_000)]

        let learned = DisplayLocation.learned(from: candidates, readings: readings, scales: scales)

        #expect(learned[device] == DisplayLocation(serial: serial, display: display, aspectRatio: 1))
    }

    @Test func aDrumCorrectedByOneDigitStillTeaches() {
        // The user fixed one misread drum; the line the scan measured was the display.
        let learned = DisplayLocation.learned(from: [candidate("IMG_1", proposed: 44_709_000)], readings: [reading("IMG_1", 44_109_902)], scales: scales)

        #expect(learned[device] != nil)
    }

    @Test func anMWhDisplayWhoseRedDrumsWereMisreadStillTeaches() {
        // 12.345 MWh proposed as 12.999: the whole MWh match; in kWh they would be another line.
        let candidates = [candidate("IMG_1", proposed: 12_999_000)]
        let readings = [reading("IMG_1", 12_345_000)]

        #expect(DisplayLocation.learned(from: candidates, readings: readings, scales: DisplayScales([device: .megawattHours]))[device] != nil)
        #expect(DisplayLocation.learned(from: candidates, readings: readings, scales: scales).isEmpty)
    }

    @Test func aValueTheUserTypedFromElsewhereTeachesNothing() {
        // Recorded on the iPhone: `209755` from the public key block, confirmed as 22,794 kWh.
        let learned = DisplayLocation.learned(from: [candidate("IMG_1", proposed: 209_755_000)], readings: [reading("IMG_1", 22_794_000)], scales: scales)

        #expect(learned.isEmpty)
    }

    @Test func onlyConfirmedCandidatesOfTheSameDeviceTeach() {
        let open = candidate("IMG_1", proposed: 43_050_000, state: .open)
        let moved = candidate("IMG_2", proposed: 43_050_000)
        let readings = [reading("IMG_1", 43_050_000), reading("IMG_2", 43_050_000, device: UUID(-2))]

        #expect(DisplayLocation.learned(from: [open, moved], readings: readings, scales: scales).isEmpty)
    }

    @Test func aReadingPhotoTeachesItsDeviceWithoutACandidate() {
        // A second device: the reading and its photo arrived from iCloud, the candidate stayed behind.
        let reading = reading("IMG_1", 43_050_000)
        let geometry = PhotoCandidate.ReadingGeometry(serial: serial, value: display, aspectRatio: 1)

        let learned = DisplayLocation.learned(from: [], readings: [reading], photoGeometries: [reading.id: geometry], scales: scales)

        #expect(learned[device] == DisplayLocation(serial: serial, display: display, aspectRatio: 1))
    }

    @Test func aReadingWithCandidateAndPhotoCountsOnceWithThePhotos() {
        let reading = reading("IMG_1", 43_050_000)
        let relocated = Quadrilateral(CGRect(x: 0.45, y: 0.60, width: 0.1, height: 0.04))
        let geometry = PhotoCandidate.ReadingGeometry(serial: serial, value: relocated, aspectRatio: 1)

        let learned = DisplayLocation.learned(from: [candidate("IMG_1", proposed: 43_050_000)], readings: [reading], photoGeometries: [reading.id: geometry], scales: scales)

        #expect(learned[device] == DisplayLocation(serial: serial, display: relocated, aspectRatio: 1))
    }

    @Test func onlyDevicesWhoseSpotMovedAreChanged() {
        let spot = DisplayLocation(serial: serial, display: display, aspectRatio: 1)
        let moved = DisplayLocation(along: 0, across: 9, size: 2, length: 8)

        let changed = DisplayLocation.changedDevices(from: [UUID(-1): spot, UUID(-2): spot, UUID(-3): spot], to: [UUID(-1): spot, UUID(-2): moved, UUID(-4): spot])

        #expect(changed == [UUID(-2), UUID(-3), UUID(-4)])
    }

    private func candidate(_ photo: String, proposed value: Int, state: PhotoCandidate.State = .confirmed) -> PhotoCandidate {
        PhotoCandidate(
            id: UUID(),
            photoCloudIdentifier: photo,
            capturedAt: .utc(2025, 3, 1),
            deviceID: device,
            readValues: [
                PhotoCandidate.ReadValue(
                    registerID: register,
                    obisCode: nil,
                    value: value,
                    boundingBox: nil,
                    geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: display, aspectRatio: 1)
                )
            ],
            tier: .certain,
            state: state
        )
    }

    private func reading(_ photo: String, _ value: Int, device: UUID? = nil) -> Reading {
        Reading(id: UUID(), registerID: register, deviceID: device ?? self.device, value: value, readAt: .utc(2025, 3, 1), source: .photo, photoCloudIdentifier: photo)
    }
}

extension Double {
    fileprivate func isAbout(_ other: Double) -> Bool {
        Swift.abs(self - other) < 1e-6
    }
}

extension CGFloat {
    fileprivate func isAbout(_ other: Double) -> Bool {
        Swift.abs(Double(self) - other) < 1e-6
    }
}

extension Quadrilateral {
    fileprivate var center: CGPoint {
        CGPoint(x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) / 4, y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) / 4)
    }

    fileprivate func transformed(_ transform: (CGPoint) -> CGPoint) -> Self {
        Self(topLeft: transform(topLeft), topRight: transform(topRight), bottomRight: transform(bottomRight), bottomLeft: transform(bottomLeft))
    }
}
