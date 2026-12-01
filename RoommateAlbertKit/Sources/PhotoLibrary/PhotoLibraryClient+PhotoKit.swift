import CoreLocation
import Foundation
import ImageIO
import Logging
import Models
import Photos
import Synchronization
#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

private let logger = Logger(label: "PhotoLibrary")

extension PhotoLibraryClient {
    /// The device's photo library through PhotoKit, read only.
    ///
    /// - access: the `readWrite` level, the one that can read; `restricted` counts as `denied`
    /// - assets: images only, newest first
    /// - image: the current version, rendered by PhotoKit at the size asked for (RAW included),
    ///   downloaded from iCloud when the device has no preview of that size
    /// - identifiers: the `PHCloudIdentifier` string, else `local:` plus the local identifier
    /// - capture date: `PHAsset.creationDate`
    public static let photoKit = Self(
        authorizationStatus: { PhotoLibraryAuthorization(PHPhotoLibrary.authorizationStatus(for: .readWrite)) },
        requestAuthorization: { PhotoLibraryAuthorization(await PHPhotoLibrary.requestAuthorization(for: .readWrite)) },
        assets: { since in await PhotoKitLibrary.assets(since: since) },
        image: { localIdentifier, maxPixelSize in try await PhotoKitLibrary.image(localIdentifier, maxPixelSize: maxPixelSize) },
        cloudIdentifier: { localIdentifier in await PhotoKitLibrary.cloudIdentifier(for: localIdentifier) },
        localIdentifier: { storedIdentifier in await PhotoKitLibrary.localIdentifier(for: storedIdentifier) },
        captureDate: { localIdentifier in try await PhotoKitLibrary.captureDate(localIdentifier) },
        cloudIdentifiers: { localIdentifiers in await PhotoKitLibrary.cloudIdentifiers(for: localIdentifiers) },
        syncedLocalIdentifiers: { storedIdentifiers in await PhotoKitLibrary.syncedLocalIdentifiers(for: storedIdentifiers) }
    )
}

/// The PhotoKit calls behind `.photoKit`, and the pure mappings the tests reach without a library.
enum PhotoKitLibrary {
    /// Marks a stored identifier that is a local identifier, because the library gave no cloud one.
    ///
    /// Real cloud identifiers start with a hex GUID, so they never carry this prefix.
    static let localPrefix = "local:"

    // Enumerating the whole library blocks; `@concurrent` keeps it off the caller's actor.
    @concurrent
    static func assets(since: Date?) async -> [PhotoAsset] {
        let result = PHAsset.fetchAssets(with: .image, options: fetchOptions(since: since))
        return (0..<result.count).map { PhotoAsset(result.object(at: $0)) }
    }

    static func fetchOptions(since: Date?) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let since {
            options.predicate = NSPredicate(format: "creationDate > %@ OR modificationDate > %@", since as NSDate, since as NSDate)
        }
        return options
    }

    @concurrent
    static func image(_ localIdentifier: String, maxPixelSize: Int) async throws -> Data {
        let (image, orientation) = try await renderedImage(of: asset(localIdentifier), maxPixelSize: maxPixelSize)
        return try downscaledJPEG(from: image, orientation: orientation, maxPixelSize: maxPixelSize)
    }

    @concurrent
    static func captureDate(_ localIdentifier: String) async throws -> Date? {
        try asset(localIdentifier).creationDate
    }

    // With limited access a photo outside the selection has no asset, even when the picker returned it.
    private static func asset(_ localIdentifier: String) throws -> PHAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw PHPhotosError(.identifierNotFound)
        }
        return asset
    }

    /// PhotoKit's own rendering of the current version, RAW included, with the orientation still to apply.
    private static func renderedImage(of asset: PHAsset, maxPixelSize: Int) async throws -> (CGImage, CGImagePropertyOrientation) {
        let options = PHImageRequestOptions()
        options.version = .current
        // One callback with the final image, never a degraded preview first.
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        try Task.checkCancellation()
        // Cancellation arrives on another thread than the one that learns the request's ID. PhotoKit
        // may skip the handler of a cancelled `requestImage`, so cancelling resumes the continuation too.
        let requestID = Mutex<PHImageRequestID?>(nil)
        let once = ResumeOnce<PlatformImage>()
        let platformImage = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PlatformImage, any Error>) in
                once.install(continuation)
                let id = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: CGSize(width: maxPixelSize, height: maxPixelSize),
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let image = image
                    once.resume(with: Result { try requestedData(image, info: info) })
                }
                requestID.withLock { $0 = id }
            }
        } onCancel: {
            if let id = requestID.withLock({ $0 }) {
                PHImageManager.default().cancelImageRequest(id)
            }
            once.cancel()
        }
        #if canImport(UIKit)
            guard let cgImage = platformImage.cgImage else { throw PHPhotosError(.missingResource) }
            return (cgImage, CGImagePropertyOrientation(platformImage.imageOrientation))
        #else
            guard let cgImage = platformImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw PHPhotosError(.missingResource)
            }
            return (cgImage, .up)
        #endif
    }

    /// The image request's value, or the reason it has none.
    static func requestedData<Value>(_ value: Value?, info: [AnyHashable: Any]?) throws -> Value {
        if let value { return value }
        if info?[PHImageCancelledKey] as? Bool == true { throw CancellationError() }
        if let error = info?[PHImageErrorKey] as? any Error { throw error }
        throw PHPhotosError(.missingResource)
    }

    // The mapping is expensive and synchronous, so it runs off the caller's actor.
    @concurrent
    static func cloudIdentifier(for localIdentifier: String) async -> String {
        let mapping = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: [localIdentifier])[localIdentifier]
        if case let .failure(error) = mapping {
            logger.notice("No cloud identifier, the local one stands in", error: error)
        }
        return storedIdentifier(for: localIdentifier, mapping: mapping)
    }

    /// The cloud identifier's string, else `local:` plus the local identifier.
    ///
    /// The pipeline proposes nothing for a photo without an identifier, so a library whose mapping
    /// fails would never get a suggestion. The fallback trades that for an identifier that only
    /// this device's library resolves: after a restore or on a second device its photo is gone.
    static func storedIdentifier(for localIdentifier: String, mapping: Result<PHCloudIdentifier, any Error>?) -> String {
        guard case let .success(cloudIdentifier)? = mapping else { return localPrefix + localIdentifier }
        // Not `archivalStringValue`: stored rows are compared as strings, and equal bytes are unproven.
        return cloudIdentifier.stringValue
    }

    @concurrent
    static func cloudIdentifiers(for localIdentifiers: [String]) async -> [String: String] {
        guard !localIdentifiers.isEmpty else { return [:] }
        return PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: localIdentifiers).compactMapValues { mapping in
            guard case let .success(cloudIdentifier) = mapping else { return nil }
            return cloudIdentifier.stringValue
        }
    }

    @concurrent
    static func syncedLocalIdentifiers(for storedIdentifiers: [String]) async -> [String: String] {
        let identifiers = storedIdentifiers.compactMap { stored in
            stored.hasPrefix(localPrefix) ? nil : (stored, PHCloudIdentifier(stringValue: stored))
        }
        guard !identifiers.isEmpty else { return [:] }
        let mappings = syncedMappings(identifiers.map(\.1))
        var localIdentifiers: [String: String] = [:]
        for (stored, cloudIdentifier) in identifiers {
            localIdentifiers[stored] = localIdentifier(from: mappings[cloudIdentifier])
        }
        return localIdentifiers
    }

    // Before iOS 27 the only lookup also matches by content: a look-alike photo then counts as searched.
    private static func syncedMappings(_ cloudIdentifiers: [PHCloudIdentifier]) -> [PHCloudIdentifier: Result<String, any Error>] {
        #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *) {
                return PHPhotoLibrary.shared().localIdentifierMappings(forSynced: cloudIdentifiers)
            }
        #endif
        return PHPhotoLibrary.shared().localIdentifierMappings(for: cloudIdentifiers)
    }

    static func fallbackLocalIdentifier(_ storedIdentifier: String) -> String? {
        guard storedIdentifier.hasPrefix(localPrefix) else { return nil }
        return String(storedIdentifier.dropFirst(localPrefix.count))
    }

    @concurrent
    static func localIdentifier(for storedIdentifier: String) async -> String? {
        if let localIdentifier = fallbackLocalIdentifier(storedIdentifier) {
            return PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject?.localIdentifier
        }
        let cloudIdentifier = PHCloudIdentifier(stringValue: storedIdentifier)
        return localIdentifier(from: PHPhotoLibrary.shared().localIdentifierMappings(for: [cloudIdentifier])[cloudIdentifier])
    }

    static func localIdentifier(from mapping: Result<String, any Error>?) -> String? {
        switch mapping {
        case let .success(localIdentifier):
            return localIdentifier

        case let .failure(error):
            // Matched by content more than once: duplicates of one picture, any of them shows it.
            return ((error as NSError).userInfo[PHLocalIdentifiersErrorKey] as? [String])?.first

        case nil:
            return nil
        }
    }
}

extension PhotoLibraryAuthorization {
    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined:
            self = .notDetermined

        // Parental controls or a profile block access; to the user that is the same as a refusal.
        case .restricted, .denied:
            self = .denied

        case .limited:
            self = .limited

        case .authorized:
            self = .authorized

        @unknown default:
            self = .denied
        }
    }
}

extension PhotoAsset {
    init(_ asset: PHAsset) {
        self.init(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            location: asset.location,
            mediaSubtypes: asset.mediaSubtypes
        )
    }

    init(localIdentifier: String, creationDate: Date?, modificationDate: Date?, location: CLLocation?, mediaSubtypes: PHAssetMediaSubtype) {
        self.init(
            localIdentifier: localIdentifier,
            capturedAt: creationDate,
            modifiedAt: modificationDate,
            location: location.flatMap { location in
                guard CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
                return GeoCoordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            },
            isScreenshot: mediaSubtypes.contains(.photoScreenshot)
        )
    }
}

#if canImport(UIKit)
    private typealias PlatformImage = UIImage

    // Matched by case: the two enums share names but not raw values.
    extension CGImagePropertyOrientation {
        init(_ orientation: UIImage.Orientation) {
            switch orientation {
            case .up: self = .up
            case .upMirrored: self = .upMirrored
            case .down: self = .down
            case .downMirrored: self = .downMirrored
            case .left: self = .left
            case .leftMirrored: self = .leftMirrored
            case .right: self = .right
            case .rightMirrored: self = .rightMirrored
            @unknown default: self = .up
            }
        }
    }
#else
    private typealias PlatformImage = NSImage
#endif
