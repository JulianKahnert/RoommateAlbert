@testable import AppUI
import ComposableArchitecture
import CoreGraphics
import DependenciesTestSupport
import Foundation
import ImageIO
import Models
import SQLiteData
import Testing
import TestSupport
import UniformTypeIdentifiers

extension AppUISuite {
    @MainActor
    @Suite struct MetersFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func listsEveryMeterWithTheLatestReadingOfEachRegister() {
            let state = MetersFeature.State()

            #expect(state.rows.map(\.meter.name) == ["Electricity", "Water"])
            #expect(state.rows[0].registers.map(\.register.name) == ["HT", "NT"])
            #expect(state.rows[0].registers.map(\.latestReading?.value) == [1_295_000, 618_000])
            #expect(state.rows[1].registers.map(\.latestReading?.readAt) == [.utc(2025, 3, 1)])
        }

        @Test func addingAMeterWritesItsDeviceRegistersReadingsAndReferencePhoto() async throws {
            let photo = try Self.jpeg()
            let store = TestStore(initialState: MetersFeature.State()) {
                MetersFeature()
            } withDependencies: {
                $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([1, 2, 3]), revision: 2) }
                $0[MeterRecognizer.self].text = { _ in [RecognizedText(string: "HP-4711", confidence: 0.9, boundingBox: .zero)] }
                $0[MeterRecognizer.self].barcodes = { _ in
                    [RecognizedBarcode(payload: "4012345678901", symbology: "EAN-13", boundingBox: .zero)]
                }
            }

            await store.send(.addButtonTapped) {
                $0.destination = .add(MeterFormFeature.State(firstRegisterID: UUID(0)))
            }
            await store.send(\.destination.add.binding.name, "Heat pump") {
                $0.destination?.modify(\.add) {
                    $0.name = "Heat pump"
                }
            }
            await store.send(\.destination.add.binding.kind, .heat) {
                $0.destination?.modify(\.add) {
                    $0.kind = .heat
                    $0.fractionDigits = 0
                }
            }
            await store.send(\.destination.add.photoSelected, photo) {
                $0.destination?.modify(\.add) {
                    $0.isProcessingPhoto = true
                }
            }
            let referenceImage = try ReferenceImage.downscaled(photo, maxPixelSize: 1_024)
            await store.receive(\.destination.add.photoProcessed.success) {
                $0.destination?.modify(\.add) {
                    $0.isProcessingPhoto = false
                    $0.barcode = "4012345678901"
                    $0.photo = MeterFormFeature.ReferencePhoto(
                        detectedTexts: ["HP-4711"],
                        featurePrint: FeaturePrint(data: Data([1, 2, 3]), revision: 2),
                        image: referenceImage
                    )
                }
            }
            #expect(store.state.destination?.add?.serialNumberSuggestions == ["HP-4711"])
            await store.send(\.destination.add.binding.serialNumber, "HP-4711") {
                $0.destination?.modify(\.add) {
                    $0.serialNumber = "HP-4711"
                }
            }
            var registers = try #require(store.state.destination?.add?.registers)
            registers[id: UUID(0)]?.name = "Total"
            registers[id: UUID(0)]?.firstReading = "1234.5"
            await store.send(\.destination.add.binding.registers, registers) {
                $0.destination?.modify(\.add) {
                    $0.registers = registers
                }
            }
            await store.send(\.destination.add.saveButtonTapped) {
                $0.destination?.modify(\.add) {
                    $0.isSaving = true
                }
            }
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            let now = Date.utc(2025, 7, 10, hour: 9)
            let saved = try await database.read { db in
                (
                    try Meter.find(UUID(1)).fetchOne(db),
                    try MeterDevice.where { $0.meterID.eq(UUID(1)) }.fetchAll(db),
                    try Register.where { $0.meterID.eq(UUID(1)) }.fetchAll(db),
                    try Reading.where { $0.registerID.eq(UUID(0)) }.fetchAll(db),
                    try MeterReference.where { $0.deviceID.eq(UUID(2)) }.fetchAll(db)
                )
            }
            expectNoDifference(saved.0, Meter(id: UUID(1), name: "Heat pump", kind: .heat))
            expectNoDifference(
                saved.1,
                [MeterDevice(id: UUID(2), meterID: UUID(1), serialNumber: "HP-4711", barcode: "4012345678901", integerDigits: 6, fractionDigits: 0, installedAt: now)]
            )
            expectNoDifference(
                saved.2,
                [Register(id: UUID(0), meterID: UUID(1), name: "Total", unit: .wattHour)]
            )
            expectNoDifference(
                saved.3,
                [Reading(id: UUID(3), registerID: UUID(0), deviceID: UUID(2), value: 1_234_500, readAt: now, source: .manual)]
            )
            expectNoDifference(
                saved.4,
                [MeterReference(id: UUID(4), deviceID: UUID(2), image: referenceImage, featurePrint: Data([1, 2, 3]), visionRevision: 2)]
            )
            try await store.state.$rows.load()
            #expect(store.state.rows.map(\.meter.name) == ["Electricity", "Heat pump", "Water"])
        }

        @Test func aHeatMeterShowingMegawattHoursTakesItsFirstReadingInThem() async throws {
            let store = TestStore(initialState: MetersFeature.State()) {
                MetersFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.addButtonTapped)
            #expect(store.state.destination?.add?.displayUnit == .kilowattHour)
            await store.send(\.destination.add.binding.name, "District heating")
            await store.send(\.destination.add.binding.kind, .heat)
            await store.send(\.destination.add.binding.displayUnit, .megawattHour)
            await store.send(\.destination.add.binding.fractionDigits, 3)
            var registers = try #require(store.state.destination?.add?.registers)
            registers[id: UUID(0)]?.name = "Total"
            registers[id: UUID(0)]?.firstReading = "12.345"
            await store.send(\.destination.add.binding.registers, registers)
            await store.send(\.destination.add.saveButtonTapped)
            await store.receive(\.destination.dismiss)

            let (device, readings) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(1)) }.fetchOne(db),
                    try Reading.where { $0.registerID.eq(UUID(0)) }.fetchAll(db)
                )
            }
            #expect(device?.displayUnit == .megawattHour)
            #expect(device?.fractionDigits == 3)
            #expect(readings.map(\.value) == [12_345_000])
        }

        @Test func aWaterMeterSavesItsDeviceInKilowattHoursWhateverWasPickedBefore() async throws {
            let store = TestStore(initialState: MetersFeature.State()) {
                MetersFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.addButtonTapped)
            await store.send(\.destination.add.binding.displayUnit, .megawattHour)
            await store.send(\.destination.add.binding.name, "Water")
            await store.send(\.destination.add.binding.kind, .coldWater)
            #expect(store.state.destination?.add?.showsDisplayUnit == false)
            var registers = try #require(store.state.destination?.add?.registers)
            registers[id: UUID(0)]?.name = "Water"
            registers[id: UUID(0)]?.firstReading = "12.345"
            await store.send(\.destination.add.binding.registers, registers)
            await store.send(\.destination.add.saveButtonTapped)
            await store.receive(\.destination.dismiss)

            let (device, readings) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(1)) }.fetchOne(db),
                    try Reading.where { $0.registerID.eq(UUID(0)) }.fetchAll(db)
                )
            }
            #expect(device?.displayUnit == .kilowattHour)
            #expect(readings.map(\.value) == [12_345])
        }

        @Test func savingNeedsANameForTheMeterAndEveryRegister() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            #expect(!form.canSave)
            form.name = "Gas"
            #expect(!form.canSave)
            form.registers[id: UUID(0)]?.name = "Total"
            #expect(form.canSave)
            form.registers[id: UUID(0)]?.firstReading = "twelve"
            #expect(!form.canSave)
        }

        @Test func anEmptyMeterNameIsAReason() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.registers[id: UUID(0)]?.name = "Total"
            #expect(form.saveBlockers == [.noMeterName])
        }

        @Test func anEmptyRegisterNameIsAReason() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            #expect(form.saveBlockers == [.noRegisterName(UUID(0))])
        }

        @Test func anUnreadableCurrentReadingIsAReasonWhileAdding() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            form.registers[id: UUID(0)]?.name = "Total"
            form.registers[id: UUID(0)]?.firstReading = "twelve"
            #expect(form.saveBlockers == [.invalidCurrentReading(UUID(0))])
        }

        @Test func theMeterNameComesBeforeTheRegisterNameBeforeTheReading() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.registers[id: UUID(0)]?.firstReading = "twelve"
            #expect(form.saveBlockers == [.noMeterName, .noRegisterName(UUID(0)), .invalidCurrentReading(UUID(0))])
        }

        @Test func aValidFormHasNoReasons() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            form.registers[id: UUID(0)]?.name = "Total"
            #expect(form.saveBlockers.isEmpty)
            #expect(form.canSave)
        }

        @Test func theDeviceScreenNamesTheMostFundamentalReasonPerSection() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.registers[id: UUID(0)]?.firstReading = "twelve"
            #expect(form.deviceScreenReasons == [.noMeterName, .noRegisterName(UUID(0))])
            form.name = "Gas"
            #expect(form.deviceScreenReasons == [.noRegisterName(UUID(0))])
        }

        @Test func theDeviceScreenShowsNoReasonForAValidForm() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            form.registers[id: UUID(0)]?.name = "Total"
            #expect(form.deviceScreenReasons.isEmpty)
        }

        @Test func theDeviceScreenShowsNoReasonForABusyForm() {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            form.registers[id: UUID(0)]?.name = "Total"
            form.isSaving = true
            form.isProcessingPhoto = true
            #expect(form.deviceScreenReasons.isEmpty)
        }

        private static func validForm() -> MeterFormFeature.State {
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.name = "Gas"
            form.registers[id: UUID(0)]?.name = "Total"
            return form
        }

        @Test func savingDisablesTheActionsWithoutAReason() {
            var form = Self.validForm()
            form.isSaving = true
            #expect(form.saveBlockers.isEmpty)
            #expect(!form.canSave)
        }

        @Test func aPhotoBeingReadDisablesTheActionsWithoutAReason() {
            var form = Self.validForm()
            form.isProcessingPhoto = true
            #expect(form.saveBlockers.isEmpty)
            #expect(!form.canSave)
        }

        @Test func aSuggestionBeingPreparedDisablesTheActionsWithoutAReason() {
            var form = Self.validForm()
            form.preparingSuggestion = UUID(5)
            #expect(form.saveBlockers.isEmpty)
            #expect(!form.canSave)
        }

        @Test func editingHasNoCurrentReadingReason() throws {
            var form = try #require(try database.read { db in try MeterFormFeature.State.editing(UUID(-1), in: db) })
            let registerID = try #require(form.registers.first?.id)
            form.registers[id: registerID]?.firstReading = "twelve"
            #expect(form.saveBlockers.isEmpty)
            #expect(form.canSave)
        }

        @Test func anUnreadablePhotoShowsAnAlert() async {
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(0))) {
                MeterFormFeature()
            }

            await store.send(.photoSelected(Data("no image".utf8))) {
                $0.isProcessingPhoto = true
            }
            await store.receive(\.photoProcessed.failure) {
                $0.isProcessingPhoto = false
                $0.alert = .photoUnreadable(ReferenceImage.Unreadable())
            }
        }

        @Test func aMeterKeepsAtLeastOneRegister() async {
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(-9))) {
                MeterFormFeature()
            }

            await store.send(.removeRegisterButtonTapped(UUID(-9)))
            await store.send(.addRegisterButtonTapped) {
                $0.registers.append(MeterFormFeature.RegisterDraft(id: UUID(0)))
            }
            await store.send(.removeRegisterButtonTapped(UUID(-9))) {
                $0.registers.remove(id: UUID(-9))
            }
        }

        @Test func anotherTypeMovesUntouchedDigitsToItsUsualDisplay() async {
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(-9))) {
                MeterFormFeature()
            }

            await store.send(.binding(.set(\.kind, .coldWater))) {
                $0.kind = .coldWater
                $0.integerDigits = 5
                $0.fractionDigits = 3
            }
        }

        @Test func anotherTypeKeepsDigitsTheUserChanged() async {
            var state = MeterFormFeature.State(firstRegisterID: UUID(-9))
            state.fractionDigits = 2
            let store = TestStore(initialState: state) {
                MeterFormFeature()
            }

            await store.send(.binding(.set(\.kind, .coldWater))) {
                $0.kind = .coldWater
            }
            #expect(store.state.integerDigits == 6)
            #expect(store.state.fractionDigits == 2)
        }

        @Test func tappingAMeterOpensItsHistory() async {
            let store = TestStore(initialState: MetersFeature.State()) {
                MetersFeature()
            }

            await store.send(.meterTapped(UUID(-2))) {
                $0.destination = .detail(MeterDetailFeature.State(meterID: UUID(-2)))
            }
            let detail = store.state.destination?.detail?.detail
            #expect(detail?.meter?.name == "Water")
            #expect(detail?.readings.map(\.value) == [105_900, 100_000])
        }

        private static func jpeg() throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil,
                    width: 40,
                    height: 20,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            )
            context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
    }
}
