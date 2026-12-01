@testable import AppUI
import ComposableArchitecture
import CustomDump
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// The device sheet of the electricity meter `UUID(-1)`: number, display, dates, and keeping a
    /// device as a separate meter.
    @MainActor
    @Suite struct MeterDeviceTests {
        @Dependency(\.defaultDatabase) var database

        @Test func savingTheSheetUpdatesTheDevice() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let device = try #require(store.state.detail.devices.first)

            await store.send(.deviceTapped(UUID(-1))) {
                $0.device = DeviceFeature.State(
                    device: device,
                    meterName: "Electricity",
                    canKeepAsSeparateMeter: false,
                    showsDisplayUnit: true,
                    readingCount: 6
                )
            }
            await store.send(\.device.binding.serialNumber, " E-1b ") {
                $0.device?.serialNumber = " E-1b "
            }
            await store.send(\.device.binding.barcode, "4012345678901") {
                $0.device?.barcode = "4012345678901"
            }
            await store.send(\.device.binding.integerDigits, 7) {
                $0.device?.integerDigits = 7
            }
            await store.send(\.device.binding.fractionDigits, 2) {
                $0.device?.fractionDigits = 2
            }
            await store.send(\.device.saveButtonTapped) {
                $0.device?.isSaving = true
            }
            await store.receive(\.device.dismiss) {
                $0.device = nil
            }

            let saved = try await database.read { db in try MeterDevice.find(UUID(-1)).fetchOne(db) }
            expectNoDifference(
                saved,
                MeterDevice(
                    id: UUID(-1),
                    meterID: UUID(-1),
                    serialNumber: "E-1b",
                    barcode: "4012345678901",
                    integerDigits: 7,
                    fractionDigits: 2,
                    installedAt: .utc(2025, 1, 1)
                )
            )
        }

        @Test func aDeviceWithoutReadingsSavesMegawattHoursAndTakesReadingsInThem() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 6, 1))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let device = try #require(store.state.detail.devices.first { $0.id == UUID(-9) })

            await store.send(.deviceTapped(UUID(-9))) {
                $0.device = DeviceFeature.State(
                    device: device,
                    meterName: "Electricity",
                    canKeepAsSeparateMeter: true,
                    showsDisplayUnit: true,
                    readingCount: 0
                )
            }
            await store.send(\.device.binding.displayUnit, .megawattHour) {
                $0.device?.displayUnit = .megawattHour
            }
            await store.send(\.device.binding.fractionDigits, 3) {
                $0.device?.fractionDigits = 3
            }
            await store.send(\.device.saveButtonTapped) {
                $0.device?.isSaving = true
            }
            await store.receive(\.device.dismiss) {
                $0.device = nil
            }
            #expect(try await database.read { try MeterDevice.find(UUID(-9)).fetchOne($0)?.displayUnit } == .megawattHour)

            store.exhaustivity = .off(showSkippedAssertions: false)
            try await store.state.$detail.load()
            await store.send(.addReadingButtonTapped)
            #expect(store.state.manualReading?.displayScale.symbol == "MWh")
            await store.send(\.manualReading.binding.value, "12.345")
            await store.send(\.manualReading.saveButtonTapped)
            await store.receive(\.manualReading.dismiss)

            try await store.state.$detail.load()
            let detail = store.state.detail
            let reading = try #require(detail.readings.first)
            #expect(reading.deviceID == UUID(-9))
            #expect(reading.value == 12_345_000)
            let shown = detail.displayScale(of: reading).measurement(reading.value)
                .formatted(ReadingValue.style(fractionDigits: detail.fractionDigits(of: reading)).locale(Locale(identifier: "en_US")))
            #expect(shown == "12.345 MWh")
            await store.send(.readingTapped(reading.id))
            #expect(store.state.manualReading?.value == "12.345")
            // The device before keeps showing its readings in kWh.
            let earlier = try #require(detail.readings.first { $0.id == UUID(-3) })
            #expect(detail.displayScale(of: earlier) == .kilowattHours)
            let list = try await database.read { db in try MeterListRequest().fetch(db) }
            let status = try #require(list.first { $0.id == UUID(-1) }?.registers.first { $0.latestReading?.id == reading.id })
            #expect(status.displayScale == .megawattHours)
        }

        @Test func switchingToMegawattHoursWithReadingsWarnsThenMultipliesOnlyThisDevicesReadings() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            try await database.write { db in
                try Reading.insert {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-9), value: 1_400_000, readAt: .utc(2025, 4, 1), source: .manual)
                }
                .execute(db)
                try TariffFixtures.seed([TariffFixtures.beginning], db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let device = try #require(store.state.detail.devices.first { $0.id == UUID(-1) })

            await store.send(.deviceTapped(UUID(-1))) {
                $0.device = DeviceFeature.State(
                    device: device,
                    meterName: "Electricity",
                    canKeepAsSeparateMeter: true,
                    showsDisplayUnit: true,
                    readingCount: 6
                )
            }
            await store.send(\.device.binding.displayUnit, .megawattHour) {
                $0.device?.displayUnit = .megawattHour
            }
            await store.send(\.device.saveButtonTapped) {
                $0.device?.alert = .changeDisplayUnit(to: .megawattHour, readings: 6)
            }
            #expect(try await displayUnit(ofDevice: -1) == .kilowattHour)
            await store.send(\.device.alert.changeDisplayUnitConfirmed) {
                $0.device?.alert = nil
                $0.device?.isSaving = true
            }
            await store.receive(\.device.dismiss) {
                $0.device = nil
            }

            #expect(try await displayUnit(ofDevice: -1) == .megawattHour)
            #expect(
                try await readingValues(ofDevice: -1) ==
                [
                    UUID(-1): 1_000_000_000, UUID(-2): 1_155_000_000, UUID(-3): 1_295_000_000,
                    UUID(-4): 500_000_000, UUID(-5): 562_000_000, UUID(-6): 618_000_000
                ]
            )
            // The replacement's reading on the same register, the water meter's and the prices stay.
            #expect(try await readingValues(ofDevice: -9) == [UUID(-20): 1_400_000])
            #expect(try await readingValues(ofDevice: -2) == [UUID(-7): 100_000, UUID(-8): 105_900])
            let prices = try await database.read { db in try TariffPrice.fetchAll(db) }
            expectNoDifference(Dictionary(uniqueKeysWithValues: prices.map { ($0.id, $0.pricePerUnit) }), [UUID(-21): 342_000, UUID(-22): 271_000])
        }

        @Test func switchingTheDisplayUnitKeepsTheDigitsTheDevicesSuggestionsRead() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.displayUnit, .megawattHour)
            await store.send(\.device.saveButtonTapped)
            await store.send(\.device.alert.changeDisplayUnitConfirmed)
            await store.receive(\.device.dismiss)

            let candidates = try await database.read { db in try PhotoCandidate.fetchAll(db) }
            let values = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.readValues.map(\.value)) })
            // Open and dismissed suggestions of the device; the water meter's and the rejected one stay.
            expectNoDifference(
                values,
                [UUID(-1): [1_300_000_000], UUID(-2): [600_000_000], UUID(-3): [106_200], UUID(-4): [], UUID(-5): [1_310_000_000]]
            )
            #expect(candidates.first { $0.id == UUID(-1) }?.readValues.first?.boundingBox == CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06))
        }

        @Test func switchingBackToKilowattHoursDividesRoundingHalfAwayFromZero() async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.displayUnit = MeterDevice.DisplayUnit.megawattHour }.execute(db)
                try Reading.find(UUID(-1)).update { $0.value = 1_000_500 }.execute(db)
                try Reading.find(UUID(-2)).update { $0.value = 1_155_499 }.execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.displayUnit, .kilowattHour)
            await store.send(\.device.saveButtonTapped) {
                $0.device?.alert = .changeDisplayUnit(to: .kilowattHour, readings: 6)
            }
            await store.send(\.device.alert.changeDisplayUnitConfirmed)
            await store.receive(\.device.dismiss)

            #expect(try await displayUnit(ofDevice: -1) == .kilowattHour)
            #expect(
                try await readingValues(ofDevice: -1) ==
                [UUID(-1): 1_001, UUID(-2): 1_155, UUID(-3): 1_295, UUID(-4): 500, UUID(-5): 562, UUID(-6): 618]
            )
        }

        @Test func cancellingTheDisplayUnitWarningKeepsTheEditAndChangesNothing() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.displayUnit, .megawattHour)
            await store.send(\.device.saveButtonTapped)

            store.exhaustivity = .on
            await store.send(\.device.alert.dismiss) {
                $0.device?.alert = nil
            }

            #expect(store.state.device?.displayUnit == .megawattHour)
            #expect(try await displayUnit(ofDevice: -1) == .kilowattHour)
            #expect(
                try await readingValues(ofDevice: -1) ==
                [UUID(-1): 1_000_000, UUID(-2): 1_155_000, UUID(-3): 1_295_000, UUID(-4): 500_000, UUID(-5): 562_000, UUID(-6): 618_000]
            )
        }

        @Test func aReadingTooLargeForMegawattHoursRefusesTheSwitch() async throws {
            // A serial number typed as a value: a thousandfold would not fit in `Int`.
            try await database.write { db in
                try Reading.find(UUID(-3)).update { $0.value = 10_000_000_000_000_000 }.execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.displayUnit, .megawattHour)
            await store.send(\.device.saveButtonTapped)

            store.exhaustivity = .on
            await store.send(\.device.alert.changeDisplayUnitConfirmed) {
                $0.device?.alert = nil
                $0.device?.isSaving = true
            }
            await store.receive(\.device.saveFailed) {
                $0.device?.isSaving = false
                $0.device?.alert = .savingFailed(DeviceFeature.ReadingTooLarge())
            }

            #expect(try await displayUnit(ofDevice: -1) == .kilowattHour)
            #expect(
                try await readingValues(ofDevice: -1) ==
                [UUID(-1): 1_000_000, UUID(-2): 1_155_000, UUID(-3): 10_000_000_000_000_000, UUID(-4): 500_000, UUID(-5): 562_000, UUID(-6): 618_000]
            )
        }

        @Test func aNewDisplayUnitWithANewDateIsRefusedAndChangesNothing() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.displayUnit, .megawattHour)
            await store.send(\.device.binding.removedAt, .utc(2025, 2, 15))
            let readings = try await readingValues(ofDevice: -1)

            store.exhaustivity = .on
            await store.send(\.device.saveButtonTapped) {
                $0.device?.alert = .saveDateFirst
            }

            let device = try await database.read { db in try MeterDevice.find(UUID(-1)).fetchOne(db) }
            #expect(device?.displayUnit == .kilowattHour)
            #expect(device?.removedAt == .utc(2025, 3, 2))
            #expect(try await readingValues(ofDevice: -1) == readings)
            #expect(try await readingValues(ofDevice: -9).isEmpty)
        }

        @Test func aWaterMetersDeviceShowsNoDisplayUnit() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            let device = try #require(store.state.detail.devices.first)

            await store.send(.deviceTapped(UUID(-2))) {
                $0.device = DeviceFeature.State(
                    device: device,
                    meterName: "Water",
                    canKeepAsSeparateMeter: false,
                    showsDisplayUnit: false,
                    readingCount: 2
                )
            }
        }

        @Test func anEarlierInstallationOfAReplacementTakesTheDataBetweenToIt() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.deviceTapped(UUID(-9)))
            await store.send(\.device.binding.installedAt, .utc(2025, 2, 15))
            await store.send(\.device.saveButtonTapped)
            await store.receive(\.device.dismiss) {
                $0.device = nil
            }

            let (devices, march) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.order(by: \.installedAt).fetchAll(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 3, 1)) && $0.registerID.in([UUID(-1), UUID(-2)]) }.fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 2, 15), nil])
            expectNoDifference(devices.map(\.installedAt), [.utc(2025, 1, 1), .utc(2025, 2, 15)])
            // The readings of 1 March now lie after the replacement.
            #expect(Set(march.map(\.deviceID)) == [UUID(-9)])
        }

        @Test func aLaterRemovalMovesTheNextDevicesInstallation() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 2, 15))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.deviceTapped(UUID(-1)))
            #expect(store.state.device?.removedAt == .utc(2025, 2, 15))
            await store.send(\.device.binding.removedAt, .utc(2025, 3, 2))
            await store.send(\.device.saveButtonTapped)
            await store.receive(\.device.dismiss)

            let devices = try await database.read { db in try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.order(by: \.installedAt).fetchAll(db) }
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 3, 2), nil])
            expectNoDifference(devices.map(\.installedAt), [.utc(2025, 1, 1), .utc(2025, 3, 2)])
            #expect(try await database.read { try Reading.find(UUID(-3)).fetchOne($0)?.deviceID } == UUID(-1))
        }

        @Test func aDateBeyondTheNeighbouringReplacementsIsRefused() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            try await recordSwap(device: -10, at: .utc(2025, 5, 1))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-10)))
            // At or before the replacement of 2 March, which installed the device before it.
            await store.send(\.device.binding.installedAt, .utc(2025, 2, 1))

            await store.send(\.device.saveButtonTapped)
            await store.receive(\.device.saveFailed) {
                $0.device?.isSaving = false
                $0.device?.alert = .dateOutsideNeighbours
            }

            let devices = try await database.read { db in try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.order(by: \.installedAt).fetchAll(db) }
            expectNoDifference(devices.map(\.installedAt), [.utc(2025, 1, 1), .utc(2025, 3, 2), .utc(2025, 5, 1)])
        }

        @Test func anInstallationAtOrAfterTheRemovalCannotBeSaved() {
            let device = MeterDevice(
                id: UUID(-1),
                meterID: UUID(-1),
                integerDigits: 6,
                fractionDigits: 1,
                installedAt: .utc(2025, 1, 1),
                removedAt: .utc(2025, 3, 2)
            )
            var state = DeviceFeature.State(device: device, meterName: "Electricity", canKeepAsSeparateMeter: true, showsDisplayUnit: true, readingCount: 0)
            #expect(state.canSave)

            state.installedAt = .utc(2025, 3, 2)
            #expect(!state.canSave)
        }

        @Test func theFirstDevicesInstallationMovesOnItsOwn() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.binding.installedAt, .utc(2024, 12, 1))
            await store.send(\.device.saveButtonTapped)
            await store.receive(\.device.dismiss)

            #expect(try await database.read { try MeterDevice.find(UUID(-1)).fetchOne($0)?.installedAt } == .utc(2024, 12, 1))
        }

        @Test func theCurrentDeviceKeptAsASeparateMeterTakesItsReadingsAndTheOneBeforeIsCurrentAgain() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let device = try #require(store.state.detail.devices.first { $0.id == UUID(-9) })

            await store.send(.deviceTapped(UUID(-9))) {
                $0.device = DeviceFeature.State(
                    device: device,
                    meterName: "Electricity",
                    canKeepAsSeparateMeter: true,
                    showsDisplayUnit: true,
                    readingCount: 0
                )
            }
            await store.send(\.device.keepAsSeparateMeterButtonTapped) {
                $0.device?.alert = .keepAsSeparateMeter(name: "Electricity 2", meterName: "Electricity")
            }
            await store.send(\.device.alert.keepAsSeparateMeterConfirmed) {
                $0.device?.alert = nil
                $0.device?.isSaving = true
            }
            await store.receive(\.device.dismiss) {
                $0.device = nil
            }

            let (meters, devices) = try await database.read { db in
                (try Meter.order(by: \.name).fetchAll(db), try MeterDevice.order(by: \.installedAt).fetchAll(db))
            }
            expectNoDifference(meters.map(\.name), ["Electricity", "Electricity 2", "Water"])
            expectNoDifference(devices.filter { $0.meterID == UUID(-1) }.map(\.id), [UUID(-1)])
            expectNoDifference(devices.filter { $0.meterID == UUID(-1) }.map(\.removedAt), [nil])
            expectNoDifference(devices.filter { $0.meterID == UUID(0) }.map(\.id), [UUID(-9)])
        }

        @Test func anEarlierDeviceKeptAsASeparateMeterLeavesTheCurrentOne() async throws {
            try await recordSwap(device: -9, at: .utc(2025, 3, 2))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.deviceTapped(UUID(-1)))
            await store.send(\.device.keepAsSeparateMeterButtonTapped)
            await store.send(\.device.alert.keepAsSeparateMeterConfirmed)
            await store.receive(\.device.dismiss)

            let (old, new, readings) = try await database.read { db in
                (
                    try MeterDevice.find(UUID(-1)).fetchOne(db),
                    try MeterDevice.find(UUID(-9)).fetchOne(db),
                    try Reading.where { $0.deviceID.eq(UUID(-1)) }.fetchAll(db)
                )
            }
            #expect(old?.meterID == UUID(0))
            #expect(old?.removedAt == nil)
            #expect(new?.meterID == UUID(-1))
            #expect(new?.removedAt == nil)
            // HT and NT were copied to the new meter, the six readings went with them.
            #expect(readings.count == 6)
            #expect(Set(readings.map(\.registerID)).isDisjoint(with: [UUID(-1), UUID(-2)]))
        }

        @Test func theMetersOnlyDeviceHasNoWayToBeKeptSeparately() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))

            await store.send(\.device.keepAsSeparateMeterButtonTapped)
            #expect(store.state.device?.alert == nil)
        }

        @Test func theSheetShowsTheDevicesReferencePhotosNewestFirst() async throws {
            try await AppUISuite.addReferences(Data([1]), Data([2]))
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))

            await store.send(\.device.task)
            await store.receive(\.device.referencesLoaded) {
                $0.device?.referenceImages = [Data([2]), Data([1])]
            }
        }

        @Test func aNewPhotoBecomesAReferenceOfTheDeviceOnlyOnSave() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            let photo = MeterFormFeature.ReferencePhoto(
                capturedAt: .utc(2025, 6, 1),
                detectedTexts: ["E-1-0815"],
                featurePrint: FeaturePrint(data: Data([7]), revision: 2),
                image: Data([3])
            )

            await store.send(.device(.presented(.photoProcessed(.success(MeterFormFeature.ProcessedPhoto(barcode: "4012345678901", photo: photo)))))) {
                $0.device?.newPhotos = [photo]
                $0.device?.barcode = "4012345678901"
            }
            #expect(store.state.device?.serialNumberSuggestions == ["E-1-0815"])
            #expect(try await database.read { db in try MeterReference.fetchCount(db) } == 0)

            await store.send(\.device.saveButtonTapped)
            await store.receive(\.device.dismiss)

            let references = try await database.read { db in try MeterReference.fetchAll(db) }
            expectNoDifference(
                references,
                [MeterReference(id: UUID(0), deviceID: UUID(-1), image: Data([3]), featurePrint: Data([7]), visionRevision: 2, capturedAt: .utc(2025, 6, 1))]
            )
        }

        @Test func cancellingTheSheetAddsNoPhoto() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.deviceTapped(UUID(-1)))
            let photo = MeterFormFeature.ReferencePhoto(detectedTexts: [], featurePrint: FeaturePrint(data: Data([7]), revision: 2), image: Data([3]))
            await store.send(.device(.presented(.photoProcessed(.success(MeterFormFeature.ProcessedPhoto(photo: photo))))))

            await store.send(\.device.cancelButtonTapped)
            await store.receive(\.device.dismiss)

            #expect(try await database.read { db in try MeterReference.fetchCount(db) } == 0)
        }

        @Test func theMeterFormAsksForDigitsOnlyWhileItCreatesTheDevice() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(-1))
            #expect(form.createsDevice)

            form.existing = MeterFormFeature.Existing(meterID: UUID(-1), deviceID: UUID(-1), kind: .electricity, readingCounts: [:])
            #expect(!form.createsDevice)
        }

        private func displayUnit(ofDevice device: Int) async throws -> MeterDevice.DisplayUnit? {
            try await database.read { db in try MeterDevice.find(UUID(device)).fetchOne(db)?.displayUnit }
        }

        private func readingValues(ofDevice device: Int) async throws -> [Reading.ID: Int] {
            try await database.read { db in
                Dictionary(uniqueKeysWithValues: try Reading.where { $0.deviceID.eq(UUID(device)) }.fetchAll(db).map { ($0.id, $0.value) })
            }
        }

        /// Records a replacement of the meter's current device by `device` at `date`, without values.
        private func recordSwap(device: Int, at date: Date) async throws {
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: date,
                        newDevice: MeterDevice(id: UUID(device), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: date)
                    ),
                    uuid: .incrementing,
                    db
                )
            }
        }
    }
}
