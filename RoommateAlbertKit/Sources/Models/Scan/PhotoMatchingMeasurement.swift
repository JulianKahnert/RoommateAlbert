import Dependencies
import Foundation
import SQLiteData

/// Measures each stage of the pipeline on labeled example photos, through the same ports and
/// sizes as ``PhotoScan``; `roommate-albert calibrate` and the example-photo evaluation share it.
public struct PhotoMatchingMeasurement: Sendable {
    public var configuration: PhotoScan.Configuration
    /// Reads every value without learned display spot and without history, as the first search
    /// for a new meter does; ``PhotoScan/reread(devices:excluding:)`` wins the difference back.
    public var isColdStart = false

    @Dependency(PhotoLibraryClient.self) private var photoLibrary
    @Dependency(MeterRecognizer.self) private var recognizer
    @Dependency(\.defaultDatabase) private var database
    @Dependency(\.uuid) private var uuid

    public init(configuration: PhotoScan.Configuration = .calibrated) {
        self.configuration = configuration
    }

    /// Feature print, text, barcodes and rectangles of every labeled photo that shows a meter, in
    /// label order; a failing rectangle request leaves the photo without rectangles.
    ///
    /// Only rows with a serial count; labels whose file is not in the library are skipped.
    public func observe(_ labels: [GroundTruthLabel]) async throws -> [ObservedPhoto] {
        let capturedAt = Dictionary(
            try await photoLibrary.assets(since: nil).map { ($0.localIdentifier, $0.capturedAt) },
            uniquingKeysWith: { first, _ in first }
        )
        let wanted = labels.compactMap { label -> (GroundTruthLabel, String, Date?)? in
            guard let serial = label.serial, let captured = capturedAt[label.file] else {
                return nil
            }
            return (label, serial, captured)
        }
        return try await withThrowingTaskGroup(of: (Int, ObservedPhoto).self) { group in
            var pending = wanted.enumerated().makeIterator()
            func addNext() {
                guard let (index, (label, serial, captured)) = pending.next() else { return }
                group.addTask { (index, try await observe(label, serial: serial, capturedAt: captured)) }
            }
            for _ in 0..<max(1, configuration.maximumConcurrentPhotos) {
                addNext()
            }
            var observed: [(Int, ObservedPhoto)] = []
            while let result = try await group.next() {
                observed.append(result)
                addNext()
            }
            return observed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func observe(_ label: GroundTruthLabel, serial: String, capturedAt: Date?) async throws -> ObservedPhoto {
        let small = try await photoLibrary.image(localIdentifier: label.file, maxPixelSize: configuration.featurePrintPixelSize)
        let large = try await photoLibrary.image(localIdentifier: label.file, maxPixelSize: configuration.recognitionPixelSize)
        async let texts = recognizer.text(image: large)
        async let barcodes = recognizer.barcodes(image: large)
        async let rectangles = recognizer.rectanglesOrNone(in: large)
        return ObservedPhoto(
            label: label,
            serial: serial,
            capturedAt: capturedAt,
            featurePrint: try await recognizer.featurePrint(image: small),
            texts: try await texts,
            barcodes: try await barcodes,
            aspectRatio: large.jpegAspectRatio,
            rectangles: try await rectangles
        )
    }

    /// The distance of every pair of photos, except two copies of one shot (same capture time).
    public func pairs(_ photos: [ObservedPhoto]) async throws -> [PhotoPair] {
        var pairs: [PhotoPair] = []
        for first in photos.indices {
            for second in photos.indices where second > first {
                guard photos[first].capturedAt == nil || photos[first].capturedAt != photos[second].capturedAt else { continue }
                let distance = try await recognizer.distance(lhs: photos[first].featurePrint, rhs: photos[second].featurePrint)
                pairs.append(PhotoPair(first: first, second: second, distance: distance, isSameMeter: photos[first].isSameMeter(as: photos[second])))
            }
        }
        return pairs
    }

    /// What the pipeline's stages make of each photo; the evaluation scores these per sample.
    ///
    /// Every stage is measured leave-one-out, so no photo teaches itself:
    /// - candidates: every other labeled shot is a reference image
    /// - new meter: whether the photo would ask about one, the nearest other shot within the
    ///   threshold deciding which device it looks like; and again with its own number hidden, its
    ///   own device as the lookalike, which shows whether anything else on it passes for a number
    /// - value: read like ``PhotoScan`` reads it; the display's spot is learned from the other photos
    ///   of the meter on which text recognition saw the labeled value, the history holds every other
    ///   legible labeled reading of the register at its capture date, copies of the same shot left
    ///   out; with ``isColdStart`` neither. The device's registers are the codes its labels name, as
    ///   the user would name them, so a code read on the photo narrows the history to its register
    ///
    /// `labels` are all rows of the labels file, for the history.
    public func outcomes(_ photos: [ObservedPhoto], pairs: [PhotoPair], labels: [GroundTruthLabel]) async throws -> [PhotoOutcome] {
        let serials = Dictionary(grouping: photos.map(\.serial), by: SerialNumber.normalized).keys.sorted()
        let devices = serials.enumerated().map { index, serial in
            // The widest display any label shows, as the user sets the device's digits: the LCD of
            // fotos-a blanks leading zeros, labeled `0004` and `12238` on one meter.
            let layouts = photos.filter { SerialNumber.normalized($0.serial) == serial }.compactMap(\.label.displayLayout)
            let layout = DisplayLayout(
                integerDigits: layouts.map(\.integerDigits).max() ?? 6,
                fractionDigits: layouts.map(\.fractionDigits).max() ?? 0,
                scale: .kilowattHours
            )
            return MeterDevice(
                id: UUID(index + 1),
                meterID: UUID(index + 1),
                serialNumber: serial,
                integerDigits: layout.integerDigits,
                fractionDigits: layout.fractionDigits,
                installedAt: .distantPast
            )
        }
        let knownNumbers = devices.compactMap(\.serialNumber)
        let capturedAt = Dictionary(
            try await photoLibrary.assets(since: nil).map { ($0.localIdentifier, $0.capturedAt) },
            uniquingKeysWith: { first, _ in first }
        )
        let history = labeledReadings(labels, capturedAt: capturedAt, devices: devices)
        let registerCodes = Dictionary(grouping: labels.compactMap { label in label.serial.map { (SerialNumber.normalized($0), label.register ?? "") } }, by: \.0)
            .mapValues { Set($0.map(\.1)).sorted() }
        let samples = photos.map { displaySample(on: $0, excluding: knownNumbers) }
        let reader = DisplayReader(recognizer: recognizer)

        return try await withThrowingTaskGroup(of: (Int, PhotoOutcome).self) { group in
            var pending = photos.indices.makeIterator()
            func addNext() {
                guard let index = pending.next() else { return }
                let photo = photos[index]
                let partners = pairs.filter { $0.first == index || $0.second == index }
                let location = isColdStart ? nil : DisplayLocation(median: photos.indices.filter { $0 != index && photos[$0].isSameMeter(as: photo) }.compactMap { samples[$0]?.location })
                let device = devices.first { $0.serialNumber == SerialNumber.normalized(photo.serial) }
                let nearest = partners.filter { $0.distance <= configuration.candidateThreshold }.min { $0.distance < $1.distance }
                let lookalike = nearest.flatMap { pair in
                    let other = photos[pair.first == index ? pair.second : pair.first]
                    return devices.first { $0.serialNumber == SerialNumber.normalized(other.serial) }
                }
                // A photo without capture date has no place in the history; the app never proposes one.
                let readings = isColdStart ? [] : photo.capturedAt.map { date in history.filter { $0.photo != photo.label.file && $0.reading.readAt != date } } ?? []
                group.addTask {
                    var outcome = PhotoOutcome(
                        file: photo.label.file,
                        ownMeterDistance: partners.filter(\.isSameMeter).map(\.distance).min(),
                        otherMeterDistance: partners.filter { !$0.isSameMeter }.map(\.distance).min()
                    )
                    outcome.expectedReading = photo.label.reading
                    outcome.meter = SerialNumber.normalized(photo.serial)
                    outcome.textLines = photo.texts.map { PhotoOutcome.TextLine(string: $0.string, characterSize: $0.characterSize) }
                    outcome.spot = location
                    outcome.displaySample = samples[index]?.location
                    outcome.displayLine = samples[index]?.line
                    if case let .device(_, serialNumber) = MeterIdentification.identify(texts: photo.texts, barcodes: photo.barcodes, devices: devices) {
                        outcome.serial = serialNumber
                    }
                    outcome.newDeviceNumbers = Self.newDeviceNumbers(photo.texts, photo.barcodes, devices: devices, lookalike: lookalike)
                    outcome.newDeviceNumbersWithoutOwnNumber = Self.newDeviceNumbers(
                        photo.texts.filter { SerialNumber.distance(of: photo.serial, in: $0.string) == nil },
                        photo.barcodes.filter { SerialNumber.normalized($0.payload) != SerialNumber.normalized(photo.serial) },
                        devices: devices,
                        lookalike: device
                    )
                    outcome.register = ObisCode.codes(in: photo.texts).first
                    // A photo with a labeled reading is read as the scan reads it, with the device's digits.
                    if photo.label.displayLayout != nil, let device {
                        // As the scan does: a meter with several registers is judged by each of them.
                        let own = readings.filter { $0.reading.deviceID == device.id }
                        let registers = registerCodes[device.serialNumber ?? ""] ?? [""]
                        let histories = registers.count > 1
                            ? registers.map { register in own.filter { $0.register == register }.map(\.reading) }
                            : [own.map(\.reading)]
                        // Every label shows kWh or m³, which read alike.
                        let layout = DisplayLayout(integerDigits: device.integerDigits, fractionDigits: device.fractionDigits, scale: .kilowattHours)
                        let decision = try await reader.read(
                            image: try await photoLibrary.image(localIdentifier: photo.label.file, maxPixelSize: configuration.recognitionPixelSize),
                            texts: photo.texts,
                            // As the scan asks Vision: only a read without a spot looks for the window.
                            rectangles: location == nil ? photo.rectangles : [],
                            layout: layout,
                            serialNumbers: [photo.serial],
                            excluding: knownNumbers,
                            location: location,
                            histories: histories,
                            registerNames: registers,
                            asksRegister: histories.count > 1,
                            deviceID: device.id,
                            readAt: photo.capturedAt ?? .distantPast
                        )
                        outcome.register = decision.register
                        outcome.reading = decision.chosen?.reading.digits
                        var seen: Set<String> = []
                        outcome.readingCandidates = decision.candidates.map(\.reading.digits).filter { seen.insert($0).inserted }
                        outcome.modelAnswers = decision.modelAnswers
                        outcome.modelRegion = decision.lookedAt
                        outcome.registerAnswer = decision.registerAnswer
                        let weights = reader.weights
                        let features = decision.candidates.map { candidate in
                            ReadingSelection.features(
                                of: candidate,
                                among: decision.candidates,
                                histories: decision.histories,
                                deviceID: device.id,
                                readAt: photo.capturedAt ?? .distantPast,
                                resolution: layout.resolution
                            )
                        }
                        let probabilities = weights.probabilities(features)
                        outcome.candidateFeatures = decision.candidates.indices.map { index in
                            let candidate = decision.candidates[index]
                            return CandidateFeatures(
                                digits: candidate.reading.digits,
                                features: features[index],
                                source: candidate.source.name,
                                fit: "\(candidate.fit)",
                                score: weights.score(features[index]),
                                probability: probabilities[index]
                            )
                        }
                    }
                    return (index, outcome)
                }
            }
            for _ in 0..<max(1, configuration.maximumConcurrentPhotos) {
                addNext()
            }
            var outcomes: [(Int, PhotoOutcome)] = []
            while let result = try await group.next() {
                outcomes.append(result)
                addNext()
            }
            return outcomes.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func newDeviceNumbers(_ texts: [RecognizedText], _ barcodes: [RecognizedBarcode], devices: [MeterDevice], lookalike: MeterDevice?) -> [String] {
        guard case let .newDevice(numbers) = MeterIdentification.identify(texts: texts, barcodes: barcodes, devices: devices, lookalike: lookalike) else {
            return []
        }
        return numbers
    }

    /// Every legible labeled reading with a capture date, as the history of its meter's device and register.
    private func labeledReadings(_ labels: [GroundTruthLabel], capturedAt: [String: Date?], devices: [MeterDevice]) -> [LabeledReading] {
        labels.compactMap { label in
            // A `?` drum counts as 0, a lower bound: IMG_8377's `39621.07?` ran IMG_8044's right
            // 39621.075 above it, taken minutes earlier.
            guard
                label.reading?.contains("?") != true,
                let serial = label.serial.map(SerialNumber.normalized),
                let device = devices.first(where: { $0.serialNumber == serial }),
                let captured = capturedAt[label.file],
                let date = captured,
                let value = label.value
            else { return nil }
            let register = label.register ?? ""
            let reading = Reading(id: UUID(), registerID: device.id, deviceID: device.id, value: value, readAt: date, source: .photo)
            return LabeledReading(photo: label.file, register: register, reading: reading)
        }
    }

    // What the app would learn once the user confirmed the photo: the labeled value's text line,
    // measured from the serial number's. A billing-date label has no value but shows the display all
    // the same: the WaterStar M of fotos-a, noted "B in display".
    private func displaySample(on photo: ObservedPhoto, excluding knownNumbers: [String]) -> (location: DisplayLocation, line: String)? {
        guard
            let layout = photo.label.displayLayout,
            let expected = photo.label.value ?? photo.label.shownValue,
            let aspectRatio = photo.aspectRatio,
            let line = DisplayLocation.line(
                showing: expected,
                in: photo.texts,
                layout: layout,
                serialNumbers: [photo.serial],
                excluding: knownNumbers,
                aspectRatio: aspectRatio
            ),
            let geometry = line.geometry
        else { return nil }
        return (DisplayLocation(serial: geometry.serial, display: geometry.value, aspectRatio: geometry.aspectRatio), line.text.string)
    }

    private struct LabeledReading: Sendable {
        var photo: String
        var register: String
        var reading: Reading
    }

    /// Seeds one meter, device, register set and reference image per labeled serial the database
    /// does not know yet, so `scan` has something to match; returns the files used as references.
    ///
    /// A stand-in for setting meters up in the app: the earliest photo of each serial becomes its
    /// reference, the device's display layout comes from the label's reading.
    public func enroll(_ labels: [GroundTruthLabel]) async throws -> [String] {
        let assets = try await photoLibrary.assets(since: nil)
        let files = Set(assets.map(\.localIdentifier))
        let capturedAt = Dictionary(
            assets.compactMap { asset in asset.capturedAt.map { (asset.localIdentifier, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let known = Set(try await database.read { db in try MeterDevice.all.fetchAll(db) }.compactMap { $0.serialNumber.map(SerialNumber.normalized) })
        let bySerial = Dictionary(grouping: labels.filter { files.contains($0.file) }) {
            $0.serial.map(SerialNumber.normalized) ?? ""
        }
        var references: [String] = []
        for (serial, serialLabels) in bySerial.sorted(by: { $0.key < $1.key }) where !serial.isEmpty && !known.contains(serial) {
            guard let first = serialLabels.min(by: { (capturedAt[$0.file] ?? .distantPast, $0.file) < (capturedAt[$1.file] ?? .distantPast, $1.file) }) else {
                continue
            }
            let image = try await photoLibrary.image(localIdentifier: first.file, maxPixelSize: configuration.featurePrintPixelSize)
            let featurePrint = try await recognizer.featurePrint(image: image)
            let enrollment = enrollment(serial: serial, labels: serialLabels, image: image, featurePrint: featurePrint, capturedAt: capturedAt[first.file])
            try await database.write { db in
                try db.seed {
                    enrollment.meter
                    enrollment.device
                    enrollment.registers
                    enrollment.reference
                }
            }
            references.append(first.file)
        }
        return references
    }

    private func enrollment(serial: String, labels: [GroundTruthLabel], image: Data, featurePrint: FeaturePrint, capturedAt: Date?) -> Enrollment {
        let codes = Set(labels.compactMap(\.register).filter { !$0.isEmpty }).sorted()
        let layout = labels.lazy.compactMap(\.displayLayout).first ?? DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours)
        // The kind does not steer matching; OBIS codes only ever appear on electricity meters.
        let meter = Meter(id: uuid(), name: "Enrolled \(serial)", kind: codes.isEmpty ? .coldWater : .electricity)
        let device = MeterDevice(
            id: uuid(),
            meterID: meter.id,
            serialNumber: serial,
            integerDigits: layout.integerDigits,
            fractionDigits: layout.fractionDigits,
            installedAt: .distantPast
        )
        let registers = (codes.isEmpty ? [nil] : codes.map(Optional.some)).map { code in
            Register(id: uuid(), meterID: meter.id, name: code ?? "Main", unit: codes.isEmpty ? .liter : .wattHour)
        }
        let reference = MeterReference(
            id: uuid(),
            deviceID: device.id,
            image: image,
            featurePrint: featurePrint.data,
            visionRevision: featurePrint.revision,
            capturedAt: capturedAt
        )
        return Enrollment(meter: meter, device: device, registers: registers, reference: reference)
    }

    private struct Enrollment {
        var meter: Meter
        var device: MeterDevice
        var registers: [Register]
        var reference: MeterReference
    }
}

/// What the recognizer saw on one labeled photo, computed once and scored by every stage.
public struct ObservedPhoto: Sendable {
    public var label: GroundTruthLabel
    /// The serial the label vouches for.
    public var serial: String
    public var capturedAt: Date?
    public var featurePrint: FeaturePrint
    public var texts: [RecognizedText]
    public var barcodes: [RecognizedBarcode]
    /// Width over height of the image text was read from; `nil` when it was no JPEG.
    public var aspectRatio: Double?
    /// The rectangles Vision detected on the image text was read from.
    public var rectangles: [Quadrilateral]

    public init(
        label: GroundTruthLabel,
        serial: String,
        capturedAt: Date?,
        featurePrint: FeaturePrint,
        texts: [RecognizedText],
        barcodes: [RecognizedBarcode],
        aspectRatio: Double? = nil,
        rectangles: [Quadrilateral] = []
    ) {
        self.label = label
        self.serial = serial
        self.capturedAt = capturedAt
        self.featurePrint = featurePrint
        self.texts = texts
        self.barcodes = barcodes
        self.aspectRatio = aspectRatio
        self.rectangles = rectangles
    }

    func isSameMeter(as other: Self) -> Bool {
        SerialNumber.normalized(serial) == SerialNumber.normalized(other.serial)
    }
}

/// Two labeled photos, by their index in the observed list, and their feature-print distance.
public struct PhotoPair: Hashable, Sendable {
    public var first: Int
    public var second: Int
    public var distance: Double
    public var isSameMeter: Bool

    public init(first: Int, second: Int, distance: Double, isSameMeter: Bool) {
        self.first = first
        self.second = second
        self.distance = distance
        self.isSameMeter = isSameMeter
    }
}

/// What the pipeline's stages read on one photo, next to the nearest distances of its candidates.
public struct PhotoOutcome: Codable, Hashable, Sendable {
    public var file: String
    /// The label's reading, so a dump scores its candidates without the labels file; `nil`
    /// without one, and in dumps written before the field existed.
    public var expectedReading: String?
    /// The normalized serial the label vouches for, which `fit` leaves out one meter at a time
    /// across several dumps; `nil` in dumps written before the field existed.
    public var meter: String?
    /// The identified serial, or nil when nothing decided it.
    ///
    /// Decided by ``MeterIdentification``.
    public var serial: String?
    public var register: String?
    /// The digits of the best display reading.
    public var reading: String?
    /// Every reading candidate, text lines first; shows whether a better choice would have found the value.
    public var readingCandidates: [String]
    /// The language model's raw answers, in the order asked; empty where no model runs.
    public var modelAnswers: [String] = []
    /// The language model's raw answer to the register question; `nil` where it was not asked or failed.
    public var registerAnswer: String?
    /// Where the model was asked for the counter, `DisplayReader.Decision.lookedAt`, also where the
    /// question threw; `nil` where it was not asked.
    public var modelRegion: String?
    /// Every reading candidate with the evidence ``ReadingSelection`` weighs, for fitting the
    /// weights and for calibrate's `--details` and `--dump`.
    public var candidateFeatures: [CandidateFeatures] = []
    /// The numbers the photo would ask about a new meter for; empty when it would not ask.
    public var newDeviceNumbers: [String] = []
    /// The same with its own number hidden, as glare hides it.
    public var newDeviceNumbersWithoutOwnNumber: [String] = []
    /// The nearest photo of the same meter, another shot.
    public var ownMeterDistance: Double?
    /// The nearest photo of another meter.
    public var otherMeterDistance: Double?
    /// Every line text recognition read on the photo, the source of the text candidates.
    public var textLines: [TextLine] = []
    /// The display spot the meter's other labeled photos teach, also on a photo that is not read; a
    /// photo with a labeled reading is read with it. `nil` in a cold start and where no other photo teaches one.
    public var spot: DisplayLocation?
    /// What this photo teaches about the spot: its labeled value's line measured from the serial
    /// number's; `nil` where no text line shows the value.
    public var displaySample: DisplayLocation?
    /// The text line `displaySample` was measured from.
    public var displayLine: String?

    /// One line text recognition read on the photo, for the calibration's details.
    public struct TextLine: Codable, Hashable, Sendable {
        public var string: String
        /// `RecognizedText.characterSize`, normalized like the box.
        public var characterSize: Double
    }

    public init(
        file: String,
        serial: String? = nil,
        register: String? = nil,
        reading: String? = nil,
        readingCandidates: [String] = [],
        ownMeterDistance: Double? = nil,
        otherMeterDistance: Double? = nil
    ) {
        self.file = file
        self.serial = serial
        self.register = register
        self.reading = reading
        self.readingCandidates = readingCandidates
        self.ownMeterDistance = ownMeterDistance
        self.otherMeterDistance = otherMeterDistance
    }

    /// Writes calibrate's `--dump`. A NaN in one feature must not throw away a ten-minute run, so
    /// non-finite numbers become the strings ``jsonDecoder`` reads back.
    public static var jsonEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    /// Reads what ``jsonEncoder`` wrote.
    public static var jsonDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }
}

private extension ReadingCandidate.Source {
    var name: String {
        switch self {
        case .text: return "text"
        case let .model(style): return "model.\(style)"
        }
    }
}
