import CoreGraphics
import Foundation
import Logging
import Models
import SQLiteData

private let logger = Logger(label: "CorrectedValues")

/// Moves a value the user corrected on confirmation to the line of its photo that shows it.
///
/// The scan's box and geometry belong to the line it misread: kept, the zoom would show that line
/// for good and the learned display spot could never outvote it (ADR-004).
enum CorrectedValues {
    /// `readValues` relocated for `readings`; the photo's text is read only when one of them
    /// corrected its value.
    ///
    /// `image` is read as the scan reads photos, whose recognition size is ``ReadingPhoto/maxPixelSize``.
    static func relocate(
        _ readValues: [PhotoCandidate.ReadValue],
        for readings: [Reading],
        scales: DisplayScales,
        image: Data,
        database: any DatabaseReader,
        recognizer: MeterRecognizer
    ) async throws -> [PhotoCandidate.ReadValue] {
        guard readings.contains(where: { readValues.isCorrected(by: $0, scales: scales) }) else { return readValues }
        let texts = try await recognizer.text(image)
        let devices = try await database.read { db in try MeterDevice.all.fetchAll(db) }
        return readValues.relocated(for: readings, in: texts, aspectRatio: image.jpegAspectRatio, devices: devices, scales: scales)
    }

    /// Relocates the values of every confirmed candidate whose readings corrected them, with the
    /// boxes of their reading photos, and returns the candidates it rewrote.
    ///
    /// For candidates confirmed before corrections were located. A relocated value matches its
    /// reading, so each photo is read once; one that fails is logged and tried on the next launch.
    static func repair(in database: any DatabaseWriter, photoLibrary: PhotoLibraryClient, recognizer: MeterRecognizer) async -> Set<PhotoCandidate.ID> {
        let pending: [(candidate: PhotoCandidate, readings: [Reading])]
        let scales: DisplayScales
        do {
            (pending, scales) = try await database.read { db in
                let readings = Dictionary(grouping: try Reading.where { $0.photoCloudIdentifier.isNot(nil) }.fetchAll(db)) { $0.photoCloudIdentifier ?? "" }
                let scales = try DisplayScales.fetch(db)
                let pending = try PhotoCandidate
                    .where { $0.state.eq(PhotoCandidate.State.confirmed) }
                    .order(by: \.id)
                    .fetchAll(db)
                    .compactMap { candidate -> (candidate: PhotoCandidate, readings: [Reading])? in
                        let readings = readings[candidate.photoCloudIdentifier] ?? []
                        return readings.contains { candidate.readValues.isCorrected(by: $0, scales: scales) } ? (candidate, readings) : nil
                    }
                return (pending, scales)
            }
        } catch {
            logger.error("Finding corrected values failed", error: error)
            return []
        }

        var repaired: Set<PhotoCandidate.ID> = []
        for (candidate, readings) in pending {
            do {
                guard let localIdentifier = try await photoLibrary.localIdentifier(candidate.photoCloudIdentifier) else {
                    logger.info("A corrected reading's photo is not in this library")
                    continue
                }
                let image = try await photoLibrary.image(localIdentifier, ReadingPhoto.maxPixelSize)
                let values = try await relocate(candidate.readValues, for: readings, scales: scales, image: image, database: database, recognizer: recognizer)
                try await database.write { db in
                    try PhotoCandidate.find(candidate.id).update { $0.readValues = #bind(values) }.execute(db)
                    for reading in readings {
                        try ReadingPhoto
                            .where { $0.readingID.eq(reading.id) }
                            .update {
                                $0.boundingBox = #bind(values.boundingBox(for: reading, scales: scales))
                                $0.geometry = #bind(values.geometry(for: reading, candidateDevice: candidate.deviceID, scales: scales))
                            }
                            .execute(db)
                    }
                }
                repaired.insert(candidate.id)
            } catch {
                logger.error("Locating a corrected value in its photo failed", error: error)
            }
        }
        return repaired
    }
}

// A value compares on the display of its reading's device (`scales`).
extension [PhotoCandidate.ReadValue] {
    /// The box of the value `reading` confirms; `nil` when the user corrected it, since the box then
    /// shows the line the scan misread.
    func boundingBox(for reading: Reading, scales: DisplayScales) -> CGRect? {
        guard let index = index(for: reading.registerID), !isCorrected(by: reading, scales: scales) else { return nil }
        return self[index].boundingBox
    }

    /// The geometry of the value `reading` confirms, for its photo; `nil` when the user corrected
    /// the value or moved the photo to another device than `candidateDevice`, whose serial number the
    /// scan measured from.
    func geometry(for reading: Reading, candidateDevice: MeterDevice.ID?, scales: DisplayScales) -> PhotoCandidate.ReadingGeometry? {
        guard reading.deviceID == candidateDevice, let index = index(for: reading.registerID), !isCorrected(by: reading, scales: scales) else { return nil }
        return self[index].geometry
    }

    /// Whether `reading` confirms another line's value than the scan proposed, not just a misread drum.
    func isCorrected(by reading: Reading, scales: DisplayScales) -> Bool {
        index(for: reading.registerID).map { !DisplayLocation.showsSameDisplay(self[$0].value, reading.value, scale: scales[reading.deviceID]) } ?? false
    }

    /// These values with each one that `readings` corrected set to the confirmed value, with the box
    /// and geometry of the line in `texts` that shows it, or with neither where no line does.
    func relocated(
        for readings: [Reading],
        in texts: [RecognizedText],
        aspectRatio: Double?,
        devices: [MeterDevice],
        scales: DisplayScales
    ) -> Self {
        let knownNumbers = devices.flatMap(\.numbers)
        var values = self
        for reading in readings {
            guard let index = values.index(for: reading.registerID), values.isCorrected(by: reading, scales: scales) else { continue }
            var line: DisplayLocation.ValueLine?
            if let aspectRatio, let device = devices.first(where: { $0.id == reading.deviceID }) {
                line = DisplayLocation.line(
                    showing: reading.value,
                    in: texts,
                    layout: DisplayLayout(
                        integerDigits: device.integerDigits,
                        fractionDigits: device.fractionDigits,
                        scale: scales[device.id]
                    ),
                    // The printed serial first, as the scan measures from it.
                    serialNumbers: device.numbers,
                    excluding: knownNumbers,
                    aspectRatio: aspectRatio
                )
            }
            values[index].value = reading.value
            values[index].boundingBox = line?.text.boundingBox
            values[index].geometry = line?.geometry
        }
        return values
    }

    // The value read for `registerID`, else the first: the edit sheet may have moved the value to a
    // register the scan did not name.
    private func index(for registerID: Register.ID) -> Int? {
        firstIndex { $0.registerID == registerID } ?? indices.first
    }
}
