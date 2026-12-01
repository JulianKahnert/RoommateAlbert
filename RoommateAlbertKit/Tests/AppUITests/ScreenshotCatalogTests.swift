import CoreGraphics
import Dependencies
import Foundation
import ImageIO
import Models
import RecognitionDemo
import SQLiteData
import Testing
import TestSupport
import UniformTypeIdentifiers

@Suite struct ScreenshotCatalogTests {
    @Test func candidatesPointAtTheFolderPhotos() async throws {
        try await withScreenshotCatalog { db in
            let candidates = try candidatesByID(db)
            #expect(candidates[UUID(1)]?.photoCloudIdentifier == "folder:electricity.jpg")
            #expect(candidates[UUID(3)]?.photoCloudIdentifier == "folder:electricity.jpg")
            #expect(candidates[UUID(2)]?.photoCloudIdentifier == "folder:water.jpg")
        }
    }

    @Test func candidatesReadTheValuesThePhotosShow() async throws {
        try await withScreenshotCatalog { db in
            let candidates = try candidatesByID(db)
            #expect(candidates[UUID(1)]?.readValues.first?.value == 33_644_700)
            #expect(candidates[UUID(2)]?.readValues.first?.value == 880_518)
        }
    }

    // The rebase shifts values up by a large delta; a negative one would mean a sign error.
    @Test func noReadingDropsToOrBelowZero() async throws {
        try await withScreenshotCatalog { db in
            let minimum = try Reading.select(\.value).fetchAll(db).min()
            #expect((try #require(minimum)) > 0)
        }
    }

    @Test func germanLocaleRenamesTheMetersAndTheWaterRegister() async throws {
        try await withScreenshotCatalog(locale: Locale(identifier: "de_DE")) { db in
            try #expect(Meter.find(UUID(1)).fetchOne(db)?.name == "Strom")
            try #expect(Meter.find(UUID(2)).fetchOne(db)?.name == "Kaltwasser")
            try #expect(Register.find(UUID(3)).fetchOne(db)?.name == "Wasser")
        }
    }

    @Test func englishLocaleKeepsThePreviewCatalogsNames() async throws {
        try await withScreenshotCatalog(locale: Locale(identifier: "en_US")) { db in
            try #expect(Meter.find(UUID(1)).fetchOne(db)?.name == "Electricity")
            try #expect(Meter.find(UUID(2)).fetchOne(db)?.name == "Cold water")
        }
    }

    @Test func everyDateMovesIntoNowsYearAndNeverPastNow() async throws {
        let now = Date.utc(2026, 9, 28, hour: 12)
        try await withScreenshotCatalog(now: now) { db in
            let readingDates = try Reading.select(\.readAt).fetchAll(db)
            let candidateDates = try PhotoCandidate.select(\.capturedAt).fetchAll(db)
            #expect((readingDates + candidateDates).allSatisfy { $0 <= now })
            #expect(Calendar.utcGregorian.component(.year, from: try #require(readingDates.max())) == 2026)
        }
    }

    // The old water device's original installedAt (2017) is 8 years before its removal; shifting
    // both by the same whole-year delta would keep that gap and show a stale-looking install date.
    @Test func theRemovedWaterDevicesInstalledDateStaysCloseToItsRemoval() async throws {
        try await withScreenshotCatalog { db in
            let device = try #require(try MeterDevice.find(UUID(3)).fetchOne(db))
            let removedAt = try #require(device.removedAt)
            let years = Calendar.utcGregorian.dateComponents([.year], from: device.installedAt, to: removedAt).year
            #expect(years == 1)
        }
    }

    // The dearer tariff starts on 1 January 2025 in the preview catalog, between its readings.
    @Test func theDearerElectricityTariffMovesWithTheReadings() async throws {
        try await withScreenshotCatalog { db in
            let starts = try Tariff.order(by: \.id).fetchAll(db).map(\.validFrom)
            #expect(starts == [nil, .utc(2026, 1, 1), nil])
        }
    }

    @Test func statisticsMonthIsTheShiftedJanuaryReading() async throws {
        try await withScreenshotCatalog { db in
            let month = try #require(try ScreenshotCatalog.statisticsMonth(in: db))
            #expect(Calendar.utcGregorian.component(.month, from: month) == 1)
        }
    }

    private func candidatesByID(_ db: Database) throws -> [UUID: PhotoCandidate] {
        Dictionary(uniqueKeysWithValues: try PhotoCandidate.fetchAll(db).map { ($0.id, $0) })
    }

    private func withScreenshotCatalog(
        locale: Locale = Locale(identifier: "en_US"),
        now: Date = Date.utc(2026, 9, 28, hour: 12),
        _ assertions: @Sendable (Database) throws -> Void
    ) async throws {
        let photos = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: photos) }
        try writeJPEG(to: photos.appending(path: "electricity.jpg"))
        try writeJPEG(to: photos.appending(path: "water.jpg"))
        try await withDependencies {
            try $0.bootstrapScreenshotCatalog(photos: photos, locale: locale, now: now)
        } operation: {
            @Dependency(\.defaultDatabase) var database
            try await database.read { db in try assertions(db) }
        }
    }

    /// A minimal but valid JPEG; the catalog only stores its bytes, never decodes them.
    private func writeJPEG(to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
