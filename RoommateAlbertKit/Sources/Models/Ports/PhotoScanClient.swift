import Dependencies
import DependenciesMacros
import Foundation

/// Starts one pass of the photo pipeline over the library's photos no pass examined yet or changed since, newest first (ADR-003).
///
/// The reducer runs it as an effect, the CLI calls it directly. The live value is
/// `PhotoScanClient.pipeline` in `Models`, registered by the composition roots.
@DependencyClient
public struct PhotoScanClient: Sendable {
    /// Emits progress while it runs and finishes with exactly one `.finished` summary.
    public var scan: @Sendable () -> AsyncThrowingStream<PhotoScanEvent, any Error> = { .finished() }
    /// Examines again the photos a pass cached without a candidate, when their stored feature print is
    /// near one of these reference photos; a photo with a candidate or a reading stays untouched.
    public var rematch: @Sendable (_ referenceIDs: Set<MeterReference.ID>) async throws -> PhotoScanSummary
    /// Runs the pipeline over photos the user picked by hand, with the same events as ``scan``.
    ///
    /// A picked photo is a meter photo by intent: it becomes a visible candidate even when no meter
    /// looks alike, then for the device of `fallbackMeterID`, then for the only device of an
    /// unarchived meter, else for no device at all.
    public var scanPhotos: @Sendable (_ localIdentifiers: [String], _ fallbackMeterID: Meter.ID?) -> AsyncThrowingStream<PhotoScanEvent, any Error> = { _, _ in .finished() }
    /// Reads the value again on the open suggestions of these devices, with the display spot and the
    /// history they have now; device, tier and serial stay, `excluding` stays untouched.
    public var reread: @Sendable (_ devices: Set<MeterDevice.ID>, _ excluding: Set<PhotoCandidate.ID>) async throws -> PhotoRereadSummary
}

extension PhotoScanClient: TestDependencyKey {
    public static let testValue = Self()
}

public enum PhotoScanEvent: Hashable, Sendable {
    case progress(PhotoScanProgress)
    case finished(PhotoScanSummary)
}

public struct PhotoScanProgress: Hashable, Sendable {
    public var processed: Int
    public var total: Int

    public init(processed: Int, total: Int) {
        self.processed = processed
        self.total = total
    }
}

public struct PhotoScanSummary: Hashable, Sendable {
    public var scannedPhotos: Int
    public var newCandidates: Int
    /// Photos whose image or recognition failed; they stay unscanned, so the next pass tries them again.
    public var failedPhotos: Int
    /// Photos that look like a meter but carry no EXIF capture date; they become no candidate.
    public var photosWithoutCaptureDate: Int
    /// Photos picked by hand that already wait in the review queue.
    public var photosAlreadyInReview: Int
    /// Photos picked by hand that already are the photo of a reading.
    public var photosAlreadyRead: Int

    public init(
        scannedPhotos: Int,
        newCandidates: Int,
        failedPhotos: Int = 0,
        photosWithoutCaptureDate: Int = 0,
        photosAlreadyInReview: Int = 0,
        photosAlreadyRead: Int = 0
    ) {
        self.scannedPhotos = scannedPhotos
        self.newCandidates = newCandidates
        self.failedPhotos = failedPhotos
        self.photosWithoutCaptureDate = photosWithoutCaptureDate
        self.photosAlreadyInReview = photosAlreadyInReview
        self.photosAlreadyRead = photosAlreadyRead
    }
}

/// What one re-read of open suggestions did.
public struct PhotoRereadSummary: Hashable, Sendable {
    /// Open suggestions of the devices asked for, excluded ones left out.
    public var examined: Int
    /// Suggestions whose read values changed and were written.
    public var changed: Int
    /// Suggestions whose photo could not be found, loaded or recognized; they keep their values.
    public var failed: Int

    public init(examined: Int, changed: Int, failed: Int) {
        self.examined = examined
        self.changed = changed
        self.failed = failed
    }
}
