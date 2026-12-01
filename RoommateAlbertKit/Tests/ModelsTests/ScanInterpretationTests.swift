import CoreGraphics
import Dependencies
import Foundation
import Models
import Testing
import TestSupport

@Suite struct ScanSerialNumberTests {
    @Test func normalizingKeepsOnlyUppercaseLettersAndDigits() {
        #expect(SerialNumber.normalized("6 HTL41 7788 2056") == "6HTL4177882056")
        #expect(SerialNumber.normalized("4krt-0291.756208") == "4KRT0291756208")
        // Vision's stray diacritics on the last drum are not letters of the serial.
        #expect(SerialNumber.normalized("14305921łę") == "14305921")
    }

    @Test func anExactSerialInsideALongerLineHasDistanceZero() {
        #expect(SerialNumber.distance(of: "4KRT0291756208", in: "4 KRT02 9175 6208") == 0)
    }

    @Test func zeroForOAndOneForIOrLCostNothing() {
        #expect(SerialNumber.distance(of: "4017093105", in: "4OI7O93I05") == 0)
        #expect(SerialNumber.distance(of: "14305921", in: "l4305921") == 0)
    }

    @Test func tolerancesGrowWithLength() {
        // Eight characters tolerate one slip: a lost last digit, as recorded on IMG_0449.
        #expect(SerialNumber.distance(of: "14305921", in: "1430592ĄęŚŘŚ") == 1)
        #expect(SerialNumber.distance(of: "14305921", in: "14304925") == nil)
        // Fourteen characters tolerate two, as on IMG_0550: `64T1 41 7788 2046`.
        #expect(SerialNumber.distance(of: "6HTL4177882056", in: "64T1 41 7788 2046") == 2)
        #expect(SerialNumber.distance(of: "6HTL4177882056", in: "6 HTL41 9999 2056") == nil)
        // Under six characters nothing is tolerated; a short serial would match too much by chance.
        #expect(SerialNumber.distance(of: "4711", in: "4712") == nil)
    }

    @Test func theRangeIsTheSerialsStretchOfTheNormalizedLine() {
        // `SERIENNR61948305`: the number follows eight letters.
        #expect(SerialNumber.range(of: "61948305", in: "Serien-Nr.: 61948305") == 8..<16)
        #expect(SerialNumber.range(of: "14305921", in: "14305921") == 0..<8)
    }

    @Test func aRangeWithinTheToleranceIsTheMatchedStretch() {
        // `NR50864Z03WATERSTAR`: one digit misread inside a longer line.
        #expect(SerialNumber.range(of: "50864203", in: "Nr. 50864Z03 WaterStar") == 2..<10)
        // A lost last digit: the stretch ends where the line does.
        #expect(SerialNumber.range(of: "14305921", in: "1430592") == 0..<7)
        // A misread last digit keeps the whole line, as on a photo that reads it right.
        #expect(SerialNumber.range(of: "14305921", in: "14305925") == 0..<8)
        #expect(SerialNumber.range(of: "14305921", in: "14304925") == nil)
    }

    @Test func aPieceOfFourCharactersOrMoreIsPartOfANumber() {
        // Recorded on IMG_5795 of fotos-b: upside down, the model read the end of the serial.
        #expect(SerialNumber.isPart("27003846", of: "5TLM4127003846"))
        #expect(SerialNumber.isPart("6182", of: "61827490"))
        #expect(!SerialNumber.isPart("618", of: "61827490"))
        #expect(!SerialNumber.isPart("61827490", of: "61827490"))
    }

    @Test func zerosAloneAreNoPieceOfANumber() {
        // A counter at zero shows `0000`, which lies inside many numbers, such as `100008027692`.
        #expect(!SerialNumber.isPart("0000", of: "100008027692"))
        #expect(SerialNumber.isPart("0802", of: "100008027692"))
    }
}

@Suite struct ScanMeterIdentificationTests {
    let gas = MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "14305921", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2021, 1, 1))
    let hotWater = MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "4017093105", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
    let electricity = MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "4KRT0291756208", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2024, 1, 1))
    let coldWater = MeterDevice(id: UUID(-4), meterID: UUID(-4), serialNumber: "6 HTL41 7788 2056", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
    var devices: [MeterDevice] { [gas, hotWater, electricity, coldWater] }

    @Test func eachRecordedPhotoIdentifiesItsMeter() {
        #expect(identify(RecordedScan.gasMeter) == .device(UUID(-1), serialNumber: "14305921"))
        #expect(identify(RecordedScan.hotWaterMeter) == .device(UUID(-2), serialNumber: "4017093105"))
        #expect(identify(RecordedScan.electricityMeter) == .device(UUID(-3), serialNumber: "4KRT0291756208"))
        #expect(identify(RecordedScan.coldWaterMeter) == .device(UUID(-4), serialNumber: "6 HTL41 7788 2056"))
    }

    @Test func theGatewayBarcodeNextToTheMeterIsNotAForeignSerial() {
        // The gateway's Code 128 is shaped unlike any serial, and the meter's own number is legible.
        #expect(identify(RecordedScan.electricityMeterWithGateway) == .device(UUID(-3), serialNumber: "4KRT0291756208"))
        #expect(identify(RecordedPhoto(texts: [], barcodes: RecordedScan.electricityMeterWithGateway.barcodes)) == .unreadable)
    }

    @Test func aBarcodeAloneIdentifiesTheDevice() {
        let photo = RecordedPhoto(texts: [], barcodes: RecordedScan.coldWaterMeter.barcodes)

        #expect(identify(photo) == .device(UUID(-4), serialNumber: "6 HTL41 7788 2056"))
    }

    @Test func aBarcodeShapedLikeAKnownSerialButUnknownIsForeign() {
        // The neighbour's gas meter of the same model: eight digits, another number.
        let photo = RecordedPhoto(
            texts: [],
            barcodes: [RecognizedBarcode(payload: "14305999", symbology: "i2of5", boundingBox: .zero)]
        )

        #expect(identify(photo) == .foreign(serialNumber: "14305999"))
    }

    @Test func anUnknownPrintedNumberIsNotEnoughToCallItForeign() {
        let photo = RecordedPhoto(texts: [text("14305999")], barcodes: [])

        #expect(identify(photo) == .unreadable)
    }

    @Test func devicesWithoutSerialOrBarcodeAreNeverIdentified() {
        let imported = MeterDevice(id: UUID(-5), meterID: UUID(-5), integerDigits: 6, fractionDigits: 0, installedAt: .utc(2020, 1, 1))

        #expect(MeterIdentification.identify(texts: RecordedScan.gasMeter.texts, barcodes: [], devices: [imported]) == .unreadable)
    }

    @Test func twoDevicesMatchingEquallyWellDecideNothing() {
        let photo = RecordedPhoto(texts: [text("14305921"), text("4017093105")], barcodes: [])

        #expect(identify(photo) == .unreadable)
    }

    @Test func aStoredBarcodePayloadMatchesToo() {
        let device = MeterDevice(id: UUID(-6), meterID: UUID(-6), serialNumber: "A-1", barcode: "4711-0815", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2020, 1, 1))
        let photo = RecordedPhoto(texts: [], barcodes: [RecognizedBarcode(payload: "47110815", symbology: "code128", boundingBox: .zero)])

        #expect(MeterIdentification.identify(texts: photo.texts, barcodes: photo.barcodes, devices: [device]) == .device(UUID(-6), serialNumber: "A-1"))
    }

    // MARK: - Another number of the lookalike's shape

    @Test func theOwnNumberWinsOverAnotherOfItsShape() {
        // The neighbour's meter of the same model on the same photo.
        let photo = RecordedPhoto(texts: RecordedScan.electricityMeter.texts + [text("1ESY1160123456")], barcodes: [])

        #expect(identify(photo, lookalike: electricity) == .device(UUID(-3), serialNumber: "4KRT0291756208"))
    }

    @Test func anotherPrintedNumberOfTheLookalikesShapeMayBeItsNewDevice() {
        // `1ESY1160123456` has the shape of `4KRT0291756208`; the gateway's `EXQT0731946205` has not.
        let photo = RecordedPhoto(texts: [text("1 ESY11 6012 3456")], barcodes: RecordedScan.electricityMeterWithGateway.barcodes)

        #expect(identify(photo, lookalike: electricity) == .newDevice(serialNumbers: ["1ESY1160123456"]))
    }

    @Test func anotherBarcodeOfTheLookalikesShapeMayBeItsNewDeviceRatherThanForeign() {
        let photo = RecordedPhoto(texts: [], barcodes: [RecognizedBarcode(payload: "14305999", symbology: "i2of5", boundingBox: .zero)])

        #expect(identify(photo, lookalike: gas) == .newDevice(serialNumbers: ["14305999"]))
    }

    @Test func aValueReadOffTheDisplayIsNoNumber() {
        // Drums recorded on IMG_0895, IMG_6070, IMG_1785 and IMG_1711, each eight digits like the
        // gas meter's serial; its display shows five black drums and three red ones.
        let gas = MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "14305921", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2021, 1, 1))
        let photo = RecordedPhoto(texts: ["37265418", "3 8 8 6 1954", "7115 19 62", "4 0 9 0 1,249"].map(text), barcodes: [])

        #expect(identify(photo, lookalike: gas) == .unreadable)
    }

    @Test func aPhotoWithSeveralOtherNumbersNamesEach() {
        let photo = RecordedPhoto(texts: [text("1ESY1160123456"), text("1ESY1160654321")], barcodes: [])

        #expect(identify(photo, lookalike: electricity) == .newDevice(serialNumbers: ["1ESY1160123456", "1ESY1160654321"]))
    }

    @Test func oneNumberReadTwiceIsOneNumberAsTheBarcodeHasIt() {
        let photo = RecordedPhoto(
            texts: [text("4017099990"), text("4017O99999")],
            barcodes: [RecognizedBarcode(payload: "4017099999", symbology: "dataMatrix", boundingBox: .zero)]
        )

        #expect(identify(photo, lookalike: hotWater) == .newDevice(serialNumbers: ["4017099999"]))
    }

    @Test func aNumberOfAnotherKnownDeviceIsNoNewOne() {
        // The meter's earlier device, no longer installed when the photo was taken.
        let photo = RecordedPhoto(texts: [text("1ESY1160123456")], barcodes: [])

        #expect(identify(photo, lookalike: electricity, excluding: ["1ESY 1160 1234 56"]) == .unreadable)
    }

    @Test func aNumberInsideALongerLineIsNoNumber() {
        // Inside other text an eight-digit run is a type approval or a date as often as a serial.
        let photo = RecordedPhoto(texts: [text("Reg.-Nr. 1ESY1160123456"), text("5160 7300 0218 3951 B")], barcodes: [])

        #expect(identify(photo, lookalike: electricity) == .unreadable)
        #expect(identify(photo, lookalike: gas) == .unreadable)
    }

    @Test func aLookalikeWithoutSerialNumberHasNoShapeToCompare() {
        let imported = MeterDevice(id: UUID(-5), meterID: UUID(-5), integerDigits: 6, fractionDigits: 0, installedAt: .utc(2020, 1, 1))
        let photo = RecordedPhoto(texts: [text("1ESY1160123456")], barcodes: [])

        #expect(MeterIdentification.identify(texts: photo.texts, barcodes: photo.barcodes, devices: devices + [imported], lookalike: imported) == .unreadable)
    }

    private func identify(_ photo: RecordedPhoto, lookalike: MeterDevice? = nil, excluding knownNumbers: [String] = []) -> MeterIdentification {
        MeterIdentification.identify(texts: photo.texts, barcodes: photo.barcodes, devices: devices, lookalike: lookalike, excluding: knownNumbers)
    }
}

@Suite struct ScanObisCodeTests {
    @Test func findsEnergyRegisterCodesAsVisionReadsThem() {
        #expect(ObisCode.codes(in: RecordedScan.electricityMeter.texts) == ["1.8.0"])
        #expect(ObisCode.codes(in: RecordedScan.electricityMeterWithGateway.texts) == ["1.8.0"])
        #expect(ObisCode.codes(in: [text("2.8.0"), text("1-0:1.8.2")]) == ["2.8.0", "1.8.2"])
    }

    @Test func ignoresNumbersThatOnlyLookSimilar() {
        #expect(ObisCode.codes(in: RecordedScan.gasMeter.texts).isEmpty)
        #expect(ObisCode.codes(in: [text("11.8.0"), text("1.8.01"), text("3.8.0")]).isEmpty)
    }

    @Test func theLanguageModelsAnswerIsCheckedLikeAText() {
        #expect(ObisCode.code(in: "1.8.0") == "1.8.0")
        #expect(ObisCode.code(in: "2,8,0 kWh") == "2.8.0")
        #expect(ObisCode.code(in: "") == nil)
        #expect(ObisCode.code(in: "180") == nil)
    }
}

@Suite struct ScanDisplayReadingTests {
    @Test func drumsWithTheRedFractionUnderOCR() {
        // Recorded on IMG_0038: the half-turned red drums read as `9 1`, the true value is 43371.61x.
        let candidates = DisplayReading.candidates(in: RecordedScan.gasMeter.texts, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: ["14305921"])

        #expect(candidates.first == DisplayReading(digits: "4337191", value: 43_371_910))
    }

    @Test func theSerialNumberIsNeverReadAsAValue() {
        // `14305921` has exactly the eight digits of this display.
        let candidates = DisplayReading.candidates(in: RecordedScan.gasMeter.texts, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: ["14305921"])

        #expect(!candidates.map(\.digits).contains("14305921"))
    }

    @Test func aDrumWindowEdgeReadAsALeadingOne() {
        // Recorded on IMG_0122: `100294m` for the drums 00294.
        let candidates = DisplayReading.candidates(in: RecordedScan.coldWaterMeter.texts, layout: DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters), excluding: ["6HTL4177882056"])

        #expect(candidates.first == DisplayReading(digits: "00294", value: 294_000))
    }

    @Test func confusedLettersAndSpacedDigits() {
        let candidates = DisplayReading.candidates(in: [text("O16 4l3 kWh")], layout: DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours), excluding: [])

        #expect(candidates == [DisplayReading(digits: "016413", value: 16_413_000)])
    }

    @Test func integerDrumsWithUnreadFraction() {
        let candidates = DisplayReading.candidates(in: [text("00076")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(candidates == [DisplayReading(digits: "00076", value: 76_000)])
    }

    @Test func allDigitsWithoutADecimalMark() {
        let candidates = DisplayReading.candidates(in: [text("00076243")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(candidates == [DisplayReading(digits: "00076243", value: 76_243)])
    }

    @Test func tallerTextRanksFirstAmongEquallyGoodCandidates() {
        let small = RecognizedText(string: "12345", confidence: 1, boundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.01))
        let tall = RecognizedText(string: "00294", confidence: 1, boundingBox: CGRect(x: 0, y: 0.5, width: 0.3, height: 0.06))

        let candidates = DisplayReading.candidates(in: [small, tall], layout: DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters), excluding: [])

        #expect(candidates.map(\.digits) == ["00294", "12345"])
    }

    @Test func digitsGluedToALetterAreAMarkingNotAReading() {
        // Recorded on the electricity meter: `CE M24 1259` and `DE-M24 0102` outranked the LCD.
        let candidates = DisplayReading.candidates(in: [text("CE M24 1259"), text("DE-M24 0102")], layout: DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours), excluding: [])

        #expect(candidates.isEmpty)
    }

    @Test func numbersOfTheWrongLengthAreNoCandidates() {
        let candidates = DisplayReading.candidates(in: [text("1999"), text("2,0 dm3"), text("7.122.43")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(candidates.isEmpty)
    }

    @Test func dividersBetweenDrumWindowsReadAsOnes() {
        // Recorded on IMG_9150: every divider of the drums 00059.763 read as a `1`.
        let candidates = DisplayReading.candidates(in: [text("010101519171613")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(candidates == [DisplayReading(digits: "00059763", value: 59_763)])
    }

    @Test func partOfTheFractionWithoutADecimalMark() {
        // Recorded on IMG_0296: the drums 43524.762 as `4 35246`, the last two red drums lost.
        let candidates = DisplayReading.candidates(in: [text("4 35246")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(candidates == [DisplayReading(digits: "435246", value: 43_524_600)])
    }

    @Test func theRegisterCodeInFrontOfAnLCDValueIsNoDigit() {
        // Recorded on IMG_5761 of fotos-b: the LCD shows `1.8.0` and the value in one line.
        let candidates = DisplayReading.candidates(in: [text("180 002868kWh"), text("2.8.0 093398")], layout: DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours), excluding: [])

        #expect(Set(candidates.map(\.digits)) == ["002868", "093398"])
    }

    @Test func anAddressIsNoReading() {
        // Recorded on IMG_0673 and IMG_0552: the makers' postcodes fit five drums; `O` and `l` stay letters.
        let addresses = [text("42097 Solingen"), text("47306 Olmenkamp, Tel. 0 5 5118")]
        let candidates = DisplayReading.candidates(in: addresses + [text("00327 m")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters), excluding: [])

        #expect(candidates.map(\.digits) == ["00327"])
    }

    @Test func cyrillicLookalikesOfDigits() {
        // Recorded on IMG_0380 and a gas photo: `з` for 3, `б` for 6.
        let candidates = DisplayReading.candidates(in: [text("00з06 m"), text("4 З4бЗ,")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .cubicMeters), excluding: [])

        #expect(candidates.map(\.digits) == ["00306", "43463"])
    }

    @Test func aDisplayInMegawattHoursIsReadInWattHours() {
        // A heat meter showing 12.345 MWh, three decimals: a resolution of 1 kWh.
        let layout = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .megawattHours)

        let readings = DisplayReading.readings(in: [text("00012.345 MWh")], layout: layout, excluding: [])

        #expect(readings.map(\.reading) == [DisplayReading(digits: "00012345", value: 12_345_000)])
    }

    @Test func digitsFinerThanAWattHourAreCutOff() {
        let kilowattHours = DisplayLayout(integerDigits: 2, fractionDigits: 4, scale: .kilowattHours)
        let megawattHours = DisplayLayout(integerDigits: 1, fractionDigits: 7, scale: .megawattHours)

        #expect(DisplayReading.readings(in: [text("12.3456")], layout: kilowattHours, excluding: []).map(\.reading.value) == [12_345])
        #expect(DisplayReading.readings(in: [text("1.2345678")], layout: megawattHours, excluding: []).map(\.reading.value) == [1_234_567])
    }

    @Test func everyReadingOfALineKeepsTheRunItCameFrom() {
        // The drum window's edge read as a `1`: the reading without it was derived, not read.
        let edge = DisplayReading.readings(in: [text("111425")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 1, scale: .kilowattHours), excluding: [])
        let drums = DisplayReading.readings(in: [text("4 3 3 7 1,6 1 0")], layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), excluding: [])

        #expect(edge.map(\.reading.digits) == ["111425", "11425"])
        #expect(edge.map(\.rawDigits) == ["111425", "111425"])
        #expect(drums.map(\.rawDigits) == ["43371610"])
    }

    @Test func aPieceOfAKnownNumberIsLeftToTheReader() {
        // Only the device's own number rules a piece out, which the reader knows and this function does not.
        let readings = DisplayReading.readings(in: [text("3846")], layout: DisplayLayout(integerDigits: 4, fractionDigits: 0, scale: .kilowattHours), excluding: ["5TLM4127003846"])

        #expect(readings.map(\.reading.digits) == ["3846"])
    }
}

@Suite struct ScanModelAnswerTests {
    let gas = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters)
    let electricity = DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)

    @Test func wholeAndFractionAsAnswered() {
        #expect(readings("43368.523", gas) == [.init("43368523", .complete)])
        #expect(readings("43368.52", gas) == [.init("4336852", .partialFraction)])
        #expect(readings("43368.", gas) == [.init("43368", .wholeOnly)])
        #expect(readings("010482", electricity) == [.init("010482", .complete)])
    }

    @Test func digitsOfTheNextLineAreCutOff() {
        // The LCD's second line, the power, follows the counter in one run: `010482` then `5735`.
        #expect(readings("0104825735", electricity) == [.init("010482", .truncated)])
        #expect(readings("39297.9360", gas) == [.init("39297936", .truncated)])
    }

    @Test func aDividerReadAsAOneIsDropped() {
        // The model read a divider of the drums 00049.921 as a `1`.
        #expect(readings("001049921", gas).contains(.init("00049921", .extraOne)))
        #expect(readings("010076.179", gas) == [.init("00076179", .extraOne)])
    }

    @Test func anAnswerWithoutDigitsIsNoReading() {
        #expect(readings("", gas).isEmpty)
    }

    @Test func anAnswerInMegawattHoursIsReadInWattHours() {
        let heat = DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .megawattHours)

        let answered = DisplayReading.readings(inAnswer: "00012.345", layout: heat)

        #expect(answered.first?.reading == DisplayReading(digits: "00012345", value: 12_345_000))
    }

    @Test func everyReadingOfAnAnswerKeepsTheDigitsAnswered() {
        let lcd = DisplayLayout(integerDigits: 5, fractionDigits: 0, scale: .kilowattHours)

        #expect(DisplayReading.readings(inAnswer: "1395", layout: lcd).map(\.rawDigits) == ["1395"])
        #expect(DisplayReading.readings(inAnswer: "43368.52", layout: gas).map(\.rawDigits) == ["4336852"])
        #expect(DisplayReading.readings(inAnswer: "010076.179", layout: gas).map(\.rawDigits) == ["010076179"])
    }

    @Test func zerosTheAnswerLacksArePaddedInFront() {
        // Recorded on IMG_5816 of fotos-b: the LCD shows `003620`, the model answered `3626`.
        #expect(readings("3626", electricity) == [.init("003626", .leadingZeros, padded: 2)])
        #expect(readings("00574", electricity) == [.init("000574", .leadingZeros, padded: 1)])
        // An LCD that blanks leading zeros shows `0.004` on a 5 + 3 display.
        #expect(readings("0.004", gas) == [.init("00000004", .leadingZeros, padded: 4)])
        // Digits fill from the right whatever the drums showed: `052716` for the drums `00527.16?`.
        #expect(readings("052716", gas).contains(.init("00052716", .leadingZeros, padded: 2)))
    }

    @Test func aDecimalMarkPadsOnlyTheIntegerPart() {
        #expect(readings("43368", gas).contains(.init("00043368", .leadingZeros, padded: 3)))
        #expect(readings("43368.", gas) == [.init("43368", .wholeOnly)])
        #expect(readings("527.16", gas) == [.init("0052716", .leadingZeros, padded: 2)])
    }

    @Test func theRegisterCodeInFrontOfTheValueIsDropped() {
        // Recorded on IMG_5787 of fotos-b: the LCD shows `1.8.0 000000`, the model answered `1800000`.
        #expect(readings("1800000", electricity).contains(.init("000000", .truncated, padded: 2)))
        #expect(readings("180002868", electricity).contains(.init("002868", .truncated)))
        // A value that starts like a code stays as read; its rest lacks three digits, which the padding counts.
        #expect(readings("180000", electricity) == [.init("180000", .complete), .init("000000", .truncated, padded: 3)])
    }

    @Test func theReadingWithoutTheRegisterCodeKeepsTheDigitsAfterIt() {
        // So it backs the text line `1.8.0 000000`, whose code text recognition drops, and is backed by it.
        let withoutCode = DisplayReading.readings(inAnswer: "1800000", layout: electricity).filter { $0.reading.digits == "000000" }

        #expect(withoutCode.map(\.rawDigits) == ["0000"])
        #expect(DisplayReading.readings(in: [text("1.8.0 000000")], layout: electricity, excluding: []).map(\.rawDigits) == ["000000"])
    }

    private func readings(_ answer: String, _ layout: DisplayLayout) -> [Fitted] {
        DisplayReading.readings(inAnswer: answer, layout: layout).map { Fitted($0.reading.digits, $0.fit, padded: $0.paddedZeros) }
    }

    struct Fitted: Equatable {
        var digits: String
        var fit: DisplayReading.Fit
        var paddedZeros: Int

        init(_ digits: String, _ fit: DisplayReading.Fit, padded paddedZeros: Int = 0) {
            self.digits = digits
            self.fit = fit
            self.paddedZeros = paddedZeros
        }
    }
}

private func text(_ string: String) -> RecognizedText {
    RecognizedText(string: string, confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.05))
}
