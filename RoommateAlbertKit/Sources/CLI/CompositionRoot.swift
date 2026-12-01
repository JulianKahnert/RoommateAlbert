import Dependencies
import Foundation
import MeterRecognition
import Models
import PhotoLibrary

// The CLI's composition root, the counterpart of `App/RoommateAlbert/CompositionRoot.swift`.

extension MeterRecognizer: DependencyKey {
    public static let liveValue = MeterRecognizer.vision
}

extension PhotoScanClient: DependencyKey {
    public static let liveValue = PhotoScanClient.pipeline
}

/// Opens the database and, when a command works on a folder of photos, installs `.folder` as the
/// photo library; both come from the command line, so they cannot be static `liveValue`s.
///
/// Without `languageModel` the displays are read as on a device without Apple Intelligence.
func prepareLiveDependencies(database: String, photos: URL? = nil, languageModel: Bool = true) throws {
    try prepareDependencies {
        try $0.bootstrapDatabase(at: database)
        if let photos {
            $0[PhotoLibraryClient.self] = .folder(photos)
        }
        if !languageModel {
            $0[MeterRecognizer.self].readDisplay = { _, _, _, _ in nil }
            $0[MeterRecognizer.self].readRegister = { _, _ in nil }
        }
    }
}
