#if os(iOS)
    @testable import AppUI
    import ComposableArchitecture
    import LegacyImport
    import Models
    import SQLiteData
    import SwiftUI
    import Testing

    extension SnapshotSuite {
        /// One test per `#Preview` in `AppUI`, plus the states a preview cannot reach on its own.
        @MainActor
        @Suite struct AppViewSnapshotTests {
            @Test func root() {
                // The tabs as the reference shows them, without the first launch's introduction.
                var state = AppFeature.State()
                state.intro = nil
                assertScreen(AppView(store: Store(initialState: state) { AppFeature() }))
            }

            @Test func intro() {
                assertScreen(IntroView(store: Store(initialState: IntroFeature.State()) { IntroFeature() }))
            }

            @Test func introSetupWithPreviousVersionDataInGerman() {
                var state = IntroFeature.State()
                state.page = .setup
                state.previousVersionFound = true
                assertScreen(IntroView(store: Store(initialState: state) { IntroFeature() }), locale: "de_DE")
            }

            @Test func meters() {
                assertScreen(MetersView(store: Store(initialState: MetersFeature.State()) { MetersFeature() }))
            }

            @Test func metersWithAnArchivedMeter() throws {
                @Dependency(\.defaultDatabase) var database
                try database.write { db in
                    try Meter.where { $0.kind.eq(Meter.Kind.coldWater) }.update { $0.isArchived = true }.execute(db)
                }
                assertScreen(MetersView(store: Store(initialState: MetersFeature.State()) { MetersFeature() }))
            }

            @Test func metersWithTheReimportBanner() throws {
                assertScreen(MetersView(store: try Self.reimportBannerStore()))
            }

            @Test func metersWithTheReimportBannerInGerman() throws {
                assertScreen(MetersView(store: try Self.reimportBannerStore()), locale: "de_DE")
            }

            @Test func metersWithTheFirstImportBanner() {
                assertScreen(MetersView(store: Self.firstImportBannerStore()))
            }

            @Test func metersWithTheFirstImportBannerInGerman() {
                assertScreen(MetersView(store: Self.firstImportBannerStore()), locale: "de_DE")
            }

            @Test func emptyMetersWithTheFirstImportBannerInGerman() throws {
                let view = try withDependencies {
                    try $0.bootstrapDatabase(at: "empty")
                } operation: {
                    MetersView(store: Self.firstImportBannerStore())
                }
                assertScreen(view, locale: "de_DE")
            }

            @Test func meterForm() {
                assertScreen(
                    MeterFormView(store: Store(initialState: MeterFormFeature.State(firstRegisterID: UUID(0))) { MeterFormFeature() })
                )
            }

            @Test func meterFormWithAReasonAndATintedField() {
                var state = MeterFormFeature.State(firstRegisterID: UUID(0))
                state.name = "Basement electricity"
                assertScreen(MeterFormView(store: Store(initialState: state) { MeterFormFeature() }))
            }

            @Test func meterFormEditingAMeterWithReadings() throws {
                @Dependency(\.defaultDatabase) var database
                let state = try #require(try database.read { db in try MeterFormFeature.State.editing(UUID(1), in: db) })
                assertScreen(MeterFormView(store: Store(initialState: state) { MeterFormFeature() }))
            }

            @Test func meterDetailWithDeviceSwap() {
                assertScreen(
                    NavigationStack {
                        MeterDetailView(store: Store(initialState: MeterDetailFeature.State(meterID: UUID(2))) { MeterDetailFeature() })
                    }
                )
            }

            @Test func meterDetailWithAFallingReadingInGerman() throws {
                @Dependency(\.defaultDatabase) var database
                // April's HT reading a digit short: May's is back above March's, so it reads as a typo.
                let april = try #require(try database.read { db in
                    try Reading.where { $0.registerID.eq(UUID(1)) }.order { $0.readAt.desc() }.limit(1, offset: 2).fetchOne(db)
                })
                try database.write { db in try Reading.find(april.id).update { $0.value = april.value / 10 }.execute(db) }
                assertScreen(
                    NavigationStack {
                        MeterDetailView(store: Store(initialState: MeterDetailFeature.State(meterID: UUID(1))) { MeterDetailFeature() })
                    },
                    locale: "de_DE"
                )
            }

            @Test func meterReplacement() throws {
                let state = try Self.meterReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }))
            }

            @Test func meterReplacementInGerman() throws {
                let state = try Self.meterReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }), locale: "de_DE")
            }

            @Test func meterReplacementOfAnOlderMeter() throws {
                let state = try Self.olderMeterReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }))
            }

            @Test func meterReplacementOfAnOlderMeterInGerman() throws {
                let state = try Self.olderMeterReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }), locale: "de_DE")
            }

            @Test func meterReplacementWithFoundMeters() async throws {
                let state = try await Self.foundMetersReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }))
            }

            @Test func meterReplacementWithFoundMetersInGerman() async throws {
                let state = try await Self.foundMetersReplacementState()
                assertScreen(MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() }), locale: "de_DE")
            }

            @Test func meterFormWithFoundMeters() async throws {
                @Dependency(\.defaultDatabase) var database
                @Dependency(PhotoLibraryClient.self) var photoLibrary
                try await Self.insertFoundMeters()
                var state = MeterFormFeature.State(firstRegisterID: UUID(0))
                state.suggestions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
                for card in state.suggestions {
                    state.suggestionPhotos[card.id] = try await card.thumbnail(photoLibrary: photoLibrary)
                }
                assertScreen(MeterFormView(store: Store(initialState: state) { MeterFormFeature() }))
            }

            @Test func editDeviceOfAReplacedMeter() throws {
                @Dependency(\.defaultDatabase) var database
                let device = try #require(try database.read { db in try MeterDevice.find(UUID(3)).fetchOne(db) })
                let state = DeviceFeature.State(device: device, meterName: "Cold water", canKeepAsSeparateMeter: true, showsDisplayUnit: false, readingCount: 1)
                assertScreen(DeviceView(store: Store(initialState: state) { DeviceFeature() }))
            }

            @Test func editDeviceOfAnElectricityMeter() throws {
                @Dependency(\.defaultDatabase) var database
                let (device, readingCount) = try database.read { db in
                    (try MeterDevice.find(UUID(1)).fetchOne(db), try Reading.where { $0.deviceID.eq(UUID(1)) }.fetchCount(db))
                }
                let state = DeviceFeature.State(
                    device: try #require(device),
                    meterName: "Electricity",
                    canKeepAsSeparateMeter: false,
                    showsDisplayUnit: true,
                    readingCount: readingCount
                )
                assertScreen(DeviceView(store: Store(initialState: state) { DeviceFeature() }))
            }

            @Test func replacedMeterWithItsRegistersMatched() {
                let store = Store(
                    initialState: MeterMergeFeature.State(
                        meter: Meter(id: UUID(2), name: "Cold water", kind: .coldWater),
                        registers: [Register(id: UUID(3), meterID: UUID(2), name: "Water", unit: .liter)],
                        candidates: [
                            MeterMergeFeature.Candidate(
                                meter: Meter(id: UUID(9), name: "Water (old)", kind: .coldWater),
                                registers: [
                                    Register(id: UUID(9), meterID: UUID(9), name: "water", unit: .liter),
                                    Register(id: UUID(10), meterID: UUID(9), name: "Garden", unit: .liter)
                                ]
                            )
                        ]
                    )
                ) {
                    MeterMergeFeature()
                }
                store.send(.meterTapped(UUID(9)))
                assertScreen(MeterMergeView(store: store))
            }

            @Test func inboxAskingAboutANewMeter() async throws {
                @Dependency(\.defaultDatabase) var database
                @Dependency(PhotoLibraryClient.self) var photoLibrary
                try await database.write { db in
                    try PhotoCandidate.insert {
                        PhotoCandidate(
                            id: UUID(50),
                            photoCloudIdentifier: "demo-cloud/meter-electricity",
                            capturedAt: Date(timeIntervalSince1970: 1_752_138_000),
                            deviceID: UUID(1),
                            readSerialNumber: "1ESY1160765432",
                            readValues: [PhotoCandidate.ReadValue(registerID: UUID(1), value: 1_200)],
                            tier: .newDevice,
                            state: .open
                        )
                    }
                    .execute(db)
                }
                var state = try await Self.inboxState(access: .authorized)
                let card = try #require(state.inbox.replacementCards.first)
                let localIdentifier = try #require(try await photoLibrary.localIdentifier(card.earliest.photoCloudIdentifier))
                state.photos[card.id] = try await photoLibrary.image(localIdentifier, 900)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }))
            }

            @Test func inboxAskingAboutAnOldMeter() async throws {
                @Dependency(\.defaultDatabase) var database
                @Dependency(PhotoLibraryClient.self) var photoLibrary
                // Taken years before the electricity meter's first reading.
                try await database.write { db in
                    try PhotoCandidate.insert {
                        PhotoCandidate(
                            id: UUID(51),
                            photoCloudIdentifier: "demo-cloud/meter-electricity",
                            capturedAt: Date(timeIntervalSince1970: 1_600_000_000),
                            deviceID: UUID(1),
                            readSerialNumber: "1ESY1160098765",
                            tier: .newDevice,
                            state: .open
                        )
                    }
                    .execute(db)
                }
                var state = try await Self.inboxState(access: .authorized)
                let card = try #require(state.inbox.replacementCards.first)
                #expect(card.isPreviousMeter)
                let localIdentifier = try #require(try await photoLibrary.localIdentifier(card.earliest.photoCloudIdentifier))
                state.photos[card.id] = try await photoLibrary.image(localIdentifier, 900)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }))
            }

            @Test func manualReadingWithPlausibilityHint() {
                let detail = MeterDetailFeature.State(meterID: UUID(1)).detail
                var state = ManualReadingFeature.State(
                    deviceID: UUID(1),
                    registers: detail.registers,
                    history: detail.readings,
                    readAt: Date(timeIntervalSince1970: 1_752_138_000)
                )
                state.value = "12000"
                assertScreen(ManualReadingView(store: Store(initialState: state) { ManualReadingFeature() }))
            }

            @Test func editReadingWithItsPhoto() throws {
                @Dependency(\.defaultDatabase) var database
                let photo = try #require(try database.read { db in try ReadingPhoto.find(UUID(1)).fetchOne(db) })
                let detail = MeterDetailFeature.State(meterID: UUID(1)).detail
                let reading = try #require(detail.readings.first { $0.id == photo.readingID })
                var state = ManualReadingFeature.State(editing: reading, registers: detail.registers, history: detail.readings)
                state.photo = photo
                // Confirmed from the library, so "Return to Review" shows.
                state.photoCloudIdentifier = "cloud-photo"
                assertScreen(ManualReadingView(store: Store(initialState: state) { ManualReadingFeature() }))
            }

            @Test func inbox() async throws {
                let state = try await Self.inboxState(access: .authorized)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }))
            }

            @Test func inboxWithACardWithoutARegister() async throws {
                @Dependency(\.defaultDatabase) var database
                try await database.write { db in
                    try PhotoCandidate.insert {
                        PhotoCandidate(
                            id: UUID(52),
                            photoCloudIdentifier: "demo-cloud/meter-electricity",
                            capturedAt: Date(timeIntervalSince1970: 1_752_138_000),
                            deviceID: UUID(1),
                            readSerialNumber: "1ESY1160123456",
                            readValues: [PhotoCandidate.ReadValue(registerID: nil, value: 12_000_000)],
                            tier: .certain,
                            state: .open
                        )
                    }
                    .execute(db)
                }
                let state = try await Self.inboxState(access: .authorized)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }))
            }

            @Test func inboxWithLimitedAccess() async throws {
                let state = try await Self.inboxState(access: .limited)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }))
            }

            @Test func emptyInboxExplainsTheSearchAtNight() throws {
                let view = try withDependencies {
                    try $0.bootstrapDatabase(at: "empty")
                } operation: {
                    var state = InboxFeature.State()
                    state.access = .status(.authorized)
                    return InboxView(store: Store(initialState: state) { InboxFeature() })
                }
                assertScreen(view)
            }

            @Test func inboxInGerman() async throws {
                let state = try await Self.inboxState(access: .authorized)
                assertScreen(InboxView(store: Store(initialState: state) { InboxFeature() }), locale: "de_DE")
            }

            @Test func candidateEditForAValueThatReadsTooLow() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                let card = try #require(inbox.inbox.cards.first { !$0.isConfirmableWithOneTap })
                assertScreen(
                    CandidateEditView(
                        store: Store(initialState: CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])) {
                            CandidateEditFeature()
                        }
                    )
                )
            }

            @Test func candidateEditWithTheFieldCleared() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                let card = try #require(inbox.inbox.cards.first { !$0.isConfirmableWithOneTap })
                var state = CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])
                // An emptied field offers the recognized value back.
                state.values[id: 0]?.text = ""
                assertScreen(CandidateEditView(store: Store(initialState: state) { CandidateEditFeature() }))
            }

            @Test func candidateEditWithACorrectedValue() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                let card = try #require(inbox.inbox.cards.first { !$0.isConfirmableWithOneTap })
                var state = CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])
                state.values[id: 0]?.text = "1"
                assertScreen(CandidateEditView(store: Store(initialState: state) { CandidateEditFeature() }))
            }

            @Test func candidateEditWithAConfirmBlocker() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                let card = try #require(inbox.inbox.cards.first { !$0.isConfirmableWithOneTap })
                var state = CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])
                // The footer says why Confirm is disabled and the Register picker turns orange.
                state.values[id: 0]?.registerID = nil
                assertScreen(CandidateEditView(store: Store(initialState: state) { CandidateEditFeature() }))
            }

            @Test func candidateEditOnAMeterWithOneRegister() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                let card = try #require(inbox.inbox.cards.first { $0.id == UUID(2) })
                // The only Register is chosen already, so its picker is gone.
                assertScreen(
                    CandidateEditView(
                        store: Store(initialState: CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])) {
                            CandidateEditFeature()
                        }
                    )
                )
            }

            @Test func candidateEditWithTwoValues() async throws {
                let inbox = try await Self.inboxState(access: .authorized)
                var card = try #require(inbox.inbox.cards.first { $0.id == UUID(2) })
                // Two values of a meter with one Register: headed by position, the second blocked until one is removed.
                let first = try #require(card.values.first)
                var second = first
                second.value += 1_000
                card.values = [first, second]
                assertScreen(
                    CandidateEditView(
                        store: Store(initialState: CandidateEditFeature.State(card: card, photo: inbox.photos[card.id])) {
                            CandidateEditFeature()
                        }
                    )
                )
            }

            @Test func statistics() {
                assertScreen(StatisticsView(store: Store(initialState: StatisticsFeature.State()) { StatisticsFeature() }))
            }

            @Test func statisticsWithADayChosen() {
                var state = StatisticsFeature.State()
                state.selectedMeterID = UUID(1)
                state.selectedMonth = Date(timeIntervalSince1970: 1_740_787_200)
                state.selectedDay = Date(timeIntervalSince1970: 1_741_219_200)
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }))
            }

            @Test func statisticsForAMeterWithoutConsumption() async throws {
                @Dependency(\.defaultDatabase) var database
                try await database.write { db in
                    try db.seed {
                        Meter(id: UUID(9), name: "Heating", kind: .heat)
                    }
                }
                var state = StatisticsFeature.State()
                state.selectedMeterID = UUID(9)
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }))
            }

            @Test func statisticsAcrossADeviceSwap() {
                var state = StatisticsFeature.State()
                state.selectedMeterID = UUID(2)
                state.selectedMonth = Date(timeIntervalSince1970: 1_738_368_000)
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }))
            }

            @Test func statisticsCosts() {
                var state = StatisticsFeature.State()
                state.mode = .costs
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }))
            }

            @Test func statisticsCostsWithoutATariff() throws {
                @Dependency(\.defaultDatabase) var database
                try database.write { db in try Tariff.delete().execute(db) }
                var state = StatisticsFeature.State()
                state.mode = .costs
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }))
            }

            @Test func statisticsCostsWithAFeedInCredit() throws {
                @Dependency(\.defaultDatabase) var database
                // The electricity meter's second register earns instead of costing, in both tariffs.
                try database.write { db in
                    try TariffPrice.where { $0.registerID.eq(UUID(2)) }.update { $0.pricePerUnit = -82_000 }.execute(db)
                }
                var state = StatisticsFeature.State()
                state.mode = .costs
                // Taller than a phone, so the month's rows with the feed-in caption are in view.
                assertScreen(StatisticsView(store: Store(initialState: state) { StatisticsFeature() }), height: 1_300)
            }

            @Test func tariffFormWithAFeedInCredit() throws {
                let detail = MeterDetailFeature.State(meterID: UUID(1)).detail
                let meter = try #require(detail.meter)
                var state = TariffFormFeature.State(
                    adding: meter.id,
                    kind: meter.kind,
                    registers: detail.registers,
                    displayUnit: .kilowattHour,
                    tariffs: detail.tariffs,
                    now: Date(timeIntervalSince1970: 1_751_356_800)
                )
                state.prices[1].isFeedIn = true
                assertScreen(TariffFormView(store: Store(initialState: state) { TariffFormFeature() }))
            }

            @Test func tariffForm() throws {
                let detail = MeterDetailFeature.State(meterID: UUID(1)).detail
                let meter = try #require(detail.meter)
                let state = TariffFormFeature.State(
                    adding: meter.id,
                    kind: meter.kind,
                    registers: detail.registers,
                    displayUnit: .kilowattHour,
                    tariffs: detail.tariffs,
                    now: Date(timeIntervalSince1970: 1_751_356_800)
                )
                assertScreen(TariffFormView(store: Store(initialState: state) { TariffFormFeature() }))
            }

            @Test func tariffFormEditingWithTheStartOfAnotherTariff() throws {
                let detail = MeterDetailFeature.State(meterID: UUID(1)).detail
                let meter = try #require(detail.meter)
                let tariff = try #require(detail.tariffs.first { $0.id == UUID(2) })
                var state = TariffFormFeature.State(editing: tariff, kind: meter.kind, registers: detail.registers, displayUnit: .kilowattHour, tariffs: detail.tariffs)
                // The tariff from the beginning already applies without a start.
                state.hasStart = false
                assertScreen(TariffFormView(store: Store(initialState: state) { TariffFormFeature() }))
            }

            @Test func settings() {
                assertScreen(Self.settingsView())
            }

            @Test func settingsInGerman() {
                assertScreen(Self.settingsView(), locale: "de_DE")
            }

            private static func settingsView() -> some View {
                var state = SettingsFeature.State(version: "2.0.0", build: "1")
                state.access = .status(.authorized)
                return SettingsView(store: Store(initialState: state) { SettingsFeature() })
            }

            @Test func exportArea() {
                assertScreen(
                    NavigationStack {
                        ExportView(store: Store(initialState: BackupFeature.State()) { BackupFeature() })
                    }
                )
            }

            @Test func legacyImportArea() {
                let previousVersion = PreviousVersionData(
                    store: PreviousVersionData.Store(
                        url: URL(filePath: "/Library/Application Support/private.sqlite"),
                        modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                        size: 4_200_000
                    ),
                    automaticBackups: [
                        PreviousVersionData.AutomaticBackup(
                            url: URL(filePath: "/Documents/RoommateAlbertBackups/2023-11-14T22-13-20Z.json"),
                            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
                        )
                    ]
                )
                var state = LegacyImportFeature.State()
                state.previousVersion = previousVersion
                assertScreen(
                    NavigationStack {
                        LegacyImportView(
                            store: Store(initialState: state) {
                                LegacyImportFeature()
                            } withDependencies: {
                                $0[LegacyImporter.self].previousVersionData = { previousVersion }
                            },
                            backup: Store(initialState: BackupFeature.State()) { BackupFeature() }
                        )
                    }
                )
            }

            @Test func legacyImportReport() {
                let report = ImportReport(
                    meters: ImportReport.Counts(inserted: 2),
                    readings: ImportReport.Counts(inserted: 128, skipped: 4),
                    readingPhotos: ImportReport.Counts(inserted: 16, skipped: 1),
                    meterReferences: ImportReport.Counts(inserted: 16, skipped: 1),
                    possibleDeviceSwaps: [
                        ImportReport.PossibleDeviceSwap(
                            meterID: UUID(1),
                            meterName: "Electricity",
                            registerID: UUID(1),
                            registerName: "Main",
                            unit: .wattHour,
                            readingID: UUID(1),
                            legacyID: UUID(7),
                            readAt: Date(timeIntervalSince1970: 1_700_000_000),
                            value: 12_500
                        )
                    ],
                    skippedReferences: [ImportReport.SkippedReference(legacyID: UUID(7), reason: .possibleDeviceSwap)],
                    tariffs: ImportReport.Counts(inserted: 3)
                )
                assertScreen(
                    LegacyImportReportView(
                        store: Store(
                            initialState: LegacyImportReportFeature.State(
                                report: report,
                                importBackup: URL(filePath: "/Documents/Backups/RoommateAlbert 2026-11-24 07-26.sqlite")
                            )
                        ) { LegacyImportReportFeature() }
                    )
                )
            }

            /// The meters of someone whose readings came from an import without a recorded revision,
            /// with the previous version's database still on the device.
            private static func reimportBannerStore() throws -> StoreOf<MetersFeature> {
                @Dependency(\.defaultDatabase) var database
                try database.write { db in
                    try Reading.update { $0.source = Reading.Source.import }.execute(db)
                }
                let previousVersion = PreviousVersionData(
                    store: PreviousVersionData.Store(
                        url: URL(filePath: "/Library/Application Support/private.sqlite"),
                        modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                        size: 4_200_000
                    )
                )
                var state = MetersFeature.State()
                state.reimportBanner.previousVersionFound = true
                return Store(initialState: state) {
                    MetersFeature()
                } withDependencies: {
                    $0[LegacyImporter.self].previousVersionData = { previousVersion }
                }
            }

            /// The meters of someone who never imported while the previous version's data holds readings.
            private static func firstImportBannerStore() -> StoreOf<MetersFeature> {
                var state = MetersFeature.State()
                state.reimportBanner.previousVersionHasReadings = true
                return Store(initialState: state) { MetersFeature() }
            }

            private static func meterReplacementState() throws -> MeterSwapFeature.State {
                @Dependency(\.defaultDatabase) var database
                var prefill = MeterSwapFeature.Prefill(date: Date(timeIntervalSince1970: 1_752_138_000))
                prefill.serialNumber = "1ESY1160765432"
                var state = try #require(try database.read { db in try MeterSwapFeature.State.recording(UUID(1), prefill: prefill, in: db) })
                state.removal[id: UUID(1)]?.text = "1302.4"
                return state
            }

            private static func olderMeterReplacementState() throws -> MeterSwapFeature.State {
                @Dependency(\.defaultDatabase) var database
                return try database.read { db in
                    var prefill = MeterSwapFeature.Prefill(date: try #require(try DeviceSwap.historyStart(of: UUID(1), db)))
                    prefill.position = .cameBefore
                    prefill.serialNumber = "1ESY1160098765"
                    return try #require(try MeterSwapFeature.State.recording(UUID(1), prefill: prefill, in: db))
                }
            }

            /// A photo of the electricity meter's replacement and one of the meter before it, both with
            /// another number than the meter's.
            private static func insertFoundMeters() async throws {
                @Dependency(\.defaultDatabase) var database
                try await database.write { db in
                    try PhotoCandidate.insert {
                        PhotoCandidate(
                            id: UUID(50),
                            photoCloudIdentifier: "demo-cloud/meter-electricity",
                            capturedAt: Date(timeIntervalSince1970: 1_752_138_000),
                            deviceID: UUID(1),
                            readSerialNumber: "1ESY1160765432",
                            readValues: [PhotoCandidate.ReadValue(registerID: UUID(1), value: 1_200)],
                            tier: .newDevice,
                            state: .open
                        )
                        PhotoCandidate(
                            id: UUID(51),
                            photoCloudIdentifier: "demo-cloud/meter-electricity",
                            capturedAt: Date(timeIntervalSince1970: 1_600_000_000),
                            deviceID: UUID(1),
                            readSerialNumber: "1ESY1160098765",
                            tier: .newDevice,
                            state: .open
                        )
                    }
                    .execute(db)
                }
            }

            /// The sheet the meter detail opens, after a tap on the replacement found on photos; the
            /// photos are loaded, so no effect races the snapshot.
            private static func foundMetersReplacementState() async throws -> MeterSwapFeature.State {
                @Dependency(\.defaultDatabase) var database
                @Dependency(PhotoLibraryClient.self) var photoLibrary
                @Dependency(MeterRecognizer.self) var recognizer
                try await insertFoundMeters()
                var state = try #require(
                    try await database.read { db in
                        try MeterSwapFeature.State.recording(UUID(1), prefill: MeterSwapFeature.Prefill(date: Date(timeIntervalSince1970: 1_752_138_000)), in: db)
                    }
                )
                for card in state.suggestions {
                    state.suggestionPhotos[card.id] = try await card.thumbnail(photoLibrary: photoLibrary)
                }
                let card = try #require(state.suggestions.first { !$0.isPreviousMeter })
                state.apply(.answering(card, with: try await card.referencePhoto(photoLibrary: photoLibrary, recognizer: recognizer)))
                return state
            }

            /// The inbox with its photos loaded and the access set, so no effect races the snapshot.
            private static func inboxState(access: PhotoLibraryAuthorization) async throws -> InboxFeature.State {
                @Dependency(PhotoLibraryClient.self) var photoLibrary
                var state = InboxFeature.State()
                state.access = .status(access)
                for card in state.inbox.cards {
                    let localIdentifier = try #require(try await photoLibrary.localIdentifier(card.candidate.photoCloudIdentifier))
                    state.photos[card.id] = try await photoLibrary.image(localIdentifier, 900)
                }
                return state
            }
        }
    }
#endif
