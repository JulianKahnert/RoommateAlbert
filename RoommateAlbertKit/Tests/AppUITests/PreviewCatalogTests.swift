import Dependencies
import DependenciesTestSupport
import Foundation
import ImageIO
import Models
import RecognitionDemo
import SQLiteData
import Testing
import TestSupport

@Suite(.dependencies { try $0.bootstrapPreviewCatalog() })
struct PreviewCatalogTests {
    @Dependency(\.defaultDatabase) var database

    @Test func seedsTheRowsThePreviewsShow() throws {
        let counts = try database.read { db in
            [
                try Meter.count().fetchOne(db),
                try MeterDevice.count().fetchOne(db),
                try Register.count().fetchOne(db),
                try Reading.count().fetchOne(db),
                try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.open) }.count().fetchOne(db),
                try ReadingPhoto.count().fetchOne(db),
                try Tariff.count().fetchOne(db),
                try TariffPrice.count().fetchOne(db)
            ]
        }
        // 13 HT + 13 NT readings; water has 9 on the old device and 5 on the new one. Electricity has
        // two tariffs with a price each for HT and NT, water one with a price.
        #expect(counts == [2, 3, 3, 40, 3, 1, 3, 5])
    }

    @Test func everyTariffPricesEveryRegisterOfItsMeter() throws {
        let (tariffs, prices, registers) = try database.read { db in
            try (Tariff.all.fetchAll(db), TariffPrice.all.fetchAll(db), Register.all.fetchAll(db))
        }
        for tariff in tariffs {
            let meterRegisters = Set(registers.filter { $0.meterID == tariff.meterID }.map(\.id))
            #expect(Set(prices.filter { $0.tariffID == tariff.id }.map(\.registerID)) == meterRegisters)
        }
    }

    @Test func electricityGetsADearerTariffOnTheFirstDayOf2025() throws {
        let (tariffs, prices) = try database.read { db in
            try (Tariff.where { $0.meterID.eq(UUID(1)) }.fetchAll(db), TariffPrice.all.fetchAll(db))
        }
        let priced = Costs.sorted(tariffs.map { tariff in PricedTariff(tariff: tariff, prices: prices.filter { $0.tariffID == tariff.id }) })

        #expect(priced.map(\.tariff.validFrom) == [nil, .utc(2025, 1, 1)])
        #expect(Costs.tariff(on: .utc(2024, 12, 31), in: priced)?.price(of: UUID(1)) == 342_000)
        #expect(Costs.tariff(on: .utc(2025, 1, 1), in: priced)?.price(of: UUID(1)) == 358_000)
    }

    @Test func theLatestHighTariffReadingKeepsItsPhoto() throws {
        let (latest, photo) = try database.read { db in
            try (
                Reading.where { $0.registerID.eq(UUID(1)) }.order { $0.readAt.desc() }.select(\.id).fetchOne(db),
                ReadingPhoto.fetchOne(db)
            )
        }
        #expect(photo?.readingID == latest)
        let image = try #require(photo?.image)
        #expect(CGImageSourceCreateWithData(image as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil)
    }

    @Test func onlyTheNightCandidateBreaksPlausibility() throws {
        let verdicts = try database.read { db in
            try PhotoCandidate.order(by: \.capturedAt).fetchAll(db).map { candidate in
                let value = try #require(candidate.readValues.first)
                let deviceID = try #require(candidate.deviceID)
                let device = try #require(try MeterDevice.find(deviceID).fetchOne(db))
                // The water candidate names no register; its meter has only one.
                let meterRegister = try Register.where { $0.meterID.eq(device.meterID) }.fetchOne(db)
                let registerID = try #require(value.registerID ?? meterRegister?.id)
                let history = try Reading.where { $0.registerID.eq(registerID) }.fetchAll(db)
                return Plausibility.check(value: value.value, readAt: candidate.capturedAt, deviceID: deviceID, history: history)
            }
        }
        #expect(verdicts == [.decreasing, .plausible, .plausible])
    }

    @Test func everyCandidatePhotoLoadsFromTheDemoLibrary() async throws {
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        let candidates = try await database.read { db in try PhotoCandidate.all.fetchAll(db) }
        #expect(candidates.count == 3)
        for candidate in candidates {
            let localIdentifier = try #require(try await photoLibrary.localIdentifier(candidate.photoCloudIdentifier))
            let data = try await photoLibrary.image(localIdentifier, 900)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 160 && image.height == 120)
        }
    }
}
