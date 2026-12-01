import CoreGraphics
import Foundation
import Logging

enum DisplayReaderLog {
    @TaskLocal static var logger = Logger(label: "DisplayReader")
}

/// Reads the value a photo's display shows (ADR-004): text recognition's lines, up to two answers of
/// the language model on the display's region, and ``ReadingSelection``'s choice among them.
///
/// The region is where ``DisplayLocation`` expects the display. Before the device has one, it is the
/// display's window Vision detects beside the serial number, unless the largest text line that can
/// be the display read the counter beyond it; else it lies around that line, else it is the whole
/// photo: read around the line or the whole photo without spot and history, 66 instead of 36 of the
/// 114 example photos came out right (2026-10-06).
/// The model is asked a second time, in the other ``DisplayReadingStyle``, only when its
/// first answer misses digits or does not fit the history: on the example photos that saved two
/// thirds of the second questions and moved the result by one reading at most (2026-09-27).
struct DisplayReader {
    var recognizer: MeterRecognizer
    var weights = ReadingSelection.Weights.calibrated

    /// What the reader made of one photo for one register.
    struct Decision: Sendable {
        /// The proposal; `nil` when nothing fits the display.
        var chosen: ReadingCandidate?
        /// Every candidate: the text lines, then the model's answers.
        var candidates: [ReadingCandidate]
        /// The serial number's characters and the text line that stands in for the chosen value, for
        /// learning; `nil` where no line does, the chosen one included.
        ///
        /// Never the display's window: the spot reads its height as the digits' text height, and a spot
        /// learned from IMG_1629's window spans 1.7 photo widths. A meter whose display only the model
        /// reads therefore takes the window path on every photo, as calibrate measures it.
        var geometry: PhotoCandidate.ReadingGeometry?
        /// The register code the photo shows, such as `1.8.0`: text recognition's, else the
        /// model's where it was asked, else the one the history names; `nil` without one.
        var register: String?
        /// The position, among the registers the photo may show, of the one register the chosen
        /// value fits by history while the photo shows no code; `nil` where a code was read or the
        /// history does not decide.
        var historyRegister: Int?
        /// The histories the candidates were judged by: the read register's alone where one name is its code.
        var histories: [[Reading]]
        /// The language model's raw answers, in the order asked.
        var modelAnswers: [String] = []
        /// Whether a question for the counter threw, as when the model is rate-limited, rather than
        /// finding no model; a thrown register question does not count.
        var modelFailed = false
        /// The language model's raw answer to the register question; `nil` where it was not asked or failed.
        var registerAnswer: String?
        /// Where the model was asked for the counter, for calibrate's details: `spot`, `window`, `line`
        /// or `whole`, with ` then whole` after the retry on the whole photo; `nil` where it was not asked.
        var lookedAt: String?
    }

    /// `serialNumbers` are the device's printed numbers to measure from, the preferred first, and
    /// no piece of them is a reading; `histories` the readings of each register the photo may show,
    /// see ``ReadingSelection``. `rectangles` are the ones Vision detected on `image`, among which
    /// ``DisplayLocation/displayWindow(among:beside:aspectRatio:)`` finds the display's window where
    /// `location` places no region in the photo; callers pass them only without a `location`.
    ///
    /// `registerNames` name those registers in the same order. Once the photo's register code is
    /// known, the register named exactly by it judges alone; in the app that is only a register the
    /// user named by its code, never one named "Bezug". Text recognition's code judges the model's
    /// answers already. With `asksRegister`, for a device with several registers, the model is
    /// asked for a code the text lines lack, on the region it read the counter in reaching further
    /// back (``DisplayLocation/registerRegion(from:layout:aspectRatio:)``), but only for a value to
    /// file and while no question to it threw. Text recognition's code goes first, since it is read
    /// off the pixels; whether the model should overrule it is not measured. Where nobody read a
    /// code, the one register the chosen value does not run against names it, if its name is a code.
    func read(
        image: Data,
        texts: [RecognizedText],
        rectangles: [Quadrilateral] = [],
        layout: DisplayLayout,
        serialNumbers: [String],
        excluding knownNumbers: [String],
        location: DisplayLocation?,
        histories: [[Reading]],
        registerNames: [String] = [],
        asksRegister: Bool = false,
        deviceID: MeterDevice.ID,
        readAt: Date
    ) async throws -> Decision {
        let aspectRatio = image.jpegAspectRatio
        let serialLine = aspectRatio.flatMap { aspectRatio in
            serialNumbers.lazy.compactMap { DisplayLocation.serialLine(in: texts, serialNumber: $0, aspectRatio: aspectRatio) }.first
        }
        var spot: Spot?
        if let location, let serialLine, let aspectRatio {
            spot = Spot(location: location, serial: serialLine.quadrilateral, aspectRatio: aspectRatio)
        }

        // Only a piece of the device's own number goes: on IMG_5802 of fotos-b the heat
        // meter's counter `3846` is the end of another meter's number.
        let lines = DisplayReading.readings(in: texts, layout: layout, excluding: knownNumbers)
            .filter { line in !serialNumbers.contains { SerialNumber.isPart(line.rawDigits, of: $0) } }
        var candidates = lines.map { located in
            ReadingCandidate(
                reading: located.reading,
                fit: located.fit,
                source: .text,
                quadrilateral: located.text.quadrilateral,
                boundingBox: located.text.boundingBox,
                characterSize: located.text.characterSize,
                distanceFromSpot: spot?.distance(of: located.text.quadrilateral),
                rawDigits: located.rawDigits
            )
        }
        // Where the model looks, the first that applies:
        // - the learned display spot, unless it falls outside the photo
        // - before the device has a spot, the display's window beside the serial number: text recognition
        //   misses the LCD's digits on 7 of the 11 photos of fotos-a, Vision finds IMG_1629's window
        // - around the largest line that can be the display, also where it read the counter beyond the window
        // - the whole photo, turned upright by the serial number's text where one was read
        // The register question looks at the same place, reaching back to where an LCD shows the code.
        var region = spot?.region(for: layout)
        var registerRegion = region == nil ? nil : spot?.registerRegion(for: layout)
        var looked = region == nil ? nil : spot.map { Looked(place: $0.display, box: $0.displayBox) }
        var lookedAt = region == nil ? nil : "spot"
        let wholePhoto = serialLine.flatMap { serialLine in aspectRatio.map { DisplayLocation.wholePhoto(readingLike: serialLine.quadrilateral, aspectRatio: $0) } }
        // A counter is the largest print on a meter: a smaller line is a hotline, a code or a year.
        let displayLine = lines.map(\.text).filter { $0.characterSize >= (serialLine?.characterSize ?? 0) }.max { $0.characterSize < $1.characterSize }
        // Every whole unit's digit, and five digits or all of a shorter display: the Elster gas meter's
        // black drums alone, `43749` on 5 + 3, on 23 of 53 photos of messungen; `9500` of a 1 + 3 LCD;
        // not a type label's `0102` on 2 + 3. On 1 + 3 the threshold is all four digits, so `0102` counts:
        // only the size rule above keeps it out, smaller than the serial number on the WaterStar M 50864203.
        let counterDigits = max(layout.integerDigits, min(5, layout.integerDigits + layout.fractionDigits))
        let displayLineReadCounter = displayLine.map { line in
            (lines.filter { $0.text == line }.map(\.rawDigits.count).max() ?? 0) >= counterDigits
        } ?? false
        // In a window or around a line that is no display after all the model reads no counter.
        var mayMissCounter = false
        if region == nil, let serialLine, let aspectRatio,
            let window = DisplayLocation.displayWindow(among: rectangles, beside: serialLine.quadrilateral, aspectRatio: aspectRatio) {
            let aroundWindow = DisplayLocation.region(around: window, from: serialLine.quadrilateral, aspectRatio: aspectRatio)
            // A counter text recognition read beyond the window outranks it: on the gas meter of messungen
            // the rectangle frames the red drums alone, and the model answers `359.09` for 43749.359.
            let isOutranked = displayLineReadCounter && displayLine.map { !aroundWindow.contains($0.quadrilateral, aspectRatio: aspectRatio) } == true
            if !isOutranked {
                region = aroundWindow
                registerRegion = DisplayLocation.registerRegion(around: window, from: serialLine.quadrilateral, aspectRatio: aspectRatio)
                looked = Looked(place: window, box: window.boundingBox)
                lookedAt = "window"
                mayMissCounter = true
            }
        }
        if region == nil, let aspectRatio, let line = displayLine?.quadrilateral {
            let aroundLine = DisplayLocation(serial: line, display: line, aspectRatio: aspectRatio)
            region = aroundLine.region(from: line, layout: layout, aspectRatio: aspectRatio)
            registerRegion = aroundLine.registerRegion(from: line, layout: layout, aspectRatio: aspectRatio)
            lookedAt = "line"
            mayMissCounter = true
        }
        if region == nil {
            region = wholePhoto
            registerRegion = wholePhoto
            lookedAt = "whole"
        }
        // Text recognition's code judges the model's first answer already: on IMG_5787 of
        // fotos-b the other register's history doubted the right `000000` and cost a question.
        var register = ObisCode.codes(in: texts).first
        var judging = Self.histories(histories, named: registerNames, showing: register)
        var modelAnswers: [String] = []
        var modelFailed = false
        func ask(_ region: Quadrilateral?, looked: Looked?) async throws -> [ReadingCandidate] {
            guard let first = try await answer(image: image, region: region, layout: layout, style: .wholeAndFraction, failed: &modelFailed) else { return [] }
            modelAnswers.append(first)
            var asked = modelCandidates(from: first, layout: layout, style: .wholeAndFraction, own: serialNumbers, excluding: knownNumbers, looked: looked)
            let confident = asked.first.map {
                ReadingSelection.isConfident(
                    $0,
                    among: candidates + asked,
                    histories: judging,
                    deviceID: deviceID,
                    readAt: readAt,
                    resolution: layout.resolution,
                    weights: weights
                )
            } ?? false
            if !confident, let second = try await answer(image: image, region: region, layout: layout, style: .digits, failed: &modelFailed) {
                modelAnswers.append(second)
                asked += modelCandidates(from: second, layout: layout, style: .digits, own: serialNumbers, excluding: knownNumbers, looked: looked)
            }
            return asked
        }
        var answered = try await ask(region, looked: looked)
        // Often it reads the serial number there instead.
        if mayMissCounter, answered.isEmpty, !modelAnswers.isEmpty {
            registerRegion = wholePhoto
            lookedAt = (lookedAt ?? "") + " then whole"
            answered = try await ask(wholePhoto, looked: nil)
        }
        candidates += answered

        // Each question is one more call to a model the system rate-limits in the background: none
        // without a value to file, and none once the model threw.
        var registerAnswer: String?
        if register == nil, asksRegister, !modelFailed, !candidates.isEmpty {
            registerAnswer = try await readRegister(image: image, region: registerRegion)
            register = registerAnswer.flatMap(ObisCode.code(in:))
            judging = Self.histories(histories, named: registerNames, showing: register)
        }
        var chosen = ReadingSelection.choose(candidates, histories: judging, deviceID: deviceID, readAt: readAt, resolution: layout.resolution, weights: weights)
        var historyRegister: Int?
        if register == nil, let value = chosen?.reading.value {
            historyRegister = Self.register(fitting: value, histories: histories, count: registerNames.count, deviceID: deviceID, readAt: readAt, resolution: layout.resolution)
            register = historyRegister.flatMap { ObisCode.code(in: registerNames[$0]) }
        }
        // The text line that saw the chosen value, one digit off at most, is where the display
        // stands; a spot's region or a window is only where the reader looked for it. A chosen line
        // that does not stand in keeps its own box for the review's zoom; the geometry comes from a
        // line that does, as for a model answer, so the app learns the spot calibrate measures.
        let valueLine = chosen.flatMap { chosen -> ReadingCandidate? in
            let standsIn = { (line: ReadingCandidate) in
                line.source == .text && DisplayLocation.standsIn(for: chosen.reading.value, reading: line.reading, fit: line.fit, layout: layout)
            }
            if standsIn(chosen) { return chosen }
            let lines = candidates.filter(standsIn)
            return lines.first { $0.reading.digits == chosen.reading.digits } ?? lines.max { ($0.characterSize ?? 0) < ($1.characterSize ?? 0) }
        }
        var geometry: PhotoCandidate.ReadingGeometry?
        if let valueLine {
            if chosen?.source != .text {
                chosen?.quadrilateral = valueLine.quadrilateral
                chosen?.boundingBox = valueLine.boundingBox
            }
            if let serialLine, let place = valueLine.quadrilateral, let aspectRatio {
                geometry = PhotoCandidate.ReadingGeometry(serial: serialLine.quadrilateral, value: place, aspectRatio: aspectRatio)
            }
        }
        return Decision(
            chosen: chosen,
            candidates: candidates,
            geometry: geometry,
            register: register,
            historyRegister: historyRegister,
            histories: judging,
            modelAnswers: modelAnswers,
            modelFailed: modelFailed,
            registerAnswer: registerAnswer,
            lookedAt: modelAnswers.isEmpty && !modelFailed ? nil : lookedAt
        )
    }

    /// The history of the register named `register` alone, where exactly one name is; all of them
    /// otherwise, also when `names` and `histories` differ in count.
    private static func histories(_ histories: [[Reading]], named names: [String], showing register: String?) -> [[Reading]] {
        guard let register, names.count == histories.count else { return histories }
        let matching = names.indices.filter { names[$0] == register }
        guard matching.count == 1, let index = matching.first else { return histories }
        return [histories[index]]
    }

    /// The position of the one register `value` does not run against, while it runs against every
    /// other's; a register whose history judges nothing counts as not run against. `nil` otherwise.
    ///
    /// A two-register LCD alternates `1.8.0` and `2.8.0`, and the feed-in register of a meter without
    /// solar stays at 0: on IMG_8562 of messungen the history alone tells them apart.
    private static func register(
        fitting value: Int,
        histories: [[Reading]],
        count: Int,
        deviceID: MeterDevice.ID,
        readAt: Date,
        resolution: Int
    ) -> Int? {
        guard count == histories.count, count > 1 else { return nil }
        let fitting = histories.indices.filter {
            !HistoryFit(value: value, readAt: readAt, deviceID: deviceID, history: histories[$0], resolution: resolution).violates
        }
        return fitting.count == 1 ? fitting.first : nil
    }

    /// The model's answer as candidates, without the known numbers, as for text lines.
    ///
    /// A piece of one of the device's `own` numbers goes before any reading is derived from it, so
    /// `27003846` never becomes `16001`.
    private func modelCandidates(
        from answer: String,
        layout: DisplayLayout,
        style: DisplayReadingStyle,
        own serialNumbers: [String],
        excluding knownNumbers: [String],
        looked: Looked?
    ) -> [ReadingCandidate] {
        guard !serialNumbers.contains(where: { SerialNumber.isPart(answer.filter(\.isNumber), of: $0) }) else { return [] }
        return DisplayReading.readings(inAnswer: answer, layout: layout)
            .filter { answer in !knownNumbers.contains { SerialNumber.distance(of: $0, in: answer.reading.digits) != nil } }
            .map { answer in
                ReadingCandidate(
                    reading: answer.reading,
                    fit: answer.fit,
                    source: .model(style),
                    quadrilateral: looked?.place,
                    boundingBox: looked?.box,
                    paddedZeros: answer.paddedZeros,
                    rawDigits: answer.rawDigits
                )
            }
    }

    /// The model's answer: `nil` where no model runs or it failed, which sets `failed`.
    private func answer(image: Data, region: Quadrilateral?, layout: DisplayLayout, style: DisplayReadingStyle, failed: inout Bool) async throws -> String? {
        do {
            return try await recognizer.readDisplay(image: image, region: region, layout: layout, style: style)
        } catch {
            try Task.checkCancellation()
            // The text lines still stand; a failing model costs only the better guess.
            DisplayReaderLog.logger.error("The language model read no display", error: error)
            failed = true
            return nil
        }
    }

    /// The model's register code, raw: `nil` where no model runs or it failed.
    ///
    /// A failure leaves ``Decision/modelFailed`` alone: the counter was read, and a guardrail that
    /// rejects this crop may reject it on every re-read, which would then never take the value.
    private func readRegister(image: Data, region: Quadrilateral?) async throws -> String? {
        do {
            return try await recognizer.readRegister(image: image, region: region)
        } catch {
            try Task.checkCancellation()
            // The value stands without its register; the user picks one in the review.
            DisplayReaderLog.logger.error("The language model read no register code", error: error)
            return nil
        }
    }
}

/// Where the model's answers stand: the display a spot expects, or the window.
private struct Looked {
    var place: Quadrilateral
    var box: CGRect?
}

/// Where the reader expects the display in this photo.
private struct Spot {
    var location: DisplayLocation
    var serial: Quadrilateral
    var aspectRatio: Double

    var display: Quadrilateral {
        location.display(from: serial, aspectRatio: aspectRatio)
    }

    /// The expected display's box inside the photo, for the review to zoom to; `nil` outside it.
    var displayBox: CGRect? {
        let box = display.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return box.isNull || box.isEmpty ? nil : box
    }

    /// `nil` when the region lies wholly outside the photo.
    func region(for layout: DisplayLayout) -> Quadrilateral? {
        let region = location.region(from: serial, layout: layout, aspectRatio: aspectRatio)
        let inside = region.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return inside.isNull || inside.isEmpty ? nil : region
    }

    func registerRegion(for layout: DisplayLayout) -> Quadrilateral {
        location.registerRegion(from: serial, layout: layout, aspectRatio: aspectRatio)
    }

    func distance(of text: Quadrilateral) -> Double {
        location.distance(of: text, from: serial, aspectRatio: aspectRatio)
    }
}

extension MeterRecognizer {
    /// The rectangles Vision detects in `image`, none where the request threw: a window is a hint, and
    /// the text lines read the display without one.
    func rectanglesOrNone(in image: Data) async throws -> [Quadrilateral] {
        do {
            return try await rectangles(image: image)
        } catch {
            try Task.checkCancellation()
            DisplayReaderLog.logger.error("Vision detected no rectangles", error: error)
            return []
        }
    }
}

extension Data {
    /// Width over height of the JPEG these bytes hold, read from its header; `nil` for anything else.
    ///
    /// The scan's images are the JPEGs `PhotoLibraryClient.image` encodes, orientation applied.
    public var jpegAspectRatio: Double? {
        guard
            let provider = CGDataProvider(data: self as CFData),
            let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
            image.height > 0
        else { return nil }
        return Double(image.width) / Double(image.height)
    }
}
