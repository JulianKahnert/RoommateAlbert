import CoreGraphics
import SQLiteData

/// Where a device's display stands relative to its printed serial number, learned from photos the
/// user confirmed (ADR-004).
///
/// Measured in the serial number's own frame, along its baseline and across it in units of its text
/// height, so zoom and tilt of a photo cancel out. On the example photos each of four meters showed
/// its display within about one text height of the same spot in every photo (2026-09-27); knowing the
/// spot lets the language model read a crop of the display, which it reads three times as often
/// right as the whole photo.
public struct DisplayLocation: Codable, Hashable, Sendable {
    /// From the serial line's center to the display's, along the serial number's baseline.
    public var along: Double
    /// The same offset across the baseline, positive towards the top of the serial number's text.
    public var across: Double
    /// The display's text height.
    public var size: Double
    /// The display's text length along its baseline.
    public var length: Double

    public init(along: Double, across: Double, size: Double, length: Double) {
        self.along = along
        self.across = across
        self.size = size
        self.length = length
    }

    /// What one photo shows: the display's line measured from the serial number's.
    ///
    /// Both are normalized; `aspectRatio` is the photo's width over its height.
    public init(serial: Quadrilateral, display: Quadrilateral, aspectRatio: Double) {
        let serial = TextFrame(serial, aspectRatio: aspectRatio)
        let display = TextFrame(display, aspectRatio: aspectRatio)
        let offset = display.center - serial.center
        self.init(
            along: offset.dot(serial.baseline) / serial.height,
            across: offset.dot(serial.upward) / serial.height,
            size: display.height / serial.height,
            length: display.length / serial.height
        )
    }

    /// The median of each measure, which one misread photo cannot move; `nil` without samples.
    public init?(median samples: [DisplayLocation]) {
        guard !samples.isEmpty else { return nil }
        func median(_ measure: (DisplayLocation) -> Double) -> Double {
            let sorted = samples.map(measure).sorted()
            let middle = sorted.count / 2
            return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }
        self.init(along: median(\.along), across: median(\.across), size: median(\.size), length: median(\.length))
    }

    /// Where the display stands in a photo whose serial number stands at `serial`.
    public func display(from serial: Quadrilateral, aspectRatio: Double) -> Quadrilateral {
        rectangle(from: serial, length: length, height: size, aspectRatio: aspectRatio)
    }

    /// The part of the photo to read the display from, its corners in reading direction and
    /// normalized like every box of ``MeterRecognizer``; it may reach beyond the photo.
    ///
    /// Measured on the example photos (2026-09-27): a text line on drums often covers only the black
    /// ones, so the region spans every digit of `layout` at 1.25 text heights each, with 30 % margin
    /// along and 2.5 times the text height across. Narrower regions cut off the red drums.
    public func region(from serial: Quadrilateral, layout: DisplayLayout, aspectRatio: Double) -> Quadrilateral {
        region(from: serial, layout: layout, aspectRatio: aspectRatio, leadingExtension: 0)
    }

    /// The part of the photo to ask for the register code: ``region(from:layout:aspectRatio:)``
    /// reaching 4 text heights further on the side where reading starts. The heights are those of
    /// the line passed as `serial`: the serial number's line at a learned spot, the display line
    /// itself where the reader looks around it.
    ///
    /// Measured on IMG_8562 and IMG_9151 of messungen (2026-10-15): the LCD shows the code in small
    /// segments two to three digit widths left of the first digit, outside the counter's region.
    public func registerRegion(from serial: Quadrilateral, layout: DisplayLayout, aspectRatio: Double) -> Quadrilateral {
        region(from: serial, layout: layout, aspectRatio: aspectRatio, leadingExtension: 4)
    }

    private func region(from serial: Quadrilateral, layout: DisplayLayout, aspectRatio: Double, leadingExtension: Double) -> Quadrilateral {
        let digits = Double(layout.integerDigits + layout.fractionDigits)
        // Moved back by half the extension, so the trailing edge stays where the counter's is.
        var extended = self
        extended.along -= leadingExtension / 2
        return extended.rectangle(from: serial, length: max(length, digits * 1.25 * size) * 1.3 + leadingExtension, height: size * 2.5, aspectRatio: aspectRatio)
    }

    /// The display's window among `rectangles`, its corners turned to the reading direction of
    /// `serial`: of the wide ones beside the serial number's line, the nearest; `nil` without one.
    ///
    /// Measured with Vision on IMG_1629, IMG_2183 and IMG_5788 (2026-10-15): the LCD's window is a
    /// rectangle 1.7 to 3.8 times as wide as tall right beside the serial number, below it on the
    /// Engelmann meters, above it on the Itron. Wide is 1.5 to 8 times in the photo's pixels. Beside is
    /// a gap of at most 1.5 of the line's text heights between the line's box and the window's, both in
    /// the line's frame: the LCDs of fotos-a touch or overlap their serial line (IMG_2183's lies
    /// 0.7 off), and so do the drum windows of IMG_5796 and IMG_5797 of fotos-b, their centers
    /// more than 6 text heights away; a label's box 2.3 under the gas meter's number on IMG_0449 of
    /// messungen is no display. Nor is a box shorter than 1.25 text heights: the display's digits are
    /// larger than the serial number's print (1.7 to 4.3 times on those LCDs), and the label under the
    /// water meter's number on IMG_0154 is 0.73 of it. Of several, the smallest gap wins, then the nearer
    /// center. A rectangle around the line's center is the housing, a frame or a barcode; around means
    /// inside the rectangle itself, since the upright box of a tilted LCD reaches over the serial
    /// number's center above it (IMG_1629 turned by 4° in a simulation).
    public static func displayWindow(among rectangles: [Quadrilateral], beside serial: Quadrilateral, aspectRatio: Double) -> Quadrilateral? {
        let serialFrame = TextFrame(serial, aspectRatio: aspectRatio)
        let serialBox = serialFrame.box(of: serial, aspectRatio: aspectRatio)
        var nearest: (window: Quadrilateral, gap: Double, distance: Double)?
        for rectangle in rectangles {
            let window = aligned(rectangle, with: serial, aspectRatio: aspectRatio)
            let frame = TextFrame(window, aspectRatio: aspectRatio)
            guard (1.5...8).contains(frame.length / frame.height), frame.height >= 1.25 * serialFrame.height, !frame.contains(serialFrame.center) else { continue }
            let windowBox = serialFrame.box(of: window, aspectRatio: aspectRatio)
            let along = gap(between: serialBox.along, and: windowBox.along)
            let across = gap(between: serialBox.across, and: windowBox.across)
            let gap = (along * along + across * across).squareRoot()
            let offset = DisplayLocation(serial: serial, display: window, aspectRatio: aspectRatio)
            let distance = (offset.along * offset.along + offset.across * offset.across).squareRoot()
            if gap <= 1.5, (gap, distance) < (nearest?.gap ?? .infinity, nearest?.distance ?? .infinity) {
                nearest = (window, gap, distance)
            }
        }
        return nearest?.window
    }

    /// How far apart two ranges lie, 0 where they overlap or touch.
    private static func gap(between lhs: ClosedRange<Double>, and rhs: ClosedRange<Double>) -> Double {
        max(0, rhs.lowerBound - lhs.upperBound, lhs.lowerBound - rhs.upperBound)
    }

    /// `rectangle` with its corners relabeled by quarter turns until its bottom edge runs most like
    /// `serial`'s: Vision reports a rectangle's corners as the photo stands, not as the meter reads.
    private static func aligned(_ rectangle: Quadrilateral, with serial: Quadrilateral, aspectRatio: Double) -> Quadrilateral {
        let baseline = TextFrame(serial, aspectRatio: aspectRatio).baseline
        var turns = [rectangle]
        for _ in 0..<3 {
            let last = turns[turns.count - 1]
            turns.append(Quadrilateral(topLeft: last.bottomLeft, topRight: last.topLeft, bottomRight: last.topRight, bottomLeft: last.bottomRight))
        }
        let alignment = { (turn: Quadrilateral) -> Double in TextFrame(turn, aspectRatio: aspectRatio).baseline.dot(baseline) }
        return turns.max { alignment($0) < alignment($1) } ?? rectangle
    }

    /// The part of the photo to read the display from where its window is known: `window` grown by
    /// 15 % on every side, its corners in the reading direction of `serial`.
    public static func region(around window: Quadrilateral, from serial: Quadrilateral, aspectRatio: Double) -> Quadrilateral {
        region(around: window, from: serial, aspectRatio: aspectRatio, leadingExtension: 0)
    }

    /// The part of the photo to ask for the register code where the display's window is known:
    /// ``region(around:from:aspectRatio:)`` reaching 4 of the serial number's text heights further on
    /// the side where reading starts, as ``registerRegion(from:layout:aspectRatio:)`` does.
    public static func registerRegion(around window: Quadrilateral, from serial: Quadrilateral, aspectRatio: Double) -> Quadrilateral {
        region(around: window, from: serial, aspectRatio: aspectRatio, leadingExtension: 4)
    }

    private static func region(around window: Quadrilateral, from serial: Quadrilateral, aspectRatio: Double, leadingExtension: Double) -> Quadrilateral {
        var location = DisplayLocation(serial: serial, display: window, aspectRatio: aspectRatio)
        // Moved back by half the extension, so the trailing edge stays where the window's is.
        location.along -= leadingExtension / 2
        return location.rectangle(from: serial, length: location.length * 1.3 + leadingExtension, height: location.size * 1.3, aspectRatio: aspectRatio)
    }

    /// The whole photo with its corners in the reading direction of `line`, to the nearest quarter turn.
    ///
    /// A photo of a meter mounted on its side still shows which way is up: the serial number's text.
    public static func wholePhoto(readingLike line: Quadrilateral, aspectRatio: Double) -> Quadrilateral {
        let upward = TextFrame(line, aspectRatio: aspectRatio).upward
        let (bottomLeft, bottomRight, topRight, topLeft) = (CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1))
        if abs(upward.y) >= abs(upward.x) {
            return upward.y >= 0
                ? Quadrilateral(topLeft: topLeft, topRight: topRight, bottomRight: bottomRight, bottomLeft: bottomLeft)
                : Quadrilateral(topLeft: bottomRight, topRight: bottomLeft, bottomRight: topLeft, bottomLeft: topRight)
        }
        return upward.x > 0
            ? Quadrilateral(topLeft: topRight, topRight: bottomRight, bottomRight: bottomLeft, bottomLeft: topLeft)
            : Quadrilateral(topLeft: bottomLeft, topRight: topLeft, bottomRight: topRight, bottomLeft: bottomRight)
    }

    /// How far `text` stands from the display's spot, in the serial number's text heights.
    public func distance(of text: Quadrilateral, from serial: Quadrilateral, aspectRatio: Double) -> Double {
        let measured = DisplayLocation(serial: serial, display: text, aspectRatio: aspectRatio)
        return ((measured.along - along) * (measured.along - along) + (measured.across - across) * (measured.across - across)).squareRoot()
    }

    /// The line to measure from, cut to the serial number's own characters: of the lines showing the
    /// number, those that are mostly the number first, then the one with the tallest text.
    ///
    /// The same rule on every photo keeps the learned spot consistent:
    /// - IMG_2183 of fotos-a shows `61948305` on the housing and on a taller paper label,
    ///   `Serien-Nr.: 61948305`, which IMG_4459 of the same meter lacks; the housing's line goes first
    /// - Vision reads `50864203 WaterStar M` as one line on IMG_4455, the number alone elsewhere; the
    ///   cut keeps the frame's center and length the number's
    ///
    /// Mostly is more than half of the line's letters and digits. The cut is proportional to them
    /// along the baseline, since letter widths differ only a little within one font. Spaces and
    /// punctuation get no share and shift it a little: `Serien-Nr.: 61948305` starts the cut at 8/16
    /// of the width, while the number starts at character 12 of 20; that line ranks second anyway.
    /// Geometries stored before the cut (``ReadingPhoto/geometry``, candidates'
    /// ``PhotoCandidate/ReadValue/geometry``) keep the whole line; the median over a device's samples
    /// absorbs them, and a number that stands alone on its line measures the same either way.
    public static func serialLine(in texts: [RecognizedText], serialNumber: String, aspectRatio: Double) -> RecognizedText? {
        let matches = texts.compactMap { text -> (text: RecognizedText, isMostlyNumber: Bool, height: Double)? in
            guard let range = SerialNumber.range(of: serialNumber, in: text.string) else { return nil }
            let characters = SerialNumber.normalized(text.string).count
            let cut = range == 0..<characters ? text : text.cut(to: range, of: characters)
            return (cut, range.count * 2 > characters, TextFrame(text.quadrilateral, aspectRatio: aspectRatio).height)
        }
        return matches.max { ($0.isMostlyNumber ? 1 : 0, $0.height) < ($1.isMostlyNumber ? 1 : 0, $1.height) }?.text
    }

    /// A value's text line in one photo, measured from the serial number's as the scan measures it.
    public struct ValueLine: Hashable, Sendable {
        public var text: RecognizedText
        /// `nil` when no line shows one of the serial numbers.
        public var geometry: PhotoCandidate.ReadingGeometry?
    }

    /// The line that shows `value`: of the lines that stand in for it (``standsIn(for:reading:fit:layout:)``),
    /// those with the same value first, the one with the largest characters.
    ///
    /// `nil` when no line shows the value. `serialNumbers` are the device's printed numbers to measure
    /// from, the preferred first, and no piece of them counts, as for ``DisplayReader``; lines showing
    /// one of `knownNumbers` never count.
    public static func line(
        showing value: Int,
        in texts: [RecognizedText],
        layout: DisplayLayout,
        serialNumbers: [String],
        excluding knownNumbers: [String],
        aspectRatio: Double
    ) -> ValueLine? {
        let lines = DisplayReading.readings(in: texts, layout: layout, excluding: knownNumbers)
            .filter { line in standsIn(for: value, reading: line.reading, fit: line.fit, layout: layout) && !serialNumbers.contains { SerialNumber.isPart(line.rawDigits, of: $0) } }
        let exact = lines.filter { $0.reading.value == value }
        guard let line = (exact.isEmpty ? lines : exact).max(by: { $0.text.characterSize < $1.text.characterSize })?.text else { return nil }
        let serial = serialNumbers.lazy.compactMap { Self.serialLine(in: texts, serialNumber: $0, aspectRatio: aspectRatio) }.first
        return ValueLine(
            text: line,
            geometry: serial.map { PhotoCandidate.ReadingGeometry(serial: $0.quadrilateral, value: line.quadrilateral, aspectRatio: aspectRatio) }
        )
    }

    /// Where each device's display stands, from the candidates the user confirmed with the value the
    /// scan read, or one digit off: the line the scan measured was the display then.
    ///
    /// A confirmed reading of another device than the candidate's says nothing: the user moved the
    /// photo to another meter, whose serial number the scan never measured. `photoGeometries` are the
    /// ``ReadingPhoto/geometry`` values by reading, which reach every device the readings sync to;
    /// each reading counts once, its photo's geometry before its candidate's. A value compares on
    /// the display of its candidate's device (`scales`).
    public static func learned(
        from candidates: [PhotoCandidate],
        readings: [Reading],
        photoGeometries: [Reading.ID: PhotoCandidate.ReadingGeometry] = [:],
        scales: DisplayScales
    ) -> [MeterDevice.ID: DisplayLocation] {
        let readingsByPhoto = Dictionary(grouping: readings.filter { $0.photoCloudIdentifier != nil }) { $0.photoCloudIdentifier ?? "" }
        var samples: [Reading.ID: (deviceID: MeterDevice.ID, geometry: PhotoCandidate.ReadingGeometry)] = [:]
        for candidate in candidates where candidate.state == .confirmed {
            guard let deviceID = candidate.deviceID else { continue }
            let confirmed = (readingsByPhoto[candidate.photoCloudIdentifier] ?? []).filter { $0.deviceID == deviceID }
            let scale = scales[deviceID]
            for value in candidate.readValues {
                guard let geometry = value.geometry, let reading = confirmed.first(where: { showsSameDisplay(value.value, $0.value, scale: scale) }) else { continue }
                samples[reading.id] = (deviceID, geometry)
            }
        }
        for reading in readings {
            guard let geometry = photoGeometries[reading.id] else { continue }
            samples[reading.id] = (reading.deviceID, geometry)
        }
        return Dictionary(grouping: samples.values, by: \.deviceID).compactMapValues { samples in
            DisplayLocation(median: samples.map { DisplayLocation(serial: $0.geometry.serial, display: $0.geometry.value, aspectRatio: $0.geometry.aspectRatio) })
        }
    }

    /// Every device's spot as the scan learns it now, from the database; reads no image.
    public static func learned(in db: Database, readings: [Reading]) throws -> [MeterDevice.ID: DisplayLocation] {
        learned(
            from: try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.confirmed) }.fetchAll(db),
            readings: readings,
            photoGeometries: try ReadingPhoto.learnedGeometries(db),
            scales: try DisplayScales.fetch(db)
        )
    }

    /// The devices whose spot `current` learned, moved or lost against `known`.
    public static func changedDevices(from known: [MeterDevice.ID: DisplayLocation], to current: [MeterDevice.ID: DisplayLocation]) -> Set<MeterDevice.ID> {
        Set(known.keys).union(current.keys).filter { known[$0] != current[$0] }
    }

    /// Whether a proposed and a confirmed value differ in one whole display unit's digit at most: a
    /// misread drum, but the display's line all the same.
    public static func showsSameDisplay(_ proposed: Int, _ confirmed: Int, scale: DisplayScale) -> Bool {
        let proposed = String(proposed / scale.factor)
        let confirmed = String(confirmed / scale.factor)
        let width = max(proposed.count, confirmed.count)
        let padded = { (digits: String) in String(repeating: "0", count: width - digits.count) + digits }
        return zip(padded(proposed), padded(confirmed)).count { $0 != $1 } <= 1
    }

    /// Whether a text line that reads `reading` with `fit` shows the display of the confirmed `value`:
    /// a line that read every digit or the fraction, with the same whole units, one of their digits off
    /// at most, a misread drum on a running counter; below one display unit only a line of every digit
    /// with the same value.
    ///
    /// A line with a dropped `1`, `.extraOne` or `.dividers`, counts by the digits left: the 6HTL
    /// water meter's `100294m` reads every digit of 00294, and IMG_9150's `010101519171613` every one
    /// of 00059.763, the sample that holds the water meter 4017093105's spot in place. The reader's
    /// value line and ``line(showing:in:layout:serialNumbers:excluding:aspectRatio:)`` share this
    /// rule, so the app learns the spots calibrate measures.
    static func standsIn(for value: Int, reading: DisplayReading, fit: DisplayReading.Fit, layout: DisplayLayout) -> Bool {
        let readsEveryDigit: Bool
        let readsFraction: Bool
        switch fit {
        case .complete:
            (readsEveryDigit, readsFraction) = (true, true)

        case .partialFraction:
            (readsEveryDigit, readsFraction) = (false, true)

        case .extraOne, .dividers:
            readsEveryDigit = reading.digits.count == layout.integerDigits + layout.fractionDigits
            readsFraction = reading.digits.count > layout.integerDigits || layout.fractionDigits == 0

        // A line of the whole units alone shows none of the fraction: it passes for any value with those
        // units, and a stray `0` is the exact value of 0.000 (IMG_1630, IMG_1719 of fotos-a).
        // Without a fraction the whole units are every digit: `00294,5` on 5 + 0.
        case .wholeOnly:
            (readsEveryDigit, readsFraction) = (layout.fractionDigits == 0, layout.fractionDigits == 0)

        case .leadingZeros, .truncated:
            return false
        }
        guard readsEveryDigit || readsFraction else { return false }
        // Below one unit every small number on a type label is one unit off: on fotos-a the
        // marking `110`, read as 1.10, taught a WaterStar M a spot off its display, and a pipe label's
        // `-00` on IMG_1719, short of digits, was the exact value of 0.000.
        guard value / layout.scale.factor != 0 else { return readsEveryDigit && reading.value == value }
        return showsSameDisplay(reading.value, value, scale: layout.scale)
    }

    private func rectangle(from serial: Quadrilateral, length: Double, height: Double, aspectRatio: Double) -> Quadrilateral {
        let frame = TextFrame(serial, aspectRatio: aspectRatio)
        let center = frame.center + frame.baseline * (along * frame.height) + frame.upward * (across * frame.height)
        let halfLength = frame.baseline * (length * frame.height / 2)
        let halfHeight = frame.upward * (height * frame.height / 2)
        return Quadrilateral(
            topLeft: (center - halfLength + halfHeight).normalized(aspectRatio),
            topRight: (center + halfLength + halfHeight).normalized(aspectRatio),
            bottomRight: (center + halfLength - halfHeight).normalized(aspectRatio),
            bottomLeft: (center - halfLength - halfHeight).normalized(aspectRatio)
        )
    }
}

/// A text line in isotropic units, the photo's height being 1: normalized x runs over the width.
private struct TextFrame {
    var center: SIMD2<Double>
    /// The unit vector along the baseline, in reading direction.
    var baseline: SIMD2<Double>
    /// The unit vector towards the top of the text.
    var upward: SIMD2<Double>
    var height: Double
    var length: Double

    init(_ quadrilateral: Quadrilateral, aspectRatio: Double) {
        let scale = SIMD2(aspectRatio, 1)
        let topLeft = SIMD2(quadrilateral.topLeft) * scale
        let topRight = SIMD2(quadrilateral.topRight) * scale
        let bottomRight = SIMD2(quadrilateral.bottomRight) * scale
        let bottomLeft = SIMD2(quadrilateral.bottomLeft) * scale
        center = (topLeft + topRight + bottomRight + bottomLeft) / 4
        let bottom = bottomRight - bottomLeft
        length = bottom.magnitude
        baseline = length > 0 ? bottom / length : SIMD2(1, 0)
        upward = SIMD2(-baseline.y, baseline.x)
        // Measured square to the baseline and averaged over both ends, so a slanted box stays honest.
        let measured = (((topLeft - bottomLeft) * upward).sum() + ((topRight - bottomRight) * upward).sum()) / 2
        height = max(abs(measured), .ulpOfOne)
    }

    /// Whether `point`, in isotropic units, lies inside the line's own rectangle.
    func contains(_ point: SIMD2<Double>) -> Bool {
        let offset = point - center
        return abs(offset.dot(baseline)) <= length / 2 && abs(offset.dot(upward)) <= height / 2
    }

    /// The box around `quadrilateral`'s corners in this frame, along and across the baseline from
    /// its center, in its text heights.
    func box(of quadrilateral: Quadrilateral, aspectRatio: Double) -> (along: ClosedRange<Double>, across: ClosedRange<Double>) {
        let scale = SIMD2(aspectRatio, 1)
        let offsets = [quadrilateral.topLeft, quadrilateral.topRight, quadrilateral.bottomRight, quadrilateral.bottomLeft]
            .map { SIMD2($0) * scale - center }
        let along = offsets.map { $0.dot(baseline) / height }
        let across = offsets.map { $0.dot(upward) / height }
        return ((along.min() ?? 0)...(along.max() ?? 0), (across.min() ?? 0)...(across.max() ?? 0))
    }
}

extension Quadrilateral {
    /// Whether every corner of `other` lies inside this rectangle, measured along and across its own
    /// baseline: the upright box of a tilted rectangle reaches past its corners.
    func contains(_ other: Quadrilateral, aspectRatio: Double) -> Bool {
        let frame = TextFrame(self, aspectRatio: aspectRatio)
        let scale = SIMD2(aspectRatio, 1)
        return [other.topLeft, other.topRight, other.bottomRight, other.bottomLeft].allSatisfy { frame.contains(SIMD2($0) * scale) }
    }
}

extension RecognizedText {
    /// The line cut along its baseline to the characters `range` of its `count` letters and digits.
    fileprivate func cut(to range: Range<Int>, of count: Int) -> RecognizedText {
        let start = Double(range.lowerBound) / Double(count)
        let end = Double(range.upperBound) / Double(count)
        func point(_ from: CGPoint, _ to: CGPoint, _ fraction: Double) -> CGPoint {
            CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
        }
        let corners = quadrilateral
        let cut = Quadrilateral(
            topLeft: point(corners.topLeft, corners.topRight, start),
            topRight: point(corners.topLeft, corners.topRight, end),
            bottomRight: point(corners.bottomLeft, corners.bottomRight, end),
            bottomLeft: point(corners.bottomLeft, corners.bottomRight, start)
        )
        return RecognizedText(string: string, confidence: confidence, boundingBox: cut.boundingBox, quadrilateral: cut)
    }
}

extension SIMD2 where Scalar == Double {
    fileprivate init(_ point: CGPoint) {
        self.init(Double(point.x), Double(point.y))
    }

    fileprivate var magnitude: Double {
        (self * self).sum().squareRoot()
    }

    fileprivate func dot(_ other: Self) -> Double {
        (self * other).sum()
    }

    fileprivate func normalized(_ aspectRatio: Double) -> CGPoint {
        CGPoint(x: x / aspectRatio, y: y)
    }
}
