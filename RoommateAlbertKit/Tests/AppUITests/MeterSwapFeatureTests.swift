@testable import AppUI
import ComposableArchitecture
import CustomDump
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// Recording that the utility replaced the electricity meter `UUID(-1)`.
    @MainActor
    @Suite struct MeterSwapFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func recordingAReplacementMovesWhatCameAfterItToTheNewMeter() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            await store.send(.swapButtonTapped)
            let expected = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            await store.receive(\.swapLoaded) {
                $0.swap = expected
            }
            await store.send(\.swap.binding.date, .utc(2025, 3, 2)) {
                $0.swap?.date = .utc(2025, 3, 2)
            }
            await store.receive(\.swap.movesLoaded) {
                // Both open suggestions were taken on 2 and 3 March.
                $0.swap?.moves = DeviceSwap.Moves(suggestions: 2)
            }
            var removal = try #require(store.state.swap?.removal)
            removal[id: UUID(-1)]?.text = "1300"
            await store.send(\.swap.binding.removal, removal) {
                $0.swap?.removal = removal
            }
            var installation = try #require(store.state.swap?.installation)
            installation[id: UUID(-2)]?.text = ""
            await store.send(\.swap.binding.installation, installation) {
                $0.swap?.installation = installation
            }
            await store.send(\.swap.binding.serialNumber, "E-2") {
                $0.swap?.serialNumber = "E-2"
            }
            await store.send(\.swap.binding.fractionDigits, 0) {
                $0.swap?.fractionDigits = 0
            }
            await store.send(\.swap.saveButtonTapped) {
                $0.swap?.isSaving = true
            }
            await store.receive(\.swap.dismiss) {
                $0.swap = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            let (devices, swapReadings, candidates) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.order(by: \.installedAt).fetchAll(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 3, 2)) }.order(by: \.value).fetchAll(db),
                    try PhotoCandidate.where { $0.id.in([UUID(-1), UUID(-2)]) }.select(\.deviceID).fetchAll(db)
                )
            }
            expectNoDifference(
                devices,
                [
                    MeterDevice(
                        id: UUID(-1),
                        meterID: UUID(-1),
                        serialNumber: "E-1",
                        integerDigits: 6,
                        fractionDigits: 1,
                        installedAt: .utc(2025, 1, 1),
                        removedAt: .utc(2025, 3, 2)
                    ),
                    MeterDevice(id: UUID(0), meterID: UUID(-1), serialNumber: "E-2", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 3, 2))
                ]
            )
            // HT's installation reading, then its removal reading; NT is not on the new meter.
            expectNoDifference(swapReadings.map { [$0.registerID, $0.deviceID] }, [[UUID(-1), UUID(0)], [UUID(-1), UUID(-1)]])
            #expect(swapReadings.map(\.value) == [0, 1_300_000])
            #expect(candidates == [UUID(0), UUID(0)])
        }

        @Test func aSkippedFinalReadingWritesNone() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.swapButtonTapped)
            await store.receive(\.swapLoaded)

            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let readings = try await database.read { db in
                try Reading.where { $0.readAt.eq(Date.utc(2025, 7, 10, hour: 9)) }.fetchAll(db)
            }
            #expect(readings.map(\.value) == [0, 0])
            #expect(Set(readings.map(\.deviceID)) == [UUID(0)])
        }

        @Test func aReadingBelowTheOneBeforeOpensTheReplacementWithItAsTheFirstReading() async throws {
            // The new meter's first photo, confirmed onto the old one before anyone recorded the swap.
            try await database.write { db in
                try Reading.insert {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_200, readAt: .utc(2025, 4, 1), source: .photo)
                }
                .execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            try await store.state.$detail.load()
            #expect(store.state.detail.fallingReadings.map(\.id) == [UUID(-20)])

            await store.send(.fallingReadingTapped(UUID(-20)))
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 4, 1))
            prefill.installation = [UUID(-1): 1_200]
            let expected = try MeterSwapFeature.State.seededElectricity(prefill)
            await store.receive(\.swapLoaded) {
                $0.swap = expected
            }
            await store.send(\.swap.saveButtonTapped) {
                $0.swap?.isSaving = true
            }
            await store.receive(\.swap.dismiss) {
                $0.swap = nil
            }

            let (reading, readingsAtSwap) = try await database.read { db in
                (
                    try Reading.find(UUID(-20)).fetchOne(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 1)) }.fetchCount(db)
                )
            }
            #expect(reading?.deviceID == UUID(0))
            // NT's installation reading joins it; HT's is the stored one.
            #expect(readingsAtSwap == 2)
            try await store.state.$detail.load()
            #expect(store.state.detail.fallingReadings.isEmpty)
        }

        @Test func theNewMeterShowsMegawattHoursLikeTheOldOneAndTakesItsFirstReadingsInThem() async throws {
            try await useMegawattHours()
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.swapButtonTapped)
            await store.receive(\.swapLoaded)
            #expect(store.state.swap?.displayUnit == .megawattHour)

            var installation = try #require(store.state.swap?.installation)
            installation[id: UUID(-1)]?.text = "12.345"
            installation[id: UUID(-2)]?.text = ""
            await store.send(\.swap.binding.installation, installation)
            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let (newDevice, installed) = try await database.read { db in
                let newDevice = try MeterDevice.current(of: UUID(-1), db)
                return (newDevice, try Reading.where { $0.deviceID.eq(newDevice?.id ?? UUID()) }.fetchAll(db))
            }
            #expect(newDevice?.displayUnit == .megawattHour)
            #expect(installed.map(\.value) == [12_345_000])
        }

        @Test func finalReadingsKeepTheOldMetersUnitWhenTheNewOneShowsAnother() async throws {
            try await useMegawattHours()
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.swapButtonTapped)
            await store.receive(\.swapLoaded)
            await store.send(\.swap.binding.displayUnit, .kilowattHour)

            var removal = try #require(store.state.swap?.removal)
            removal[id: UUID(-1)]?.text = "1.3"
            await store.send(\.swap.binding.removal, removal)
            var installation = try #require(store.state.swap?.installation)
            installation[id: UUID(-1)]?.text = "12"
            installation[id: UUID(-2)]?.text = ""
            await store.send(\.swap.binding.installation, installation)
            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let (newDevice, atSwap) = try await database.read { db in
                (
                    try MeterDevice.current(of: UUID(-1), db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 7, 10, hour: 9)) }.order(by: \.value).fetchAll(db)
                )
            }
            #expect(newDevice?.displayUnit == .kilowattHour)
            // 12 kWh on the new meter, 1.3 MWh on the old one.
            expectNoDifference(atSwap.map(\.deviceID), [newDevice?.id, UUID(-1)])
            expectNoDifference(atSwap.map(\.value), [12_000, 1_300_000])
        }

        @Test func aMeterThatCameBeforeTakesItsFinalReadingsInItsOwnUnit() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.swapButtonTapped)
            await store.receive(\.swapLoaded)
            await store.send(\.swap.binding.position, .cameBefore)
            // Inside the data: the old meter takes the readings from before 15 February.
            await store.send(\.swap.binding.date, .utc(2025, 2, 15))
            await store.send(\.swap.binding.serialNumber, "E-0")
            await store.send(\.swap.binding.displayUnit, .megawattHour)
            var removal = try #require(store.state.swap?.removal)
            removal[id: UUID(-1)]?.text = "1.2"
            await store.send(\.swap.binding.removal, removal)
            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let (oldDevice, final) = try await database.read { db in
                (
                    try MeterDevice.where { $0.serialNumber.eq("E-0") }.fetchOne(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 2, 15)) }.fetchAll(db)
                )
            }
            #expect(oldDevice?.displayUnit == .megawattHour)
            expectNoDifference(final.map(\.deviceID), [oldDevice?.id])
            #expect(final.map(\.value) == [1_200_000])
        }

        // The seeded electricity device shows MWh with three decimals, as a district heating meter does.
        private func useMegawattHours() async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update {
                    $0.displayUnit = MeterDevice.DisplayUnit.megawattHour
                    $0.fractionDigits = 3
                }
                .execute(db)
            }
        }

        @Test func aMeterThatCameBeforeWithoutFinalReadingsEntersNone() async throws {
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-30),
                        photoCloudIdentifier: "cloud-30",
                        capturedAt: .utc(2024, 10, 1),
                        deviceID: UUID(-1),
                        readSerialNumber: "E-0",
                        tier: .newDevice,
                        state: .open
                    )
                }
                .execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            await store.send(.swapButtonTapped)
            var expected = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            // The photo asks about the old meter in the review too, and the sheet offers that question.
            expected.suggestions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: UUID(-1), db) }
            #expect(expected.suggestions.map(\.id) == [UUID(-30)])
            await store.receive(\.swapLoaded) {
                $0.swap = expected
            }
            await store.send(\.swap.binding.position, .cameBefore) {
                $0.swap?.position = .cameBefore
            }
            // Still at today, which lies inside the current meter's data: the old one would take all of it.
            await store.receive(\.swap.movesLoaded) {
                $0.swap?.moves = DeviceSwap.Moves(readings: 6, suggestions: 3)
            }
            #expect(store.state.swap?.canSave == true)
            await store.send(\.swap.binding.date, .utc(2024, 12, 1)) {
                $0.swap?.date = .utc(2024, 12, 1)
            }
            await store.receive(\.swap.movesLoaded) {
                $0.swap?.moves = DeviceSwap.Moves(suggestions: 1)
            }
            await store.send(\.swap.binding.serialNumber, "E-0") {
                $0.swap?.serialNumber = "E-0"
            }
            await store.send(\.swap.saveButtonTapped) {
                $0.swap?.isSaving = true
            }
            await store.receive(\.swap.dismiss) {
                $0.swap = nil
            }
            @Shared(.enteredReadings) var entered
            #expect(entered == 0)
        }

        @Test func recordingAMeterThatCameBeforeKeepsTheCurrentMetersReadings() async throws {
            // A photo of the old meter, found after the current one was added.
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-30),
                        photoCloudIdentifier: "cloud-30",
                        capturedAt: .utc(2024, 10, 1),
                        deviceID: UUID(-1),
                        readSerialNumber: "E-0",
                        tier: .newDevice,
                        state: .open
                    )
                }
                .execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            await store.send(.swapButtonTapped)
            var expected = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            // The photo asks about the old meter in the review too, and the sheet offers that question.
            expected.suggestions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: UUID(-1), db) }
            #expect(expected.suggestions.map(\.id) == [UUID(-30)])
            await store.receive(\.swapLoaded) {
                $0.swap = expected
            }
            await store.send(\.swap.binding.position, .cameBefore) {
                $0.swap?.position = .cameBefore
            }
            // Still at today, which lies inside the current meter's data: the old one would take all of it.
            await store.receive(\.swap.movesLoaded) {
                $0.swap?.moves = DeviceSwap.Moves(readings: 6, suggestions: 3)
            }
            #expect(store.state.swap?.canSave == true)
            await store.send(\.swap.binding.date, .utc(2024, 12, 1)) {
                $0.swap?.date = .utc(2024, 12, 1)
            }
            await store.receive(\.swap.movesLoaded) {
                $0.swap?.moves = DeviceSwap.Moves(suggestions: 1)
            }
            await store.send(\.swap.binding.serialNumber, "E-0") {
                $0.swap?.serialNumber = "E-0"
            }
            var removal = try #require(store.state.swap?.removal)
            removal[id: UUID(-1)]?.text = "900"
            await store.send(\.swap.binding.removal, removal) {
                $0.swap?.removal = removal
            }
            await store.send(\.swap.saveButtonTapped) {
                $0.swap?.isSaving = true
            }
            await store.receive(\.swap.dismiss) {
                $0.swap = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            let (devices, readings, candidate) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.order(by: \.installedAt).fetchAll(db),
                    try Reading.where { $0.registerID.in([UUID(-1), UUID(-2)]) }.order(by: \.readAt).fetchAll(db),
                    try PhotoCandidate.find(UUID(-30)).fetchOne(db)
                )
            }
            expectNoDifference(devices.map(\.serialNumber), ["E-0", "E-1"])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 10, 1), .utc(2024, 12, 1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2024, 12, 1), nil])
            #expect(readings.first?.deviceID == UUID(0))
            #expect(readings.first?.value == 900_000)
            #expect(readings.dropFirst().allSatisfy { $0.deviceID == UUID(-1) })
            #expect(candidate?.deviceID == UUID(0))
            #expect(candidate?.tier == .certain)
        }

        @Test func cameBeforeOffersEveryRegisterAtAnyDateOfTheFirstMeter() {
            let highTariff = Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
            let total = Register(id: UUID(-3), meterID: UUID(-1), name: "Total", unit: .wattHour)
            var state = MeterSwapFeature.State(
                meter: Meter(id: UUID(-1), name: "Electricity", kind: .electricity),
                currentDevice: MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1)),
                registers: [total],
                prefill: MeterSwapFeature.Prefill(date: .utc(2025, 7, 1)),
                meterRegisters: [highTariff, total]
            )
            state.earliestDate = .utc(2025, 1, 1)
            state.removal[id: UUID(-3)]?.text = "12"
            #expect(state.canSave)

            state.position = .cameBefore
            state.positionChanged()
            #expect(state.removal.map(\.name) == ["HT", "Total"])
            // Typed as the current meter's final reading, not the old one's.
            #expect(state.removal[id: UUID(-3)]?.text.isEmpty == true)
            // Inside the data the old meter takes what came before, and before it only suggestions.
            #expect(state.canSave)
            state.date = .utc(2025, 1, 1)
            #expect(state.canSave)

            // Replacing the first device at its history's start would hand it all its data.
            state.position = .afterCurrent
            state.positionChanged()
            #expect(state.removal.map(\.name) == ["Total"])
            #expect(!state.canSave)
        }

        @Test func cameBeforeEndsAfterTheReplacementThatInstalledTheFollowingMeter() async throws {
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 2, 15),
                        newDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), serialNumber: "E-2", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 2, 15))
                    ),
                    uuid: .incrementing,
                    db
                )
            }
            var state = try #require(try await database.read { db in
                try MeterSwapFeature.State.recording(UUID(-1), prefill: MeterSwapFeature.Prefill(date: .utc(2025, 2, 15)), in: db)
            })
            state.position = .cameBefore

            // The old meter goes in front of the one on the wall since that replacement, not the first.
            #expect(state.followingDevice.serialNumber == "E-2")
            #expect(!state.canSave)
            state.date = .utc(2025, 3, 1)
            #expect(state.canSave)
            state.date = .utc(2025, 2, 1)
            #expect(state.followingDevice.serialNumber == "E-1")
            #expect(state.canSave)
        }

        @Test func nextStopsAtADateBeforeTheCurrentMetersInstallation() async {
            var state = MeterSwapFeature.State(
                meter: Meter(id: UUID(-1), name: "Electricity", kind: .electricity),
                currentDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 3, 1)),
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                prefill: MeterSwapFeature.Prefill(date: .utc(2025, 3, 1))
            )
            state.earliestDate = .utc(2025, 3, 1)
            #expect(!state.canContinue)
            await TestStore(initialState: state) { MeterSwapFeature() }.send(.nextButtonTapped)

            state.date = .utc(2025, 3, 2)
            let store = TestStore(initialState: state) { MeterSwapFeature() }
            await store.send(.nextButtonTapped) { $0.step = .oldMeter }
            await store.send(.nextButtonTapped) { $0.step = .newMeter }
            // The new meter is the last page; Next goes nowhere, Back returns.
            await store.send(.nextButtonTapped)
            await store.send(.backButtonTapped) { $0.step = .oldMeter }
        }

        @Test func aMeterThatCameBeforeEndsOnTheOldMetersPage() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 1)))
            #expect(state.lastStep == .newMeter)
            state.position = .cameBefore
            #expect(state.lastStep == .oldMeter)
        }

        @Test func aNumberTheMeterHasAlreadyCannotBeSaved() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 1)))
            state.serialNumber = "e 1"
            #expect(state.isSerialNumberKnown)
            #expect(!state.canSave)

            state.serialNumber = "E-2"
            #expect(state.canSave)
        }

        @Test func aReplacementCannotBeSavedAtOrBeforeTheCurrentMetersInstallation() throws {
            var state = MeterSwapFeature.State(
                meter: Meter(id: UUID(-1), name: "Electricity", kind: .electricity),
                currentDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 3, 1)),
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                prefill: MeterSwapFeature.Prefill(date: .utc(2025, 3, 1))
            )
            state.earliestDate = .utc(2025, 3, 1)
            #expect(!state.canSave)

            state.date = .utc(2025, 3, 2)
            #expect(state.canSave)
        }

        @Test func aBannerForTwoRegistersFallingAtOnceKeepsBothReadingsAsTheFirstOnes() async throws {
            // HT and NT fall on 1 April; the user taps HT's banner and saves as prefilled.
            try await database.write { db in
                try Reading.insert {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_200, readAt: .utc(2025, 4, 1), source: .photo)
                    Reading(id: UUID(-21), registerID: UUID(-2), deviceID: UUID(-1), value: 50, readAt: .utc(2025, 4, 1), source: .photo)
                }
                .execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            try await store.state.$detail.load()

            await store.send(.fallingReadingTapped(UUID(-20)))
            await store.receive(\.swapLoaded)
            #expect(store.state.swap?.installation.map(\.text) == ["1.2", "0.05"])
            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let atSwap = try await database.read { db in
                try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 1)) }.order(by: \.value).fetchAll(db)
            }
            #expect(atSwap.map(\.id) == [UUID(-21), UUID(-20)])
            #expect(Set(atSwap.map(\.deviceID)) == [UUID(0)])
        }

        @Test func theReadingsListMarksWhereTheMeterWasReplaced() async throws {
            try await database.write { db in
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
            let detail = try await database.read { db in try MeterDetailRequest(meterID: UUID(-1)).fetch(db) }
            let highTariff = detail.readings.filter { $0.registerID == UUID(-1) }

            #expect(highTariff.map { detail.replacement(after: $0, in: highTariff) } == [nil, .utc(2025, 2, 15), nil])
        }

        // MARK: - The history on the first step

        @Test func theHistorySplitsAtTheReplacementWithTheEntriesNextToItAsBoundaries() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 3, 2)))

            // Three days of readings, then the two open suggestions; the dismissed one and the water
            // meter's stay out.
            expectNoDifference(
                state.listedEntries.map(\.id),
                [
                    .readings(UUID(-1), .utc(2025, 1, 1)),
                    .readings(UUID(-1), .utc(2025, 2, 1)),
                    .readings(UUID(-1), .utc(2025, 3, 1)),
                    .suggestion(UUID(-1)),
                    .suggestion(UUID(-2))
                ]
            )
            expectNoDifference(state.sideEntries(on: .before).map(\.date), [.utc(2025, 1, 1), .utc(2025, 2, 1), .utc(2025, 3, 1)])
            expectNoDifference(state.sideEntries(on: .after).map(\.id), [.suggestion(UUID(-1)), .suggestion(UUID(-2))])
            #expect(state.boundaryEntry(on: .before)?.id == .readings(UUID(-1), .utc(2025, 3, 1)))
            #expect(state.boundaryEntry(on: .after)?.id == .suggestion(UUID(-1)))

            // At its own instant an entry lies after the replacement, as the swap moves it.
            state.date = .utc(2025, 3, 3)
            #expect(state.boundaryEntry(on: .before)?.id == .suggestion(UUID(-1)))
            #expect(state.boundaryEntry(on: .after)?.id == .suggestion(UUID(-2)))
        }

        @Test func anEntryChangesSidesWhenTheDateMovesPastItAndAnExpandedSideStaysExpanded() async throws {
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 3, 2)))
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            }
            #expect(store.state.hiddenEntries(on: .before).map(\.date) == [.utc(2025, 1, 1)])

            await store.send(.showAllEntriesTapped(.before)) {
                $0.expandedSides = [.before]
            }
            #expect(store.state.hiddenEntries(on: .before).isEmpty)
            await store.send(.binding(.set(\.date, .utc(2025, 3, 4)))) {
                $0.date = .utc(2025, 3, 4)
            }
            await store.receive(\.movesLoaded)

            expectNoDifference(store.state.sideEntries(on: .before).suffix(2).map(\.id), [.suggestion(UUID(-1)), .suggestion(UUID(-2))])
            #expect(store.state.sideEntries(on: .after).isEmpty)
            #expect(store.state.shownEntries(on: .before).count == 5)
        }

        @Test(arguments: [0, 1, 2, 5])
        func eachSideShowsTheTwoEntriesNextToTheReplacementUntilItIsExpanded(count: Int) {
            var state = MeterSwapFeature.State(
                meter: Meter(id: UUID(-1), name: "Electricity", kind: .electricity),
                currentDevice: MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1)),
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                prefill: MeterSwapFeature.Prefill(date: .utc(2025, 2, 1))
            )
            let before = (0..<count).map { Date.utc(2025, 1, 1 + $0) }
            let after = (0..<count).map { Date.utc(2025, 2, 1 + $0) }
            state.entries = (before + after).map(Self.readings(at:))

            #expect(state.shownEntries(on: .before).map(\.date) == Array(before.suffix(2)))
            #expect(state.hiddenEntries(on: .before).map(\.date) == Array(before.dropLast(2)))
            #expect(state.shownEntries(on: .after).map(\.date) == Array(after.prefix(2)))
            #expect(state.hiddenEntries(on: .after).map(\.date) == Array(after.dropFirst(2)))

            state.expandedSides = [.before, .after]
            #expect(state.shownEntries(on: .before).map(\.date) == before)
            #expect(state.shownEntries(on: .after).map(\.date) == after)
            #expect(state.hiddenEntries(on: .before).isEmpty)
            #expect(state.hiddenEntries(on: .after).isEmpty)
        }

        @Test func aRowShowsEveryRegistersValueInTheMetersOrderOrThatNoneWasRead() throws {
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            let march = try #require(state.entries.first { $0.date == .utc(2025, 3, 1) })

            #expect(state.valuesText(of: march, locale: Locale(identifier: "en_US")) == "HT 1,295.0 · NT 618.0 kWh")
            #expect(state.valuesText(of: march, locale: Locale(identifier: "de_DE")) == "HT 1.295,0 · NT 618,0 kWh")
            // A value whose register nobody could tell has no name; a photo without any value has no line.
            let unnamed = MeterSwapFeature.HistoryEntry(
                id: .suggestion(UUID(-60)),
                deviceID: UUID(-1),
                date: .utc(2025, 3, 5),
                values: [MeterSwapFeature.HistoryEntry.Value(registerID: nil, value: 1_300_500)],
                readingIDs: [],
                photoCloudIdentifier: "cloud-60",
                readSerialNumber: "E-1",
                focus: nil
            )
            #expect(state.valuesText(of: unnamed, locale: Locale(identifier: "en_US")) == "1,300.5 kWh")
            #expect(state.valuesText(of: Self.readings(at: .utc(2025, 3, 5)), locale: Locale(identifier: "en_US")) == nil)
        }

        @Test func aRowShowsItsValuesInTheUnitOfTheDisplayTheyWereReadOff() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            let march = try #require(state.entries.first { $0.date == .utc(2025, 3, 1) })
            var device = try #require(state.device(march.deviceID))
            device.displayUnit = .megawattHour
            device.fractionDigits = 3
            state.devices.insert(device, at: 0)

            #expect(state.valuesText(of: march, locale: Locale(identifier: "en_US")) == "HT 1.295 · NT 0.618 MWh")
        }

        @Test func theSuggestionBeforeTheReplacementFillsInTheFinalReadingsWhereNobodyTyped() async throws {
            // The newest entry before the replacement is the suggestion of 2 March, which read HT.
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 3, 2, hour: 12)))
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            }
            #expect(store.state.removal.map(\.text) == ["1300", ""])
            #expect(store.state.removalPrefill == MeterSwapFeature.RemovalPrefill(entryID: .suggestion(UUID(-1)), date: .utc(2025, 3, 2), texts: [UUID(-1): "1300"]))
            var removal = store.state.removal
            removal[id: UUID(-2)]?.text = "610"
            await store.send(.binding(.set(\.removal, removal))) {
                $0.removal = removal
            }

            // Before it the readings of 1 March are the newest: the prefill goes, the typed value stays.
            await store.send(.binding(.set(\.date, .utc(2025, 3, 1, hour: 12)))) {
                $0.date = .utc(2025, 3, 1, hour: 12)
                $0.removal[id: UUID(-1)]?.text = ""
                $0.removalPrefill = nil
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 2)
            }
            // Back after the suggestion, it fills in the field it left empty again.
            await store.send(.binding(.set(\.date, .utc(2025, 3, 2, hour: 12)))) {
                $0.date = .utc(2025, 3, 2, hour: 12)
                $0.removal[id: UUID(-1)]?.text = "1300"
                $0.removalPrefill = MeterSwapFeature.RemovalPrefill(entryID: .suggestion(UUID(-1)), date: .utc(2025, 3, 2), texts: [UUID(-1): "1300"])
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 1)
            }
            #expect(store.state.removal.map(\.text) == ["1300", "610"])

            // A value without a register fills in the only one: the water meter's suggestion of 4 March.
            let water = try MeterSwapFeature.State.seededWater(MeterSwapFeature.Prefill(date: .utc(2025, 3, 10)))
            #expect(water.removal.map(\.text) == ["106.2"])
        }

        @Test func aSuggestedValueBelowTheNewestReadingBeforeTheReplacementFillsInNothing() throws {
            // The suggestion of 3 March read NT at 600 kWh, below the 618 kWh confirmed on 1 March.
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))

            #expect(state.boundaryEntry(on: .before)?.id == .suggestion(UUID(-2)))
            #expect(state.removal.map(\.text) == ["", ""])
            #expect(state.removalPrefill == nil)
        }

        @Test func aSuggestionWithAnotherNumberFillsInOnlyTheMeterItShows() throws {
            // A photo with another number, taken while the water meter on the wall was in use.
            try database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-70),
                        photoCloudIdentifier: "cloud-70",
                        capturedAt: .utc(2025, 3, 20),
                        deviceID: UUID(-2),
                        readSerialNumber: "W-0",
                        readValues: [PhotoCandidate.ReadValue(value: 106_500)],
                        tier: .newDevice,
                        state: .open
                    )
                }
                .execute(db)
            }
            var state = try MeterSwapFeature.State.seededWater(MeterSwapFeature.Prefill(date: .utc(2025, 3, 25)))

            // Replacing the current meter, the old side is the meter on the wall: the photo shows another.
            #expect(state.boundaryEntry(on: .before)?.id == .suggestion(UUID(-70)))
            #expect(state.removal.map(\.text) == [""])

            // Entered as the meter that came before, the photo shows the meter being entered.
            state.position = .cameBefore
            state.positionChanged()
            #expect(state.removal.map(\.text) == ["106.5"])
        }

        @Test func aTapOnAQuestionKeepsATypedFinalReadingAndFillsInTheRest() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 3, 1, hour: 12)))
            #expect(state.removal.map(\.text) == ["", ""])
            state.removal[id: UUID(-2)]?.text = "610"

            // After the suggestion of 2 March, it fills in HT; NT was typed.
            state.answer(with: MeterSwapFeature.Prefill(date: .utc(2025, 3, 2, hour: 12)))
            #expect(state.removal.map(\.text) == ["1300", "610"])

            // Before it again, what the suggestion filled in goes, what was typed stays.
            state.answer(with: MeterSwapFeature.Prefill(date: .utc(2025, 3, 1, hour: 12)))
            #expect(state.removal.map(\.text) == ["", "610"])
        }

        @Test func theGroupTitlesNameTheMeterEachSideBelongsToAfterSaving() throws {
            var state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            state.serialNumber = "E-2 "

            #expect(state.role(of: .before) == .current)
            #expect(state.meterNumber(of: .before) == "E-1")
            #expect(state.role(of: .after) == .new)
            #expect(state.meterNumber(of: .after) == "E-2")

            state.position = .cameBefore
            #expect(state.role(of: .before) == .old)
            #expect(state.meterNumber(of: .before) == "E-2")
            #expect(state.role(of: .after) == .current)
            #expect(state.meterNumber(of: .after) == "E-1")
        }

        @Test func aSuggestionWhosePhotoHasAReadingAlreadyIsNoEntry() throws {
            // Another device confirmed the photo of 2 March; its suggestion here is still open.
            try database.write { db in
                try Reading.insert {
                    Reading(
                        id: UUID(-25),
                        registerID: UUID(-1),
                        deviceID: UUID(-1),
                        value: 1_300_000,
                        readAt: .utc(2025, 3, 2),
                        source: .photo,
                        photoCloudIdentifier: "cloud-ht"
                    )
                }
                .execute(db)
            }
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))

            expectNoDifference(
                state.listedEntries.map(\.id),
                [
                    .readings(UUID(-1), .utc(2025, 1, 1)),
                    .readings(UUID(-1), .utc(2025, 2, 1)),
                    .readings(UUID(-1), .utc(2025, 3, 1)),
                    .readings(UUID(-1), .utc(2025, 3, 2)),
                    .suggestion(UUID(-2))
                ]
            )
        }

        @Test func theSentenceUnderTheStepBarSaysWhyTheSheetOpened() async throws {
            // Found on photos: the meter before the first one, and a new one on two photos.
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(id: UUID(-30), photoCloudIdentifier: "cloud-30", capturedAt: .utc(2024, 10, 1), deviceID: UUID(-1), readSerialNumber: "E-0", tier: .newDevice, state: .open)
                    PhotoCandidate(id: UUID(-31), photoCloudIdentifier: "cloud-31", capturedAt: .utc(2025, 4, 1), deviceID: UUID(-1), readSerialNumber: "E-2", tier: .newDevice, state: .open)
                    PhotoCandidate(id: UUID(-32), photoCloudIdentifier: "cloud-32", capturedAt: .utc(2025, 4, 5), deviceID: UUID(-1), readSerialNumber: "E-2", tier: .newDevice, state: .open)
                }
                .execute(db)
                try Reading.insert {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_200, readAt: .utc(2025, 5, 1), source: .photo)
                }
                .execute(db)
            }
            let falling = try #require(try await database.read { db in try Reading.find(UUID(-20)).fetchOne(db) })
            let sheets = try await database.read { db in
                let cards = try InboxRequest.ReplacementCard.load(meterID: UUID(-1), db)
                var previous = MeterSwapFeature.Prefill(date: .utc(2025, 1, 1))
                previous.suggestionID = cards.first?.id
                var new = MeterSwapFeature.Prefill(date: .utc(2025, 4, 1))
                new.suggestionID = cards.last?.id
                let prefills: [MeterSwapFeature.Prefill] = [
                    MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)),
                    .falling(falling, among: [falling]),
                    previous,
                    new
                ]
                return try prefills.map { try MeterSwapFeature.State.recording(UUID(-1), prefill: $0, in: db)?.hint }
            }

            expectNoDifference(
                sheets,
                [
                    nil,
                    .falling(.utc(2025, 5, 1)),
                    .photos(count: 1, serialNumber: "E0", isPreviousMeter: true),
                    .photos(count: 2, serialNumber: "E2", isPreviousMeter: false)
                ]
            )
        }

        @Test func anEntryAndTheFoundMetersOpenOverTheFirstStepWhereNextWaits() async throws {
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            } withDependencies: {
                // The pushed suggestion's photo would come from the library, which has no access here.
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
            }
            let suggestion = MeterSwapFeature.HistoryEntry.ID.suggestion(UUID(-2))

            await store.send(.binding(.set(\.path, [.entry(suggestion)]))) {
                $0.path = [.entry(suggestion)]
            }
            #expect(store.state.openEntry == suggestion)
            // Its page shows NT's neighbours on its side, the fall to the suggested value included.
            let entry = try #require(store.state.entries.first { $0.id == suggestion })
            expectNoDifference(
                store.state.neighbours(of: entry, register: UUID(-2)).map(\.change),
                [.perDay(2_000), .perDay(2_000), .fall(-18_000)]
            )
            // Next is hidden there, and the steps wait for Back.
            await store.send(.nextButtonTapped)
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
            #expect(store.state.openEntry == nil)

            await store.send(.binding(.set(\.path, [.foundMeters]))) {
                $0.path = [.foundMeters]
            }
            #expect(store.state.openEntry == nil)
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
            await store.send(.nextButtonTapped) {
                $0.step = .oldMeter
            }
            await store.finish()
        }

        @Test func theListShowsOnlyTheDeviceTheDateFallsInto() async throws {
            // Two replacements nobody had recorded: E-2 from 15 February, E-3 from 2 March at noon.
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 2, 15),
                        newDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), serialNumber: "E-2", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 2, 15))
                    ),
                    uuid: .incrementing,
                    db
                )
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 3, 2, hour: 12),
                        newDevice: MeterDevice(id: UUID(-8), meterID: UUID(-1), serialNumber: "E-3", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 3, 2, hour: 12))
                    ),
                    uuid: .incrementing,
                    db
                )
            }
            var state = try #require(try await database.read { db in
                try MeterSwapFeature.State.recording(UUID(-1), prefill: MeterSwapFeature.Prefill(date: .utc(2025, 2, 20)), in: db)
            })

            #expect(state.listedDevice.serialNumber == "E-2")
            expectNoDifference(state.listedEntries.map(\.id), [.readings(UUID(-9), .utc(2025, 3, 1)), .suggestion(UUID(-1))])
            state.date = .utc(2025, 1, 15)
            #expect(state.listedDevice.serialNumber == "E-1")
            // Neither the entered meter nor the one on the wall.
            #expect(state.role(of: .before) == .other)
            expectNoDifference(state.listedEntries.map(\.id), [.readings(UUID(-1), .utc(2025, 1, 1)), .readings(UUID(-1), .utc(2025, 2, 1))])
            state.date = .utc(2025, 7, 1)
            #expect(state.listedDevice.serialNumber == "E-3")
            expectNoDifference(state.listedEntries.map(\.id), [.suggestion(UUID(-2))])
        }

        @Test func theSheetLoadsTheCardsPhotosAndAnEntrysWhenItsPageOpens() async throws {
            let march = Data([1, 2, 3])
            let february = Data([4])
            try await database.write { db in
                try ReadingPhoto.insert {
                    ReadingPhoto(id: UUID(-50), readingID: UUID(-2), image: february)
                    ReadingPhoto(id: UUID(-51), readingID: UUID(-3), image: march, boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1))
                }
                .execute(db)
            }
            let state = try MeterSwapFeature.State.seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 3, 2)))
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            } withDependencies: {
                // Without access the suggestions' library photos stay unloaded; stored photos load.
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.task)
            await store.receive(\.entryPhotoLoaded) {
                $0.entryPhotos[.readings(UUID(-1), .utc(2025, 3, 1))] = MeterSwapFeature.Photo(data: march, focus: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1))
            }
            #expect(store.state.cardPhoto(of: .before)?.data == march)
            #expect(store.state.cardPhoto(of: .after) == nil)
            // February is no boundary: its photo loads once its page opens.
            #expect(store.state.entryPhotos[.readings(UUID(-1), .utc(2025, 2, 1))] == nil)

            await store.send(.binding(.set(\.path, [.entry(.readings(UUID(-1), .utc(2025, 2, 1)))])))
            await store.receive(\.entryPhotoLoaded) {
                $0.entryPhotos[.readings(UUID(-1), .utc(2025, 2, 1))] = MeterSwapFeature.Photo(data: february, focus: nil)
            }
        }

        @Test func aDateInAnotherDevicesSpanLoadsItsCardsPhotos() async throws {
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 2, 15),
                        newDevice: MeterDevice(id: UUID(-9), meterID: UUID(-1), serialNumber: "E-2", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 2, 15))
                    ),
                    uuid: .incrementing,
                    db
                )
            }
            let reference = Data([9])
            try await AppUISuite.addReferences(reference)
            let state = try #require(try await database.read { db in
                try MeterSwapFeature.State.recording(UUID(-1), prefill: MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)), in: db)
            })
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            #expect(store.state.listedDevice.serialNumber == "E-2")

            await store.send(.binding(.set(\.date, .utc(2025, 1, 15))))
            await store.receive(\.referencePhotoLoaded) {
                $0.referencePhotos[UUID(-1)] = reference
            }
            #expect(store.state.listedDevice.serialNumber == "E-1")
            #expect(store.state.cardPhoto(of: .before)?.data == reference)
        }

        @Test func aPhotoTakenOffTheCardIsNotSavedAsAReference() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.swapButtonTapped)
            await store.receive(\.swapLoaded)
            let photo = MeterFormFeature.ReferencePhoto(detectedTexts: [], featurePrint: FeaturePrint(data: Data([7]), revision: 2), image: Data([3]))
            await store.send(\.swap.binding.photo, photo) {
                $0.swap?.photo = photo
            }
            await store.send(\.swap.removePhotoButtonTapped) {
                $0.swap?.photo = nil
            }
            await store.send(\.swap.saveButtonTapped)
            await store.receive(\.swap.dismiss)

            let references = try await database.read { db in
                try MeterReference.where { $0.deviceID.eq(UUID(0)) }.fetchCount(db)
            }
            #expect(references == 0)
        }

        private static func readings(at date: Date) -> MeterSwapFeature.HistoryEntry {
            MeterSwapFeature.HistoryEntry(
                id: .readings(UUID(-1), date),
                deviceID: UUID(-1),
                date: date,
                values: [],
                readingIDs: [],
                photoCloudIdentifier: nil,
                readSerialNumber: nil,
                focus: nil
            )
        }
    }
}
