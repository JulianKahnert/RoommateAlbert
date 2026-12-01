import Dependencies
import Foundation
import Logging
import SQLiteData

/// Where `PhotoScan` logs; a test binds a logger that records.
enum PhotoScanLog {
    @TaskLocal static var logger = Logger(label: "PhotoScan")
}

/// One pass of the photo pipeline over the library's photos no pass examined yet or changed since, newest first (ADR-003, ADR-004).
///
/// Per photo:
/// - prefilter: skip photos scanned before and unchanged since, screenshots, and photos taken far from every located meter
/// - candidates: feature-print distance to the reference images of the devices installed when the
///   photo was taken, for a device without any those of its meter's other devices; the closest
///   device within ``Configuration/candidateThreshold`` is the candidate
/// - identity: barcode or serial number, see ``MeterIdentification``; another number of the
///   candidate's shape makes a ``PhotoCandidate/Tier/newDevice`` candidate, read without its history
/// - register and value: the meter's only register (with several, the user picks one in the review)
///   and the display's value, read by ``DisplayReader`` from text recognition and the language model
///
/// Writes a ``ScannedAsset`` for every photo it examined and a ``PhotoCandidate`` for every photo
/// within the threshold that carries an EXIF capture date. A photo whose image or recognition throws
/// is counted in ``PhotoScanSummary/failedPhotos`` and left uncached, so the next pass tries it
/// again. The app runs it as an effect through ``PhotoScanClient``, the CLI directly.
public struct PhotoScan: Sendable {
    /// The pipeline's thresholds and sizes.
    ///
    /// ``calibrated`` is what the app ships.
    public struct Configuration: Hashable, Sendable {
        /// The largest feature-print distance at which a photo is a candidate for a device.
        public var candidateThreshold: Double
        /// The longer side, in pixels, of the image a feature print is computed from.
        public var featurePrintPixelSize: Int
        /// The longer side, in pixels, of the image text and barcodes are read from.
        public var recognitionPixelSize: Int
        /// Photos taken farther than this many meters from every meter with a location are skipped.
        public var maximumDistanceFromMeter: Double
        /// How many photos are examined at the same time.
        public var maximumConcurrentPhotos: Int

        public init(
            candidateThreshold: Double,
            featurePrintPixelSize: Int,
            recognitionPixelSize: Int,
            maximumDistanceFromMeter: Double,
            maximumConcurrentPhotos: Int
        ) {
            self.candidateThreshold = candidateThreshold
            self.featurePrintPixelSize = featurePrintPixelSize
            self.recognitionPixelSize = recognitionPixelSize
            self.maximumDistanceFromMeter = maximumDistanceFromMeter
            self.maximumConcurrentPhotos = maximumConcurrentPhotos
        }

        /// The values measured on the example photos, which the app ships.
        ///
        /// Measured with `roommate-albert calibrate` on 114 example photos of 4 meters, on a Mac,
        /// against proposed labels not yet confirmed (2026-09-26):
        /// - 256 px prints: best F2 over 6,441 photo pairs (0.968), ahead of 192, 384 and 512 px
        ///   (0.964, 0.961, 0.932); the threshold belongs to this size, the distances shrink with it
        /// - threshold 0.575: that best F2, at recall 0.977 and precision 0.934
        /// - 200 m: five times the farthest photo from its meter's median position (36 m)
        /// - 2,048 px: serials read equally at 1,024, 2,048 and 4,032 px; 2,048 keeps some margin
        public static let calibrated = Self(
            candidateThreshold: 0.575,
            featurePrintPixelSize: 256,
            recognitionPixelSize: 2_048,
            maximumDistanceFromMeter: 200,
            maximumConcurrentPhotos: 4
        )
    }

    public var configuration: Configuration

    @Dependency(\.continuousClock) private var clock
    @Dependency(PhotoLibraryClient.self) private var photoLibrary
    @Dependency(MeterRecognizer.self) private var recognizer
    @Dependency(\.defaultDatabase) private var database

    public init(configuration: Configuration = .calibrated) {
        self.configuration = configuration
    }

    /// Emits progress per examined photo and finishes with exactly one summary.
    ///
    /// The summary arrives as ``PhotoScanEvent/finished(_:)``.
    public func run() -> AsyncThrowingStream<PhotoScanEvent, any Error> {
        stream { progress in try await scan(progress: progress) }
    }

    /// Runs the pipeline over photos the user picked by hand, as ``PhotoScanClient/scanPhotos`` describes.
    ///
    /// Writes no ``ScannedAsset``: the library scan may look at the photo again and finds its candidate.
    public func run(pickedPhotos localIdentifiers: [String], fallbackMeterID: Meter.ID?) -> AsyncThrowingStream<PhotoScanEvent, any Error> {
        stream { progress in try await scan(picked: localIdentifiers, fallbackMeterID: fallbackMeterID, progress: progress) }
    }

    private func stream(
        _ body: @escaping @Sendable (_ progress: (PhotoScanProgress) -> Void) async throws -> PhotoScanSummary
    ) -> AsyncThrowingStream<PhotoScanEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
        let task = Task {
            do {
                let summary = try await body { continuation.yield(.progress($0)) }
                continuation.yield(.finished(summary))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func scan(progress: (PhotoScanProgress) -> Void) async throws -> PhotoScanSummary {
        let logger = PhotoScanLog.logger
        var loaded = try await database.read { db in try Catalog(db) }
        guard !loaded.references.isEmpty else {
            logger.info("No reference photos to search for")
            return PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
        }
        let library = try await photoLibrary.assets(since: nil)
        // Before the prefilter, so photos another device searched are skipped in this pass already.
        loaded.scannedAssets.merge(try await bestEffort("Taking over searched photos failed") { try await takeOverSearchedPhotos(in: library) } ?? [:]) { $1 }
        let catalog = loaded
        let photos = Self.prefilter(
            library,
            scanned: catalog.scannedAssets,
            meterLocations: catalog.meterLocations,
            maximumDistance: configuration.maximumDistanceFromMeter
        )
        logger.info("Searching photos", metadata: ["library": "\(library.count)", "queued": "\(photos.count)"])
        progress(PhotoScanProgress(processed: 0, total: photos.count))

        var processed = 0
        var summary = PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
        let duration: Duration
        do {
            duration = try await clock.measure {
                try await withThrowingTaskGroup(of: Outcome.self) { group in
                    var pending = photos.makeIterator()
                    for _ in 0..<max(1, configuration.maximumConcurrentPhotos) {
                        guard let photo = pending.next() else { break }
                        group.addTask { try await attempt(photo, in: catalog) }
                    }
                    while let outcome = try await group.next() {
                        switch outcome {
                        case let .examined(examination):
                            summary.scannedPhotos += 1
                            if try await record(examination) {
                                summary.newCandidates += 1
                            }

                        case let .withoutCaptureDate(examination):
                            summary.scannedPhotos += 1
                            summary.photosWithoutCaptureDate += 1
                            _ = try await record(examination)

                        case .waiting:
                            break

                        case .failed:
                            summary.failedPhotos += 1
                        }
                        processed += 1
                        progress(PhotoScanProgress(processed: processed, total: photos.count))
                        // A long pass shares its markers as it goes, one batch at a time, so the first search
                        // after an update does not stop at photo 200 to catch up the whole cache.
                        if processed.isMultiple(of: Self.markerBatchSize) {
                            try await bestEffort("Marking searched photos failed") { try await markSearchedPhotos(batches: 1) }
                        }
                        if let photo = pending.next() {
                            group.addTask { try await attempt(photo, in: catalog) }
                        }
                    }
                }
            }
            // After the pass, so its progress starts at once; it also catches up rows of earlier passes.
            try await bestEffort("Marking searched photos failed") { try await markSearchedPhotos() }
        } catch {
            if Task.isCancelled {
                logger.info("Stopped searching photos", metadata: ["processed": "\(processed)", "queued": "\(photos.count)"])
            }
            throw error
        }
        logger.info(
            "Searched photos",
            metadata: [
                "scannedPhotos": "\(summary.scannedPhotos)",
                "newCandidates": "\(summary.newCandidates)",
                "failedPhotos": "\(summary.failedPhotos)",
                "photosWithoutCaptureDate": "\(summary.photosWithoutCaptureDate)",
                "duration": "\(duration)"
            ]
        )
        return summary
    }

    /// What became of one photo in a pass.
    enum Outcome: Sendable {
        case examined(Examination)
        /// Looks like a meter but has no EXIF capture date; cached without a candidate.
        case withoutCaptureDate(Examination)
        /// A candidate without a cloud identifier yet; uncached, so the next pass tries again.
        case waiting
        /// Its image or recognition threw; uncached, so the next pass tries again.
        case failed
    }

    // One unreadable photo must not end the pass: uncached, it would end every later pass as well.
    func attempt(_ photo: PhotoAsset, in catalog: Catalog) async throws -> Outcome {
        do {
            return try await examine(photo, in: catalog)
        } catch {
            try Task.checkCancellation()
            PhotoScanLog.logger.error("Skipped a photo", error: error)
            return .failed
        }
    }

    /// The photos worth examining: new or changed, no screenshots, near a meter or of unknown place.
    static func prefilter(
        _ assets: [PhotoAsset],
        scanned: [String: Date?],
        meterLocations: [GeoCoordinate],
        maximumDistance: Double
    ) -> [PhotoAsset] {
        assets.filter { asset in
            guard !asset.isScreenshot else { return false }
            if let scannedVersion = scanned[asset.localIdentifier], isSameVersion(scannedVersion, asset.modifiedAt) {
                return false
            }
            guard let location = asset.location, !meterLocations.isEmpty else { return true }
            return meterLocations.contains { $0.distance(to: location) <= maximumDistance }
        }
    }

    // The database keeps milliseconds, a file system nanoseconds: equal within a second is unchanged.
    private static func isSameVersion(_ stored: Date?, _ current: Date?) -> Bool {
        guard let stored, let current else { return stored == nil && current == nil }
        return abs(stored.timeIntervalSince(current)) < 1
    }

    /// Everything the pipeline decides about one photo, before anything is written.
    struct Examination: Sendable {
        var localIdentifier: String
        var modifiedAt: Date?
        var featurePrint: FeaturePrint
        var proposal: Proposal?
    }

    /// The candidate a photo becomes, as a value that may leave its child task.
    ///
    /// A `PhotoCandidate.Draft` is not `Sendable`.
    struct Proposal: Sendable {
        var photoCloudIdentifier: String
        var capturedAt: Date
        var deviceID: MeterDevice.ID?
        var distance: Double?
        var readSerialNumber: String?
        var readValues: [PhotoCandidate.ReadValue] = []
        var tier: PhotoCandidate.Tier
    }

    private func examine(_ photo: PhotoAsset, in catalog: Catalog) async throws -> Outcome {
        let featurePrint = try await recognizer.featurePrint(
            image: photoLibrary.image(localIdentifier: photo.localIdentifier, maxPixelSize: configuration.featurePrintPixelSize)
        )
        var examination = Examination(localIdentifier: photo.localIdentifier, modifiedAt: photo.modifiedAt, featurePrint: featurePrint)
        let distances = try await distances(of: featurePrint, in: catalog)
        // Text recognition renders the photo at 2,048 px, which may need iCloud; only a photo that looks like a meter pays for that.
        guard distances.values.contains(where: { $0 <= configuration.candidateThreshold }) else { return .examined(examination) }
        guard let capturedAt = try await photoLibrary.captureDate(localIdentifier: photo.localIdentifier) else {
            return .withoutCaptureDate(examination)
        }
        let devices = catalog.devices(installedAt: capturedAt)
        guard let closestDevice = closestDevice(among: devices, distances: distances) else { return .examined(examination) }

        // Asked one by one only for a candidate: PhotoKit's mapping is expensive; the cache rows'
        // markers map in batches. Without one there is nothing a candidate could point to.
        guard let cloudIdentifier = try await photoLibrary.cloudIdentifier(localIdentifier: photo.localIdentifier) else {
            return .waiting
        }
        examination.proposal = try await proposal(
            for: photo.localIdentifier,
            cloudIdentifier: cloudIdentifier,
            capturedAt: capturedAt,
            devices: devices,
            distances: distances,
            guess: closestDevice,
            mayReject: true,
            catalog: catalog
        )
        return .examined(examination)
    }

    /// The smallest feature-print distance per device, over the references of the photo's Vision revision.
    ///
    /// A device without references of its own, such as one a swap just installed, takes those of
    /// its meter's other devices: the spot is the same and often the model too; the number then
    /// decides identity. Its first confirmed photo becomes its own reference.
    private func distances(of featurePrint: FeaturePrint, in catalog: Catalog) async throws -> [MeterDevice.ID: Double] {
        var own: [MeterDevice.ID: Double] = [:]
        for reference in catalog.references where reference.visionRevision == featurePrint.revision {
            let distance = try await recognizer.distance(
                lhs: featurePrint,
                rhs: FeaturePrint(data: reference.featurePrint, revision: reference.visionRevision)
            )
            own[reference.deviceID] = min(distance, own[reference.deviceID] ?? .infinity)
        }
        var distances = own
        for device in catalog.devices where own[device.id] == nil {
            distances[device.id] = catalog.devices.filter { $0.meterID == device.meterID }.compactMap { own[$0.id] }.min()
        }
        return distances
    }

    private func closestDevice(among devices: [MeterDevice], distances: [MeterDevice.ID: Double]) -> MeterDevice? {
        devices
            .compactMap { device in distances[device.id].map { (device: device, distance: $0) } }
            .filter { $0.distance <= configuration.candidateThreshold }
            .min { $0.distance < $1.distance }?
            .device
    }

    /// Reads the number and the display off the photo; `guess` is its device unless a number names another.
    ///
    /// `mayReject` lets a foreign number reject the photo; a photo picked by hand is never rejected.
    private func proposal(
        for localIdentifier: String,
        cloudIdentifier: String,
        capturedAt: Date,
        devices: [MeterDevice],
        distances: [MeterDevice.ID: Double],
        guess: MeterDevice?,
        mayReject: Bool,
        catalog: Catalog
    ) async throws -> Proposal {
        let image = try await photoLibrary.image(localIdentifier: localIdentifier, maxPixelSize: configuration.recognitionPixelSize)
        async let recognizedTexts = recognizer.text(image: image)
        async let recognizedBarcodes = recognizer.barcodes(image: image)
        let texts = try await recognizedTexts
        let identification = MeterIdentification.identify(
            texts: texts,
            barcodes: try await recognizedBarcodes,
            devices: devices,
            lookalike: guess,
            excluding: catalog.devices.flatMap(\.numbers)
        )

        var device = guess
        var proposal = Proposal(photoCloudIdentifier: cloudIdentifier, capturedAt: capturedAt, tier: .probable)
        var newNumbers: [String]?
        switch identification {
        case let .device(deviceID, serialNumber):
            device = devices.first { $0.id == deviceID } ?? guess
            proposal.tier = .certain
            proposal.readSerialNumber = serialNumber

        // A question, not a rejection, so a photo picked by hand asks it too.
        case let .newDevice(serialNumbers):
            proposal.tier = .newDevice
            proposal.readSerialNumber = serialNumbers.count == 1 ? serialNumbers.first : nil
            newNumbers = serialNumbers

        case let .foreign(serialNumber) where mayReject && (guess?.serialNumber != nil || guess?.barcode != nil):
            proposal.tier = .rejected
            proposal.readSerialNumber = serialNumber

        case .foreign, .unreadable:
            break
        }
        proposal.deviceID = device?.id
        proposal.distance = device.flatMap { distances[$0.id] }
        if [.certain, .probable, .newDevice].contains(proposal.tier), let device {
            let knownNumbers = devices.flatMap(\.numbers) + (newNumbers ?? [])
            proposal.readValues = try await readValues(
                on: image,
                texts: texts,
                of: device,
                at: capturedAt,
                knownNumbers: knownNumbers,
                newDeviceNumbers: newNumbers,
                catalog: catalog
            ).readValues
        }
        return proposal
    }

    /// `modelFailed` tells the re-read that the values may be worse than the model's earlier ones.
    ///
    /// With `newDeviceNumbers` the photo shows another device in `device`'s place, read without
    /// `device`'s history and display spot: a new meter starts low and may have its display elsewhere.
    /// Vision's rectangles are asked for only where the read has no spot, the only read that looks
    /// for the display's window.
    func readValues(
        on image: Data,
        texts: [RecognizedText],
        of device: MeterDevice,
        at capturedAt: Date,
        knownNumbers: [String],
        newDeviceNumbers: [String]? = nil,
        catalog: Catalog
    ) async throws -> (readValues: [PhotoCandidate.ReadValue], modelFailed: Bool) {
        let registers = Register.shown(by: device, registers: catalog.registers, readings: catalog.readings)
        guard !registers.isEmpty else { return ([], false) }
        // With several registers the photo may show any of them; each register's history may judge.
        // A new device's read has no learned codes to go by.
        let choosesRegister = registers.count > 1 && newDeviceNumbers == nil
        let histories = registers.map { register in catalog.readings.filter { $0.registerID == register.id } }
        let location = newDeviceNumbers == nil ? catalog.displayLocations[device.id] : nil
        var rectangles: [Quadrilateral] = []
        if location == nil {
            rectangles = try await recognizer.rectanglesOrNone(in: image)
        }
        let decision = try await DisplayReader(recognizer: recognizer).read(
            image: image,
            texts: texts,
            rectangles: rectangles,
            layout: DisplayLayout(integerDigits: device.integerDigits, fractionDigits: device.fractionDigits, scale: DisplayScale(of: device, for: registers)),
            // The printed serial first: a stored barcode may be a gateway's mounted next to the meter.
            serialNumbers: newDeviceNumbers ?? device.numbers,
            excluding: knownNumbers,
            location: location,
            histories: newDeviceNumbers == nil ? histories : [],
            registerNames: newDeviceNumbers == nil ? registers.map(\.name) : [],
            // Only a register named exactly by its code can narrow, as in `DisplayReader`; a new device's read passes no names.
            asksRegister: choosesRegister
                && (registers.contains { ObisCode.code(in: $0.name) == $0.name } || catalog.registerCodes.hasLearned(device.id)),
            deviceID: device.id,
            readAt: capturedAt
        )
        guard let chosen = decision.chosen else { return ([], decision.modelFailed) }
        var registerID = registers.count == 1 ? registers.first?.id : nil
        var registerChoice: PhotoCandidate.RegisterChoice?
        if choosesRegister {
            if decision.historyRegister == nil, let code = decision.register, let learned = catalog.registerCodes.register(for: code, on: device.id), registers.contains(where: { $0.id == learned }) {
                registerID = learned
                registerChoice = .code
            } else if let index = decision.historyRegister, registers.indices.contains(index) {
                // Only without a code read: `historyRegister` is nil where text recognition or the model saw one.
                registerID = registers[index].id
                registerChoice = .history
            }
        }
        var readValue = PhotoCandidate.ReadValue(
            registerID: registerID,
            obisCode: decision.register,
            value: chosen.reading.value,
            boundingBox: chosen.boundingBox,
            registerChoice: registerChoice
        )
        readValue.geometry = decision.geometry
        return ([readValue], decision.modelFailed)
    }

    /// Writes the photo's cache row and, unless the photo already has one, its candidate.
    ///
    /// Returns whether a candidate for the review queue was added; rejected ones never show there.
    func record(_ examination: Examination) async throws -> Bool {
        try await database.write { db in
            try ScannedAsset.where { $0.localIdentifier.eq(examination.localIdentifier) }.delete().execute(db)
            try ScannedAsset.insert {
                ScannedAsset.Draft(
                    localIdentifier: examination.localIdentifier,
                    assetModifiedAt: examination.modifiedAt,
                    featurePrint: examination.featurePrint.data,
                    visionRevision: examination.featurePrint.revision
                )
            }
            .execute(db)
            // A photo is proposed at most once, so a dismissed one never comes back after an edit, and
            // never once it has a reading, which may come from another device ahead of its marker.
            guard
                let proposal = examination.proposal,
                try PhotoCandidate.where({ $0.photoCloudIdentifier.eq(proposal.photoCloudIdentifier) }).fetchCount(db) == 0,
                try Reading.where({ $0.photoCloudIdentifier.eq(proposal.photoCloudIdentifier) }).fetchCount(db) == 0
            else { return false }
            try PhotoCandidate.insert {
                PhotoCandidate.Draft(
                    photoCloudIdentifier: proposal.photoCloudIdentifier,
                    capturedAt: proposal.capturedAt,
                    deviceID: proposal.deviceID,
                    distance: proposal.distance,
                    readSerialNumber: proposal.readSerialNumber,
                    readValues: proposal.readValues,
                    tier: proposal.tier,
                    state: .open
                )
            }
            .execute(db)
            guard proposal.tier != .rejected else { return false }
            try Self.deleteMarker(of: proposal.photoCloudIdentifier, db)
            return true
        }
    }
}

// MARK: - Searched photos shared through iCloud

extension PhotoScan {
    /// Photos per PhotoKit lookup and per transaction when markers are written or taken over.
    static let markerBatchSize = 200

    /// Gives cached photos not offered a marker yet their ``SearchedPhoto``, up to `batches` of
    /// ``markerBatchSize``, unless a photo is an open suggestion by now or has no cloud identifier.
    ///
    /// The candidates are checked inside the write: a re-match or a pick running beside the pass may
    /// have proposed the photo since it was cached.
    func markSearchedPhotos(batches: Int = .max) async throws {
        var marked = 0
        for _ in 0..<batches {
            try Task.checkCancellation()
            let batch = try await database.read { db in
                try ScannedAsset.where { !$0.markerChecked }.order(by: \.id).limit(Self.markerBatchSize).select { ($0.id, $0.localIdentifier) }.fetchAll(db)
            }
            guard !batch.isEmpty else { break }
            let cloudIdentifiers = try await photoLibrary.cloudIdentifiers(batch.map(\.1))
            marked += try await database.write { db in
                let proposed = Set(
                    try PhotoCandidate
                        .where { $0.state.eq(PhotoCandidate.State.open) && $0.tier.neq(PhotoCandidate.Tier.rejected) }
                        .where { $0.photoCloudIdentifier.in(Array(cloudIdentifiers.values)) }
                        .select(\.photoCloudIdentifier)
                        .fetchAll(db)
                )
                var marked = 0
                for (rowID, localIdentifier) in batch {
                    var markerID: SearchedPhoto.ID?
                    if let cloudIdentifier = cloudIdentifiers[localIdentifier], !proposed.contains(cloudIdentifier), let id = try SearchedPhoto.mark(cloudIdentifier, db) {
                        markerID = id
                        marked += 1
                    }
                    try ScannedAsset
                        .find(rowID)
                        .where { !$0.markerChecked }
                        .update {
                            $0.searchedPhotoID = #bind(markerID)
                            $0.markerChecked = true
                        }
                        .execute(db)
                }
                return marked
            }
        }
        if marked > 0 {
            PhotoScanLog.logger.info("Marked searched photos", metadata: ["marked": "\(marked)"])
        }
    }

    /// Caches, without a print, the photos of `library` that another device's markers name, and
    /// returns them for the pass's prefilter.
    ///
    /// A marker that resolves to no photo here, because it has not synced yet or is gone, is looked
    /// up again a day later, not in every pass.
    func takeOverSearchedPhotos(in library: [PhotoAsset]) async throws -> [String: Date?] {
        guard try await database.read({ db in try SearchedPhoto.fetchCount(db) }) > 0 else { return [:] }
        @Dependency(\.date.now) var now
        let markers = try await database.read { db in
            try SearchedPhoto
                .where { #sql("NOT EXISTS (SELECT 1 FROM \"scannedAssets\" WHERE \"scannedAssets\".\"searchedPhotoID\" = \($0.id))") }
                .where {
                    // The wait doubles with each miss, from one day to 32.
                    #sql(
                        """
                        NOT EXISTS (SELECT 1 FROM "searchedPhotoLookups" WHERE "searchedPhotoLookups"."id" = \($0.id)
                        AND julianday("searchedPhotoLookups"."lookedUpAt") + min(32, 1 << ("searchedPhotoLookups"."attempts" - 1)) > julianday(\(bind: now)))
                        """
                    )
                }
                .fetchAll(db)
        }
        guard !markers.isEmpty else { return [:] }
        let modifiedAt = Dictionary(library.map { ($0.localIdentifier, $0.modifiedAt) }) { first, _ in first }
        var takenOver: [String: Date?] = [:]
        var notFound = 0
        for start in stride(from: 0, to: markers.count, by: Self.markerBatchSize) {
            try Task.checkCancellation()
            let batch = markers[start..<min(start + Self.markerBatchSize, markers.count)]
            let localIdentifiers = try await photoLibrary.syncedLocalIdentifiers(batch.map(\.photoCloudIdentifier))
            let (written, missing) = try await database.write { db in
                var written: [String: Date?] = [:]
                var missing = 0
                for marker in batch {
                    let linked: Bool
                    if let localIdentifier = localIdentifiers[marker.photoCloudIdentifier], let photoModifiedAt = modifiedAt[localIdentifier] {
                        linked = try Self.link(marker, to: localIdentifier, modifiedAt: photoModifiedAt, db, written: &written)
                    } else {
                        linked = false
                    }
                    guard !linked else { continue }
                    // Not synced here yet, gone, or a second marker of a photo another one names.
                    try SearchedPhotoLookup.insert { SearchedPhotoLookup(id: marker.id, lookedUpAt: now) } onConflictDoUpdate: { lookup, excluded in
                        lookup.lookedUpAt = excluded.lookedUpAt
                        lookup.attempts += 1
                    }
                    .execute(db)
                    missing += 1
                }
                return (written, missing)
            }
            takenOver.merge(written) { $1 }
            notFound += missing
        }
        PhotoScanLog.logger.info("Took over searched photos", metadata: ["markers": "\(markers.count)", "takenOver": "\(takenOver.count)", "notFound": "\(notFound)"])
        return takenOver
    }

    /// Links `marker` to the photo's cache row, or writes one without print; `false` when the row
    /// is linked to another marker already.
    private static func link(_ marker: SearchedPhoto, to localIdentifier: String, modifiedAt: Date?, _ db: Database, written: inout [String: Date?]) throws -> Bool {
        guard let row = try ScannedAsset.where({ $0.localIdentifier.eq(localIdentifier) }).fetchOne(db) else {
            try ScannedAsset.insert {
                ScannedAsset.Draft(localIdentifier: localIdentifier, assetModifiedAt: modifiedAt, searchedPhotoID: marker.id, markerChecked: true)
            }
            .execute(db)
            written[localIdentifier] = modifiedAt
            return true
        }
        guard row.searchedPhotoID == nil else { return false }
        // Searched here as well: linked, it is searched again here once the marker goes.
        try ScannedAsset.find(row.id).update {
            $0.searchedPhotoID = #bind(marker.id)
            $0.markerChecked = true
        }
        .execute(db)
        return true
    }

    /// Removes the marker of a photo that became an open suggestion; on every other device the cache
    /// row goes with it, so they search the photo again.
    static func deleteMarker(of cloudIdentifier: String, _ db: Database) throws {
        guard let id = SearchedPhoto.id(for: cloudIdentifier) else { return }
        // Unlinked first: this device keeps its own row and print; the cascade is for the others.
        try ScannedAsset.where { $0.searchedPhotoID.eq(id) }.update { $0.searchedPhotoID = #bind(nil) }.execute(db)
        try SearchedPhoto.find(id).delete().execute(db)
    }

    /// Runs one of the marker steps, which only save other devices work: a failure is logged, and
    /// the search goes on; a cancellation still ends it.
    @discardableResult
    func bestEffort<T: Sendable>(_ message: Logger.Message, _ operation: () async throws -> T) async throws -> T? {
        do {
            return try await operation()
        } catch {
            try Task.checkCancellation()
            PhotoScanLog.logger.error(message, error: error)
            return nil
        }
    }
}

extension PhotoCandidate {
    /// Dismisses the suggestions and marks their photos searched, so other devices skip them too.
    public static func dismiss(_ ids: [PhotoCandidate.ID], _ db: Database) throws {
        try PhotoCandidate.where { $0.id.in(ids) }.update { $0.state = PhotoCandidate.State.dismissed }.execute(db)
        try markSearched(ids, db)
    }

    /// Confirms the suggestion and marks its photo searched, so other devices skip it too.
    public static func confirm(_ id: PhotoCandidate.ID, _ db: Database) throws {
        try PhotoCandidate.find(id).update { $0.state = PhotoCandidate.State.confirmed }.execute(db)
        try markSearched([id], db)
    }

    /// Takes back the confirmation of a photo, so the review asks about it again, for another meter
    /// perhaps: its readings go, with their photos and the reference its confirmation added.
    ///
    /// The photo comes back as a suggestion of the readings' device with their values, under the ID
    /// of its candidate here; one confirmed on another device has none, since suggestions stay local.
    public static func returnToReview(_ cloudIdentifier: String, uuid: UUIDGenerator, _ db: Database) throws {
        let readings = try Reading
            .where { $0.photoCloudIdentifier.eq(cloudIdentifier) }
            .order { _ in #sql("rowid", as: Int.self) }
            .fetchAll(db)
        guard let reading = readings.first else { return }
        let existing = try PhotoCandidate.where { $0.photoCloudIdentifier.eq(cloudIdentifier) }.fetchOne(db)
        let capturedAt = existing?.capturedAt ?? reading.readAt
        // One only: a photo also picked as the device's reference in a form has the same date, and stays.
        if let referenceID = try MeterReference
            .where({ $0.deviceID.eq(reading.deviceID) && $0.capturedAt.eq(capturedAt) })
            .select(\.id)
            .fetchOne(db) {
            try MeterReference.find(referenceID).delete().execute(db)
        }
        let photos = try ReadingPhoto.where { $0.readingID.in(readings.map(\.id)) }.fetchAll(db)
        let values = readings.map { reading in
            let photo = photos.first { $0.readingID == reading.id }
            return ReadValue(registerID: reading.registerID, obisCode: nil, value: reading.value, boundingBox: photo?.boundingBox, geometry: photo?.geometry)
        }
        try PhotoCandidate.upsert {
            PhotoCandidate(
                id: existing?.id ?? uuid(),
                photoCloudIdentifier: cloudIdentifier,
                capturedAt: capturedAt,
                deviceID: reading.deviceID,
                distance: existing?.distance,
                readSerialNumber: existing?.readSerialNumber,
                readValues: values,
                tier: .certain,
                state: .open
            )
        }
        .execute(db)
        // The photos go with them (`ON DELETE CASCADE`).
        try Reading.where { $0.photoCloudIdentifier.eq(cloudIdentifier) }.delete().execute(db)
        try PhotoScan.deleteMarker(of: cloudIdentifier, db)
    }

    /// The search marks only photos without an open suggestion, and an answered one has its cache
    /// row checked already; without this marker every other device would propose the photo again.
    static func markSearched(_ ids: [PhotoCandidate.ID], _ db: Database) throws {
        for cloudIdentifier in try PhotoCandidate.where({ $0.id.in(ids) }).select(\.photoCloudIdentifier).fetchAll(db) {
            try SearchedPhoto.mark(cloudIdentifier, db)
        }
    }
}

extension SearchedPhoto {
    /// Writes the photo's marker unless it has one; a photo without cloud identifier gets none.
    @discardableResult
    static func mark(_ cloudIdentifier: String, _ db: Database) throws -> SearchedPhoto.ID? {
        guard let id = SearchedPhoto.id(for: cloudIdentifier) else { return nil }
        // DO NOTHING, never REPLACE: a replaced marker would cascade to every cache row it has.
        try SearchedPhoto.insert { SearchedPhoto(id: id, photoCloudIdentifier: cloudIdentifier) } onConflictDoUpdate: { _, _ in }.execute(db)
        return id
    }
}

// MARK: - Photos picked by hand

extension PhotoScan {
    /// What the database already holds for a photo picked by hand.
    private enum KnownPhoto {
        case inReview
        case read
    }

    /// What became of one photo picked by hand, before its candidate is written.
    private enum PickedOutcome: Sendable {
        case withoutCaptureDate
        case known(KnownPhoto)
        case proposed(Proposal)
    }

    /// A picked photo the library gives no identifier for, so no candidate could point to it.
    private struct NoPhotoIdentifier: Error {}

    private func scan(picked localIdentifiers: [String], fallbackMeterID: Meter.ID?, progress: (PhotoScanProgress) -> Void) async throws -> PhotoScanSummary {
        let catalog = try await database.read { db in try Catalog(db) }
        var summary = PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
        progress(PhotoScanProgress(processed: 0, total: localIdentifiers.count))
        for (index, localIdentifier) in localIdentifiers.enumerated() {
            do {
                var outcome = try await examine(picked: localIdentifier, fallbackMeterID: fallbackMeterID, in: catalog)
                if case let .proposed(proposal) = outcome, let known = try await record(picked: proposal) {
                    outcome = .known(known)
                }
                summary.scannedPhotos += 1
                switch outcome {
                case .withoutCaptureDate: summary.photosWithoutCaptureDate += 1
                case .known(.inReview): summary.photosAlreadyInReview += 1
                case .known(.read): summary.photosAlreadyRead += 1
                case .proposed: summary.newCandidates += 1
                }
            } catch {
                try Task.checkCancellation()
                PhotoScanLog.logger.error("Skipped a picked photo", error: error)
                summary.failedPhotos += 1
            }
            progress(PhotoScanProgress(processed: index + 1, total: localIdentifiers.count))
        }
        return summary
    }

    private func examine(picked localIdentifier: String, fallbackMeterID: Meter.ID?, in catalog: Catalog) async throws -> PickedOutcome {
        guard let capturedAt = try await photoLibrary.captureDate(localIdentifier: localIdentifier) else { return .withoutCaptureDate }
        guard let cloudIdentifier = try await photoLibrary.cloudIdentifier(localIdentifier: localIdentifier) else {
            throw NoPhotoIdentifier()
        }
        if let known = try await database.read({ db in try Self.known(cloudIdentifier, db) }) {
            return .known(known)
        }
        let featurePrint = try await recognizer.featurePrint(
            image: photoLibrary.image(localIdentifier: localIdentifier, maxPixelSize: configuration.featurePrintPixelSize)
        )
        let distances = try await distances(of: featurePrint, in: catalog)
        let devices = catalog.devices(installedAt: capturedAt)
        let (guess, guessSource) = Self.guess(
            lookalike: closestDevice(among: devices, distances: distances),
            fallbackMeterID: fallbackMeterID,
            devices: devices,
            archivedMeterIDs: catalog.archivedMeterIDs
        )
        var proposal = try await proposal(
            for: localIdentifier,
            cloudIdentifier: cloudIdentifier,
            capturedAt: capturedAt,
            devices: devices,
            distances: distances,
            guess: guess,
            mayReject: false,
            catalog: catalog
        )
        // A probable candidate without distance is one nothing but the user's pick ties to its device.
        if guessSource != .lookalike, proposal.tier == .probable {
            proposal.distance = nil
        }
        PhotoScanLog.logger.info(
            "Proposed a picked photo",
            metadata: [
                "guessSource": "\(guessSource.rawValue)",
                "tier": "\(proposal.tier.rawValue)",
                "device": "\(proposal.deviceID.map { "\($0)" } ?? "none")",
                "readValues": "\(proposal.readValues.count)"
            ]
        )
        return .proposed(proposal)
    }

    /// What made a picked photo's device guess; the log names it.
    enum GuessSource: String {
        case lookalike
        case fallbackMeter
        case singleDevice
        case none
    }

    /// The device a picked photo is read as, unless its number names another: the lookalike, else the
    /// meter it was picked for, else the only device of an unarchived meter installed at the time.
    ///
    /// The last one covers a freshly imported meter without reference photos; with two meters or
    /// more, nothing but a number or the user may decide.
    static func guess(
        lookalike: MeterDevice?,
        fallbackMeterID: Meter.ID?,
        devices: [MeterDevice],
        archivedMeterIDs: Set<Meter.ID>
    ) -> (device: MeterDevice?, source: GuessSource) {
        if let lookalike {
            return (lookalike, .lookalike)
        }
        if let fallback = fallbackMeterID.flatMap({ meterID in devices.first { $0.meterID == meterID } }) {
            return (fallback, .fallbackMeter)
        }
        let active = devices.filter { !archivedMeterIDs.contains($0.meterID) }
        if active.count == 1, let only = active.first {
            return (only, .singleDevice)
        }
        return (nil, .none)
    }

    /// Writes the candidate unless the photo is known by now; a rejected or dismissed one is reopened.
    private func record(picked proposal: Proposal) async throws -> KnownPhoto? {
        try await database.write { db in
            if let known = try Self.known(proposal.photoCloudIdentifier, db) { return known }
            let existingID = try PhotoCandidate
                .where { $0.photoCloudIdentifier.eq(proposal.photoCloudIdentifier) }
                .select(\.id)
                .fetchOne(db)
            try PhotoCandidate.upsert {
                PhotoCandidate.Draft(
                    id: existingID,
                    photoCloudIdentifier: proposal.photoCloudIdentifier,
                    capturedAt: proposal.capturedAt,
                    deviceID: proposal.deviceID,
                    distance: proposal.distance,
                    readSerialNumber: proposal.readSerialNumber,
                    readValues: proposal.readValues,
                    tier: proposal.tier,
                    state: .open
                )
            }
            .execute(db)
            if proposal.tier != .rejected {
                try Self.deleteMarker(of: proposal.photoCloudIdentifier, db)
            }
            return nil
        }
    }

    /// `nil` for a new photo, and for a rejected, dismissed or confirmed candidate without readings:
    /// picking it by hand overrules them all, also the deleting of its readings.
    private static func known(_ cloudIdentifier: String, _ db: Database) throws -> KnownPhoto? {
        if try Reading.where({ $0.photoCloudIdentifier.eq(cloudIdentifier) }).fetchCount(db) > 0 {
            return .read
        }
        guard let candidate = try PhotoCandidate.where({ $0.photoCloudIdentifier.eq(cloudIdentifier) }).fetchOne(db) else {
            return nil
        }
        switch candidate.state {
        case .open:
            // One without a meter waits for the user to name one; picked again, it gets another try.
            return candidate.tier == .rejected || candidate.deviceID == nil ? nil : .inReview

        case .confirmed, .dismissed:
            return nil
        }
    }
}

/// What one pass reads from the database up front: devices, reference prints, history, cache.
struct Catalog: Sendable {
    struct Reference: Sendable {
        var deviceID: MeterDevice.ID
        var featurePrint: Data
        var visionRevision: Int
    }

    var meterLocations: [GeoCoordinate]
    var archivedMeterIDs: Set<Meter.ID>
    var devices: [MeterDevice]
    var registers: [Register]
    var references: [Reference]
    var readings: [Reading]
    var scannedAssets: [String: Date?]
    /// Where each device's display stands, learned from confirmed candidates and reading photos.
    var displayLocations: [MeterDevice.ID: DisplayLocation]
    /// Which register each Register Code belongs to, learned from confirmed suggestions.
    var registerCodes = LearnedRegisterCodes()

    init(_ db: Database) throws {
        let meters = try Meter.all.fetchAll(db)
        archivedMeterIDs = Set(meters.filter(\.isArchived).map(\.id))
        meterLocations = meters.compactMap { meter in
            guard let latitude = meter.latitude, let longitude = meter.longitude else { return nil }
            return GeoCoordinate(latitude: latitude, longitude: longitude)
        }
        devices = try MeterDevice.all.fetchAll(db)
        registers = try Register.all.fetchAll(db)
        // Only the prints: the reference images themselves are not needed to compare.
        references = try MeterReference
            .select { ($0.deviceID, $0.featurePrint, $0.visionRevision) }
            .fetchAll(db)
            .map { Reference(deviceID: $0, featurePrint: $1, visionRevision: $2) }
        readings = try Reading.all.fetchAll(db)
        displayLocations = try DisplayLocation.learned(in: db, readings: readings)
        registerCodes = try LearnedRegisterCodes(db)
        scannedAssets = try Dictionary(
            ScannedAsset.select { ($0.localIdentifier, $0.assetModifiedAt) }.fetchAll(db).map { ($0, $1) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func devices(installedAt date: Date) -> [MeterDevice] {
        MeterDevice.installed(at: date, among: devices)
    }
}

extension GeoCoordinate {
    /// Great-circle distance in meters (haversine).
    ///
    /// Hand-written because `Models` stays free of CoreLocation, whose `CLLocation.distance(from:)` does the same.
    func distance(to other: GeoCoordinate) -> Double {
        let earthRadius = 6_371_000.0
        let latitude1 = latitude * .pi / 180
        let latitude2 = other.latitude * .pi / 180
        let deltaLatitude = latitude2 - latitude1
        let deltaLongitude = (other.longitude - longitude) * .pi / 180
        let haversine = sin(deltaLatitude / 2) * sin(deltaLatitude / 2)
            + cos(latitude1) * cos(latitude2) * sin(deltaLongitude / 2) * sin(deltaLongitude / 2)
        return 2 * earthRadius * asin(min(1, sqrt(haversine)))
    }
}
