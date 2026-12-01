import Foundation
import Logging
import Models

/// What "Report Recognition Error" sends: the Diagnostics report and the photo without metadata.
enum RecognitionFeedback {
    static let subject = "Roommate Albert: Recognition Error"

    /// `Meter-Photo-2026-09-30T08-15-00Z.jpg`: the capture date the stripped photo no longer carries.
    static func photoFileName(capturedAt: Date) -> String {
        "Meter-Photo-\(capturedAt.formatted(.iso8601).replacing(":", with: "-")).jpg"
    }

    /// The photo re-encoded from its pixels, so GPS, camera, date and orientation tags are gone.
    ///
    /// Only `CGImageDestinationAddImage` with a `CGImage` drops the source's metadata; the
    /// source-copying calls keep it.
    static func strippedPhoto(_ data: Data) throws -> Data {
        try ReferenceImage.downscaled(data, maxPixelSize: ReadingPhoto.maxPixelSize, quality: 0.9)
    }

    /// The facts of the misread, logged right before the report is built so they land in it.
    static func metadata(for state: CandidateEditFeature.State) -> Logger.Metadata {
        let candidate = state.candidate
        let values = state.values.map { edited in
            let register = state.selectedChoice?.registers.first { $0.id == edited.registerID }?.name
            return "register=\(register ?? "none") suggested=\(edited.suggestion ?? "none") entered=\(edited.text)"
        }
        return [
            "candidateID": "\(candidate.id)",
            "photoFile": "\(photoFileName(capturedAt: candidate.capturedAt))",
            "capturedAt": "\(candidate.capturedAt.formatted(.iso8601))",
            "tier": "\(candidate.tier.rawValue)",
            "distance": "\(candidate.distance.map { "\($0)" } ?? "none")",
            "readSerialNumber": "\(candidate.readSerialNumber ?? "none")",
            "proposedMeter": "\(state.proposedMeter?.name ?? "none")",
            "proposedMeterKind": "\(state.proposedMeter.map { "\($0.kind)" } ?? "none")",
            "proposedSerialNumber": "\(state.proposedDevice?.serialNumber ?? "none")",
            "proposedBarcode": "\(state.proposedDevice?.barcode ?? "none")",
            "chosenMeter": "\(state.selectedChoice?.meter.name ?? "none")",
            "values": "\(values.joined(separator: "; "))",
            "readValues": "\(String(describing: candidate.readValues))"
        ]
    }
}
