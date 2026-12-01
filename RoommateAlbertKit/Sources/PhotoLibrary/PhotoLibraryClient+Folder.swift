import Foundation
import ImageIO
import Models
import UniformTypeIdentifiers

extension PhotoLibraryClient {
    /// A flat folder of image files standing in for the photo library, for the CLI and pipeline tests.
    ///
    /// The file name is the local identifier and `folder:<file name>` the cloud identifier, since a
    /// folder has no iCloud. Capture time is EXIF `DateTimeOriginal` with its offset; without it the
    /// time is unknown, as it is for the pipeline. Only ImageIO, so it builds on iOS and macOS
    /// without the Photos framework.
    public static func folder(_ url: URL) -> Self {
        let folder = PhotoFolder(url: url)
        return Self(
            authorizationStatus: { .authorized },
            requestAuthorization: { .authorized },
            assets: { since in try folder.assets(since: since) },
            image: { localIdentifier, maxPixelSize in try folder.image(localIdentifier, maxPixelSize: maxPixelSize) },
            cloudIdentifier: { localIdentifier in PhotoFolder.cloudPrefix + localIdentifier },
            localIdentifier: { cloudIdentifier in folder.localIdentifier(cloudIdentifier) },
            captureDate: { localIdentifier in try folder.captureDate(localIdentifier) },
            cloudIdentifiers: { localIdentifiers in
                Dictionary(uniqueKeysWithValues: localIdentifiers.map { ($0, PhotoFolder.cloudPrefix + $0) })
            },
            syncedLocalIdentifiers: { cloudIdentifiers in
                Dictionary(uniqueKeysWithValues: cloudIdentifiers.compactMap { cloudIdentifier in
                    folder.localIdentifier(cloudIdentifier).map { (cloudIdentifier, $0) }
                })
            }
        )
    }
}

private struct PhotoFolder: Sendable {
    static let cloudPrefix = "folder:"

    /// The file a `folder:` identifier names, while the folder still holds it.
    func localIdentifier(_ cloudIdentifier: String) -> String? {
        guard cloudIdentifier.hasPrefix(Self.cloudPrefix) else { return nil }
        let localIdentifier = String(cloudIdentifier.dropFirst(Self.cloudPrefix.count))
        return file(localIdentifier) == nil ? nil : localIdentifier
    }

    let url: URL

    func assets(since: Date?) throws -> [PhotoAsset] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        let assets = try files.compactMap { file -> PhotoAsset? in
            let values = try file.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else {
                return nil
            }
            let metadata = Self.metadata(of: file)
            return PhotoAsset(
                localIdentifier: file.lastPathComponent,
                capturedAt: metadata.capturedAt,
                modifiedAt: values.contentModificationDate,
                location: metadata.location
            )
        }
        return assets
            .filter { asset in
                guard let since else { return true }
                return (asset.capturedAt ?? .distantPast) > since || (asset.modifiedAt ?? .distantPast) > since
            }
            .sorted { ($0.capturedAt ?? .distantPast, $0.localIdentifier) > ($1.capturedAt ?? .distantPast, $1.localIdentifier) }
    }

    func captureDate(_ localIdentifier: String) throws -> Date? {
        guard let file = file(localIdentifier) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: localIdentifier])
        }
        return Self.metadata(of: file).capturedAt
    }

    func image(_ localIdentifier: String, maxPixelSize: Int) throws -> Data {
        guard let file = file(localIdentifier) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: localIdentifier])
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: file])
        }
        return try downscaledJPEG(from: source, maxPixelSize: maxPixelSize)
    }

    /// The existing file for a local identifier; only plain names inside the folder resolve.
    func file(_ localIdentifier: String) -> URL? {
        let file = url.appending(path: localIdentifier)
        guard
            file.lastPathComponent == localIdentifier,
            FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        else { return nil }
        return file
    }

    private static func metadata(of file: URL) -> (capturedAt: Date?, location: GeoCoordinate?) {
        guard
            let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (nil, nil) }
        return (exifCaptureDate(in: properties), location(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]))
    }

    private static func location(_ gps: [CFString: Any]?) -> GeoCoordinate? {
        guard
            let gps,
            let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
            let longitude = gps[kCGImagePropertyGPSLongitude] as? Double
        else { return nil }
        // EXIF stores magnitudes; the hemisphere lives in the reference letter.
        let south = gps[kCGImagePropertyGPSLatitudeRef] as? String == "S"
        let west = gps[kCGImagePropertyGPSLongitudeRef] as? String == "W"
        return GeoCoordinate(latitude: south ? -latitude : latitude, longitude: west ? -longitude : longitude)
    }
}
