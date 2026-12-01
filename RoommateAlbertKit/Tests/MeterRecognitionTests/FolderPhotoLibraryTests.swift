import Foundation
import Models
import PhotoLibrary
import Testing
import TestSupport

@Suite struct FolderPhotoLibraryTests {
    @Test func listsImageFilesNewestFirstWithEXIFCaptureTimeAndLocation() async throws {
        try await withFolder { folder in
            try TestImage.jpeg(TestImage.stripes(3), capturedAt: "2025:11:16 10:53:44", offset: "+01:00", latitude: 52.52, longitude: 13.405)
                .write(to: folder.appending(path: "IMG_0124 (1).jpeg"))
            try TestImage.jpeg(TestImage.stripes(4), capturedAt: "2024:02:22 18:00:00", offset: "-05:00", latitude: -33.9, longitude: -70.6)
                .write(to: folder.appending(path: "IMG_1894.JPG"))
            try Data("not a photo".utf8).write(to: folder.appending(path: "labels.csv"))

            let assets = try await PhotoLibraryClient.folder(folder).assets(since: nil)

            #expect(assets.map(\.localIdentifier) == ["IMG_0124 (1).jpeg", "IMG_1894.JPG"])
            #expect(assets.map(\.capturedAt) == [.utc(2025, 11, 16, hour: 9, minute: 53).addingTimeInterval(44), .utc(2024, 2, 22, hour: 23)])
            #expect(assets.map(\.location) == [
                GeoCoordinate(latitude: 52.52, longitude: 13.405),
                GeoCoordinate(latitude: -33.9, longitude: -70.6)
            ])
            #expect(assets.allSatisfy { !$0.isScreenshot && $0.modifiedAt != nil })
        }
    }

    @Test func withoutEXIFCaptureTimeTheCaptureTimeIsUnknown() async throws {
        try await withFolder { folder in
            let file = folder.appending(path: "scan.jpg")
            try TestImage.jpeg(TestImage.stripes(2)).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date.utc(2023, 5, 1, hour: 8)], ofItemAtPath: file.path())

            let asset = try #require(try await PhotoLibraryClient.folder(folder).assets(since: nil).first)

            #expect(asset.capturedAt == nil)
            #expect(asset.modifiedAt == .utc(2023, 5, 1, hour: 8))
            #expect(asset.location == nil)
        }
    }

    @Test func captureDateReadsEXIFWithItsOffsetFromTheImageData() async throws {
        try await withFolder { folder in
            try TestImage.jpeg(TestImage.stripes(2), capturedAt: "2025:11:16 10:53:44", offset: "+01:00").write(to: folder.appending(path: "camera.jpeg"))
            try TestImage.jpeg(TestImage.stripes(3)).write(to: folder.appending(path: "messenger.jpeg"))
            let library = PhotoLibraryClient.folder(folder)

            #expect(try await library.captureDate(localIdentifier: "camera.jpeg") == .utc(2025, 11, 16, hour: 9, minute: 53).addingTimeInterval(44))
            #expect(try await library.captureDate(localIdentifier: "messenger.jpeg") == nil)
            await #expect(throws: CocoaError.self) {
                try await library.captureDate(localIdentifier: "missing.jpeg")
            }
        }
    }

    @Test func readsEXIFTimeWithoutOffsetInTheLocalTimeZone() async throws {
        try await withFolder { folder in
            try TestImage.jpeg(TestImage.stripes(2), capturedAt: "2025:07:01 12:00:00").write(to: folder.appending(path: "a.jpeg"))

            let asset = try #require(try await PhotoLibraryClient.folder(folder).assets(since: nil).first)

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            #expect(asset.capturedAt == calendar.date(from: DateComponents(year: 2025, month: 7, day: 1, hour: 12)))
        }
    }

    @Test func sinceKeepsPhotosTakenOrChangedLater() async throws {
        try await withFolder { folder in
            let old = folder.appending(path: "old.jpeg")
            let edited = folder.appending(path: "edited.jpeg")
            let new = folder.appending(path: "new.jpeg")
            try TestImage.jpeg(TestImage.stripes(2), capturedAt: "2024:01:01 10:00:00", offset: "+00:00").write(to: old)
            try TestImage.jpeg(TestImage.stripes(3), capturedAt: "2024:01:01 11:00:00", offset: "+00:00").write(to: edited)
            try TestImage.jpeg(TestImage.stripes(4), capturedAt: "2025:01:01 10:00:00", offset: "+00:00").write(to: new)
            try FileManager.default.setAttributes([.modificationDate: Date.utc(2024, 1, 1, hour: 10)], ofItemAtPath: old.path())
            try FileManager.default.setAttributes([.modificationDate: Date.utc(2025, 6, 1)], ofItemAtPath: edited.path())
            try FileManager.default.setAttributes([.modificationDate: Date.utc(2025, 1, 1, hour: 10)], ofItemAtPath: new.path())

            let assets = try await PhotoLibraryClient.folder(folder).assets(since: .utc(2024, 6, 1))

            #expect(assets.map(\.localIdentifier) == ["new.jpeg", "edited.jpeg"])
        }
    }

    @Test func loadsTheImageDownscaledAndUprightFromItsEXIFOrientation() async throws {
        try await withFolder { folder in
            // Orientation 6: the stored landscape pixels display as portrait.
            try TestImage.jpeg(TestImage.stripes(3, width: 800, height: 400), orientation: 6)
                .write(to: folder.appending(path: "rotated.jpeg"))

            let data = try await PhotoLibraryClient.folder(folder).image(localIdentifier: "rotated.jpeg", maxPixelSize: 200)

            let size = try TestImage.size(of: data)
            #expect(size.width == 100)
            #expect(size.height == 200)
        }
    }

    @Test func loadingAMissingFileThrows() async throws {
        try await withFolder { folder in
            await #expect(throws: CocoaError.self) {
                try await PhotoLibraryClient.folder(folder).image(localIdentifier: "missing.jpeg", maxPixelSize: 200)
            }
        }
    }

    @Test func cloudIdentifierRoundTripsThroughTheFileName() async throws {
        try await withFolder { folder in
            try TestImage.jpeg(TestImage.stripes(2)).write(to: folder.appending(path: "IMG_0124 (1).jpeg"))
            let library = PhotoLibraryClient.folder(folder)

            let cloudIdentifier = try await library.cloudIdentifier(localIdentifier: "IMG_0124 (1).jpeg")

            #expect(cloudIdentifier == "folder:IMG_0124 (1).jpeg")
            #expect(try await library.localIdentifier(cloudIdentifier: "folder:IMG_0124 (1).jpeg") == "IMG_0124 (1).jpeg")
            #expect(try await library.localIdentifier(cloudIdentifier: "folder:gone.jpeg") == nil)
            #expect(try await library.localIdentifier(cloudIdentifier: "photokit-cloud-id") == nil)
            #expect(try await library.authorizationStatus() == .authorized)
            #expect(try await library.requestAuthorization() == .authorized)
        }
    }

    @Test func manyIdentifiersMapInOneLookupAndOnlyExistingFilesResolve() async throws {
        try await withFolder { folder in
            try TestImage.jpeg(TestImage.stripes(2)).write(to: folder.appending(path: "IMG_1.jpeg"))
            let library = PhotoLibraryClient.folder(folder)

            #expect(try await library.cloudIdentifiers(["IMG_1.jpeg"]) == ["IMG_1.jpeg": "folder:IMG_1.jpeg"])
            #expect(
                try await library.syncedLocalIdentifiers(["folder:IMG_1.jpeg", "folder:gone.jpeg", "photokit-cloud-id"])
                    == ["folder:IMG_1.jpeg": "IMG_1.jpeg"]
            )
        }
    }
}

private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = try TestImage.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}
