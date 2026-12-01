extension PhotoScanClient {
    /// The live pipeline with its calibrated configuration.
    ///
    /// Runs ``PhotoScan``, which resolves `PhotoLibraryClient`, `MeterRecognizer` and the database when a scan
    /// starts, so the dependencies of the caller's context apply.
    public static let pipeline = Self(
        scan: { PhotoScan().run() },
        rematch: { try await PhotoScan().rematch(against: $0) },
        scanPhotos: { localIdentifiers, fallbackMeterID in
            PhotoScan().run(pickedPhotos: localIdentifiers, fallbackMeterID: fallbackMeterID)
        },
        reread: { try await PhotoScan().reread(devices: $0, excluding: $1) }
    )
}
