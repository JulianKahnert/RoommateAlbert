@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// Editing and deleting a stored meter, and correcting a stored reading, from the meter detail.
    @MainActor
    @Suite struct MeterManagementTests {
        @Dependency(\.defaultDatabase) var database

        @Test func editingPrefillsTheFormFromTheMeterAndShowsTheDevicesNumber() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }

            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded) {
                $0.edit = Self.electricityForm()
            }
            #expect(store.state.edit?.selectableKinds == [.electricity, .heat])
        }

        @Test func savingAnEditChangesTheMeterAndItsRegistersButNotTheDevice() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded) {
                $0.edit = Self.electricityForm()
            }

            await store.send(\.edit.binding.name, "House") {
                $0.edit?.name = "House"
            }
            await store.send(\.edit.binding.kind, .heat) {
                $0.edit?.kind = .heat
            }
            await store.send(\.edit.addRegisterButtonTapped) {
                $0.edit?.registers.append(MeterFormFeature.RegisterDraft(id: UUID(0)))
            }
            // The device's number, barcode and digits belong to its own sheet; values sent anyway stay unsaved.
            await store.send(\.edit.binding.serialNumber, "E-2") {
                $0.edit?.serialNumber = "E-2"
            }
            await store.send(\.edit.binding.integerDigits, 7) {
                $0.edit?.integerDigits = 7
            }
            var registers = try #require(store.state.edit?.registers)
            registers[id: UUID(-2)]?.name = "Night"
            registers[id: UUID(0)]?.name = "Feed-in"
            await store.send(\.edit.binding.registers, registers) {
                $0.edit?.registers = registers
            }
            await store.send(\.edit.saveButtonTapped) {
                $0.edit?.isSaving = true
            }
            await store.receive(\.edit.dismiss) {
                $0.edit = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 0)

            let saved = try await database.read { db in
                (
                    try Meter.find(UUID(-1)).fetchOne(db),
                    try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.fetchAll(db),
                    try Register.where { $0.meterID.eq(UUID(-1)) }.order(by: \.name).fetchAll(db),
                    try MeterReference.fetchCount(db),
                    try Reading.where { $0.registerID.in([UUID(-1), UUID(-2)]) }.fetchCount(db)
                )
            }
            expectNoDifference(saved.0, Meter(id: UUID(-1), name: "House", kind: .heat))
            expectNoDifference(saved.1, [MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "E-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1))])
            expectNoDifference(
                saved.2,
                [
                    Register(id: UUID(0), meterID: UUID(-1), name: "Feed-in", unit: .wattHour),
                    Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour),
                    Register(id: UUID(-2), meterID: UUID(-1), name: "Night", unit: .wattHour)
                ]
            )
            #expect(saved.3 == 0)
            #expect(saved.4 == 6)
        }

        @Test func archivingAMeterSavesItWithTheFormsOtherChanges() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded)
            await store.send(\.edit.binding.name, "Old Flat")

            await store.send(\.edit.archiveButtonTapped) {
                $0.edit?.isArchived = true
            }
            await store.receive(\.edit.dismiss) {
                $0.edit = nil
            }

            let meter = try await database.read { db in try Meter.find(UUID(-1)).fetchOne(db) }
            expectNoDifference(meter, Meter(id: UUID(-1), name: "Old Flat", kind: .electricity, isArchived: true))
        }

        @Test func unarchivingAMeterClearsTheFlag() async throws {
            try await database.write { db in
                try Meter.find(UUID(-1)).update { $0.isArchived = true }.execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded)
            #expect(store.state.edit?.isArchived == true)

            await store.send(\.edit.archiveButtonTapped)
            await store.receive(\.edit.dismiss)

            #expect(try await database.read { db in try Meter.find(UUID(-1)).fetchOne(db)?.isArchived } == false)
        }

        @Test func removingARegisterWithReadingsAsksAndDeletesThemOnSave() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded) {
                $0.edit = Self.electricityForm()
            }

            await store.send(\.edit.addRegisterButtonTapped) {
                $0.edit?.registers.append(MeterFormFeature.RegisterDraft(id: UUID(0)))
            }
            await store.send(\.edit.removeRegisterButtonTapped, UUID(0)) {
                $0.edit?.registers.remove(id: UUID(0))
            }
            await store.send(\.edit.removeRegisterButtonTapped, UUID(-2)) {
                $0.edit?.alert = .removeRegister(UUID(-2), name: "NT", readings: 3)
            }
            await store.send(\.edit.alert.presented.removeRegisterConfirmed, UUID(-2)) {
                $0.edit?.alert = nil
                $0.edit?.registers.remove(id: UUID(-2))
            }
            await store.send(\.edit.saveButtonTapped) {
                $0.edit?.isSaving = true
            }
            await store.receive(\.edit.dismiss) {
                $0.edit = nil
            }

            let remaining = try await database.read { db in
                (
                    try Register.where { $0.meterID.eq(UUID(-1)) }.fetchAll(db).map(\.name),
                    try Reading.where { $0.registerID.eq(UUID(-2)) }.fetchCount(db),
                    try Reading.where { $0.registerID.eq(UUID(-1)) }.fetchCount(db)
                )
            }
            #expect(remaining.0 == ["HT"])
            #expect(remaining.1 == 0)
            #expect(remaining.2 == 3)
        }

        @Test func aMeterWithReadingsOnlyChangesToATypeOfTheSameUnit() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            await store.send(.editButtonTapped)
            await store.receive(\.editFormLoaded) {
                var form = MeterFormFeature.State(firstRegisterID: UUID(-3))
                form.existing = MeterFormFeature.Existing(
                    meterID: UUID(-2),
                    deviceID: UUID(-2),
                    kind: .coldWater,
                    readingCounts: [UUID(-3): 2],
                    serialNumber: "W-1"
                )
                form.kind = .coldWater
                form.integerDigits = Meter.Kind.coldWater.usualDigits.integer
                form.fractionDigits = Meter.Kind.coldWater.usualDigits.fraction
                form.name = "Water"
                form.registers = [MeterFormFeature.RegisterDraft(Register(id: UUID(-3), meterID: UUID(-2), name: "Water", unit: .liter))]
                $0.edit = form
            }
            #expect(store.state.edit?.selectableKinds == [.gas, .coldWater, .hotWater])

            await store.send(\.edit.binding.kind, .electricity)
            await store.send(\.edit.binding.kind, .hotWater) {
                $0.edit?.kind = .hotWater
            }
        }

        @Test func deletingAMeterInItsFormAsksThenRemovesEverythingAttachedAndClosesTheDetail() async throws {
            try await AppUISuite.addReferences(Data([1]))
            try await database.write { db in
                try ScannedAsset.insert { ScannedAsset(id: UUID(-1), localIdentifier: "local-1") }.execute(db)
            }
            let store = TestStore(initialState: MetersFeature.State()) {
                MetersFeature()
            }
            await store.send(.meterTapped(UUID(-1))) {
                $0.destination = .detail(MeterDetailFeature.State(meterID: UUID(-1)))
            }
            await store.send(\.destination.detail.editButtonTapped)
            await store.receive(\.destination.detail.editFormLoaded) {
                $0.destination?.modify(\.detail) { $0.edit = Self.electricityForm() }
            }

            await store.send(\.destination.detail.edit.deleteButtonTapped) {
                $0.destination?.modify(\.detail) {
                    $0.edit?.alert = .deleteMeter(name: "Electricity", readings: 6)
                }
            }
            await store.send(\.destination.detail.edit.alert.presented.deleteConfirmed) {
                $0.destination?.modify(\.detail) {
                    $0.edit?.alert = nil
                    $0.edit?.isSaving = true
                }
            }
            await store.receive(\.destination.detail.edit.delegate.meterDeleted) {
                $0.destination?.modify(\.detail) { $0.edit = nil }
            }
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }

            let left = try await database.read { db in
                (
                    try Meter.all.fetchAll(db).map(\.name),
                    try Reading.where { $0.registerID.in([UUID(-1), UUID(-2)]) }.fetchCount(db),
                    try MeterReference.all.fetchCount(db),
                    try PhotoCandidate.where { $0.deviceID.eq(UUID(-1)) }.fetchCount(db),
                    try ScannedAsset.all.fetchCount(db)
                )
            }
            #expect(left.0 == ["Water"])
            #expect(left.1 == 0)
            #expect(left.2 == 0)
            #expect(left.3 == 0)
            #expect(left.4 == 1)
            try await store.state.$rows.load()
            #expect(store.state.rows.map(\.meter.name) == ["Water"])
        }

        @Test func tappingAReadingPrefillsTheSheetAndLeavesItselfOutOfThePlausibilityCheck() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            let history = store.state.detail.readings
            let devices = store.state.detail.devices
            let reading = try #require(history.first { $0.id == UUID(-3) })

            await store.send(.readingTapped(UUID(-3))) {
                $0.manualReading = ManualReadingFeature.State(editing: reading, devices: devices, registers: registers, history: history)
            }
            #expect(store.state.manualReading?.value == "1295")
            // Against its own old value of 1295 kWh on the same day, 1290 kWh would read as decreasing.
            await store.send(\.manualReading.binding.value, "1290") {
                $0.manualReading?.value = "1290"
            }
            #expect(store.state.manualReading?.plausibility == .plausible)
        }

        @Test func savingAnEditedReadingUpdatesItsRowInsteadOfAddingOne() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.binding.registerID, UUID(-2))
            await store.send(\.manualReading.binding.value, "650")
            await store.send(\.manualReading.binding.readAt, .utc(2025, 3, 2))
            await store.send(\.manualReading.saveButtonTapped)
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 0)

            let readings = try await database.read { db in try Reading.where { $0.deviceID.eq(UUID(-1)) }.fetchAll(db) }
            #expect(readings.count == 6)
            expectNoDifference(
                readings.first { $0.id == UUID(-3) },
                Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-1), value: 650_000, readAt: .utc(2025, 3, 2), source: .photo)
            )
        }

        @Test(arguments: [
            ("1296", UUID(-1), true),
            ("650", UUID(-1), false),
            ("1295", UUID(-2), true)
        ])
        func anEditKeepsThePhotosDisplayGeometryOnlyForTheSameDisplay(value: String, registerID: UUID, keepsGeometry: Bool) async throws {
            // A misread drum keeps the line, and so does another register: the spot is the device's.
            // Another value is another line of the photo.
            let geometry = PhotoCandidate.ReadingGeometry(
                serial: Quadrilateral(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.02)),
                value: Quadrilateral(CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.04)),
                aspectRatio: 0.75
            )
            try await database.write { db in
                try db.seed { ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1]), boundingBox: nil, geometry: geometry) }
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.binding.registerID, registerID)
            await store.send(\.manualReading.binding.value, value)
            await store.send(\.manualReading.saveButtonTapped)
            await store.receive(\.manualReading.dismiss)

            let stored = try await database.read { db in try ReadingPhoto.find(UUID(-1)).fetchOne(db)?.geometry }
            #expect(stored == (keepsGeometry ? geometry : nil))
        }

        @Test func anEditMovingTheReadingToAnotherDeviceDropsThePhotosDisplayGeometry() async throws {
            // The spot was measured on the old device's display; the new one may show it elsewhere.
            let geometry = PhotoCandidate.ReadingGeometry(
                serial: Quadrilateral(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.02)),
                value: Quadrilateral(CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.04)),
                aspectRatio: 0.75
            )
            try await database.write { db in
                try db.seed { ReadingPhoto(id: UUID(-1), readingID: UUID(-2), image: Data([1]), boundingBox: nil, geometry: geometry) }
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 2, 15),
                        newDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .distantPast)
                    ),
                    uuid: .incrementing,
                    db
                )
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-2)))
            await store.send(\.manualReading.binding.readAt, .utc(2025, 2, 20))
            await store.send(\.manualReading.saveButtonTapped)
            await store.receive(\.manualReading.dismiss)

            let (reading, stored) = try await database.read { db in
                (try Reading.find(UUID(-2)).fetchOne(db), try ReadingPhoto.find(UUID(-1)).fetchOne(db)?.geometry)
            }
            #expect(reading?.deviceID == UUID(-9))
            #expect(stored == nil)
        }

        @Test func theEditSheetShowsTheReadingsPhoto() async throws {
            let photo = ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1, 2]), boundingBox: CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.1))
            try await database.write { db in try db.seed { photo } }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.task)
            await store.receive(\.manualReading.photoLoaded) {
                $0.manualReading?.photo = photo
            }
        }

        @Test func aReadingWithoutPhotoOpensWithoutOne() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.task)
            await store.receive(\.manualReading.photoLoaded)
            #expect(store.state.manualReading?.photo == nil)
        }

        @Test func deletingAReadingAsksFirstThenRemovesItWithItsPhoto() async throws {
            try await database.write { db in
                try db.seed { ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1])) }
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.task)
            await store.receive(\.manualReading.photoLoaded)

            await store.send(\.manualReading.deleteButtonTapped) {
                $0.manualReading?.alert = .deleteReading(hasPhoto: true)
            }
            #expect(try await database.read { db in try Reading.find(UUID(-3)).fetchCount(db) } == 1)
            await store.send(\.manualReading.alert.deleteConfirmed) {
                $0.manualReading?.alert = nil
            }
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            let left = try await database.read { db in
                try (Reading.find(UUID(-3)).fetchCount(db), ReadingPhoto.fetchCount(db), Reading.fetchCount(db))
            }
            #expect(left.0 == 0)
            #expect(left.1 == 0)
            #expect(left.2 == 7)
        }

        @Test func cancellingTheDeleteKeepsTheReading() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.readingTapped(UUID(-3)))

            await store.send(\.manualReading.deleteButtonTapped) {
                $0.manualReading?.alert = .deleteReading(hasPhoto: false)
            }
            await store.send(\.manualReading.alert.dismiss) {
                $0.manualReading?.alert = nil
            }
            await store.finish()

            #expect(store.state.manualReading != nil)
            #expect(try await database.read { db in try Reading.find(UUID(-3)).fetchCount(db) } == 1)
        }

        @Test func returningAPhotosReadingToReviewAsksFirstThenShowsThePhotoInTheReviewAgain() async throws {
            try await database.write { db in
                try Reading.find(UUID(-3)).update { $0.photoCloudIdentifier = #bind("cloud-returned") }.execute(db)
                try db.seed {
                    PhotoCandidate(id: UUID(-9), photoCloudIdentifier: "cloud-returned", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), tier: .certain, state: .confirmed)
                }
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.readingTapped(UUID(-3)))

            await store.send(\.manualReading.returnToReviewButtonTapped) {
                $0.manualReading?.alert = .returnToReview
            }
            await store.send(\.manualReading.alert.returnToReviewConfirmed) {
                $0.manualReading?.alert = nil
            }
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            let (readings, review) = try await database.read { db in
                try (Reading.find(UUID(-3)).fetchCount(db), InboxRequest().fetch(db))
            }
            #expect(readings == 0)
            #expect(review.cards.contains { $0.candidate.id == UUID(-9) })
        }

        @Test func aTypedReadingHasNoPhotoToReturnToReview() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.readingTapped(UUID(-1)))

            #expect(store.state.manualReading?.photoCloudIdentifier == nil)
        }

        @Test func aFailedDeleteSaysDeletingFailedAndKeepsTheSheet() async throws {
            try await database.write { db in
                try #sql(#"CREATE TRIGGER "keepReadings" BEFORE DELETE ON "readings" BEGIN SELECT RAISE(ABORT, 'kept'); END"#).execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.deleteButtonTapped)

            await store.send(\.manualReading.alert.deleteConfirmed)
            await store.receive(\.manualReading.deleteFailed)

            #expect(store.state.manualReading?.isSaving == false)
            struct Kept: Error {}
            #expect(store.state.manualReading?.alert?.title == AlertState<ManualReadingFeature.Action.Alert>.deletingFailed(Kept()).title)
            #expect(try await database.read { db in try Reading.find(UUID(-3)).fetchCount(db) } == 1)
        }

        @Test func aNewReadingHasNothingToDelete() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.addReadingButtonTapped)

            await store.send(\.manualReading.deleteButtonTapped)
            #expect(store.state.manualReading?.alert == nil)
        }

        @Test func cancellingAReadingEditChangesNothing() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingTapped(UUID(-3)))
            await store.send(\.manualReading.binding.value, "1")
            await store.send(\.manualReading.cancelButtonTapped)
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            let reading = try await database.read { db in try Reading.find(UUID(-3)).fetchOne(db) }
            expectNoDifference(
                reading,
                Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 1_295_000, readAt: .utc(2025, 3, 1), source: .photo)
            )
        }

        /// The edit form for the seeded electricity meter.
        private static func electricityForm() -> MeterFormFeature.State {
            var form = MeterFormFeature.State(firstRegisterID: UUID(-1))
            form.existing = MeterFormFeature.Existing(
                meterID: UUID(-1),
                deviceID: UUID(-1),
                kind: .electricity,
                readingCounts: [UUID(-1): 3, UUID(-2): 3],
                serialNumber: "E-1"
            )
            form.name = "Electricity"
            form.registers = [
                MeterFormFeature.RegisterDraft(Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)),
                MeterFormFeature.RegisterDraft(Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour))
            ]
            return form
        }
    }
}
