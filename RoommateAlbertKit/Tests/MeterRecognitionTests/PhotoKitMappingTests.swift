import CoreLocation
import Foundation
import Models
@testable import PhotoLibrary
import Photos
import Testing
import TestSupport

/// The pure parts of `PhotoLibraryClient.photoKit`; the library itself needs a device or simulator
/// with photo access, which `swift test` does not have.
@Suite struct PhotoKitMappingTests {
    @Test func restrictedAccessCountsAsDenied() {
        #expect(PhotoLibraryAuthorization(PHAuthorizationStatus.notDetermined) == .notDetermined)
        #expect(PhotoLibraryAuthorization(PHAuthorizationStatus.restricted) == .denied)
        #expect(PhotoLibraryAuthorization(PHAuthorizationStatus.denied) == .denied)
        #expect(PhotoLibraryAuthorization(PHAuthorizationStatus.limited) == .limited)
        #expect(PhotoLibraryAuthorization(PHAuthorizationStatus.authorized) == .authorized)
    }

    @Test func anAssetKeepsItsDatesPlaceAndScreenshotFlag() {
        let asset = PhotoAsset(
            localIdentifier: "A/L0/001",
            creationDate: .utc(2025, 3, 1),
            modificationDate: .utc(2025, 3, 2),
            location: CLLocation(latitude: 52.52, longitude: 13.405),
            mediaSubtypes: [.photoHDR, .photoScreenshot]
        )

        #expect(asset == PhotoAsset(
            localIdentifier: "A/L0/001",
            capturedAt: .utc(2025, 3, 1),
            modifiedAt: .utc(2025, 3, 2),
            location: GeoCoordinate(latitude: 52.52, longitude: 13.405),
            isScreenshot: true
        ))
    }

    @Test func anInvalidCoordinateIsNoPlace() {
        let asset = PhotoAsset(
            localIdentifier: "A/L0/001",
            creationDate: nil,
            modificationDate: nil,
            location: CLLocation(coordinate: kCLLocationCoordinate2DInvalid, altitude: 0, horizontalAccuracy: -1, verticalAccuracy: -1, timestamp: .now),
            mediaSubtypes: [.photoLive]
        )

        #expect(asset.location == nil)
        #expect(asset.isScreenshot == false)
    }

    @Test func theFetchFindsPhotosCreatedOrModifiedAfterTheDateNewestFirst() throws {
        let options = PhotoKitLibrary.fetchOptions(since: .utc(2025, 3, 1))
        let predicate = try #require(options.predicate)

        #expect(predicate.evaluate(with: ["creationDate": Date.utc(2025, 3, 2), "modificationDate": Date.utc(2025, 3, 2)]))
        #expect(predicate.evaluate(with: ["creationDate": Date.utc(2025, 2, 1), "modificationDate": Date.utc(2025, 3, 2)]))
        #expect(!predicate.evaluate(with: ["creationDate": Date.utc(2025, 2, 1), "modificationDate": Date.utc(2025, 2, 1)]))
        #expect(options.sortDescriptors == [NSSortDescriptor(key: "creationDate", ascending: false)])
        #expect(PhotoKitLibrary.fetchOptions(since: nil).predicate == nil)
    }

    @Test func aCloudIdentifierIsStoredAsItsStringValue() {
        let cloudIdentifier = PHCloudIdentifier(stringValue: "5C1C1F3B-0F1E-4B8D-9E5E-3B0C8C6F7A10:001:AYp0")

        let stored = PhotoKitLibrary.storedIdentifier(for: "A/L0/001", mapping: .success(cloudIdentifier))

        #expect(stored == "5C1C1F3B-0F1E-4B8D-9E5E-3B0C8C6F7A10:001:AYp0")
        #expect(PhotoKitLibrary.fallbackLocalIdentifier(stored) == nil)
    }

    @Test func withoutACloudIdentifierTheLocalOneIsStoredAndResolvesBack() {
        let notFound = PHPhotosError(.identifierNotFound)

        let failed = PhotoKitLibrary.storedIdentifier(for: "A/L0/001", mapping: .failure(notFound))
        let missing = PhotoKitLibrary.storedIdentifier(for: "B/L0/001", mapping: nil)

        #expect(failed == "local:A/L0/001")
        #expect(missing == "local:B/L0/001")
        #expect(PhotoKitLibrary.fallbackLocalIdentifier(failed) == "A/L0/001")
    }

    @Test func aResolvedCloudIdentifierGivesItsLocalIdentifier() {
        #expect(PhotoKitLibrary.localIdentifier(from: .success("A/L0/001")) == "A/L0/001")
        #expect(PhotoKitLibrary.localIdentifier(from: .failure(PHPhotosError(.identifierNotFound))) == nil)
        #expect(PhotoKitLibrary.localIdentifier(from: nil) == nil)
    }

    @Test func aPhotoFoundTwiceByItsContentResolvesToTheFirstCopy() {
        let duplicates = PHPhotosError(.multipleIdentifiersFound, userInfo: [PHLocalIdentifiersErrorKey: ["A/L0/001", "B/L0/001"]])

        #expect(PhotoKitLibrary.localIdentifier(from: .failure(duplicates)) == "A/L0/001")
    }

    @Test func theImageRequestHandsOverItsDataOrTheReasonItHasNone() throws {
        #expect(try PhotoKitLibrary.requestedData(Data([1, 2]), info: nil) == Data([1, 2]))
        #expect(try PhotoKitLibrary.requestedData("image", info: nil) == "image")
        #expect(throws: CancellationError.self) {
            try PhotoKitLibrary.requestedData(nil as Data?, info: [PHImageCancelledKey: true])
        }
        #expect(throws: PHPhotosError(.networkError)) {
            try PhotoKitLibrary.requestedData(nil as Data?, info: [PHImageErrorKey: PHPhotosError(.networkError)])
        }
        #expect(throws: PHPhotosError(.missingResource)) {
            try PhotoKitLibrary.requestedData(nil as Data?, info: [:])
        }
    }
}
