import CoreGraphics
import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import ImageIO
import InMemoryLogging
import Logging
@testable import Models
import SQLiteData
import Testing
import TestSupport
import UniformTypeIdentifiers

extension BaseSuite {
    @Suite struct ScanPipelineTests {
        @Dependency(\.defaultDatabase) var database
        let log = LockIsolated<[String]>([])

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Gas", kind: .gas, latitude: 52.52, longitude: 13.405)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "14305921", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2021, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-gas".utf8), visionRevision: 2)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 43_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 43_100_000, readAt: .utc(2025, 2, 1), source: .manual)

                    // Imported: no serial number, so its photos can only ever be probable.
                    Meter(id: UUID(-2), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
                    Register(id: UUID(-2), meterID: UUID(-2), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-2), deviceID: UUID(-2), image: Data(), featurePrint: Data("ref-water".utf8), visionRevision: 2)
                }
            }
        }

        @Test func aLegibleSerialMakesACertainCandidateWithItsReading() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"])

            let events = try await scan([photo])

            expectNoDifference(events, [
                .progress(PhotoScanProgress(processed: 0, total: 1)),
                .progress(PhotoScanProgress(processed: 1, total: 1)),
                .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1))
            ])
            try expectNoDifference(candidates(), [
                PhotoCandidate(
                    id: UUID(1),
                    photoCloudIdentifier: "cloud/IMG_1",
                    capturedAt: .utc(2025, 3, 1),
                    deviceID: UUID(-1),
                    distance: 0.2,
                    readSerialNumber: "14305921",
                    readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 43_371_610, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))],
                    tier: .certain,
                    state: .open
                )
            ])
            // An open suggestion gets no marker: other devices search the photo themselves.
            try expectNoDifference(scannedAssets(), [
                ScannedAsset(id: UUID(0), localIdentifier: "IMG_1", assetModifiedAt: nil, featurePrint: Data("IMG_1".utf8), visionRevision: 2, searchedPhotoID: nil, markerChecked: true)
            ])
        }

        @Test func aPassLogsWhatItQueuedAndWhatItFound() async throws {
            let photos = [
                FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"]),
                FakePhoto("IMG_2", capturedAt: .utc(2025, 3, 2), isScreenshot: true, distances: [:])
            ]
            let handler = InMemoryLogHandler()

            _ = try await PhotoScanLog.$logger.withValue(Logger(label: "PhotoScan") { _ in handler }) {
                try await scan(photos)
            }

            let start = try #require(handler.entries.first { $0.message == "Searching photos" })
            #expect(start.level == .info)
            #expect(start.metadata["library"] == "2")
            #expect(start.metadata["queued"] == "1")
            let summary = try #require(handler.entries.first { $0.message == "Searched photos" })
            #expect(summary.level == .info)
            #expect(summary.metadata["scannedPhotos"] == "1")
            #expect(summary.metadata["newCandidates"] == "1")
            #expect(summary.metadata["failedPhotos"] == "0")
            #expect(summary.metadata["duration"] != nil)
        }

        @Test func withoutALegibleNumberTheClosestDeviceIsProbable() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.3, "ref-water": 0.2], texts: ["00294"])

            _ = try await scan([photo])

            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .probable)
            #expect(candidate.deviceID == UUID(-2))
            #expect(candidate.distance == 0.2)
            #expect(candidate.readSerialNumber == nil)
            #expect(candidate.readValues == [PhotoCandidate.ReadValue(registerID: UUID(-2), value: 294_000, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))])
        }

        @Test func aBarcodeShapedLikeAnotherMetersSerialRejectsThePhoto() async throws {
            try seedHotWaterMeter()
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], barcodes: [Self.otherHotWaterBarcode])

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0)))
            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .rejected)
            #expect(candidate.deviceID == UUID(-1))
            #expect(candidate.readSerialNumber == Self.otherHotWaterBarcode)
            #expect(candidate.readValues.isEmpty)
        }

        // MARK: - Another number of the lookalike's shape

        @Test func aPhotoLikeAMeterWithAnotherNumberOfItsShapeAsksAboutANewDevice() async throws {
            // A new meter starts low; the old one's history would call `00012.345` running back
            // and pick the small `43180000` instead.
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                tallTexts: ["00012345"],
                smallTexts: ["43180000"],
                barcodes: ["98765432"]
            )

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .newDevice)
            #expect(candidate.deviceID == UUID(-1))
            #expect(candidate.distance == 0.2)
            #expect(candidate.readSerialNumber == "98765432")
            #expect(candidate.readValues == [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 12_345, boundingBox: CGRect(x: 0.1, y: 0.3, width: 0.5, height: 0.08))])
        }

        @Test func severalOtherNumbersLeaveTheNumberOfTheNewDeviceOpen() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], barcodes: ["98765432", "55551111"])

            _ = try await scan([photo])

            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .newDevice)
            #expect(candidate.readSerialNumber == nil)
        }

        @Test func aPickedPhotoWithAnotherNumberOfItsShapeAsksAboutANewDeviceToo() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9], barcodes: ["98765432"])

            let events = try await scan([photo], picked: ["IMG_1"], fallbackMeterID: UUID(-1))

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().map(\.tier) == [.newDevice])
            #expect(try candidates().map(\.readSerialNumber) == ["98765432"])
        }

        @Test func aForeignBarcodeCannotRejectADeviceWithoutNumber() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-water": 0.2], barcodes: ["14305999"])

            _ = try await scan([photo])

            #expect(try candidates().map(\.tier) == [.probable])
        }

        @Test func aPhotoUnlikeEveryReferenceIsRememberedButNeitherReadNorProposed() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9, "ref-water": 0.8])

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0)))
            #expect(try candidates().isEmpty)
            #expect(try scannedAssets().map(\.localIdentifier) == ["IMG_1"])
            #expect(log.value == ["image IMG_1 512"])
        }

        @Test func photosAlreadyScannedAreSkippedOnTheNextPass() async throws {
            // A file date finer than the database's milliseconds must still count as unchanged.
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), modifiedAt: Date(timeIntervalSince1970: 1_750_000_000.123_456_7), distances: ["ref-gas": 0.2])

            _ = try await scan([photo])
            let second = try await scan([photo])

            #expect(second == [.progress(PhotoScanProgress(processed: 0, total: 0)), .finished(PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))])
            #expect(try candidates().count == 1)
        }

        @Test func anEditedPhotoIsExaminedAgainWithoutASecondCandidate() async throws {
            var photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), modifiedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2])
            _ = try await scan([photo])
            photo.modifiedAt = .utc(2025, 4, 1)

            let second = try await scan([photo])

            #expect(second.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0)))
            #expect(try candidates().count == 1)
            #expect(try scannedAssets().map(\.assetModifiedAt) == [.utc(2025, 4, 1)])
        }

        @Test func screenshotsAndPhotosFarFromEveryMeterAreNeverLoaded() async throws {
            let photos = [
                FakePhoto("screenshot", capturedAt: .utc(2025, 3, 1), isScreenshot: true, distances: ["ref-gas": 0.2]),
                FakePhoto("holiday", capturedAt: .utc(2025, 3, 2), location: GeoCoordinate(latitude: 48.137, longitude: 11.575), distances: ["ref-gas": 0.2]),
                FakePhoto("basement", capturedAt: .utc(2025, 3, 3), location: GeoCoordinate(latitude: 52.5203, longitude: 13.4053), distances: ["ref-gas": 0.9]),
                FakePhoto("unknown place", capturedAt: .utc(2025, 3, 4), distances: ["ref-gas": 0.9])
            ]

            let events = try await scan(photos)

            #expect(events.first == .progress(PhotoScanProgress(processed: 0, total: 2)))
            #expect(log.value == ["image basement 512", "image unknown place 512"])
        }

        @Test func referencesOfAnotherRevisionAreNeverCompared() async throws {
            try await database.write { db in
                try db.seed {
                    MeterReference(id: UUID(-3), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-gas-old".utf8), visionRevision: 1)
                }
            }
            // The fake recognizer throws on mixed revisions, so a comparison would skip the photo and
            // leave no candidate.
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2, "ref-gas-old": 0.01])

            _ = try await scan([photo])

            #expect(try candidates().map(\.distance) == [0.2])
        }

        @Test func aPhotoWithoutCloudIdentifierWaitsForTheNextPass() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), hasCloudIdentifier: false, distances: ["ref-gas": 0.2])

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)))
            #expect(try scannedAssets().isEmpty)
        }

        @Test(arguments: [FakeFailure.image, .text])
        func aPhotoThatFailsIsSkippedAndTriedAgainOnTheNextPass(failure: FakeFailure) async throws {
            var broken = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"], failure: failure)
            let intact = FakePhoto("IMG_2", capturedAt: .utc(2025, 3, 2), distances: ["ref-gas": 0.2], texts: ["14305921"])

            let first = try await scan([broken, intact])

            #expect(first.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1, failedPhotos: 1)))
            #expect(try scannedAssets().map(\.localIdentifier) == ["IMG_2"])

            broken.failure = nil
            let second = try await scan([broken, intact])

            #expect(second.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().map(\.photoCloudIdentifier) == ["cloud/IMG_1", "cloud/IMG_2"])
        }

        @Test func onlyACandidateNeedsACloudIdentifier() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), hasCloudIdentifier: false, distances: ["ref-gas": 0.9])

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0)))
            #expect(try scannedAssets().map(\.localIdentifier) == ["IMG_1"])
        }

        @Test func thePlausibleReadingWinsOverALargerImplausibleOne() async throws {
            // Tall `12345678` would be 12 345.678 m³, far below the history of 43 100 m³.
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["14305921"],
                tallTexts: ["12345678"],
                smallTexts: ["43180000"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [43_180_000])
        }

        @Test func anMWhDisplayIsProposedInWattHoursAfterAKWhDevice() async throws {
            // Tall `00002.345` lies below the installation at 12 MWh; read as kWh, both lines would.
            try seedMegawattHourHeatMeter()
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2024, 6, 11),
                distances: ["ref-heat-new": 0.2],
                texts: ["7ABC1234567"],
                tallTexts: ["00002.345"],
                smallTexts: ["00012.345"]
            )

            _ = try await scan([photo])

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-4))
            #expect(candidate.tier == .certain)
            #expect(candidate.readValues.map(\.value) == [12_345_000])
        }

        @Test func aPhotoTakenBeforeAMeterWasAddedMatchesItsFirstDevice() async throws {
            // A meter added in the app gets a device installed that day; its older photos still count.
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2022, 6, 1), distances: ["ref-gas": 0.3, "ref-water": 0.1])

            _ = try await scan([photo])

            #expect(try candidates().map(\.deviceID) == [UUID(-2)])
        }

        @Test func aReplacementDeviceIsNoCandidateBeforeItWentIn() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Heat", kind: .heat)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2020, 1, 1), removedAt: .utc(2024, 6, 1))
                    MeterDevice(id: UUID(-4), meterID: UUID(-3), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2024, 6, 1))
                    MeterReference(id: UUID(-3), deviceID: UUID(-3), image: Data(), featurePrint: Data("ref-heat-old".utf8), visionRevision: 2)
                    MeterReference(id: UUID(-4), deviceID: UUID(-4), image: Data(), featurePrint: Data("ref-heat-new".utf8), visionRevision: 2)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2024, 3, 1), distances: ["ref-heat-old": 0.3, "ref-heat-new": 0.1])

            _ = try await scan([photo])

            #expect(try candidates().map(\.deviceID) == [UUID(-3)])
        }

        @Test func aDeviceWithoutReferencesIsSearchedWithItsMetersOtherDevices() async throws {
            try seedHeatMeterSwap(newReference: nil)
            let photos = [
                FakePhoto("IMG_1", capturedAt: .utc(2024, 9, 1), distances: ["ref-heat-old": 0.2], texts: ["7ABC1234567"]),
                FakePhoto("IMG_2", capturedAt: .utc(2024, 9, 2), distances: ["ref-heat-old": 0.3])
            ]

            _ = try await scan(photos)

            let candidates = try candidates()
            #expect(candidates.map(\.deviceID) == [UUID(-4), UUID(-4)])
            #expect(candidates.map(\.distance) == [0.2, 0.3])
            // The number decides identity, as for a device's own references.
            #expect(candidates.map(\.tier) == [.certain, .probable])
        }

        @Test func aDeviceWithReferencesOfItsOwnIsSearchedWithThoseAlone() async throws {
            try seedHeatMeterSwap(newReference: "ref-heat-new")
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2024, 9, 1), distances: ["ref-heat-old": 0.1, "ref-heat-new": 0.45])

            _ = try await scan([photo])

            #expect(try candidates().map(\.distance) == [0.45])
        }

        @Test func aPickedPhotoTakenBeforeAMeterWasAddedIsIdentifiedByItsSerialNumber() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "6HTL4177882056", integerDigits: 5, fractionDigits: 0, installedAt: .utc(2026, 9, 26))
                    Register(id: UUID(-3), meterID: UUID(-3), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-3), deviceID: UUID(-3), image: Data(), featurePrint: Data("ref-new-water".utf8), visionRevision: 2)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2024, 4, 1), distances: ["ref-new-water": 0.9], texts: ["6HTL4177882056", "00410"])

            _ = try await scan([photo], picked: ["IMG_1"])

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-3))
            #expect(candidate.tier == .certain)
        }

        @Test func aMeterWithTwoRegistersLeavesTheRegisterToTheUserWithoutALearnedCode() async throws {
            try seedElectricityMeter()
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues == [PhotoCandidate.ReadValue(obisCode: "2.8.0", value: 4_512_000, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))])
        }

        @Test func aLearnedRegisterCodeFilesThePhotoUnderItsRegister() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try seedConfirmed([("1.8.0", UUID(-3)), ("2.8.0", UUID(-4))])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.registerID == UUID(-4))
            #expect(value.obisCode == "2.8.0")
        }

        @Test func theMajorityOfConfirmationsDecidesTheRegisterOfACode() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try seedConfirmed([("2.8.0", UUID(-4)), ("2.8.0", UUID(-4)), ("2.8.0", UUID(-3))])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            #expect(try candidates().first { $0.state == .open }?.readValues.first?.registerID == UUID(-4))
        }

        @Test func aCodeWithoutLearnedRegisterLeavesTheRegisterEmpty() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try seedConfirmed([("1.8.0", UUID(-3))])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.first?.registerID == nil)
        }

        @Test func aPhotoWithoutCodeIsFiledUnderTheOneRegisterItsValueFitsAndSaysSo() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try seedHistory(netzbezug: 4_500_000, einspeisung: 9_000_000)
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "004512"])

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.registerID == UUID(-3))
            #expect(value.registerChoice == .history)
        }

        @Test(arguments: [(4_500_000, 4_500_000), (9_000_000, 9_000_000)])
        func aPhotoWithoutCodeStaysWithoutRegisterWhenTheHistoryFitsSeveralOrNone(netzbezug: Int, einspeisung: Int) async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            // 4_512_000 runs back against both when each is at 9 million, and against neither when both are at 4.5 million.
            try seedHistory(netzbezug: netzbezug, einspeisung: einspeisung)
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "004512"])

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.registerID == nil)
            #expect(value.registerChoice == nil)
        }

        @Test func aLearnedCodeWinsOverTheHistory() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try seedConfirmed([("1.8.0", UUID(-3)), ("2.8.0", UUID(-4))])
            try seedHistory(netzbezug: 4_500_000, einspeisung: 9_000_000)
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.registerID == UUID(-4))
            #expect(value.registerChoice == .code)
        }

        @Test func readingsNotConfirmedHereTeachNoCode() async throws {
            try seedElectricityMeter(registerNames: ["Netzbezug", "Einspeisung"])
            try await database.write { db in
                try db.seed {
                    // Imported and hand-entered readings, with photos and without a confirmed suggestion.
                    Reading(id: UUID(-20), registerID: UUID(-4), deviceID: UUID(-3), value: 4_000_000, readAt: .utc(2025, 1, 1), source: .import, photoCloudIdentifier: "legacy")
                    Reading(id: UUID(-21), registerID: UUID(-4), deviceID: UUID(-3), value: 4_100_000, readAt: .utc(2025, 1, 2), source: .manual, photoCloudIdentifier: "manual")
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.first?.registerID == nil)
        }

        @Test func aMeterWithTwoRegistersAsksTheModelForTheCodeTheTextLacks() async throws {
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "004512"], registerAnswer: "2,8,0")

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues == [PhotoCandidate.ReadValue(obisCode: "2.8.0", value: 4_512_000, boundingBox: FakePhoto.box)])
            #expect(log.value.filter { $0.hasPrefix("register") } == ["register IMG_1 whole photo"])
        }

        @Test func theCodeTextRecognitionReadWinsAndSparesTheQuestion() async throws {
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "1.8.0", "004512"], registerAnswer: "2.8.0")

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.obisCode) == ["1.8.0"])
            #expect(log.value.filter { $0.hasPrefix("register") }.isEmpty)
        }

        @Test(arguments: [["Consumption", "Feed-in"], ["Bezug 1.8.0", "Einspeisung 2.8.0"]])
        func aMeterWithoutARegisterNamedByItsCodeAloneNeverAsksForTheCode(registerNames: [String]) async throws {
            // Only a register named exactly by its code can narrow the histories; the question would cost a model call.
            try seedElectricityMeter(registerNames: registerNames)
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "004512"], registerAnswer: "2.8.0")

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.obisCode) == [nil])
            #expect(log.value.filter { $0.hasPrefix("register") }.isEmpty)
        }

        @Test func theRegisterQuestionLooksFurtherBeforeTheCounterThanTheCounterQuestion() async throws {
            // Recorded on IMG_8562 of messungen: the LCD's code stands left of the counter's region.
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-electricity": 0.1],
                texts: ["010482"],
                smallTexts: ["4 KRT02 9175 6208"],
                modelAnswers: [.wholeAndFraction: "010482"],
                registerAnswer: "1.8.0"
            )

            _ = try await scan([photo])

            let counter = try #require(log.value.first { $0.hasPrefix("model") }.flatMap(FakePhoto.region(in:)))
            let register = try #require(log.value.first { $0.hasPrefix("register") }.flatMap(FakePhoto.region(in:)))
            // The counter's region is the one measured: around the largest line that can be the display.
            let line = Quadrilateral(FakePhoto.box)
            let aroundLine = DisplayLocation(serial: line, display: line, aspectRatio: 0.75)
            #expect(counter == aroundLine.region(from: line, layout: DisplayLayout(integerDigits: 6, fractionDigits: 0, scale: .kilowattHours), aspectRatio: 0.75))
            #expect(register.boundingBox.width > counter.boundingBox.width)
            #expect(abs(register.boundingBox.maxX - counter.boundingBox.maxX) < 1e-9)
            #expect(abs(register.boundingBox.height - counter.boundingBox.height) < 1e-9)
            #expect(try candidates().first?.readValues.map(\.obisCode) == ["1.8.0"])
        }

        @Test func aRegisterQuestionThatThrowsKeepsTheValueAndIsLogged() async throws {
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-electricity": 0.1], texts: ["4 KRT02 9175 6208", "004512"], failure: .register)
            let handler = InMemoryLogHandler()

            let events = try await DisplayReaderLog.$logger.withValue(Logger(label: "DisplayReader") { _ in handler }) {
                try await scan([photo])
            }

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().first?.readValues == [PhotoCandidate.ReadValue(value: 4_512_000, boundingBox: FakePhoto.box)])
            let entry = try #require(handler.entries.first { $0.message == "The language model read no register code" })
            #expect(entry.level == .error)
        }

        @Test func aMeterWithOneRegisterNeverAsksForTheCode() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"], registerAnswer: "2.8.0")

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.obisCode) == [nil])
            #expect(log.value.filter { $0.hasPrefix("register") }.isEmpty)
        }

        @Test(arguments: [("1.8.0", 0), (nil, 800_000_000)] as [(String?, Int)])
        func aRegisterNamedByItsCodeJudgesThePhotoShowingIt(code: String?, expected: Int) async throws {
            // Recorded on IMG_5787 of fotos-b: the feed-in register's reading judged the
            // consumption register's `000000`, and a stray `800000` won.
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-3), registerID: UUID(-4), deviceID: UUID(-3), value: 93_398_000, readAt: .utc(2025, 1, 1), source: .manual)
                }
            }
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-electricity": 0.1],
                texts: ["4 KRT02 9175 6208"] + (code.map { [$0] } ?? []) + ["000000"],
                smallTexts: ["800000"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [expected])
        }

        @Test(arguments: [("1.8.0", 0), (nil, 800_000_000)] as [(String?, Int)])
        func aRegisterCodeTheModelReadJudgesLikeOneTextRecognitionRead(code: String?, expected: Int) async throws {
            try seedElectricityMeter(registerNames: ["1.8.0", "2.8.0"])
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-3), registerID: UUID(-4), deviceID: UUID(-3), value: 93_398_000, readAt: .utc(2025, 1, 1), source: .manual)
                }
            }
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-electricity": 0.1],
                texts: ["4 KRT02 9175 6208", "000000"],
                smallTexts: ["800000"],
                registerAnswer: code
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [expected])
        }

        @Test func severalPhotosAtOnceEachGetExaminedOnce() async throws {
            let photos = (1...5).map { FakePhoto("IMG_\($0)", capturedAt: .utc(2025, 3, $0), distances: ["ref-gas": 0.2], texts: ["14305921"]) }

            let events = try await scan(photos, concurrentPhotos: 3)

            #expect(events.count == 7)
            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 5, newCandidates: 5)))
            #expect(try Set(candidates().map(\.photoCloudIdentifier)) == Set(photos.map { "cloud/\($0.name)" }))
        }

        @Test func withoutReferenceImagesThereIsNothingToScan() async throws {
            try await database.write { db in try MeterReference.delete().execute(db) }

            let events = try await scan([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:])])

            #expect(events == [.finished(PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))])
            #expect(log.value.isEmpty)
        }

        @Test func theLanguageModelsReadingOfTheDisplayIsProposed() async throws {
            // Text recognition read the half-turned red drums as `9 1`; the model read them right.
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["14305921", "4 3 3 7 1,9 1E"],
                modelAnswers: [.wholeAndFraction: "43371.610"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
            // Every digit and near the value the history expects: one question is enough.
            #expect(log.value.filter { $0.hasPrefix("model") } == ["model IMG_1 wholeAndFraction whole photo"])
        }

        @Test func aDoubtfulFirstAnswerAsksTheModelAgainInTheOtherStyle() async throws {
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43371.61", .digits: "43371610"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
            #expect(log.value.filter { $0.hasPrefix("model") } == ["model IMG_1 wholeAndFraction whole photo", "model IMG_1 digits whole photo"])
        }

        @Test func aFailingLanguageModelLeavesTheTextReading() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"], failure: .model)

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
        }

        @Test func whereTheSerialNumberAndTheValueStoodIsKeptForLearning() async throws {
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                texts: ["4 3 3 7 1,6 1 0"],
                smallTexts: ["14305921"]
            )

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.geometry == PhotoCandidate.ReadingGeometry(
                serial: Quadrilateral(FakePhoto.smallBox),
                value: Quadrilateral(FakePhoto.box),
                aspectRatio: 0.75
            ))
        }

        @Test func aCandidateConfirmedAsProposedShowsTheModelWhereToLook() async throws {
            // A photo confirmed earlier: the drums 5 serial text heights above the serial number.
            let serial = Quadrilateral(CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = Quadrilateral(CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud/IMG_0",
                        capturedAt: .utc(2025, 2, 15),
                        deviceID: UUID(-1),
                        readValues: [
                            PhotoCandidate.ReadValue(
                                registerID: UUID(-1),
                                obisCode: nil,
                                value: 43_050_000,
                                boundingBox: drums.boundingBox,
                                geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: drums, aspectRatio: 0.75)
                            )
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 43_050_000, readAt: .utc(2025, 2, 15), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                }
            }
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000"]
            )

            _ = try await scan([photo])

            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            #expect(asked.hasPrefix("model IMG_1 wholeAndFraction region"))
            let region = try #require(FakePhoto.region(in: asked)).boundingBox
            // Measured from this photo's serial number, as far above it as on the confirmed one.
            let serialCenterY = FakePhoto.smallBox.midY
            #expect(abs(region.midY - (serialCenterY + 0.1)) < 1e-6)
        }

        @Test func anMWhCandidateWhoseRedDrumsWereCorrectedShowsTheModelWhereToLook() async throws {
            // Proposed as 12.999 MWh and confirmed as 12.345: the same whole MWh, so the same line.
            try seedMegawattHourHeatMeter()
            let serial = Quadrilateral(CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = Quadrilateral(CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud/IMG_0",
                        capturedAt: .utc(2024, 6, 5),
                        deviceID: UUID(-4),
                        readValues: [
                            PhotoCandidate.ReadValue(
                                registerID: UUID(-3),
                                obisCode: nil,
                                value: 12_999_000,
                                boundingBox: drums.boundingBox,
                                geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: drums, aspectRatio: 0.75)
                            )
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                    Reading(id: UUID(-6), registerID: UUID(-3), deviceID: UUID(-4), value: 12_345_000, readAt: .utc(2024, 6, 5), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                }
            }
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2024, 6, 11),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-heat-new": 0.2],
                smallTexts: ["7ABC1234567"],
                modelAnswers: [.wholeAndFraction: "00012.400"]
            )

            _ = try await scan([photo])

            // Around the learned spot, as far above the serial number as on the confirmed photo.
            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            let region = try #require(FakePhoto.region(in: asked)).boundingBox
            #expect(abs(region.midY - (FakePhoto.smallBox.midY + 0.1)) < 1e-6)
        }

        @Test func aModelAnswerThatIsTheSerialNumberIsNoReading() async throws {
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["4 3 3 7 1,6 1 0"],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "14305.921", .digits: "14305921"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
        }

        @Test func theLineOneDigitOffTeachesWhereTheDisplayStandsWhenTheModelReadItBetter() async throws {
            // Text recognition read the red drums as `9 1`; its line still shows where the drums are.
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                texts: ["4 3 3 7 1,9 1E"],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43371.610"]
            )

            _ = try await scan([photo])

            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.value == 43_371_610)
            #expect(value.boundingBox == FakePhoto.box)
            #expect(value.geometry?.value == Quadrilateral(FakePhoto.box))
        }

        @Test func theChosenLineKeepsItsPlaceWhenAnotherLineShowsTheSameDigits() async throws {
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["43371610"],
                tallTexts: ["43371610"],
                smallTexts: ["14305921"]
            )

            _ = try await scan([photo])

            #expect(try candidates().first?.readValues.first?.boundingBox == CGRect(x: 0.1, y: 0.3, width: 0.5, height: 0.08))
        }

        @Test func aSpotOutsideThePhotoLetsTheModelReadAllOfItAndClaimsNoBox() async throws {
            // Learned far above the serial number: from this photo's serial the spot lies outside.
            let serial = Quadrilateral(CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = Quadrilateral(CGRect(x: 0.3, y: 0.9, width: 0.3, height: 0.04))
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud/IMG_0",
                        capturedAt: .utc(2025, 2, 15),
                        deviceID: UUID(-1),
                        readValues: [
                            PhotoCandidate.ReadValue(
                                registerID: UUID(-1),
                                obisCode: nil,
                                value: 43_050_000,
                                boundingBox: drums.boundingBox,
                                geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: drums, aspectRatio: 0.75)
                            )
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 43_050_000, readAt: .utc(2025, 2, 15), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                }
            }
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                tallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000"]
            )

            _ = try await scan([photo])

            // The whole photo instead, upright as the serial number reads.
            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            #expect(try #require(FakePhoto.region(in: asked)) == Quadrilateral(CGRect(x: 0, y: 0, width: 1, height: 1)))
            let value = try #require(try candidates().first { $0.photoCloudIdentifier == "cloud/IMG_1" }?.readValues.first)
            #expect(value.value == 43_190_000)
            #expect(value.boundingBox == nil)
        }

        @Test func aPhotoOfAMeterOnItsSideReachesTheModelUpright() async throws {
            // The serial number reads from top to bottom; no spot is learned yet.
            let turned = Quadrilateral(topLeft: CGPoint(x: 0.3, y: 0.7), topRight: CGPoint(x: 0.3, y: 0.3), bottomRight: CGPoint(x: 0.27, y: 0.3), bottomLeft: CGPoint(x: 0.27, y: 0.7))
            var photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), pixelSize: CGSize(width: 30, height: 40), distances: ["ref-gas": 0.2], modelAnswers: [.wholeAndFraction: "43190.000"])
            photo.extraTexts = [RecognizedText(string: "14305921", confidence: 1, boundingBox: turned.boundingBox, quadrilateral: turned)]

            _ = try await scan([photo])

            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            // The photo's right edge is the top in reading direction.
            #expect(FakePhoto.region(in: asked) == Quadrilateral(
                topLeft: CGPoint(x: 1, y: 1),
                topRight: CGPoint(x: 1, y: 0),
                bottomRight: .zero,
                bottomLeft: CGPoint(x: 0, y: 1)
            ))
        }

        @Test func withoutASpotTheModelReadsTheDisplayWindowBesideTheSerialNumber() async throws {
            // fotos-a: text recognition reads no LCD digits, Vision detects the LCD's window.
            var photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000"]
            )
            photo.spotAnswers = [.wholeAndFraction: "43371.610"]
            photo.rectangles = [Quadrilateral(FakePhoto.window)]

            _ = try await scan([photo])

            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            #expect(FakePhoto.region(in: asked) == DisplayLocation.region(around: Quadrilateral(FakePhoto.window), from: Quadrilateral(FakePhoto.smallBox), aspectRatio: 0.75))
            let value = try #require(try candidates().first { $0.state == .open }?.readValues.first)
            #expect(value.value == 43_371_610)
            // The review zooms to the window, but its height is no text height to learn a spot from.
            #expect(value.boundingBox == Quadrilateral(FakePhoto.window).boundingBox)
            #expect(value.geometry == nil)
        }

        @Test func aFailingRectangleRequestStillReadsTheTextLines() async throws {
            let photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["4 3 3 7 1,6 1 0"],
                smallTexts: ["14305921"],
                failure: .rectangles
            )

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
        }

        @Test func theLiveClientRunsThisPipeline() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"])

            let events = try await withFakePorts([photo]) {
                try await PhotoScanClient.pipeline.scan().reduce(into: []) { $0.append($1) }
            }

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
        }

        // MARK: - EXIF capture date

        @Test func theEXIFCaptureDateBecomesTheCandidatesDate() async throws {
            // The library's own date is the save time, a day after the photo was taken.
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 2), exifDate: .utc(2025, 3, 1, hour: 9), distances: ["ref-gas": 0.2], texts: ["14305921"])

            _ = try await scan([photo])

            #expect(try candidates().map(\.capturedAt) == [.utc(2025, 3, 1, hour: 9)])
        }

        @Test func aLibraryPhotoWithoutEXIFCaptureDateBecomesNoCandidate() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), hasCaptureDate: false, distances: ["ref-gas": 0.2], texts: ["14305921"])

            let events = try await scan([photo])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0, photosWithoutCaptureDate: 1)))
            #expect(try candidates().isEmpty)
            // Remembered, so the next pass neither loads its original again nor counts it twice.
            #expect(try scannedAssets().map(\.localIdentifier) == ["IMG_1"])
            #expect(log.value == ["image IMG_1 512", "original IMG_1"])
        }

        @Test func onlyAPhotoThatLooksLikeAMeterLoadsItsOriginal() async throws {
            let photos = [
                FakePhoto("meter", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2]),
                FakePhoto("holiday", capturedAt: .utc(2025, 3, 2), distances: ["ref-gas": 0.9])
            ]

            _ = try await scan(photos)

            #expect(log.value.filter { $0.hasPrefix("original") } == ["original meter"])
        }

        // MARK: - Photos picked by hand

        @Test func aPickedPhotoUnlikeEveryMeterStillBecomesAVisibleCandidateWithoutMeter() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9, "ref-water": 0.8])

            let events = try await scan([photo], picked: ["IMG_1"])

            expectNoDifference(events, [
                .progress(PhotoScanProgress(processed: 0, total: 1)),
                .progress(PhotoScanProgress(processed: 1, total: 1)),
                .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1))
            ])
            try expectNoDifference(candidates(), [
                PhotoCandidate(id: UUID(0), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), tier: .probable, state: .open)
            ])
        }

        @Test func aPickedPhotoFallsBackToTheMeterItWasPickedFor() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9, "ref-water": 0.8], texts: ["00294"])

            _ = try await scan([photo], picked: ["IMG_1"], fallbackMeterID: UUID(-2))

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-2))
            #expect(candidate.distance == nil)
            #expect(candidate.tier == .probable)
            #expect(candidate.readValues == [PhotoCandidate.ReadValue(registerID: UUID(-2), value: 294_000, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))])
        }

        // MARK: Only one meter, no reference photos (fresh from the import)

        @Test func aPickedPhotoIsReadAsTheOnlyMetersDeviceWithoutReferences() async throws {
            try await keepOnlyTheImportedWaterMeterWithoutReferences()
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["00294"])
            let handler = InMemoryLogHandler()

            _ = try await PhotoScanLog.$logger.withValue(Logger(label: "PhotoScan") { _ in handler }) {
                try await scan([photo], picked: ["IMG_1"])
            }

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-2))
            #expect(candidate.distance == nil)
            #expect(candidate.tier == .probable)
            #expect(candidate.readValues == [PhotoCandidate.ReadValue(registerID: UUID(-2), value: 294_000, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))])
            let proposed = try #require(handler.entries.first { $0.message == "Proposed a picked photo" })
            #expect(proposed.metadata["guessSource"] == "singleDevice")
            #expect(proposed.metadata["readValues"] == "1")
        }

        @Test func aForeignNumberOnThePhotoOfTheOnlyActiveDeviceStaysProbable() async throws {
            // The archived gas meter's serial gives the barcode a known shape, so it reads as foreign.
            try await deleteAllReferences()
            try await database.write { db in
                try Meter.find(UUID(-1)).update { $0.isArchived = true }.execute(db)
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["00294"], barcodes: ["14305999"])

            _ = try await scan([photo], picked: ["IMG_1"])

            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .probable)
            #expect(candidate.deviceID == UUID(-2))
            #expect(candidate.readValues.map(\.value) == [294_000])
        }

        @Test func anArchivedMeterLeavesTheOtherAsTheOnlyDevice() async throws {
            try await deleteAllReferences()
            try await database.write { db in
                try Meter.find(UUID(-1)).update { $0.isArchived = true }.execute(db)
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["00294"])

            _ = try await scan([photo], picked: ["IMG_1"])

            #expect(try candidates().map(\.deviceID) == [UUID(-2)])
        }

        @Test func twoMetersWithoutReferencesLeaveAPickedPhotoWithoutMeter() async throws {
            try await deleteAllReferences()
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["00294"])
            let handler = InMemoryLogHandler()

            _ = try await PhotoScanLog.$logger.withValue(Logger(label: "PhotoScan") { _ in handler }) {
                try await scan([photo], picked: ["IMG_1"])
            }

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == nil)
            #expect(candidate.readValues.isEmpty)
            #expect(handler.entries.first { $0.message == "Proposed a picked photo" }?.metadata["guessSource"] == "none")
        }

        @Test func theMeterAPhotoWasPickedForWinsOverTheOnlyActiveDevice() async throws {
            // The gas meter is archived, so water would be the only device; the user named gas.
            try await deleteAllReferences()
            try await database.write { db in
                try Meter.find(UUID(-1)).update { $0.isArchived = true }.execute(db)
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["4 3 3 7 1,6 1 0"])

            _ = try await scan([photo], picked: ["IMG_1"], fallbackMeterID: UUID(-1))

            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-1))
            #expect(candidate.readValues.map(\.value) == [43_371_610])
        }

        @Test func theLibraryScanNeverFallsBackToTheOnlyDevice() async throws {
            // Without a lookalike the scan reads no text at all: the fallback is the picker's only.
            try await database.write { db in
                try Meter.find(UUID(-1)).delete().execute(db)
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-water": 0.9], texts: ["00294"])

            _ = try await scan([photo])

            #expect(try candidates().isEmpty)
        }

        private func deleteAllReferences() async throws {
            try await database.write { db in
                try MeterReference.delete().execute(db)
            }
        }

        private func keepOnlyTheImportedWaterMeterWithoutReferences() async throws {
            try await deleteAllReferences()
            try await database.write { db in
                try Meter.find(UUID(-1)).delete().execute(db)
            }
        }

        @Test func aLookalikeMeterWinsOverTheFallback() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2])

            _ = try await scan([photo], picked: ["IMG_1"], fallbackMeterID: UUID(-2))

            #expect(try candidates().map(\.deviceID) == [UUID(-1)])
        }

        @Test func aPickedPhotoIsIdentifiedByItsSerialNumberAlone() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9], texts: ["14305921", "4 3 3 7 1,6 1 0"])

            _ = try await scan([photo], picked: ["IMG_1"])

            let candidate = try #require(try candidates().first)
            #expect(candidate.tier == .certain)
            #expect(candidate.deviceID == UUID(-1))
            #expect(candidate.readValues.map(\.value) == [43_371_610])
        }

        @Test func aPickedPhotoWithAForeignNumberIsNeverRejected() async throws {
            try seedHotWaterMeter()
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], barcodes: [Self.otherHotWaterBarcode])

            let events = try await scan([photo], picked: ["IMG_1"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().map(\.tier) == [.probable])
        }

        @Test func aRejectedOrDismissedCandidateComesBackWhenPickedByHand() async throws {
            try seedHotWaterMeter()
            let rejected = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], barcodes: [Self.otherHotWaterBarcode])
            let dismissed = FakePhoto("IMG_2", capturedAt: .utc(2025, 3, 2), distances: ["ref-gas": 0.2], texts: ["14305921"])
            _ = try await scan([rejected, dismissed])
            try await database.write { db in
                try PhotoCandidate.where { $0.photoCloudIdentifier.eq("cloud/IMG_2") }.update { $0.state = PhotoCandidate.State.dismissed }.execute(db)
            }

            let events = try await scan([rejected, dismissed], picked: ["IMG_1", "IMG_2"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 2)))
            let reopened = try candidates()
            #expect(reopened.map(\.photoCloudIdentifier) == ["cloud/IMG_1", "cloud/IMG_2"])
            #expect(reopened.map(\.tier) == [.probable, .certain])
            #expect(reopened.map(\.state) == [.open, .open])
        }

        @Test func aPickedPhotoAlreadyInReviewIsNotAddedTwice() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"])
            _ = try await scan([photo], picked: ["IMG_1"])
            log.setValue([])

            let events = try await scan([photo], picked: ["IMG_1"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0, photosAlreadyInReview: 1)))
            #expect(try candidates().count == 1)
            #expect(log.value == ["original IMG_1"])
        }

        @Test func aPickedPhotoWhoseOpenCandidateHasNoMeterIsExaminedAgain() async throws {
            // An earlier build left such candidates behind when no meter could match yet.
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-9), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), tier: .probable, state: .open)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"])

            _ = try await scan([photo], picked: ["IMG_1"])

            let candidates = try candidates()
            #expect(candidates.map(\.id) == [UUID(-9)])
            #expect(candidates.first?.deviceID == UUID(-1))
        }

        @Test func aPickedPhotoThatIsAReadingsPhotoIsNotProposed() async throws {
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 43_200_000, readAt: .utc(2025, 3, 1), source: .photo, photoCloudIdentifier: "cloud/IMG_1")
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"])

            let events = try await scan([photo], picked: ["IMG_1"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0, photosAlreadyRead: 1)))
            #expect(try candidates().isEmpty)
        }

        @Test func aPickedPhotoWhoseReadingWasDeletedIsProposedAgain() async throws {
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-9), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .certain, state: .confirmed)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921"])

            let events = try await scan([photo], picked: ["IMG_1"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
            #expect(try candidates().map(\.state) == [.open])
        }

        @Test func aPickedPhotoWithoutEXIFCaptureDateIsRefusedAndNothingIsWritten() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), hasCaptureDate: false, distances: ["ref-gas": 0.2], texts: ["14305921"])

            let events = try await scan([photo], picked: ["IMG_1"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0, photosWithoutCaptureDate: 1)))
            #expect(try candidates().isEmpty)
            #expect(try scannedAssets().isEmpty)
            #expect(log.value == ["original IMG_1"])
        }

        @Test func aPickedPhotoThatFailsIsCountedAndTheOthersStillAdded() async throws {
            let broken = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], failure: .image)
            let intact = FakePhoto("IMG_2", capturedAt: .utc(2025, 3, 2), distances: ["ref-gas": 0.2])

            let events = try await scan([broken, intact], picked: ["IMG_1", "IMG_2"])

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1, failedPhotos: 1)))
            #expect(try candidates().map(\.photoCloudIdentifier) == ["cloud/IMG_2"])
        }

        @Test func theLiveClientRunsThePickedPipeline() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.9])

            let events = try await withFakePorts([photo]) {
                try await PhotoScanClient.pipeline.scanPhotos(["IMG_1"], nil).reduce(into: []) { $0.append($1) }
            }

            #expect(events.last == .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
        }

        private func scan(_ photos: [FakePhoto], concurrentPhotos: Int = 1) async throws -> [PhotoScanEvent] {
            // Own values, so recalibrating the pipeline never changes what these tests expect.
            let configuration = PhotoScan.Configuration(
                candidateThreshold: 0.5,
                featurePrintPixelSize: 512,
                recognitionPixelSize: 2_048,
                maximumDistanceFromMeter: 500,
                maximumConcurrentPhotos: concurrentPhotos
            )
            return try await withFakePorts(photos) {
                try await PhotoScan(configuration: configuration).run().reduce(into: []) { $0.append($1) }
            }
        }

        private func scan(_ photos: [FakePhoto], picked: [String], fallbackMeterID: Meter.ID? = nil) async throws -> [PhotoScanEvent] {
            let configuration = PhotoScan.Configuration(
                candidateThreshold: 0.5,
                featurePrintPixelSize: 512,
                recognitionPixelSize: 2_048,
                maximumDistanceFromMeter: 500,
                maximumConcurrentPhotos: 1
            )
            return try await withFakePorts(photos) {
                try await PhotoScan(configuration: configuration)
                    .run(pickedPhotos: picked, fallbackMeterID: fallbackMeterID)
                    .reduce(into: []) { $0.append($1) }
            }
        }

        private func withFakePorts<T>(_ photos: [FakePhoto], operation: () async throws -> T) async throws -> T {
            try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake(photos, log: log)
                $0[MeterRecognizer.self] = .fake(photos, log: log)
            } operation: {
                try await operation()
            }
        }

        private func candidates() throws -> [PhotoCandidate] {
            try database.read { db in try PhotoCandidate.order(by: \.capturedAt).fetchAll(db) }
        }

        private func scannedAssets() throws -> [ScannedAsset] {
            try database.read { db in try ScannedAsset.all.fetchAll(db) }
        }

        /// An electricity meter with a consumption and a feed-in register.
        /// Confirmed suggestions of the electricity device, each with the code it read and the register the user filed its reading under.
        private func seedConfirmed(_ filed: [(code: String, registerID: Register.ID)]) throws {
            try database.write { db in
                for (index, entry) in filed.enumerated() {
                    let identifier = "confirmed-\(UUID().uuidString)"
                    try db.seed {
                        PhotoCandidate(
                            id: UUID(),
                            photoCloudIdentifier: identifier,
                            capturedAt: .utc(2025, 2, 1 + index),
                            deviceID: UUID(-3),
                            readValues: [PhotoCandidate.ReadValue(obisCode: entry.code, value: 4_500_000 + index * 1000)],
                            tier: .certain,
                            state: .confirmed
                        )
                        Reading(id: UUID(), registerID: entry.registerID, deviceID: UUID(-3), value: 4_500_000 + index * 1000, readAt: .utc(2025, 2, 1 + index), source: .photo, photoCloudIdentifier: identifier)
                    }
                }
            }
        }

        /// One hand-entered reading per register on 2025-02-01, which teaches no code.
        private func seedHistory(netzbezug: Int, einspeisung: Int) throws {
            try database.write { db in
                try db.seed {
                    Reading(id: UUID(-30), registerID: UUID(-3), deviceID: UUID(-3), value: netzbezug, readAt: .utc(2025, 2, 1), source: .manual)
                    Reading(id: UUID(-31), registerID: UUID(-4), deviceID: UUID(-3), value: einspeisung, readAt: .utc(2025, 2, 1), source: .manual)
                }
            }
        }

        private func seedElectricityMeter(registerNames: [String] = ["Consumption", "Feed-in"]) throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "4KRT0291756208", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-3), meterID: UUID(-3), name: registerNames[0], unit: .wattHour)
                    Register(id: UUID(-4), meterID: UUID(-3), name: registerNames[1], unit: .wattHour)
                    MeterReference(id: UUID(-3), deviceID: UUID(-3), image: Data(), featurePrint: Data("ref-electricity".utf8), visionRevision: 2)
                }
            }
        }

        /// A heat meter whose device was replaced on 2024-06-01; the old one has a reference image.
        private func seedHeatMeterSwap(newReference: String?) throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Heat", kind: .heat)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "6XYZ7654321", integerDigits: 5, fractionDigits: 0, installedAt: .utc(2020, 1, 1), removedAt: .utc(2024, 6, 1))
                    MeterDevice(id: UUID(-4), meterID: UUID(-3), serialNumber: "7ABC1234567", integerDigits: 5, fractionDigits: 0, installedAt: .utc(2024, 6, 1))
                    Register(id: UUID(-3), meterID: UUID(-3), name: "Main", unit: .wattHour)
                    MeterReference(id: UUID(-3), deviceID: UUID(-3), image: Data(), featurePrint: Data("ref-heat-old".utf8), visionRevision: 2)
                }
                if let newReference {
                    try db.seed {
                        MeterReference(id: UUID(-4), deviceID: UUID(-4), image: Data(), featurePrint: Data(newReference.utf8), visionRevision: 2)
                    }
                }
            }
        }

        /// A heat meter whose kWh device, counting 30 kWh a day, was replaced on 2024-06-01 by one
        /// showing MWh with three decimals, installed at 12 MWh.
        private func seedMegawattHourHeatMeter() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Heat", kind: .heat)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "6XYZ7654321", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2020, 1, 1), removedAt: .utc(2024, 6, 1))
                    MeterDevice(
                        id: UUID(-4),
                        meterID: UUID(-3),
                        serialNumber: "7ABC1234567",
                        integerDigits: 5,
                        fractionDigits: 3,
                        installedAt: .utc(2024, 6, 1),
                        displayUnit: .megawattHour
                    )
                    Register(id: UUID(-3), meterID: UUID(-3), name: "Main", unit: .wattHour)
                    MeterReference(id: UUID(-4), deviceID: UUID(-4), image: Data(), featurePrint: Data("ref-heat-new".utf8), visionRevision: 2)
                    Reading(id: UUID(-3), registerID: UUID(-3), deviceID: UUID(-3), value: 40_000_000, readAt: .utc(2024, 5, 1), source: .manual)
                    Reading(id: UUID(-4), registerID: UUID(-3), deviceID: UUID(-3), value: 40_300_000, readAt: .utc(2024, 5, 11), source: .manual)
                    Reading(id: UUID(-5), registerID: UUID(-3), deviceID: UUID(-4), value: 12_000_000, readAt: .utc(2024, 6, 1), source: .manual)
                }
            }
        }

        /// A neighbour's hot water meter: ten digits, unlike the gas meter's eight.
        private static let otherHotWaterBarcode = "4017099999"

        // Without a reference image: no photo looks like it, but its serial's shape is known.
        private func seedHotWaterMeter() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Hot Water", kind: .hotWater)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "4017093105", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2021, 1, 1))
                    Register(id: UUID(-3), meterID: UUID(-3), name: "Main", unit: .liter)
                }
            }
        }
    }
}

/// Where a fake photo's examination throws.
enum FakeFailure: Sendable {
    case image
    case text
    case model
    /// Only the question for the register code throws.
    case register
    /// Only Vision's rectangle detection throws.
    case rectangles
}

/// A photo as the fake ports see it: its metadata, its distance to each reference print, and what Vision reads on it.
private struct FakePhoto: Sendable {
    var name: String
    var capturedAt: Date
    var modifiedAt: Date?
    var location: GeoCoordinate?
    var isScreenshot = false
    var hasCloudIdentifier = true
    /// EXIF `DateTimeOriginal`; `nil` for a photo without one, like an image saved from a messenger.
    var captureDate: Date?
    var distances: [String: Double]
    var texts: [String] = []
    var tallTexts: [String] = []
    var smallTexts: [String] = []
    var barcodes: [String] = []
    /// What the language model answers per style; none means no model runs.
    var modelAnswers: [DisplayReadingStyle: String] = [:]
    /// What it answers instead when asked about less than the whole photo, as on a learned spot.
    var spotAnswers: [DisplayReadingStyle: String] = [:]
    /// The register code it reads next to the counter; `nil` for none.
    var registerAnswer: String?
    /// Lines with corners of their own, such as a tilted serial number.
    var extraTexts: [RecognizedText] = []
    /// The rectangles Vision detects, such as a display's window.
    var rectangles: [Quadrilateral] = []
    /// A real JPEG header of this size, so the scan can measure the photo; plain bytes otherwise.
    var pixelSize: CGSize?
    var failure: FakeFailure?
    /// Further cloud identifiers PhotoKit resolves to this photo, as a content match can.
    var cloudAliases: [String] = []

    init(
        _ name: String,
        capturedAt: Date,
        modifiedAt: Date? = nil,
        location: GeoCoordinate? = nil,
        isScreenshot: Bool = false,
        hasCloudIdentifier: Bool = true,
        hasCaptureDate: Bool = true,
        exifDate: Date? = nil,
        pixelSize: CGSize? = nil,
        distances: [String: Double],
        texts: [String] = [],
        tallTexts: [String] = [],
        smallTexts: [String] = [],
        barcodes: [String] = [],
        modelAnswers: [DisplayReadingStyle: String] = [:],
        registerAnswer: String? = nil,
        failure: FakeFailure? = nil
    ) {
        self.name = name
        self.capturedAt = capturedAt
        self.modifiedAt = modifiedAt
        self.location = location
        self.isScreenshot = isScreenshot
        self.hasCloudIdentifier = hasCloudIdentifier
        captureDate = hasCaptureDate ? exifDate ?? capturedAt : nil
        self.distances = distances
        self.texts = texts
        self.tallTexts = tallTexts
        self.smallTexts = smallTexts
        self.barcodes = barcodes
        self.modelAnswers = modelAnswers
        self.registerAnswer = registerAnswer
        self.pixelSize = pixelSize
        self.failure = failure
    }

    static let box = CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05)
    static let smallBox = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.02)
    /// An LCD's window just above `smallBox`, three times as wide as tall on a 30 × 40 photo.
    static let window = CGRect(x: 0.08, y: 0.14, width: 0.3, height: 0.07)

    /// The bytes the fake library hands out: a JPEG whose trailing name tells the fake recognizer
    /// which photo it is.
    var image: Data {
        guard let pixelSize else { return Data(name.utf8) }
        return jpeg(width: Int(pixelSize.width), height: Int(pixelSize.height)) + Data(name.utf8)
    }

    /// The region a logged model question asked about, its corners in reading direction.
    static func region(in logLine: String) -> Quadrilateral? {
        let numbers = logLine.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 8 else { return nil }
        let points = stride(from: 0, to: 8, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
        return Quadrilateral(topLeft: points[0], topRight: points[1], bottomRight: points[2], bottomLeft: points[3])
    }

    var recognizedTexts: [RecognizedText] {
        texts.map { RecognizedText(string: $0, confidence: 1, boundingBox: Self.box) }
            + tallTexts.map { RecognizedText(string: $0, confidence: 1, boundingBox: CGRect(x: 0.1, y: 0.3, width: 0.5, height: 0.08)) }
            + smallTexts.map { RecognizedText(string: $0, confidence: 1, boundingBox: Self.smallBox) }
            + extraTexts
    }
}

private extension PhotoLibraryClient {
    static func fake(_ photos: [FakePhoto], log: LockIsolated<[String]>) -> Self {
        Self(
            authorizationStatus: { .authorized },
            requestAuthorization: { .authorized },
            assets: { _ in
                photos.map {
                    PhotoAsset(localIdentifier: $0.name, capturedAt: $0.capturedAt, modifiedAt: $0.modifiedAt, location: $0.location, isScreenshot: $0.isScreenshot)
                }
            },
            image: { localIdentifier, maxPixelSize in
                log.withValue { $0.append("image \(localIdentifier) \(maxPixelSize)") }
                guard let photo = photos.first(where: { $0.name == localIdentifier }), photo.failure != .image else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return photo.image
            },
            cloudIdentifier: { localIdentifier in
                photos.first { $0.name == localIdentifier }?.hasCloudIdentifier == true ? "cloud/\(localIdentifier)" : nil
            },
            localIdentifier: { cloudIdentifier in
                photos.first { $0.hasCloudIdentifier && "cloud/\($0.name)" == cloudIdentifier }?.name
            },
            captureDate: { localIdentifier in
                log.withValue { $0.append("original \(localIdentifier)") }
                return photos.first { $0.name == localIdentifier }?.captureDate
            },
            cloudIdentifiers: { localIdentifiers in
                Dictionary(uniqueKeysWithValues: photos.filter { $0.hasCloudIdentifier && localIdentifiers.contains($0.name) }.map { ($0.name, "cloud/\($0.name)") })
            },
            syncedLocalIdentifiers: { cloudIdentifiers in
                var localIdentifiers: [String: String] = [:]
                for photo in photos where photo.hasCloudIdentifier {
                    for cloudIdentifier in ["cloud/\(photo.name)"] + photo.cloudAliases where cloudIdentifiers.contains(cloudIdentifier) {
                        localIdentifiers[cloudIdentifier] = photo.name
                    }
                }
                return localIdentifiers
            }
        )
    }
}

private extension MeterRecognizer {
    /// `rectangleRequests` counts the requests for Vision's rectangles.
    static func fake(_ photos: [FakePhoto], log: LockIsolated<[String]>? = nil, rectangleRequests: LockIsolated<Int>? = nil) -> Self {
        @Sendable func photo(_ image: Data) -> FakePhoto? {
            photos.first { image == Data($0.name.utf8) || image.suffix($0.name.utf8.count) == Data($0.name.utf8) && $0.pixelSize != nil }
        }
        @Sendable func place(_ region: Quadrilateral?) -> String {
            region.map { corners in
                "region " + [corners.topLeft, corners.topRight, corners.bottomRight, corners.bottomLeft].map { "\($0.x) \($0.y)" }.joined(separator: " ")
            } ?? "whole photo"
        }
        return Self(
            featurePrint: { image in FeaturePrint(data: image, revision: 2) },
            distance: { lhs, rhs in
                guard lhs.revision == rhs.revision else { throw CocoaError(.featureUnsupported) }
                return String(bytes: rhs.data, encoding: .utf8).flatMap { photo(lhs.data)?.distances[$0] } ?? 2
            },
            text: { image in
                guard photo(image)?.failure != .text else { throw CocoaError(.featureUnsupported) }
                return photo(image)?.recognizedTexts ?? []
            },
            barcodes: { image in
                (photo(image)?.barcodes ?? []).map { RecognizedBarcode(payload: $0, symbology: "i2of5", boundingBox: .zero) }
            },
            rectangles: { image in
                rectangleRequests?.withValue { $0 += 1 }
                guard photo(image)?.failure != .rectangles else { throw CocoaError(.featureUnsupported) }
                return photo(image)?.rectangles ?? []
            },
            readDisplay: { image, region, _, style in
                // A photo without answers stands for a device without a language model.
                guard let photo = photo(image), !photo.modelAnswers.isEmpty || photo.failure == .model else { return nil }
                log?.withValue { $0.append("model \(photo.name) \(style) \(place(region))") }
                guard photo.failure != .model else { throw CocoaError(.featureUnsupported) }
                let wholePhoto = region.map { $0.boundingBox.insetBy(dx: -1e-6, dy: -1e-6).contains(CGRect(x: 0, y: 0, width: 1, height: 1)) } ?? true
                return wholePhoto ? photo.modelAnswers[style] : photo.spotAnswers[style] ?? photo.modelAnswers[style]
            },
            readRegister: { image, region in
                guard let photo = photo(image), photo.registerAnswer != nil || photo.failure == .register else { return nil }
                log?.withValue { $0.append("register \(photo.name) \(place(region))") }
                guard photo.failure != .register else { throw CocoaError(.featureUnsupported) }
                return photo.registerAnswer
            }
        )
    }
}

/// A uniform JPEG of the given size: enough for the scan to measure a photo's shape.
func jpeg(width: Int, height: Int) -> Data {
    let data = NSMutableData()
    guard
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
        let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { preconditionFailure("Could not encode a \(width) × \(height) JPEG") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { preconditionFailure("Could not encode a \(width) × \(height) JPEG") }
    return data as Data
}

extension BaseSuite {
    /// Photos an earlier pass cached without a candidate, matched against a reference photo added later.
    @Suite struct ScanRematchTests {
        @Dependency(\.defaultDatabase) var database
        let log = LockIsolated<[String]>([])

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-old".utf8), visionRevision: 2)
                    MeterReference(id: UUID(-2), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-new".utf8), visionRevision: 2)
                }
            }
        }

        @Test func aCachedPhotoNearTheNewReferenceBecomesACandidate() async throws {
            try cache("IMG_1")

            let summary = try await rematch([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-old": 0.9, "ref-new": 0.2], texts: ["00294"])])

            #expect(summary == PhotoScanSummary(scannedPhotos: 1, newCandidates: 1))
            try expectNoDifference(candidates(), [
                PhotoCandidate(
                    id: UUID(1),
                    photoCloudIdentifier: "cloud/IMG_1",
                    capturedAt: .utc(2025, 3, 1),
                    deviceID: UUID(-1),
                    distance: 0.2,
                    readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 294_000, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))],
                    tier: .probable,
                    state: .open
                )
            ])
        }

        @Test(arguments: [true, false])
        func aFinishedRematchRemembersItsReferences(withCachedPhoto: Bool) async throws {
            if withCachedPhoto {
                try cache("IMG_1")
            }

            _ = try await rematch([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.2], texts: ["00294"])])

            #expect(try await database.read { db in try MatchedReference.select(\.id).fetchAll(db) } == [UUID(-2)])
        }

        @Test func aRematchThatThrowsRemembersNothing() async throws {
            try cache("IMG_1")
            let photos = [FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.2], texts: ["00294"])]
            var library = PhotoLibraryClient.fake(photos, log: log)
            library.assets = { _ in throw CocoaError(.fileReadUnknown) }

            await #expect(throws: CocoaError.self) {
                try await withDependencies {
                    $0[PhotoLibraryClient.self] = library
                    $0[MeterRecognizer.self] = .fake(photos)
                } operation: {
                    try await PhotoScan(configuration: PhotoScan.Configuration(
                        candidateThreshold: 0.5,
                        featurePrintPixelSize: 512,
                        recognitionPixelSize: 2_048,
                        maximumDistanceFromMeter: 500,
                        maximumConcurrentPhotos: 1
                    )).rematch(against: [UUID(-2)])
                }
            }

            #expect(try await database.read { db in try MatchedReference.fetchCount(db) } == 0)
        }

        @Test func aCachedPhotoFarFromTheNewReferenceIsNeverLoaded() async throws {
            try cache("IMG_1")

            let summary = try await rematch([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.9])])

            #expect(summary == PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))
            #expect(try candidates().isEmpty)
            #expect(log.value.isEmpty)
        }

        @Test func photosWithACandidateOrAReadingAreLeftAlone() async throws {
            try cache("dismissed", "open", "read")
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/dismissed", capturedAt: .utc(2025, 3, 1), tier: .probable, state: .dismissed)
                    PhotoCandidate(id: UUID(-2), photoCloudIdentifier: "cloud/open", capturedAt: .utc(2025, 3, 2), tier: .probable, state: .open)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1, readAt: .utc(2025, 3, 3), source: .import, photoCloudIdentifier: "cloud/read")
                }
            }
            let photos = ["dismissed", "open", "read"].map { FakePhoto($0, capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.2]) }

            let summary = try await rematch(photos)

            #expect(summary == PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))
            #expect(try candidates().map(\.state) == [.dismissed, .open])
            #expect(log.value.isEmpty)
        }

        @Test func aPrintOfAnotherRevisionIsNeverCompared() async throws {
            // The fake recognizer throws on mixed revisions, so a comparison would end the pass.
            try cache("IMG_1", revision: 1)

            let summary = try await rematch([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.2])])

            #expect(summary == PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))
            #expect(log.value.isEmpty)
        }

        @Test func theLiveClientRematchesThroughThisPipeline() async throws {
            try cache("IMG_1")
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-new": 0.2])

            let summary = try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake([photo], log: log)
                $0[MeterRecognizer.self] = .fake([photo])
            } operation: {
                try await PhotoScanClient.pipeline.rematch(referenceIDs: [UUID(-2)])
            }

            #expect(summary.newCandidates == 1)
        }

        private func cache(_ localIdentifiers: String..., revision: Int = 2) throws {
            let assets = localIdentifiers.enumerated().map { index, localIdentifier in
                ScannedAsset(id: UUID(-1 - index), localIdentifier: localIdentifier, featurePrint: Data(localIdentifier.utf8), visionRevision: revision)
            }
            try database.write { db in
                try ScannedAsset.insert { assets }.execute(db)
            }
        }

        private func rematch(_ photos: [FakePhoto]) async throws -> PhotoScanSummary {
            let configuration = PhotoScan.Configuration(
                candidateThreshold: 0.5,
                featurePrintPixelSize: 512,
                recognitionPixelSize: 2_048,
                maximumDistanceFromMeter: 500,
                maximumConcurrentPhotos: 1
            )
            return try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake(photos, log: log)
                $0[MeterRecognizer.self] = .fake(photos)
            } operation: {
                try await PhotoScan(configuration: configuration).rematch(against: [UUID(-2)])
            }
        }

        private func candidates() throws -> [PhotoCandidate] {
            try database.read { db in try PhotoCandidate.order(by: \.capturedAt).fetchAll(db) }
        }
    }
}

extension BaseSuite {
    /// Open suggestions read again once their device's history or display spot grew.
    @Suite struct ScanRereadTests {
        @Dependency(\.defaultDatabase) var database
        let log = LockIsolated<[String]>([])
        let rectangleRequests = LockIsolated(0)

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Gas", kind: .gas)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "14305921", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2021, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-gas".utf8), visionRevision: 2)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 43_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 43_100_000, readAt: .utc(2025, 2, 1), source: .manual)

                    Meter(id: UUID(-2), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
                    Register(id: UUID(-2), meterID: UUID(-2), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-2), deviceID: UUID(-2), image: Data(), featurePrint: Data("ref-water".utf8), visionRevision: 2)
                }
            }
        }

        @Test func aReadingInTheHistoryPicksTheRightValueOfAnAmbiguousSuggestion() async throws {
            // Without history the tall line wins; a meter never runs back below 300 m³.
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-water": 0.2], tallTexts: ["00150"], smallTexts: ["00310"])
            _ = try await scan([photo])
            let before = try #require(try candidates().first)
            #expect(before.readValues.map(\.value) == [150_000])
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-2), value: 300_000, readAt: .utc(2025, 2, 1), source: .manual)
                }
            }

            let summary = try await reread([photo], devices: [UUID(-2)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            let after = try #require(try candidates().first)
            #expect(after.readValues.map(\.value) == [310_000])
            var unchanged = after
            unchanged.readValues = before.readValues
            expectNoDifference(unchanged, before)
        }

        /// Where the device learned the spot: its own confirmed suggestion, or the photo of a reading
        /// another device confirmed, which arrives through iCloud without the suggestion.
        enum LearnedFrom: CaseIterable, Sendable {
            case candidate
            case syncedPhoto
        }

        @Test(arguments: LearnedFrom.allCases)
        func aLearnedDisplaySpotIsWhereTheModelLooksOnTheNextRead(learnedFrom: LearnedFrom) async throws {
            var photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000", .digits: "43190000"]
            )
            photo.spotAnswers = [.wholeAndFraction: "43371.610", .digits: "43371610"]
            _ = try await scan([photo])
            #expect(try candidates().first?.readValues.map(\.value) == [43_190_000])
            try await confirmPhotoWithDisplayAboveTheSerial(syncedPhotoOnly: learnedFrom == .syncedPhoto)
            log.setValue([])

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            let region = try #require(FakePhoto.region(in: asked)).boundingBox
            #expect(abs(region.midY - (FakePhoto.smallBox.midY + 0.1)) < 1e-6)
            #expect(try candidates().first { $0.photoCloudIdentifier == "cloud/IMG_1" }?.readValues.map(\.value) == [43_371_610])
        }

        @Test func theRereadAsksVisionForTheDisplayWindowAgain() async throws {
            var photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000", .digits: "43190000"]
            )
            photo.spotAnswers = [.wholeAndFraction: "43371.610", .digits: "43371610"]
            _ = try await scan([photo])
            #expect(try candidates().first?.readValues.map(\.value) == [43_190_000])
            // The scan found no window; the re-read detects rectangles on the photo itself.
            photo.rectangles = [Quadrilateral(FakePhoto.window)]
            log.setValue([])

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            let asked = try #require(log.value.first { $0.hasPrefix("model") })
            #expect(FakePhoto.region(in: asked) == DisplayLocation.region(around: Quadrilateral(FakePhoto.window), from: Quadrilateral(FakePhoto.smallBox), aspectRatio: 0.75))
            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
        }

        @Test func theRereadAsksForNoRectanglesOnceTheDeviceHasASpot() async throws {
            var photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                pixelSize: CGSize(width: 30, height: 40),
                distances: ["ref-gas": 0.2],
                smallTexts: ["14305921"],
                modelAnswers: [.wholeAndFraction: "43190.000", .digits: "43190000"]
            )
            photo.spotAnswers = [.wholeAndFraction: "43371.610", .digits: "43371610"]
            _ = try await scan([photo])
            #expect(rectangleRequests.value == 1)
            try await confirmPhotoWithDisplayAboveTheSerial()
            rectangleRequests.setValue(0)

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            #expect(rectangleRequests.value == 0)
        }

        @Test func anUnchangedValueIsNotWrittenAgain() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            _ = try await scan([photo])

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 0, failed: 0))
        }

        @Test func aModelThatFailsOnTheRereadKeepsTheValueItReadBefore() async throws {
            var photo = FakePhoto(
                "IMG_1",
                capturedAt: .utc(2025, 3, 1),
                distances: ["ref-gas": 0.2],
                texts: ["14305921", "4 3 3 7 1,9 1E"],
                modelAnswers: [.wholeAndFraction: "43371.610"]
            )
            _ = try await scan([photo])
            let before = try candidates()
            #expect(before.first?.readValues.map(\.value) == [43_371_610])
            photo.failure = .model

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 0, failed: 0))
            #expect(try candidates() == before)
        }

        @Test func aRegisterQuestionThatFailsOnTheRereadStillTakesTheValueTheCounterRead() async throws {
            // A guardrail can reject the same crop on every re-read; the counter was read all the same.
            let stored = [PhotoCandidate.ReadValue(value: 4_000_000)]
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "4KRT0291756208", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-3), meterID: UUID(-3), name: "1.8.0", unit: .wattHour)
                    Register(id: UUID(-4), meterID: UUID(-3), name: "2.8.0", unit: .wattHour)
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-3), readValues: stored, tier: .certain, state: .open)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["4 KRT02 9175 6208", "004512"], failure: .register)

            let summary = try await reread([photo], devices: [UUID(-3)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            #expect(try candidates().first?.readValues == [PhotoCandidate.ReadValue(value: 4_512_000, boundingBox: FakePhoto.box)])
        }

        @Test func aCodeLearnedFromAConfirmationReSortsTheOpenSuggestionsOfItsDevice() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "4KRT0291756208", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-3), meterID: UUID(-3), name: "Netzbezug", unit: .wattHour)
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Einspeisung", unit: .wattHour)
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud/IMG_1",
                        capturedAt: .utc(2025, 3, 1),
                        deviceID: UUID(-3),
                        readValues: [PhotoCandidate.ReadValue(obisCode: "2.8.0", value: 4_512_000, boundingBox: FakePhoto.box)],
                        tier: .certain,
                        state: .open
                    )
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["4 KRT02 9175 6208", "2.8.0", "004512"])
            _ = try await reread([photo], devices: [UUID(-3)])
            #expect(try candidates().first?.readValues.first?.registerID == nil)

            // The user confirms a first suggestion of the feed-in register.
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-2),
                        photoCloudIdentifier: "cloud/IMG_0",
                        capturedAt: .utc(2025, 2, 1),
                        deviceID: UUID(-3),
                        readValues: [PhotoCandidate.ReadValue(obisCode: "2.8.0", value: 4_000_000)],
                        tier: .certain,
                        state: .confirmed
                    )
                    Reading(id: UUID(-30), registerID: UUID(-4), deviceID: UUID(-3), value: 4_000_000, readAt: .utc(2025, 2, 1), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                }
            }
            let summary = try await reread([photo], devices: [UUID(-3)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            #expect(try candidates().first { $0.state == .open }?.readValues.first?.registerID == UUID(-4))
        }

        @Test func aModelThatFailsOnTheRereadStillFillsASuggestionWithoutValue() async throws {
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .certain, state: .open)
                }
            }
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["14305921", "4 3 3 7 1,6 1 0"], failure: .model)

            let summary = try await reread([photo], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            #expect(try candidates().first?.readValues.map(\.value) == [43_371_610])
        }

        @Test func aReadWithoutValueKeepsTheStoredValue() async throws {
            let stored = [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 43_200_000)]
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), readValues: stored, tier: .certain, state: .open)
                }
            }

            let summary = try await reread([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["14305921"])], devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 0, failed: 0))
            #expect(try candidates().first?.readValues == stored)
        }

        @Test func onlyOpenSuggestionsOfTheGivenDevicesAreRead() async throws {
            let stale = [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1)]
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/confirmed", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .confirmed)
                    PhotoCandidate(id: UUID(-2), photoCloudIdentifier: "cloud/dismissed", capturedAt: .utc(2025, 3, 2), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .dismissed)
                    PhotoCandidate(id: UUID(-3), photoCloudIdentifier: "cloud/rejected", capturedAt: .utc(2025, 3, 3), deviceID: UUID(-1), readValues: stale, tier: .rejected, state: .open)
                    PhotoCandidate(id: UUID(-4), photoCloudIdentifier: "cloud/edited", capturedAt: .utc(2025, 3, 4), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                    PhotoCandidate(id: UUID(-5), photoCloudIdentifier: "cloud/water", capturedAt: .utc(2025, 3, 5), deviceID: UUID(-2), readValues: stale, tier: .probable, state: .open)
                    PhotoCandidate(id: UUID(-6), photoCloudIdentifier: "cloud/open", capturedAt: .utc(2025, 3, 6), deviceID: UUID(-1), readValues: stale, tier: .probable, state: .open)
                }
            }
            let before = try candidates()
            let photos = ["confirmed", "dismissed", "rejected", "edited", "water", "open"].map {
                FakePhoto($0, capturedAt: .utc(2025, 3, 1), distances: [:], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            }

            let summary = try await reread(photos, devices: [UUID(-1)], excluding: [UUID(-4)])

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 1, failed: 0))
            #expect(log.value == ["image open 2048"])
            let after = try candidates()
            #expect(after.filter { $0.id != UUID(-6) } == before.filter { $0.id != UUID(-6) })
            #expect(after.first { $0.id == UUID(-6) }?.readValues.map(\.value) == [43_371_610])
        }

        @Test func aSuggestionConfirmedDuringTheReadKeepsItsValues() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            let stale = [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 43_200_000)]
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                }
            }
            var library = PhotoLibraryClient.fake([photo], log: log)
            let loadImage = library.image
            library.image = { [database] localIdentifier, maxPixelSize in
                // The user confirms while the photo is being read.
                try await database.write { db in
                    try PhotoCandidate.find(UUID(-1)).update { $0.state = PhotoCandidate.State.confirmed }.execute(db)
                }
                return try await loadImage(localIdentifier, maxPixelSize)
            }

            let summary = try await withDependencies {
                $0[PhotoLibraryClient.self] = library
                $0[MeterRecognizer.self] = .fake([photo])
            } operation: {
                try await PhotoScan(configuration: configuration).reread(devices: [UUID(-1)], excluding: [])
            }

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 0, failed: 0))
            let candidate = try #require(try candidates().first)
            #expect(candidate.state == .confirmed)
            #expect(candidate.readValues == stale)
        }

        @Test func aSuggestionPickedAgainDuringTheReadKeepsItsNewValues() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            let stale = [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 43_200_000)]
            let picked = [PhotoCandidate.ReadValue(registerID: UUID(-2), value: 250_000)]
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                }
            }
            var library = PhotoLibraryClient.fake([photo], log: log)
            let loadImage = library.image
            library.image = { [database] localIdentifier, maxPixelSize in
                // The user dismisses it and picks the photo again for the water meter while it is read.
                try await database.write { db in
                    try PhotoCandidate.find(UUID(-1)).update {
                        $0.deviceID = #bind(UUID(-2))
                        $0.readValues = #bind(picked)
                    }
                    .execute(db)
                }
                return try await loadImage(localIdentifier, maxPixelSize)
            }

            let summary = try await withDependencies {
                $0[PhotoLibraryClient.self] = library
                $0[MeterRecognizer.self] = .fake([photo])
            } operation: {
                try await PhotoScan(configuration: configuration).reread(devices: [UUID(-1)], excluding: [])
            }

            #expect(summary == PhotoRereadSummary(examined: 1, changed: 0, failed: 0))
            let candidate = try #require(try candidates().first)
            #expect(candidate.deviceID == UUID(-2))
            #expect(candidate.readValues == picked)
        }

        @Test func aPhotoThatCannotBeLoadedIsCountedAndTheOthersStillRead() async throws {
            let stale = [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1)]
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/deleted", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                    PhotoCandidate(id: UUID(-2), photoCloudIdentifier: "cloud/broken", capturedAt: .utc(2025, 3, 2), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                    PhotoCandidate(id: UUID(-3), photoCloudIdentifier: "cloud/intact", capturedAt: .utc(2025, 3, 3), deviceID: UUID(-1), readValues: stale, tier: .certain, state: .open)
                }
            }
            let photos = [
                FakePhoto("broken", capturedAt: .utc(2025, 3, 2), distances: [:], failure: .image),
                FakePhoto("intact", capturedAt: .utc(2025, 3, 3), distances: [:], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            ]

            let summary = try await reread(photos, devices: [UUID(-1)])

            #expect(summary == PhotoRereadSummary(examined: 3, changed: 1, failed: 2))
            #expect(try candidates().map { $0.readValues.map(\.value) } == [[1], [1], [43_371_610]])
        }

        @Test func theLiveClientRereadsThroughThisPipeline() async throws {
            let photo = FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref-gas": 0.2], texts: ["14305921", "4 3 3 7 1,6 1 0"])
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .certain, state: .open)
                }
            }

            let summary = try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake([photo], log: log)
                $0[MeterRecognizer.self] = .fake([photo])
            } operation: {
                try await PhotoScanClient.pipeline.reread(devices: [UUID(-1)], excluding: [])
            }

            #expect(summary.changed == 1)
        }

        // A photo confirmed as proposed: the drums 5 serial text heights above the serial number.
        private func confirmPhotoWithDisplayAboveTheSerial(syncedPhotoOnly: Bool = false) async throws {
            let serial = Quadrilateral(CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.02))
            let drums = Quadrilateral(CGRect(x: 0.3, y: 0.29, width: 0.3, height: 0.04))
            guard !syncedPhotoOnly else {
                try await database.write { db in
                    try db.seed {
                        Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 43_150_000, readAt: .utc(2025, 2, 15), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                        ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1]), boundingBox: nil, geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: drums, aspectRatio: 0.75))
                    }
                }
                return
            }
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud/IMG_0",
                        capturedAt: .utc(2025, 2, 15),
                        deviceID: UUID(-1),
                        readValues: [
                            PhotoCandidate.ReadValue(
                                registerID: UUID(-1),
                                obisCode: nil,
                                value: 43_150_000,
                                boundingBox: drums.boundingBox,
                                geometry: PhotoCandidate.ReadingGeometry(serial: serial, value: drums, aspectRatio: 0.75)
                            )
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 43_150_000, readAt: .utc(2025, 2, 15), source: .photo, photoCloudIdentifier: "cloud/IMG_0")
                }
            }
        }

        // Own values, so recalibrating the pipeline never changes what these tests expect.
        private let configuration = PhotoScan.Configuration(
            candidateThreshold: 0.5,
            featurePrintPixelSize: 512,
            recognitionPixelSize: 2_048,
            maximumDistanceFromMeter: 500,
            maximumConcurrentPhotos: 1
        )

        private func scan(_ photos: [FakePhoto]) async throws -> [PhotoScanEvent] {
            try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake(photos, log: log)
                $0[MeterRecognizer.self] = .fake(photos, log: log, rectangleRequests: rectangleRequests)
            } operation: {
                try await PhotoScan(configuration: configuration).run().reduce(into: []) { $0.append($1) }
            }
        }

        private func reread(_ photos: [FakePhoto], devices: Set<MeterDevice.ID>, excluding: Set<PhotoCandidate.ID> = []) async throws -> PhotoRereadSummary {
            try await withDependencies {
                $0[PhotoLibraryClient.self] = .fake(photos, log: log)
                $0[MeterRecognizer.self] = .fake(photos, log: log, rectangleRequests: rectangleRequests)
            } operation: {
                try await PhotoScan(configuration: configuration).reread(devices: devices, excluding: excluding)
            }
        }

        private func candidates() throws -> [PhotoCandidate] {
            try database.read { db in try PhotoCandidate.order(by: \.capturedAt).fetchAll(db) }
        }
    }
}

extension BaseSuite {
    /// The marker a search leaves for each photo it looked at, so another device skips it.
    @Suite struct ScanSearchedPhotoTests {
        @Dependency(\.defaultDatabase) var database
        let log = LockIsolated<[String]>([])
        let lookups = LockIsolated<[[String]]>([])
        let markingLookups = LockIsolated(0)
        /// Runs inside the fake's `cloudIdentifiers`, between the search's read and its write.
        let beforeMarking = LockIsolated<(@Sendable () async throws -> Void)?>(nil)

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 0, installedAt: .utc(2023, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref".utf8), visionRevision: 2)
                }
            }
        }

        @Test func theMarkersKeyIgnoresTheHashAndNeverComesFromALocalIdentifier() throws {
            let guid = "32A01DD9-75DF-41B2-8773-80C153D73A5A"

            #expect(SearchedPhoto.id(for: "\(guid):001:AQohY6") == SearchedPhoto.id(for: "\(guid):001:other"))
            #expect(SearchedPhoto.id(for: "\(guid):001:AQohY6") != SearchedPhoto.id(for: "\(guid):002:AQohY6"))
            #expect(SearchedPhoto.id(for: "local:\(guid)/L0/001") == nil)
            #expect(SearchedPhoto.id(for: "folder:IMG_1.jpeg") != SearchedPhoto.id(for: "folder:IMG_2.jpeg"))
        }

        @Test func aSearchMarksThePhotosThatGaveNoSuggestion() async throws {
            _ = try await scan([
                FakePhoto("IMG_far", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.9]),
                FakePhoto("IMG_meter", capturedAt: .utc(2025, 3, 2), distances: ["ref": 0.2], texts: ["00294"]),
                FakePhoto("IMG_local", capturedAt: .utc(2025, 3, 3), hasCloudIdentifier: false, distances: ["ref": 0.9])
            ])

            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_far"))
            #expect(try await markers() == [SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_far")])
            let cache = try await database.read { db in try ScannedAsset.order(by: \.localIdentifier).fetchAll(db) }
            #expect(cache.map(\.localIdentifier) == ["IMG_far", "IMG_local", "IMG_meter"])
            #expect(cache.map(\.searchedPhotoID) == [marker, nil, nil])
            #expect(cache.map(\.markerChecked) == [true, true, true])
        }

        @Test func aDismissedSuggestionIsMarkedSoOtherDevicesSkipIt() async throws {
            _ = try await scan([FakePhoto("IMG_meter", capturedAt: .utc(2025, 3, 2), distances: ["ref": 0.2], texts: ["00294"])])
            try await database.write { db in
                try db.seed {
                    // PhotoKit gave no cloud identifier: no other device could resolve a marker.
                    PhotoCandidate(id: UUID(-2), photoCloudIdentifier: "local:IMG_2", capturedAt: .utc(2025, 3, 3), deviceID: UUID(-1), tier: .probable, state: .open)
                }
            }
            let suggestion = try #require(try await database.read { db in try PhotoCandidate.where { $0.photoCloudIdentifier.eq("cloud/IMG_meter") }.fetchOne(db) })
            #expect(try await markers().isEmpty)

            try await database.write { db in try PhotoCandidate.dismiss([suggestion.id, UUID(-2)], db) }
            // Twice, as from two cards showing the photo: the marker is written once.
            try await database.write { db in try PhotoCandidate.dismiss([suggestion.id], db) }

            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_meter"))
            #expect(try await markers() == [SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_meter")])
            #expect(try await database.read { db in try PhotoCandidate.select(\.state).fetchAll(db) } == [.dismissed, .dismissed])
        }

        @Test func aConfirmedSuggestionIsMarkedSoOtherDevicesSkipIt() async throws {
            _ = try await scan([FakePhoto("IMG_meter", capturedAt: .utc(2025, 3, 2), distances: ["ref": 0.2], texts: ["00294"])])
            let suggestion = try #require(try await database.read { db in try PhotoCandidate.where { $0.photoCloudIdentifier.eq("cloud/IMG_meter") }.fetchOne(db) })

            try await database.write { db in try PhotoCandidate.confirm(suggestion.id, db) }

            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_meter"))
            #expect(try await markers() == [SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_meter")])
            #expect(try await database.read { db in try PhotoCandidate.select(\.state).fetchAll(db) } == [.confirmed])
        }

        @Test func aPhotoAnotherDeviceConfirmedBecomesNoSuggestion() async throws {
            // Its reading arrived through iCloud before its marker did.
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 294, readAt: .utc(2025, 3, 2), source: .photo, photoCloudIdentifier: "cloud/IMG_meter")
                }
            }

            _ = try await scan([FakePhoto("IMG_meter", capturedAt: .utc(2025, 3, 2), distances: ["ref": 0.2], texts: ["00294"])])

            #expect(try await database.read { db in try PhotoCandidate.fetchCount(db) } == 0)
        }

        @Test func anotherDevicesMarkerSkipsThePhotoOnTheFirstSearch() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            try await database.write { db in
                try db.seed { SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_1") }
            }

            _ = try await scan([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), modifiedAt: .utc(2025, 3, 1), distances: ["ref": 0.2], texts: ["00294"])])

            #expect(!log.value.contains { $0.hasPrefix("image IMG_1") })
            #expect(try await database.read { db in try PhotoCandidate.fetchCount(db) } == 0)
            let cache = try await database.read { db in try ScannedAsset.fetchAll(db) }
            #expect(cache.map(\.localIdentifier) == ["IMG_1"])
            #expect(cache.map(\.searchedPhotoID) == [marker])
            #expect(cache.map(\.featurePrint) == [nil])
            #expect(cache.map(\.assetModifiedAt) == [.utc(2025, 3, 1)])
        }

        @Test func aMarkerNotFoundHereIsLookedUpAgainAfterADayThenTwo() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/elsewhere"))
            try await database.write { db in
                try db.seed { SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/elsewhere") }
            }

            // The wait doubles with each miss: a photo that never syncs here costs ever fewer lookups.
            _ = try await scan([], at: .utc(2025, 3, 1))
            _ = try await scan([], at: .utc(2025, 3, 1, hour: 12))
            _ = try await scan([], at: .utc(2025, 3, 2, hour: 1))
            _ = try await scan([], at: .utc(2025, 3, 3, hour: 2))
            _ = try await scan([], at: .utc(2025, 3, 4, hour: 2))

            #expect(lookups.value == [["cloud/elsewhere"], ["cloud/elsewhere"], ["cloud/elsewhere"]])
        }

        @Test func aPhotoSearchedHereKeepsItsPrintAndTakesOneMarker() async throws {
            // Searched here before the marker arrived, then a second marker naming the same photo.
            let first = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            let second = try #require(SearchedPhoto.id(for: "cloud/IMG_1-copy"))
            try await database.write { db in
                try db.seed {
                    SearchedPhoto(id: first, photoCloudIdentifier: "cloud/IMG_1")
                    SearchedPhoto(id: second, photoCloudIdentifier: "cloud/IMG_1-copy")
                    ScannedAsset(id: UUID(-1), localIdentifier: "IMG_1", assetModifiedAt: nil, featurePrint: Data("IMG_1".utf8), visionRevision: 2, searchedPhotoID: nil, markerChecked: true)
                }
            }
            var photos = [FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.9])]
            photos[0].cloudAliases = ["cloud/IMG_1-copy"]

            _ = try await scan(photos)
            _ = try await scan(photos, at: .utc(2025, 4, 1, hour: 1))

            // Linked to one marker, its own print kept; the other waits instead of being looked up each search.
            let cache = try await database.read { db in try ScannedAsset.fetchAll(db) }
            #expect(cache.map(\.searchedPhotoID) == [first])
            #expect(cache.map(\.featurePrint) == [Data("IMG_1".utf8)])
            #expect(lookups.value.count == 1)
        }

        @Test func moreCachedPhotosThanOneBatchAllGetTheirMarkers() async throws {
            let photos = (0..<201).map { FakePhoto("IMG_\($0)", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.9]) }
            try await database.write { db in
                try ScannedAsset.insert {
                    photos.enumerated().map { ScannedAsset(id: UUID(-1 - $0), localIdentifier: $1.name, featurePrint: Data($1.name.utf8), visionRevision: 2) }
                }
                .execute(db)
            }

            _ = try await scan(photos)

            #expect(try await markers().count == 201)
            #expect(markingLookups.value == 2)
        }

        @Test func aDeletedMarkerTakesTheCacheRowAlong() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            try await database.write { db in
                try db.seed {
                    SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_1")
                    ScannedAsset(id: UUID(-1), localIdentifier: "IMG_1", assetModifiedAt: nil, featurePrint: nil, visionRevision: nil, searchedPhotoID: marker, markerChecked: true)
                }
                // As SQLiteData applies a deletion from iCloud: a plain DELETE.
                try db.execute(sql: #"DELETE FROM "searchedPhotos""#)
            }

            #expect(try await database.read { db in try ScannedAsset.fetchCount(db) } == 0)
        }

        @Test func aPhotoThatBecomesAnOpenSuggestionWhileItsMarkerIsLookedUpGetsNone() async throws {
            try await database.write { db in
                try db.seed {
                    ScannedAsset(id: UUID(-1), localIdentifier: "IMG_1", featurePrint: Data("IMG_1".utf8), visionRevision: 2)
                }
            }
            // A re-match running beside the search proposes the photo while PhotoKit maps it.
            let database = database
            beforeMarking.setValue {
                try await database.write { db in
                    try db.seed {
                        PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .probable, state: .open)
                    }
                }
            }

            _ = try await scan([FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.2])])

            #expect(try await markers().isEmpty)
            #expect(try await database.read { db in try ScannedAsset.select(\.markerChecked).fetchAll(db) } == [true])
        }

        @Test func aPhotoThatBecomesASuggestionLosesItsMarker() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            try await database.write { db in
                try db.seed {
                    MeterReference(id: UUID(-2), deviceID: UUID(-1), image: Data(), featurePrint: Data("ref-new".utf8), visionRevision: 2)
                    SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_1")
                    ScannedAsset(id: UUID(-1), localIdentifier: "IMG_1", assetModifiedAt: nil, featurePrint: Data("IMG_1".utf8), visionRevision: 2, searchedPhotoID: marker, markerChecked: true)
                }
            }
            let photos = [FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.9, "ref-new": 0.2], texts: ["00294"])]

            _ = try await withFakePorts(photos) {
                try await PhotoScan(configuration: configuration).rematch(against: [UUID(-2)])
            }

            #expect(try await markers().isEmpty)
            #expect(try await database.read { db in try PhotoCandidate.fetchCount(db) } == 1)
        }

        @Test func aDismissedPhotoPickedByHandLosesItsMarker() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            try await database.write { db in
                try db.seed {
                    SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_1")
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .probable, state: .dismissed)
                }
            }
            let photos = [FakePhoto("IMG_1", capturedAt: .utc(2025, 3, 1), distances: ["ref": 0.2], texts: ["00294"])]

            try await database.write { db in
                try db.seed {
                    ScannedAsset(id: UUID(-1), localIdentifier: "IMG_1", assetModifiedAt: nil, featurePrint: Data("IMG_1".utf8), visionRevision: 2, searchedPhotoID: marker, markerChecked: true)
                }
            }

            _ = try await withFakePorts(photos) {
                try await PhotoScan(configuration: configuration).run(pickedPhotos: ["IMG_1"], fallbackMeterID: nil).reduce(into: []) { $0.append($1) }
            }

            #expect(try await markers().isEmpty)
            // Only the other devices search it again: this one keeps its row and print for the re-match.
            #expect(try await database.read { db in try ScannedAsset.select(\.featurePrint).fetchAll(db) } == [Data("IMG_1".utf8)])
        }

        private let configuration = PhotoScan.Configuration(
            candidateThreshold: 0.5,
            featurePrintPixelSize: 512,
            recognitionPixelSize: 2_048,
            maximumDistanceFromMeter: 500,
            maximumConcurrentPhotos: 1
        )

        private func scan(_ photos: [FakePhoto], at now: Date = .utc(2025, 4, 1)) async throws -> [PhotoScanEvent] {
            try await withDependencies {
                $0.date = .constant(now)
            } operation: {
                try await withFakePorts(photos) {
                    try await PhotoScan(configuration: configuration).run().reduce(into: []) { $0.append($1) }
                }
            }
        }

        private func withFakePorts<T>(_ photos: [FakePhoto], operation: () async throws -> T) async throws -> T {
            var library = PhotoLibraryClient.fake(photos, log: log)
            let fakeLookup = library.syncedLocalIdentifiers
            library.syncedLocalIdentifiers = { [lookups] cloudIdentifiers in
                lookups.withValue { $0.append(cloudIdentifiers) }
                return try await fakeLookup(cloudIdentifiers)
            }
            let fakeMapping = library.cloudIdentifiers
            library.cloudIdentifiers = { [markingLookups, beforeMarking] localIdentifiers in
                markingLookups.withValue { $0 += 1 }
                if let hook = beforeMarking.withValue({ hook in defer { hook = nil }; return hook }) {
                    try await hook()
                }
                return try await fakeMapping(localIdentifiers)
            }
            return try await withDependencies {
                $0[PhotoLibraryClient.self] = library
                $0[MeterRecognizer.self] = .fake(photos, log: log)
            } operation: {
                try await operation()
            }
        }

        private func markers() async throws -> [SearchedPhoto] {
            try await database.read { db in try SearchedPhoto.fetchAll(db) }
        }
    }
}
