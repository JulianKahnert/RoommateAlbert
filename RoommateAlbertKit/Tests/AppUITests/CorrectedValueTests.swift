@testable import AppUI
import ComposableArchitecture
import CoreGraphics
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

/// The electricity meter's HT photo `cloud-ht` from the seed: the scan proposed 1,300 kWh on the
/// line `proposal`; the display itself reads 1,296 kWh on `display`.
enum CorrectedPhoto {
    static let serial = RecognizedText(string: "E-1", confidence: 1, boundingBox: CGRect(x: 0.4, y: 0.40, width: 0.2, height: 0.02))
    static let display = RecognizedText(string: "0012960", confidence: 1, boundingBox: CGRect(x: 0.35, y: 0.49, width: 0.3, height: 0.04))
    static let proposal = RecognizedText(string: "0013000", confidence: 1, boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06))
    static let proposalBox = CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06)

    static func reading(_ value: Int) -> Reading {
        Reading(id: UUID(-30), registerID: UUID(-1), deviceID: UUID(-1), value: value, readAt: .utc(2025, 3, 2), source: .photo, photoCloudIdentifier: "cloud-ht")
    }

    static let readValues = [
        PhotoCandidate.ReadValue(
            registerID: UUID(-1),
            obisCode: "1.8.1",
            value: 1_300_000,
            boundingBox: proposalBox,
            geometry: PhotoCandidate.ReadingGeometry(serial: serial.quadrilateral, value: proposal.quadrilateral, aspectRatio: 0.75)
        )
    ]

    static let devices = [
        MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "E-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1)),
        MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "W-1", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 1, 1))
    ]

    static let scales = DisplayScales([UUID(-1): .kilowattHours, UUID(-2): .cubicMeters])
}

@Suite struct CorrectedValueTests {
    @Test func aCorrectedValueMovesToTheLineThatShowsIt() {
        let values = CorrectedPhoto.readValues.relocated(
            for: [CorrectedPhoto.reading(1_296_000)],
            in: [CorrectedPhoto.serial, CorrectedPhoto.proposal, CorrectedPhoto.display],
            aspectRatio: 0.75,
            devices: CorrectedPhoto.devices,
            scales: CorrectedPhoto.scales
        )

        expectNoDifference(
            values,
            [
                PhotoCandidate.ReadValue(
                    registerID: UUID(-1),
                    obisCode: "1.8.1",
                    value: 1_296_000,
                    boundingBox: CorrectedPhoto.display.boundingBox,
                    geometry: PhotoCandidate.ReadingGeometry(serial: CorrectedPhoto.serial.quadrilateral, value: CorrectedPhoto.display.quadrilateral, aspectRatio: 0.75)
                )
            ]
        )
    }

    @Test func aCorrectedValueNoLineShowsLosesTheProposalsLine() {
        let values = CorrectedPhoto.readValues.relocated(
            for: [CorrectedPhoto.reading(1_296_000)],
            in: [CorrectedPhoto.serial, CorrectedPhoto.proposal],
            aspectRatio: 0.75,
            devices: CorrectedPhoto.devices,
            scales: CorrectedPhoto.scales
        )

        expectNoDifference(values, [PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: "1.8.1", value: 1_296_000, boundingBox: nil, geometry: nil)])
    }

    @Test func aMisreadDrumKeepsTheProposalsLine() {
        let reading = CorrectedPhoto.reading(1_309_000)

        let values = CorrectedPhoto.readValues.relocated(for: [reading], in: [], aspectRatio: 0.75, devices: CorrectedPhoto.devices, scales: CorrectedPhoto.scales)

        #expect(values == CorrectedPhoto.readValues)
        #expect(values.boundingBox(for: reading, scales: CorrectedPhoto.scales) == CorrectedPhoto.proposalBox)
        // Another value altogether: the proposal's box shows the wrong line.
        #expect(values.boundingBox(for: CorrectedPhoto.reading(1_296_000), scales: CorrectedPhoto.scales) == nil)
    }

    @Test func thePhotoKeepsTheGeometryOnlyForTheCandidatesDevice() {
        let reading = CorrectedPhoto.reading(1_309_000)

        #expect(CorrectedPhoto.readValues.geometry(for: reading, candidateDevice: UUID(-1), scales: CorrectedPhoto.scales) == CorrectedPhoto.readValues[0].geometry)
        // Moved to another meter: the scan measured from the first meter's serial number.
        #expect(CorrectedPhoto.readValues.geometry(for: reading, candidateDevice: UUID(-2), scales: CorrectedPhoto.scales) == nil)
        // Another value altogether: the geometry shows the line the scan misread.
        #expect(CorrectedPhoto.readValues.geometry(for: CorrectedPhoto.reading(1_296_000), candidateDevice: UUID(-1), scales: CorrectedPhoto.scales) == nil)
    }

    @Test func onlyALocatedCorrectionTeachesTheDisplaySpot() {
        let reading = CorrectedPhoto.reading(1_296_000)
        func learned(from texts: [RecognizedText]) -> [MeterDevice.ID: DisplayLocation] {
            let values = CorrectedPhoto.readValues.relocated(for: [reading], in: texts, aspectRatio: 0.75, devices: CorrectedPhoto.devices, scales: CorrectedPhoto.scales)
            let candidate = PhotoCandidate(id: UUID(-30), photoCloudIdentifier: "cloud-ht", capturedAt: .utc(2025, 3, 2), deviceID: UUID(-1), readValues: values, tier: .certain, state: .confirmed)
            return DisplayLocation.learned(from: [candidate], readings: [reading], scales: CorrectedPhoto.scales)
        }

        #expect(
            learned(from: [CorrectedPhoto.serial, CorrectedPhoto.proposal, CorrectedPhoto.display])[UUID(-1)]
                == DisplayLocation(serial: CorrectedPhoto.serial.quadrilateral, display: CorrectedPhoto.display.quadrilateral, aspectRatio: 0.75)
        )
        #expect(learned(from: [CorrectedPhoto.serial, CorrectedPhoto.proposal]).isEmpty)
    }

    @Test func anMWhDisplaysMisreadRedDrumsKeepTheProposalsLine() {
        // 12.345 MWh proposed as 12.999: the same whole MWh, so the line the scan read was the display.
        let values = MegawattHourPhoto.readValues(proposed: 12_999_000)
        let reading = MegawattHourPhoto.reading(12_345_000)

        #expect(!values.isCorrected(by: reading, scales: MegawattHourPhoto.scales))
        #expect(values.boundingBox(for: reading, scales: MegawattHourPhoto.scales) == MegawattHourPhoto.proposalBox)
        #expect(values.geometry(for: reading, candidateDevice: UUID(-3), scales: MegawattHourPhoto.scales) == values[0].geometry)
    }

    @Test func aCorrectedMWhValueMovesToTheLineThatShowsIt() {
        let reading = MegawattHourPhoto.reading(12_345_000)

        let values = MegawattHourPhoto.readValues(proposed: 34_000_000).relocated(
            for: [reading],
            in: [MegawattHourPhoto.serial, MegawattHourPhoto.display],
            aspectRatio: 0.75,
            devices: [MegawattHourPhoto.device],
            scales: MegawattHourPhoto.scales
        )

        #expect(values.map(\.value) == [12_345_000])
        #expect(values.map(\.boundingBox) == [MegawattHourPhoto.display.boundingBox])
        #expect(values.first?.geometry?.value == MegawattHourPhoto.display.quadrilateral)
    }
}

/// A heat meter's photo whose display shows 12.345 MWh on `display`, on a device set to MWh.
private enum MegawattHourPhoto {
    static let serial = RecognizedText(string: "H-1", confidence: 1, boundingBox: CGRect(x: 0.4, y: 0.40, width: 0.2, height: 0.02))
    static let display = RecognizedText(string: "00012.345", confidence: 1, boundingBox: CGRect(x: 0.35, y: 0.49, width: 0.3, height: 0.04))
    static let proposalBox = CGRect(x: 0.3, y: 0.6, width: 0.25, height: 0.06)
    static let device = MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "H-1", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1), displayUnit: .megawattHour)
    static let scales = DisplayScales([UUID(-3): .megawattHours])

    static func reading(_ value: Int) -> Reading {
        Reading(id: UUID(-31), registerID: UUID(-3), deviceID: UUID(-3), value: value, readAt: .utc(2025, 3, 2), source: .photo, photoCloudIdentifier: "cloud-heat")
    }

    static func readValues(proposed value: Int) -> [PhotoCandidate.ReadValue] {
        [
            PhotoCandidate.ReadValue(
                registerID: UUID(-3),
                obisCode: nil,
                value: value,
                boundingBox: proposalBox,
                geometry: PhotoCandidate.ReadingGeometry(serial: serial.quadrilateral, value: Quadrilateral(proposalBox), aspectRatio: 0.75)
            )
        ]
    }
}

extension AppUISuite {
    @MainActor
    @Suite(
        .dependencies {
            $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
            $0[PhotoLibraryClient.self].localIdentifier = { "local/\($0)" }
            $0[PhotoLibraryClient.self].image = { _, maxPixelSize in
                maxPixelSize == ReadingPhoto.maxPixelSize ? try ReferenceImageTests.jpeg(width: 300, height: 400) : Data([9])
            }
            $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([7]), revision: 2) }
        }
    )
    struct CorrectedValueConfirmationTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aCorrectedValueZoomsToTheLineThatShowsIt() async throws {
            try await confirm("1296") {
                [CorrectedPhoto.serial, CorrectedPhoto.proposal, CorrectedPhoto.display]
            }

            let (photos, values) = try await written()
            #expect(photos.map(\.boundingBox) == [CorrectedPhoto.display.boundingBox])
            #expect(photos.map(\.geometry?.value) == [CorrectedPhoto.display.quadrilateral])
            #expect(values.map(\.value) == [1_296_000])
            #expect(values.map(\.boundingBox) == [CorrectedPhoto.display.boundingBox])
            #expect(values.first?.geometry?.value == CorrectedPhoto.display.quadrilateral)
        }

        @Test func aCorrectedValueNoLineShowsKeepsTheWholePhoto() async throws {
            try await confirm("1296") {
                [CorrectedPhoto.serial, CorrectedPhoto.proposal]
            }

            let (photos, values) = try await written()
            #expect(photos.map(\.boundingBox) == [nil])
            #expect(photos.map(\.geometry) == [nil])
            expectNoDifference(values, [PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: "1.8.1", value: 1_296_000, boundingBox: nil, geometry: nil)])
        }

        @Test func aFailingRecognitionStillStoresThePhoto() async throws {
            try await confirm("1296") {
                throw RecognitionFailed()
            }

            let (photos, values) = try await written()
            #expect(photos.map(\.boundingBox) == [nil])
            #expect(values == CorrectedPhoto.readValues)
            #expect(try await database.read { db in try Reading.where { $0.photoCloudIdentifier.eq("cloud-ht") }.fetchCount(db) } == 1)
        }

        @Test func anMWhDisplaysMisreadDrumKeepsTheProposalsLine() async throws {
            // In MWh, 1.300 and 1.296 share the whole MWh: the line the scan read was the display.
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.displayUnit = MeterDevice.DisplayUnit.megawattHour }.execute(db)
            }

            try await confirm("1.296") {
                throw RecognitionFailed()
            }

            let (photos, values) = try await written()
            #expect(photos.map(\.boundingBox) == [CorrectedPhoto.proposalBox])
            #expect(photos.map(\.geometry) == [CorrectedPhoto.readValues[0].geometry])
            #expect(values == CorrectedPhoto.readValues)
        }

        /// Confirms the HT suggestion from the edit sheet with `text` while the photo's text is `texts`.
        private func confirm(_ text: String, texts: @escaping @Sendable () throws -> [RecognizedText]) async throws {
            // The seed's proposal carries no geometry; the scan's does, and a correction must drop it.
            try await database.write { db in
                try PhotoCandidate.find(UUID(-1)).update { $0.readValues = #bind(CorrectedPhoto.readValues) }.execute(db)
            }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[MeterRecognizer.self].text = { _ in try texts() }
            }
            store.exhaustivity = .off
            await store.send(.editButtonTapped(UUID(-1)))
            var values = try #require(store.state.destination?.edit?.values)
            values[id: 0]?.text = text
            await store.send(\.destination.edit.binding.values, values)
            await store.send(\.destination.edit.saveButtonTapped)
            await store.receive(\.destination.edit.delegate.confirmed)
            await store.finish()
        }

        private func written() async throws -> ([ReadingPhoto], [PhotoCandidate.ReadValue]) {
            try await database.read { db in
                (try ReadingPhoto.fetchAll(db), try PhotoCandidate.find(UUID(-1)).fetchOne(db)?.readValues ?? [])
            }
        }
    }
}

private struct RecognitionFailed: Error {}
