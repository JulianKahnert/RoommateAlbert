// DEBUG INSPECTOR — the app's debug integration for the `inspector` CLI. The Release configuration
// leaves this file out (EXCLUDED_SOURCE_FILE_NAMES), so its one call line sits in `#if DEBUG`:
//
//     DebugInspector.start(root: Self.store) // DEBUG INSPECTOR
//
// Everything is registered from the root store, and this file is the only caller of `serve()`.
import AppUI
import ComposableArchitecture

#if DEBUG
    import Foundation
    import InspectorKit
    import Logging
    import Models
    import Observation
    import UIKit

    private let logger = Logger(label: "Inspector")
#endif

@MainActor
enum DebugInspector {
    /// Registers the app's state and actions and starts serving over Bonjour; does nothing in a
    /// release build.
    ///
    /// State keys carry no dot, so `inspector state app.tab` reaches the tab: the CLI splits
    /// paths at dots. The exception is a screen's own key, such as `meters.detail`, listed only
    /// while that screen is open so `--until '{"meters.detail":{}}'` waits for it. An `int` payload
    /// is the row's `index` in the reader's list.
    static func start(root store: StoreOf<AppFeature>) {
        #if DEBUG
            registerApp(store)
            registerIntro(store)
            registerMeters(store)
            registerEditReadingClose(store)
            registerInbox(store)
            registerStatistics(store)
            registerSettings(store)
            registerReadingSheets(store)
            registerDeliberateError()
            registerRollback()
            Task {
                do {
                    try await Inspector.shared.serve()
                } catch {
                    logger.error("Inspector stopped serving", error: error)
                }
            }
        #endif
    }
}

#if DEBUG
    extension DebugInspector {
        private static var shared: Inspector { .shared }
        private static var screens: [AnyObject] = []

        /// Lists `key` in the state while `read` returns a value and removes it once it returns
        /// `nil`, so the key exists exactly while its screen does and `--until '{"<key>":{}}'`
        /// waits for the screen. A plain reader would leave a closed screen as `null`, which `{}`
        /// matches too. A dotted key is read with `state | jq '."<key>"'`.
        private static func registerWhileOpen<Value: Encodable & Sendable>(
            _ key: String,
            read: @escaping @MainActor @Sendable () -> Value?
        ) {
            let screen = ScreenRegistration(key: key, read: read)
            screens.append(screen)
            screen.track()
        }

        /// The root: the selected tab, the review prompt's counters and the introduction.
        private static func registerApp(_ store: StoreOf<AppFeature>) {
            shared.state("app") { @MainActor in
                @Shared(.enteredReadings) var entered
                @Shared(.reviewRequestedVersion) var requestedVersion
                return AppSnapshot(
                    tab: store.selectedTab,
                    reviewPrompt: ReviewPromptSnapshot(enteredReadings: entered, requestedVersion: requestedVersion),
                    intro: store.intro.map(IntroSnapshot.init)
                )
            }
            shared.action(
                "app.selectTab",
                schema: .enumeration(values: AppFeature.Tab.allCases.map(\.rawValue))
            ) { @MainActor (tab: AppFeature.Tab) in
                store.send(.tabSelected(tab))
            }
        }

        /// The introduction; `intro.show` opens it as Settings' "Introduction" row does.
        @MainActor
        private static func registerIntro(_ store: StoreOf<AppFeature>) {
            shared.action("intro.show") { @MainActor in
                store.send(.settings(.introButtonTapped))
            }
            shared.action("intro.continue") { @MainActor in
                try sendToIntro(store, .continueButtonTapped)
            }
            shared.action("intro.addMeter") { @MainActor in
                try sendToIntro(store, .addMeterButtonTapped)
            }
            // The import card's button, shown only with `app.intro.previousVersionFound`.
            shared.action("intro.openImportArea") { @MainActor in
                try sendToIntro(store, .importAreaButtonTapped)
            }
            // Closes the meter form over the intro if one is open, else the intro, as "Done" does.
            shared.action("intro.close") { @MainActor in
                if store.intro?.addMeter != nil {
                    try sendToIntro(store, .addMeter(.dismiss))
                } else {
                    try sendToIntro(store, .doneButtonTapped)
                }
            }
        }

        @MainActor
        private static func sendToReimportBanner(_ store: StoreOf<AppFeature>, _ action: ReimportBannerFeature.Action) throws {
            guard store.meters.reimportBanner.isVisible else {
                throw InspectorError(code: .badRequest, message: "the reimport banner is not shown, see meters.reimportBanner")
            }
            store.send(.meters(.reimportBanner(action)))
        }

        @MainActor
        private static func sendToIntro(_ store: StoreOf<AppFeature>, _ action: IntroFeature.Action) throws {
            guard store.intro != nil else {
                throw InspectorError(code: .badRequest, message: "the introduction is not open, send intro.show first")
            }
            store.send(.intro(.presented(action)))
        }

        @MainActor
        private static func registerMeters(_ store: StoreOf<AppFeature>) {
            shared.state("meters") { @MainActor in
                MetersSnapshot(store.meters)
            }
            registerWhileOpen("meters.detail") { @MainActor in
                MetersSnapshot.detail(store.meters)
            }
            shared.action("meters.add") { @MainActor in
                store.send(.meters(.addButtonTapped))
            }
            shared.action("meters.open") { @MainActor (index: Int) in
                let rows = store.meters.rows
                guard rows.indices.contains(index) else { throw indexError(index, count: rows.count) }
                store.send(.meters(.meterTapped(rows[index].id)))
            }
            // Closes the Add Meter sheet or the detail, whichever is open.
            shared.action("meters.close") { @MainActor in
                store.send(.meters(.destination(.dismiss)))
            }
            // The banner's two buttons, shown only with `meters.reimportBanner.isVisible`.
            shared.action("meters.importAgain") { @MainActor in
                try sendToReimportBanner(store, .importButtonTapped)
            }
            shared.action("meters.hideReimportBanner") { @MainActor in
                try sendToReimportBanner(store, .hideButtonTapped)
            }
            // The next four act on the detail `meters.open` opened.
            shared.action("meters.edit") { @MainActor in
                try sendToDetail(store, .editButtonTapped)
            }
            // In the form `meters.edit` opened: opens the confirmation, and nothing is deleted until
            // `meters.confirmDelete`.
            shared.action("meters.delete") { @MainActor in
                try sendToEditForm(store, .deleteButtonTapped)
            }
            shared.action("meters.confirmDelete") { @MainActor in
                try await Confirmation.answer(.deleteMeter, opener: "meters.delete") {
                    store.meters.destination?.detail?.edit?.inspectorAlert
                } answer: {
                    try sendToEditForm(store, .alert(.presented(.deleteConfirmed)))
                }
            }
            // "Archive Meter" or "Unarchive Meter" in the form `meters.edit` opened: saves the form with the flag flipped.
            shared.action("meters.archive") { @MainActor in
                try sendToEditForm(store, .archiveButtonTapped)
            }
            shared.action("meters.editReading") { @MainActor (index: Int) in
                let readings = store.meters.destination?.detail?.detail.readings ?? []
                guard readings.indices.contains(index) else { throw indexError(index, count: readings.count) }
                try sendToDetail(store, .readingTapped(readings[index].id))
            }
            // "Show All Readings" or "Show Less" under the register of that name.
            shared.action("meters.toggleReadings") { @MainActor (name: String) in
                guard let register = store.meters.destination?.detail?.detail.registers.first(where: { $0.name == name }) else {
                    throw InspectorError(code: .badRequest, message: "no register \(name) in meters.detail.readingsPerRegister")
                }
                try sendToDetail(store, .readingsExpansionToggled(register.id))
            }
            // Opens the confirmation in the Edit Reading sheet; nothing is deleted until
            // `meters.confirmDeleteReading`.
            shared.action("meters.deleteReading") { @MainActor in
                try sendToEditedReading(store, .deleteButtonTapped)
            }
            shared.action("meters.confirmDeleteReading") { @MainActor in
                try await Confirmation.answer(.deleteReading, opener: "meters.deleteReading") {
                    store.meters.destination?.detail?.manualReading?.inspectorAlert
                } answer: {
                    try sendToEditedReading(store, .alert(.presented(.deleteConfirmed)))
                }
            }
            // "Return to Review" in the Edit Reading sheet opens its confirmation; the readings go
            // only with `meters.confirmReturnReadingToReview`.
            shared.action("meters.returnReadingToReview") { @MainActor in
                guard store.meters.destination?.detail?.manualReading?.photoCloudIdentifier != nil else {
                    throw InspectorError(code: .badRequest, message: "the edited reading has no photo from the library")
                }
                try sendToEditedReading(store, .returnToReviewButtonTapped)
            }
            shared.action("meters.confirmReturnReadingToReview") { @MainActor in
                try await Confirmation.answer(.returnToReview, opener: "meters.returnReadingToReview") {
                    store.meters.destination?.detail?.manualReading?.inspectorAlert
                } answer: {
                    try sendToEditedReading(store, .alert(.presented(.returnToReviewConfirmed)))
                }
            }
            // Local identifiers, as if "Find Photos of This Meter" had picked them in the open detail.
            shared.action("meters.findPhotos") { @MainActor (localIdentifiers: [String]) in
                store.send(.meters(.destination(.presented(.detail(.photosPicked(localIdentifiers))))))
            }
            // The tariff sheet of the detail `meters.open` opened. `meters.addTariff` prefills the
            // latest tariff and `meters.editTariff` takes an `index` of `meters.detail.tariffs`;
            // `meters.saveTariff` saves what `meters.detail.tariffForm` shows, where `canSave` is true.
            shared.action("meters.addTariff") { @MainActor in
                try sendToDetail(store, .addTariffButtonTapped)
            }
            shared.action("meters.editTariff") { @MainActor (index: Int) in
                let tariffs = store.meters.destination?.detail?.detail.tariffs ?? []
                guard tariffs.indices.contains(index) else { throw indexError(index, count: tariffs.count) }
                try sendToDetail(store, .tariffTapped(tariffs[index].id))
            }
            shared.action("meters.saveTariff") { @MainActor in
                guard store.meters.destination?.detail?.tariffForm?.canSave != false else {
                    throw InspectorError(code: .badRequest, message: "the tariff cannot be saved, see meters.detail.tariffForm")
                }
                try sendToTariffForm(store, .saveButtonTapped)
            }
            shared.action("meters.closeTariff") { @MainActor in
                try sendToDetail(store, .tariffForm(.dismiss))
            }
            // The Meter Replacement sheet of the detail `meters.open` opened: `meters.swap` opens it
            // for today, `meters.recordFallingReading` takes an `index` of `meters.detail.fallingReadings`,
            // `meters.setSwap` types into it (`step` taps Next or Back), `meters.saveSwap` saves where `meters.detail.swap.canSave` is true.
            shared.action("meters.swap") { @MainActor in
                try sendToDetail(store, .swapButtonTapped)
            }
            shared.action("meters.recordFallingReading") { @MainActor (index: Int) in
                let readings = store.meters.destination?.detail?.detail.fallingReadings ?? []
                guard readings.indices.contains(index) else { throw indexError(index, count: readings.count) }
                try sendToDetail(store, .fallingReadingTapped(readings[index].id))
            }
            // "Correct Reading" under the falling reading `index`: opens it in Edit Reading.
            shared.action("meters.correctFallingReading") { @MainActor (index: Int) in
                let readings = store.meters.destination?.detail?.detail.fallingReadings ?? []
                guard readings.indices.contains(index) else { throw indexError(index, count: readings.count) }
                try sendToDetail(store, .readingTapped(readings[index].id))
            }
            shared.action("meters.setSwap") { @MainActor (input: SwapInput) in
                let sheet = { store.meters.destination?.detail?.swap }
                guard sheet() != nil else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet is open, send meters.swap first")
                }
                try apply(input, to: sheet, at: "meters.detail.swap") { try sendToSwap(store, $0) }
            }
            shared.action("meters.saveSwap") { @MainActor in
                guard store.meters.destination?.detail?.swap?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "the replacement cannot be saved, see meters.detail.swap")
                }
                try sendToSwap(store, .saveButtonTapped)
            }
            shared.action("meters.closeSwap") { @MainActor in
                try sendToDetail(store, .swap(.dismiss))
            }
            // A tap on the row `index` of `meters.detail.swap.suggestions`, on the page `meters.openFoundMeters` opens.
            shared.action("meters.chooseSwapSuggestion") { @MainActor (index: Int) in
                let suggestions = store.meters.destination?.detail?.swap?.suggestions ?? []
                guard suggestions.indices.contains(index) else { throw indexError(index, count: suggestions.count) }
                try sendToSwap(store, .suggestionTapped(suggestions[index].id))
            }
            // The first step's pages: `meters.openSwapEntry` takes an `index` of `meters.detail.swap.entries`,
            // `meters.closeSwapEntry` goes back from whichever page is on top.
            let swapMissing = "no Meter Replacement sheet is open, send meters.swap first"
            shared.action("meters.openSwapEntry") { @MainActor (index: Int) in
                try openSwapEntry(index, in: store.meters.destination?.detail?.swap, missing: swapMissing) { try sendToSwap(store, $0) }
            }
            shared.action("meters.closeSwapEntry") { @MainActor in
                try closeSwapPage(in: store.meters.destination?.detail?.swap, missing: swapMissing) { try sendToSwap(store, $0) }
            }
            shared.action("meters.expandSwapSide") { @MainActor (side: String) in
                try expandSwapSide(side, in: store.meters.destination?.detail?.swap, missing: swapMissing) { try sendToSwap(store, $0) }
            }
            shared.action("meters.openFoundMeters") { @MainActor in
                try openFoundMeters(in: store.meters.destination?.detail?.swap, missing: swapMissing) { try sendToSwap(store, $0) }
            }
            // A tap on the row `index` of `meters.addForm.suggestions`, in the form `meters.add` opened.
            shared.action("meters.chooseFormSuggestion") { @MainActor (index: Int) in
                guard let form = store.meters.destination?.add else {
                    throw InspectorError(code: .badRequest, message: "no Add Meter form is open, send meters.add first")
                }
                guard form.suggestions.indices.contains(index) else { throw indexError(index, count: form.suggestions.count) }
                store.send(.meters(.destination(.presented(.add(.suggestionTapped(form.suggestions[index].id))))))
            }
            // The device sheet: `meters.openDevice` takes an `index` of `meters.detail.devices`,
            // `meters.setDevice` types into it, `meters.saveDevice` saves where
            // `meters.detail.deviceSheet.canSave` is true. `meters.keepDeviceSeparate` opens the
            // confirmation; nothing moves until `meters.confirmKeepDeviceSeparate`. Saving another
            // display unit for a device with readings opens a confirmation as well; nothing is
            // saved until `meters.confirmDisplayUnit`.
            shared.action("meters.openDevice") { @MainActor (index: Int) in
                let devices = store.meters.destination?.detail?.detail.devices ?? []
                guard devices.indices.contains(index) else { throw indexError(index, count: devices.count) }
                try sendToDetail(store, .deviceTapped(devices[index].id))
            }
            shared.action("meters.setDevice") { @MainActor (input: DeviceInput) in
                if let serialNumber = input.serialNumber {
                    try sendToDevice(store, .binding(.set(\.serialNumber, serialNumber)))
                }
                if let barcode = input.barcode {
                    try sendToDevice(store, .binding(.set(\.barcode, barcode)))
                }
                if let integerDigits = input.integerDigits {
                    try sendToDevice(store, .binding(.set(\.integerDigits, integerDigits)))
                }
                if let fractionDigits = input.fractionDigits {
                    try sendToDevice(store, .binding(.set(\.fractionDigits, fractionDigits)))
                }
                if let displayUnit = input.displayUnit {
                    let shows = store.meters.destination?.detail?.device?.showsDisplayUnit == true
                    let unit = try parsedDisplayUnit(displayUnit, shows: shows, at: "meters.detail.deviceSheet")
                    try sendToDevice(store, .binding(.set(\.displayUnit, unit)))
                }
                if let installedAt = input.installedAt {
                    let date = try isoDate(installedAt, "installedAt")
                    try sendToDevice(store, .binding(.set(\.installedAt, date)))
                }
                if let removedAt = input.removedAt {
                    guard store.meters.destination?.detail?.device?.removedAt != nil else {
                        throw InspectorError(code: .badRequest, message: "the device is not removed, so it has no removal date")
                    }
                    let date: Date? = try isoDate(removedAt, "removedAt")
                    try sendToDevice(store, .binding(.set(\.removedAt, date)))
                }
            }
            shared.action("meters.saveDevice") { @MainActor in
                guard store.meters.destination?.detail?.device?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "the device cannot be saved, see meters.detail.deviceSheet")
                }
                try sendToDevice(store, .saveButtonTapped)
            }
            shared.action("meters.closeDevice") { @MainActor in
                try sendToDetail(store, .device(.dismiss))
            }
            shared.action("meters.keepDeviceSeparate") { @MainActor in
                guard store.meters.destination?.detail?.device?.canKeepAsSeparateMeter == true else {
                    throw InspectorError(code: .badRequest, message: "the meter's only device cannot be kept as a separate meter")
                }
                try sendToDevice(store, .keepAsSeparateMeterButtonTapped)
            }
            shared.action("meters.confirmKeepDeviceSeparate") { @MainActor in
                try await Confirmation.answer(.keepDeviceSeparate, opener: "meters.keepDeviceSeparate") {
                    store.meters.destination?.detail?.device?.inspectorAlert
                } answer: {
                    try sendToDevice(store, .alert(.presented(.keepAsSeparateMeterConfirmed)))
                }
            }
            shared.action("meters.confirmDisplayUnit") { @MainActor in
                try await Confirmation.answer(.displayUnit, opener: "meters.saveDevice", hint: "after changing displayUnit with meters.setDevice") {
                    store.meters.destination?.detail?.device?.inspectorAlert
                } answer: {
                    try sendToDevice(store, .alert(.presented(.changeDisplayUnitConfirmed)))
                }
            }
            // "Replaces Another Meter…": `meters.openMerge` opens the sheet, `meters.setMerge` picks
            // the replaced meter by `index` of `meters.detail.merge.meters` and maps its registers,
            // `meters.saveMerge` opens the confirmation; nothing moves until `meters.confirmMerge`.
            shared.action("meters.openMerge") { @MainActor in
                guard store.meters.destination?.detail?.detail.mergeableMeters.isEmpty == false else {
                    throw InspectorError(code: .badRequest, message: "no other meter of this type, see meters.detail.mergeableMeters")
                }
                try sendToDetail(store, .mergeButtonTapped)
            }
            shared.action("meters.setMerge") { @MainActor (input: MergeInput) in
                guard let sheet = store.meters.destination?.detail?.merge else {
                    throw InspectorError(code: .badRequest, message: "no Replaced Meter sheet is open, send meters.openMerge first")
                }
                if let index = input.meter {
                    guard sheet.candidates.indices.contains(index) else { throw indexError(index, count: sheet.candidates.count) }
                    try sendToMerge(store, .meterTapped(sheet.candidates[index].id))
                }
                guard let registers = input.registers else { return }
                guard var choices = store.meters.destination?.detail?.merge?.choices, !choices.isEmpty else {
                    throw InspectorError(code: .badRequest, message: "choose a meter first, with meter")
                }
                for (name, target) in registers {
                    guard let index = choices.firstIndex(where: { $0.name == name }) else {
                        throw InspectorError(code: .badRequest, message: "no register \(name) in meters.detail.merge.registers")
                    }
                    if target.isEmpty {
                        choices[index].target = nil
                    } else {
                        guard let register = sheet.registers.first(where: { $0.name == target }) else {
                            throw InspectorError(code: .badRequest, message: "this meter has no register \(target)")
                        }
                        choices[index].target = register.id
                    }
                }
                try sendToMerge(store, .binding(.set(\.choices, choices)))
            }
            shared.action("meters.saveMerge") { @MainActor in
                guard store.meters.destination?.detail?.merge?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "the merge cannot be saved, see meters.detail.merge")
                }
                try sendToMerge(store, .saveButtonTapped)
            }
            shared.action("meters.confirmMerge") { @MainActor in
                try await Confirmation.answer(.merge, opener: "meters.saveMerge") {
                    store.meters.destination?.detail?.merge?.inspectorAlert
                } answer: {
                    try sendToMerge(store, .alert(.presented(.mergeConfirmed)))
                }
            }
            shared.action("meters.closeMerge") { @MainActor in
                try sendToDetail(store, .merge(.dismiss))
            }
        }

        /// The replaced meter and where its registers go, by name; "" keeps one as a new register.
        struct MergeInput: Decodable, Sendable {
            /// An `index` of `meters.detail.merge.meters`.
            var meter: Int?
            var registers: [String: String]?
        }

        @MainActor
        private static func sendToMerge(_ store: StoreOf<AppFeature>, _ action: MeterMergeFeature.Action) throws {
            guard store.meters.destination?.detail?.merge != nil else {
                throw InspectorError(code: .badRequest, message: "no Replaced Meter sheet is open, send meters.openMerge first")
            }
            try sendToDetail(store, .merge(.presented(action)))
        }

        /// Values for the open device sheet; dates in ISO 8601.
        struct DeviceInput: Decodable, Sendable {
            var serialNumber: String?
            var barcode: String?
            var integerDigits: Int?
            var fractionDigits: Int?
            /// `kilowattHour` or `megawattHour`.
            var displayUnit: String?
            var installedAt: String?
            var removedAt: String?
        }

        private static func isoDate(_ text: String, _ field: String) throws -> Date {
            do {
                return try Date(text, strategy: .iso8601)
            } catch {
                throw InspectorError(code: .badRequest, message: "\(field) is no ISO 8601 date")
            }
        }

        /// `text` as the display unit of a sheet at `path`, which `shows` its picker.
        private static func parsedDisplayUnit(_ text: String, shows: Bool, at path: String) throws -> MeterDevice.DisplayUnit {
            guard let unit = MeterDevice.DisplayUnit(rawValue: text) else {
                throw InspectorError(code: .badRequest, message: "displayUnit is kilowattHour or megawattHour")
            }
            guard shows else {
                throw InspectorError(code: .badRequest, message: "\(path) shows no display unit for a meter counting liters")
            }
            return unit
        }

        @MainActor
        private static func sendToDevice(_ store: StoreOf<AppFeature>, _ action: DeviceFeature.Action) throws {
            guard store.meters.destination?.detail?.device != nil else {
                throw InspectorError(code: .badRequest, message: "no device sheet is open, send meters.openDevice first")
            }
            try sendToDetail(store, .device(.presented(action)))
        }

        /// Types `input` into a Meter Replacement sheet, whichever screen opened it.
        @MainActor
        private static func apply(
            _ input: SwapInput,
            to current: () -> MeterSwapFeature.State?,
            at path: String,
            send: (MeterSwapFeature.Action) throws -> Void
        ) throws {
            if let position = input.position {
                guard let parsed = DeviceSwap.Position(rawValue: position) else {
                    throw InspectorError(code: .badRequest, message: "position is afterCurrent or cameBefore")
                }
                try send(.binding(.set(\.position, parsed)))
            }
            if let date = input.date {
                let parsed: Date
                do {
                    parsed = try Date(date, strategy: .iso8601)
                } catch {
                    throw InspectorError(code: .badRequest, message: "date is no ISO 8601 date")
                }
                try send(.binding(.set(\.date, parsed)))
            }
            if let serialNumber = input.serialNumber {
                try send(.binding(.set(\.serialNumber, serialNumber)))
            }
            if let integerDigits = input.integerDigits {
                try send(.binding(.set(\.integerDigits, integerDigits)))
            }
            if let fractionDigits = input.fractionDigits {
                try send(.binding(.set(\.fractionDigits, fractionDigits)))
            }
            if let displayUnit = input.displayUnit {
                let unit = try parsedDisplayUnit(displayUnit, shows: current()?.showsDisplayUnit == true, at: path)
                try send(.binding(.set(\.displayUnit, unit)))
            }
            // Read after the position: switching it rebuilds the removal rows.
            guard var sheet = current() else {
                throw InspectorError(code: .badRequest, message: "\(path) closed")
            }
            for (name, text) in input.removal ?? [:] {
                guard let index = sheet.removal.firstIndex(where: { $0.name == name }) else {
                    throw InspectorError(code: .badRequest, message: "no register \(name) in \(path).removal")
                }
                sheet.removal[index].text = text
            }
            for (name, text) in input.installation ?? [:] {
                guard let index = sheet.installation.firstIndex(where: { $0.name == name }) else {
                    throw InspectorError(code: .badRequest, message: "no register \(name) in \(path).installation")
                }
                sheet.installation[index].text = text
            }
            try send(.binding(.set(\.removal, sheet.removal)))
            try send(.binding(.set(\.installation, sheet.installation)))
            if let step = input.step {
                guard let target = MeterSwapFeature.Step.allCases.first(where: { "\($0)" == step }) else {
                    throw InspectorError(code: .badRequest, message: "step is when, oldMeter or newMeter")
                }
                // Taps Next or Back like the user, after the values above, so a disabled Next stops here.
                while let page = current()?.step, page != target {
                    try send(page.rawValue < target.rawValue ? .nextButtonTapped : .backButtonTapped)
                    guard current()?.step != page else {
                        throw InspectorError(code: .badRequest, message: "\(path) stays on \(page), see \(path).canContinue")
                    }
                }
            }
        }

        /// Values for the open Meter Replacement sheet; registers by name, readings as typed.
        struct SwapInput: Decodable, Sendable {
            /// `afterCurrent` or `cameBefore`.
            var position: String?
            var date: String?
            var serialNumber: String?
            var integerDigits: Int?
            var fractionDigits: Int?
            /// The entered meter's display unit: `kilowattHour` or `megawattHour`.
            var displayUnit: String?
            var removal: [String: String]?
            var installation: [String: String]?
            /// The page to go to: `when`, `oldMeter` or `newMeter`.
            var step: String?
        }

        @MainActor
        private static func sendToSwap(_ store: StoreOf<AppFeature>, _ action: MeterSwapFeature.Action) throws {
            guard store.meters.destination?.detail?.swap != nil else {
                throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet is open, send meters.swap first")
            }
            try sendToDetail(store, .swap(.presented(action)))
        }

        @MainActor
        private static func sendToInboxReplacement(_ store: StoreOf<AppFeature>, _ action: MeterSwapFeature.Action) {
            store.send(.inbox(.destination(.presented(.replacement(action)))))
        }

        @MainActor
        private static func sendToImportReplacement(_ store: StoreOf<AppFeature>, _ action: MeterSwapFeature.Action) {
            store.send(.settings(.legacyImport(.destination(.presented(.report(.replacement(.presented(action))))))))
        }

        /// Opens the entry `index` of a Meter Replacement sheet's `entries`, as a tap on its row does.
        @MainActor
        private static func openSwapEntry(
            _ index: Int,
            in sheet: MeterSwapFeature.State?,
            missing: String,
            send: (MeterSwapFeature.Action) throws -> Void
        ) throws {
            guard let sheet else { throw InspectorError(code: .badRequest, message: missing) }
            try requireFirstStep(sheet)
            let entries = sheet.listedEntries
            guard entries.indices.contains(index) else { throw indexError(index, count: entries.count) }
            try send(.binding(.set(\.path, [.entry(entries[index].id)])))
        }

        /// The history and "Found on Photos" are on the first step only.
        private static func requireFirstStep(_ sheet: MeterSwapFeature.State) throws {
            guard sheet.step == .when else {
                throw InspectorError(code: .badRequest, message: "the sheet shows \(sheet.step), not the first step; set its step to when first")
            }
        }

        /// Goes back from the page on top of a Meter Replacement sheet's first step, an entry or the
        /// meters found on photos, as Back does.
        @MainActor
        private static func closeSwapPage(in sheet: MeterSwapFeature.State?, missing: String, send: (MeterSwapFeature.Action) throws -> Void) throws {
            guard let sheet else { throw InspectorError(code: .badRequest, message: missing) }
            guard !sheet.path.isEmpty else {
                throw InspectorError(code: .badRequest, message: "no page is open over the first step")
            }
            try send(.binding(.set(\.path, Array(sheet.path.dropLast()))))
        }

        /// Taps the row that shows every entry of a side, `before` or `after` the replacement.
        @MainActor
        private static func expandSwapSide(
            _ side: String,
            in sheet: MeterSwapFeature.State?,
            missing: String,
            send: (MeterSwapFeature.Action) throws -> Void
        ) throws {
            guard sheet != nil else { throw InspectorError(code: .badRequest, message: missing) }
            guard let parsed = MeterSwapFeature.Side(rawValue: side) else {
                throw InspectorError(code: .badRequest, message: "side is before or after")
            }
            try send(.showAllEntriesTapped(parsed))
        }

        /// Taps "Found on Photos", which the first step shows only while the review has questions.
        @MainActor
        private static func openFoundMeters(in sheet: MeterSwapFeature.State?, missing: String, send: (MeterSwapFeature.Action) throws -> Void) throws {
            guard let sheet else { throw InspectorError(code: .badRequest, message: missing) }
            try requireFirstStep(sheet)
            guard !sheet.suggestions.isEmpty else {
                throw InspectorError(code: .badRequest, message: "no meters were found on photos, so the sheet shows no such row")
            }
            try send(.binding(.set(\.path, [.foundMeters])))
        }

        @MainActor
        private static func sendToDetail(_ store: StoreOf<AppFeature>, _ action: MeterDetailFeature.Action) throws {
            guard store.meters.destination?.detail != nil else {
                throw InspectorError(code: .badRequest, message: "no meter detail is open, send meters.open first")
            }
            store.send(.meters(.destination(.presented(.detail(action)))))
        }

        @MainActor
        private static func sendToEditForm(_ store: StoreOf<AppFeature>, _ action: MeterFormFeature.Action) throws {
            guard store.meters.destination?.detail?.edit != nil else {
                throw InspectorError(code: .badRequest, message: "no Edit Meter form is open, send meters.edit first")
            }
            try sendToDetail(store, .edit(.presented(action)))
        }

        @MainActor
        private static func sendToEditedReading(_ store: StoreOf<AppFeature>, _ action: ManualReadingFeature.Action) throws {
            guard store.meters.destination?.detail?.manualReading?.readingID != nil else {
                throw InspectorError(code: .badRequest, message: "no Edit Reading sheet is open, send meters.editReading first")
            }
            try sendToDetail(store, .manualReading(.presented(action)))
        }

        @MainActor
        private static func sendToTariffForm(_ store: StoreOf<AppFeature>, _ action: TariffFormFeature.Action) throws {
            guard store.meters.destination?.detail?.tariffForm != nil else {
                throw InspectorError(code: .badRequest, message: "no tariff sheet is open, send meters.addTariff or meters.editTariff first")
            }
            try sendToDetail(store, .tariffForm(.presented(action)))
        }

        // MARK: Closing the Edit Reading sheet (#79)

        /// `meters.closeReading` leaves the Edit Reading sheet `meters.editReading` opened as its
        /// "Cancel" does, without saving; `--until '{"meters.detail":{"isEnterReadingOpen":false}}'`
        /// returns once the sheet is gone.
        @MainActor
        private static func registerEditReadingClose(_ store: StoreOf<AppFeature>) {
            shared.action("meters.closeReading") { @MainActor in
                try sendToEditedReading(store, .cancelButtonTapped)
            }
        }

        @MainActor
        private static func registerInbox(_ store: StoreOf<AppFeature>) {
            shared.state("inbox") { @MainActor in
                InboxSnapshot(store.inbox)
            }
            // A flagged suggestion opens the edit sheet instead, as a tap does.
            shared.action("inbox.confirm") { @MainActor (index: Int) in
                store.send(.inbox(.confirmButtonTapped(try cardID(store, index))))
            }
            shared.action("inbox.dismiss") { @MainActor (index: Int) in
                store.send(.inbox(.rejectButtonTapped(try cardID(store, index))))
            }
            shared.action("inbox.edit") { @MainActor (index: Int) in
                store.send(.inbox(.editButtonTapped(try cardID(store, index))))
            }
            // Taps the suggestion above the reading of the edit sheet `inbox.edit` opened.
            shared.action("inbox.takeSuggestion") { @MainActor (index: Int) in
                store.send(.inbox(.destination(.presented(.edit(.suggestionTapped(index))))))
            }
            // The "Report Recognition Error" button of the edit sheet `inbox.edit` opened.
            shared.action("inbox.reportRecognitionError") { @MainActor in
                store.send(.inbox(.destination(.presented(.edit(.reportRecognitionErrorButtonTapped)))))
            }
            shared.action("inbox.close") { @MainActor in
                try await Confirmation.close { store.inbox.inspectorAlert } close: {
                    store.send(.inbox(.destination(.dismiss)))
                }
            }
            shared.action("inbox.scan") { @MainActor in
                store.send(.inbox(.scanButtonTapped))
            }
            shared.action("inbox.cancelScan") { @MainActor in
                store.send(.inbox(.scanCancelButtonTapped))
            }
            // The search the system starts while charging, with a job that never expires.
            shared.action("inbox.scheduledSearch") { @MainActor in
                store.send(.inbox(.scheduledSearchStarted(.foreground)))
            }
            // Local identifiers, as if "Add Photos" had picked them.
            shared.action("inbox.addPhotos") { @MainActor (localIdentifiers: [String]) in
                store.send(.inbox(.photosPicked(localIdentifiers, fallbackMeterID: nil)))
            }
            registerRematch(store)
            registerReread(store)
            registerReplacementCards(store)
        }

        // The answers to the question `index` of `inbox.replacementCards`, and the sheets they open.
        @MainActor
        private static func registerReplacementCards(_ store: StoreOf<AppFeature>) {
            shared.action("inbox.recordReplacement") { @MainActor (index: Int) in
                store.send(.inbox(.replacementButtonTapped(try replacementCardID(store, index))))
            }
            shared.action("inbox.addAsAnotherMeter") { @MainActor (index: Int) in
                store.send(.inbox(.additionalMeterButtonTapped(try replacementCardID(store, index))))
            }
            shared.action("inbox.notMyMeter") { @MainActor (index: Int) in
                store.send(.inbox(.notMyMeterButtonTapped(try replacementCardID(store, index))))
            }
            // One of `inbox.serialNumberChoices`, or "" for "None of These".
            shared.action("inbox.chooseSerialNumber") { @MainActor (number: String) in
                let choices = store.inbox.destination?.serialNumberChoice.map(InboxSnapshot.serialNumbers) ?? []
                guard number.isEmpty || choices.isEmpty || choices.contains(number) else {
                    throw InspectorError(code: .badRequest, message: "\(number) is none of \(choices)")
                }
                try await Confirmation.answer(.serialNumber, opener: "inbox.recordReplacement") {
                    store.inbox.inspectorAlert
                } answer: {
                    store.send(.inbox(.destination(.presented(.serialNumberChoice(number.isEmpty ? .noneOfThese : .number(number))))))
                }
            }
            // Types into the sheet `inbox.recordReplacement` opened, like `meters.setSwap`.
            shared.action("inbox.setReplacement") { @MainActor (input: SwapInput) in
                let sheet = { store.inbox.destination?.replacement }
                guard sheet() != nil else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet is open, send inbox.recordReplacement first")
                }
                try apply(input, to: sheet, at: "inbox.replacement") { store.send(.inbox(.destination(.presented(.replacement($0))))) }
            }
            // A tap on the row `index` of `inbox.replacement.suggestions`.
            shared.action("inbox.chooseReplacementSuggestion") { @MainActor (index: Int) in
                guard let sheet = store.inbox.destination?.replacement else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet is open, send inbox.recordReplacement first")
                }
                guard sheet.suggestions.indices.contains(index) else { throw indexError(index, count: sheet.suggestions.count) }
                store.send(.inbox(.destination(.presented(.replacement(.suggestionTapped(sheet.suggestions[index].id))))))
            }
            // The first step's pages of that sheet, like `meters.openSwapEntry` and its siblings.
            let replacementMissing = "no Meter Replacement sheet is open, send inbox.recordReplacement first"
            shared.action("inbox.openReplacementEntry") { @MainActor (index: Int) in
                try openSwapEntry(index, in: store.inbox.destination?.replacement, missing: replacementMissing) { sendToInboxReplacement(store, $0) }
            }
            shared.action("inbox.closeReplacementEntry") { @MainActor in
                try closeSwapPage(in: store.inbox.destination?.replacement, missing: replacementMissing) { sendToInboxReplacement(store, $0) }
            }
            shared.action("inbox.expandReplacementSide") { @MainActor (side: String) in
                try expandSwapSide(side, in: store.inbox.destination?.replacement, missing: replacementMissing) { sendToInboxReplacement(store, $0) }
            }
            shared.action("inbox.openFoundMeters") { @MainActor in
                try openFoundMeters(in: store.inbox.destination?.replacement, missing: replacementMissing) { sendToInboxReplacement(store, $0) }
            }
            shared.action("inbox.saveAdditionalMeter") { @MainActor in
                guard store.inbox.destination?.additionalMeter?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "no Add Meter form can be saved, see inbox.additionalMeter")
                }
                store.send(.inbox(.destination(.presented(.additionalMeter(.saveButtonTapped)))))
            }
            shared.action("inbox.saveReplacement") { @MainActor in
                guard store.inbox.destination?.replacement?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet can be saved, see inbox.replacement")
                }
                store.send(.inbox(.destination(.presented(.replacement(.saveButtonTapped)))))
            }
        }

        @MainActor
        private static func replacementCardID(_ store: StoreOf<AppFeature>, _ index: Int) throws -> InboxRequest.ReplacementCard.ID {
            let cards = store.inbox.inbox.replacementCards
            guard cards.indices.contains(index) else { throw indexError(index, count: cards.count) }
            return cards[index].id
        }

        // A reference photo added anywhere starts a re-match by itself; `inbox.rematch` compares
        // the cached photos with every reference photo.
        @MainActor
        private static func registerRematch(_ store: StoreOf<AppFeature>) {
            struct RematchSnapshot: Encodable, Sendable {
                let isRunning: Bool
                /// Reference photos added during the running re-match; the next one compares with them.
                let pendingReferences: Int
            }
            shared.state("rematch") { @MainActor in
                RematchSnapshot(isRunning: store.inbox.isRematching, pendingReferences: store.inbox.pendingRematch.count)
            }
            shared.action("inbox.rematch") { @MainActor in
                store.send(.inbox(.rematchRequested))
            }
        }

        // A changed reading starts a re-read of its device by itself, after a 2 s pause; `inbox.reread`
        // reads every device with open suggestions right away.
        @MainActor
        private static func registerReread(_ store: StoreOf<AppFeature>) {
            struct RereadSnapshot: Encodable, Sendable {
                let isRunning: Bool
                /// Devices whose readings changed since the running re-read started; the next one reads them.
                let pendingDevices: Int
                /// The next time the app becomes active, every open suggestion is read again.
                let afterScheduledSearch: Bool
            }
            shared.state("reread") { @MainActor in
                RereadSnapshot(
                    isRunning: store.inbox.isRereading,
                    pendingDevices: store.inbox.pendingReread.count,
                    afterScheduledSearch: store.inbox.rereadAfterScheduledSearch
                )
            }
            shared.action("inbox.reread") { @MainActor in
                store.send(.inbox(.rereadRequested))
            }
        }

        // Each payload is read against the state shown: a meter's `index` in `meters`, a year, the
        // month (1–12) of the shown year, the day of the shown month. In the costs mode the year
        // and month are the ones `costs` shows.
        @MainActor
        private static func registerStatistics(_ store: StoreOf<AppFeature>) {
            shared.state("statistics") { @MainActor in
                StatisticsSnapshot(store.statistics)
            }
            // `consumption` or `costs`.
            shared.action("statistics.selectMode") { @MainActor (mode: String) in
                guard let mode = StatisticsFeature.Mode(rawValue: mode) else {
                    let known = StatisticsFeature.Mode.allCases.map(\.rawValue).joined(separator: ", ")
                    throw InspectorError(code: .badRequest, message: "unknown mode \(mode), use one of \(known)")
                }
                store.send(.statistics(.modeSelected(mode)))
            }
            shared.action("statistics.selectMeter") { @MainActor (index: Int) in
                let statistics = store.statistics.statistics
                guard statistics.indices.contains(index) else { throw indexError(index, count: statistics.count) }
                store.send(.statistics(.meterSelected(statistics[index].id)))
            }
            shared.action("statistics.selectYear") { @MainActor (year: Int) in
                store.send(.statistics(.yearSelected(year)))
            }
            shared.action("statistics.selectMonth") { @MainActor (month: Int) in
                let state = store.statistics
                let shownYear = state.mode == .costs ? state.costYear : state.year
                guard let year = shownYear, let date = state.calendar.date(from: DateComponents(year: year, month: month)) else {
                    throw InspectorError(code: .badRequest, message: "no year shown or month \(month) invalid")
                }
                store.send(.statistics(.monthSelected(date)))
            }
            shared.action("statistics.selectDay") { @MainActor (day: Int) in
                let state = store.statistics
                guard let month = state.month, let date = state.calendar.date(byAdding: .day, value: day - 1, to: month) else {
                    throw InspectorError(code: .badRequest, message: "no month shown")
                }
                store.send(.statistics(.daySelected(date)))
            }
            shared.action("statistics.editReading") { @MainActor (index: Int) in
                let readings = store.statistics.monthReadings
                guard readings.indices.contains(index) else { throw indexError(index, count: readings.count) }
                store.send(.statistics(.readingTapped(readings[index].id)))
            }
            shared.action("statistics.closeReading") { @MainActor in
                store.send(.statistics(.manualReading(.dismiss)))
            }
            shared.action("statistics.addTariff") { @MainActor in
                // Only where the costs mode shows the button.
                guard store.statistics.costMeters.isEmpty else {
                    throw InspectorError(code: .badRequest, message: "a meter has a tariff, the costs mode shows no Add Tariff")
                }
                guard store.statistics.tariffMeter != nil else {
                    throw InspectorError(code: .badRequest, message: "every meter is archived")
                }
                store.send(.statistics(.addTariffButtonTapped))
            }
        }

        // `settings.legacyImport.previousVersion` is read when the import area appears, so open it
        // with `settings.openImport` before `settings.importContainer` or
        // `settings.importAutomaticBackup`.
        @MainActor
        private static func registerSettings(_ store: StoreOf<AppFeature>) {
            shared.state("settings") { @MainActor in
                SettingsSnapshot(store.settings)
            }
            // Pushes the import area, as a tap on "Import" does; `settings.closeImportArea` goes back.
            shared.action("settings.openImport") { @MainActor in
                store.send(.settings(.binding(.set(\.path, [.legacyImport]))))
            }
            shared.action("settings.closeImportArea") { @MainActor in
                store.send(.settings(.binding(.set(\.path, []))))
            }
            // Opens the confirmation for the previous version's database; nothing is imported until
            // `settings.confirmImport`.
            shared.action("settings.importContainer") { @MainActor in
                store.send(.settings(.legacyImport(.databaseImportButtonTapped)))
                guard store.settings.legacyImport.destination?.alert != nil else {
                    throw InspectorError(code: .badRequest, message: "no confirmation opened: nothing found in settings.legacyImport.previousVersion.store (send settings.openImport first), or an import runs")
                }
            }
            // Opens the confirmation for the newest automatic backup of the previous version.
            shared.action("settings.importAutomaticBackup") { @MainActor in
                store.send(.settings(.legacyImport(.automaticBackupImportButtonTapped)))
                guard store.settings.legacyImport.destination?.alert != nil else {
                    throw InspectorError(code: .badRequest, message: "no confirmation opened: nothing found in settings.legacyImport.previousVersion.automaticBackups (send settings.openImport first), or an import runs")
                }
            }
            // Taps the open confirmation's "Import", whichever of the two it is.
            shared.action("settings.confirmImport") { @MainActor in
                let confirmed = { () -> LegacyImportFeature.Action.Alert? in
                    store.settings.legacyImport.destination?.alert?.buttons.lazy.compactMap(\.action.action).first {
                        if case .importConfirmed = $0 { true } else { false }
                    }
                }
                try await Confirmation.answer(.import, opener: "settings.importContainer", hint: "or settings.importAutomaticBackup") {
                    store.settings.legacyImport.inspectorAlert
                } answer: {
                    guard let confirmation = confirmed() else {
                        throw InspectorError(code: .badRequest, message: "the import confirmation has no Import button")
                    }
                    store.send(.settings(.legacyImport(.destination(.presented(.alert(confirmation))))))
                }
            }
            // Turns "Only Add Tariffs" on or off; every import started afterwards follows it.
            shared.action("settings.importOnlyTariffs") { @MainActor (onlyTariffs: Bool) in
                store.send(.settings(.legacyImport(.binding(.set(\.onlyTariffs, onlyTariffs)))))
            }
            // A path inside the app's sandbox, handed over as if the file importer had picked it.
            shared.action("settings.importFile") { @MainActor (path: String) in
                store.send(.settings(.legacyImport(.fileImporterCompleted(.success(URL(filePath: path))))))
            }
            // Closes the confirmation, the failure alert or the report, whichever is open.
            shared.action("settings.closeImport") { @MainActor in
                try await Confirmation.close { store.settings.legacyImport.inspectorAlert } close: {
                    store.send(.settings(.legacyImport(.destination(.dismiss))))
                }
            }
            // Opens "Record Meter Replacement" over the report for an `index` of
            // `settings.legacyImport.report.possibleMeterReplacements`, as a tap on the row does;
            // `settings.saveReplacement` saves it, `settings.closeReplacement` closes it.
            shared.action("settings.recordReplacement") { @MainActor (index: Int) in
                guard let swaps = store.settings.legacyImport.destination?.report?.report.possibleDeviceSwaps else {
                    throw InspectorError(code: .badRequest, message: "no import report is open")
                }
                guard swaps.indices.contains(index) else { throw indexError(index, count: swaps.count) }
                store.send(.settings(.legacyImport(.destination(.presented(.report(.possibleReplacementTapped(swaps[index])))))))
            }
            // Types into the sheet `settings.recordReplacement` opened, like `meters.setSwap`.
            shared.action("settings.setReplacement") { @MainActor (input: SwapInput) in
                let sheet = { store.settings.legacyImport.destination?.report?.replacement }
                guard sheet() != nil else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet is open, send settings.recordReplacement first")
                }
                try apply(input, to: sheet, at: "settings.legacyImport.report.replacement") {
                    store.send(.settings(.legacyImport(.destination(.presented(.report(.replacement(.presented($0))))))))
                }
            }
            shared.action("settings.saveReplacement") { @MainActor in
                guard store.settings.legacyImport.destination?.report?.replacement?.canSave == true else {
                    throw InspectorError(code: .badRequest, message: "no Meter Replacement sheet can be saved, see settings.legacyImport.report.replacement")
                }
                store.send(.settings(.legacyImport(.destination(.presented(.report(.replacement(.presented(.saveButtonTapped))))))))
            }
            shared.action("settings.closeReplacement") { @MainActor in
                store.send(.settings(.legacyImport(.destination(.presented(.report(.replacement(.dismiss)))))))
            }
            // The first step's pages of that sheet, like `meters.openSwapEntry` and its siblings.
            let replacementMissing = "no Meter Replacement sheet is open, send settings.recordReplacement first"
            shared.action("settings.openReplacementEntry") { @MainActor (index: Int) in
                try openSwapEntry(index, in: store.settings.legacyImport.destination?.report?.replacement, missing: replacementMissing) {
                    sendToImportReplacement(store, $0)
                }
            }
            shared.action("settings.closeReplacementEntry") { @MainActor in
                try closeSwapPage(in: store.settings.legacyImport.destination?.report?.replacement, missing: replacementMissing) {
                    sendToImportReplacement(store, $0)
                }
            }
            shared.action("settings.expandReplacementSide") { @MainActor (side: String) in
                try expandSwapSide(side, in: store.settings.legacyImport.destination?.report?.replacement, missing: replacementMissing) {
                    sendToImportReplacement(store, $0)
                }
            }
            shared.action("settings.openFoundMeters") { @MainActor in
                try openFoundMeters(in: store.settings.legacyImport.destination?.report?.replacement, missing: replacementMissing) {
                    sendToImportReplacement(store, $0)
                }
            }
            // Writes the backup to a temporary file, whose path `settings.backup.file` shows, and
            // opens the system's picker for where it goes, as a tap does.
            shared.action("settings.createBackup") { @MainActor in
                store.send(.settings(.backup(.createButtonTapped)))
            }
            // Writes the ZIP archive to a temporary file, whose path `settings.backup.file` shows,
            // and opens the system's picker for where it goes, as a tap does.
            shared.action("settings.exportArchive") { @MainActor in
                store.send(.settings(.backup(.exportArchiveButtonTapped)))
            }
            // A path inside the app's sandbox, handed over as if the file importer had picked it.
            shared.action("settings.importBackup") { @MainActor (path: String) in
                store.send(.settings(.backup(.fileImporterCompleted(.success(URL(filePath: path))))))
            }
            // Closes the failure alert or the report, whichever is open.
            shared.action("settings.closeBackup") { @MainActor in
                try await Confirmation.close { OpenAlert(store.settings.backup.destination?.alert) } close: {
                    store.send(.settings(.backup(.destination(.dismiss))))
                }
            }
            // Builds the report, then opens the mail composer, or the share sheet without a mail account.
            shared.action("settings.contactSupport") { @MainActor in
                store.send(.settings(.contactSupportButtonTapped))
            }
            // Opens "Delete All Data?", as a tap on the row does.
            shared.action("settings.deleteAllData") { @MainActor in
                store.send(.settings(.deleteAllDataButtonTapped))
            }
            shared.action("settings.confirmDeleteAllData") { @MainActor in
                try await Confirmation.answer(.deleteAllData, opener: "settings.deleteAllData") {
                    store.settings.inspectorAlert
                } answer: {
                    store.send(.settings(.destination(.presented(.confirmDeleteAllData(.delete)))))
                }
            }
            // Closes the settings screen's alert or the Delete All Data confirmation.
            shared.action("settings.closeAlert") { @MainActor in
                try await Confirmation.close { store.settings.inspectorAlert } close: {
                    store.send(.settings(.destination(.dismiss)))
                }
            }
            registerSync(store)
        }

        // The sync screen reads the account when it appears, so open it with `settings.openSync`
        // before `settings.setSync true`, which needs `settings.sync.accountStatus == "available"`.
        @MainActor
        private static func registerSync(_ store: StoreOf<AppFeature>) {
            shared.action("settings.openSync") { @MainActor in
                store.send(.settings(.binding(.set(\.path, [.cloudSync]))))
            }
            shared.action("settings.closeSync") { @MainActor in
                store.send(.settings(.binding(.set(\.path, []))))
            }
            // Flips the switch; `true` starts the engine, `false` stops it.
            shared.action("settings.setSync") { @MainActor (isEnabled: Bool) in
                let sync = store.settings.cloudSync
                guard !isEnabled || sync.canToggle else {
                    let status = sync.accountStatus?.rawValue ?? "not read yet, send settings.openSync first"
                    throw InspectorError(code: .badRequest, message: "sync cannot be turned on: settings.sync.accountStatus is \(status), or the engine is starting")
                }
                store.send(.settings(.cloudSync(.syncToggled(isEnabled))))
            }
            shared.action("settings.syncNow") { @MainActor in
                store.send(.settings(.cloudSync(.syncNowButtonTapped)))
            }
            shared.action("settings.refreshSyncStatus") { @MainActor in
                store.send(.settings(.cloudSync(.refreshStatus)))
            }
            shared.action("settings.closeSyncAlert") { @MainActor in
                try await Confirmation.close { OpenAlert(store.settings.cloudSync.alert) } close: {
                    store.send(.settings(.cloudSync(.alert(.dismiss))))
                }
            }
        }

        @MainActor
        private static func cardID(_ store: StoreOf<AppFeature>, _ index: Int) throws -> PhotoCandidate.ID {
            let cards = store.inbox.inbox.cards
            guard cards.indices.contains(index) else { throw indexError(index, count: cards.count) }
            return cards[index].id
        }

        private static func indexError(_ index: Int, count: Int) -> InspectorError {
            InspectorError(code: .badRequest, message: "index \(index) out of range 0..<\(count)")
        }
    }

    // MARK: - Rollback

    extension DebugInspector {
        /// Puts back what saving a test reading changed besides the reading itself: a route reads
        /// `app.reviewPrompt` before the run and sends its values here after deleting the reading.
        /// No screen sets these counters, so the actions exist only for the rollback.
        @MainActor
        fileprivate static func registerRollback() {
            shared.action("app.setEnteredReadings") { @MainActor (value: Int) in
                guard value >= 0 else {
                    throw InspectorError(code: .badRequest, message: "enteredReadings counts saves and cannot be \(value)")
                }
                @Shared(.enteredReadings) var entered
                $entered.withLock { $0 = value }
            }
            // `null` clears it, as on a device that never asked for a review.
            shared.action("app.setReviewRequestedVersion", schema: .optional(of: .string)) { @MainActor (version: String?) in
                @Shared(.reviewRequestedVersion) var requestedVersion
                $requestedVersion.withLock { $0 = version }
            }
        }
    }

    private struct AppSnapshot: Encodable, Sendable {
        let tab: AppFeature.Tab
        let reviewPrompt: ReviewPromptSnapshot
        /// `nil` while the introduction is closed.
        let intro: IntroSnapshot?
    }

    private struct ReviewPromptSnapshot: Encodable, Sendable {
        let enteredReadings: Int
        let requestedVersion: String?
    }

    private struct IntroSnapshot: Encodable, Sendable {
        let page: String
        let meterNames: [String]
        let isAddingMeter: Bool
        let previousVersionFound: Bool

        init(_ state: IntroFeature.State) {
            page = state.page.rawValue
            meterNames = state.meterNames
            isAddingMeter = state.addMeter != nil
            previousVersionFound = state.previousVersionFound
        }
    }

    private struct MetersSnapshot: Encodable, Sendable {
        struct Row: Encodable, Sendable {
            let index: Int
            let id: String
            let name: String
            let kind: String
            /// Listed under "Archived" at the end.
            let isArchived: Bool
            let registers: [RegisterSnapshot]
        }

        struct RegisterSnapshot: Encodable, Sendable {
            let name: String
            /// In the stored unit (Wh or liters), not the display's kWh, MWh or m³.
            let latestStoredValue: Int?
            let latestReadAt: String?
        }

        struct Detail: Encodable, Sendable {
            let meterID: String
            let name: String?
            let serialNumbers: [String]
            let readingsPerRegister: [String: Int]
            let isEnterReadingOpen: Bool
            /// Newest first, every reading, also those a collapsed list hides; `meters.editReading`
            /// takes an `index` of this list.
            let readings: [ReadingSnapshot]
            /// Registers, by name, whose list shows every reading rather than the latest four.
            let expandedRegisters: [String]
            /// The reading the open Edit Reading sheet corrects.
            let editedReadingID: String?
            /// The open Edit Reading sheet shows the reading's photo.
            let editedReadingHasPhoto: Bool
            /// The open Edit Reading sheet offers "Return to Review": its reading came from a library photo.
            let editedReadingCanReturnToReview: Bool
            let edit: EditForm?
            /// Newest first; `meters.editTariff` takes an `index` of this list.
            let tariffs: [TariffSnapshot]
            /// The open tariff sheet.
            let tariffForm: TariffFormSnapshot?
            /// Oldest installation last, as the detail lists them.
            let devices: [DeviceSnapshot]
            /// Readings of the current device below the one before; `meters.recordFallingReading`
            /// and `meters.correctFallingReading` take an `index` of this list.
            let fallingReadings: [FallingReadingSnapshot]
            /// The open Meter Replacement sheet.
            let swap: SwapSnapshot?
            /// The open device sheet.
            let deviceSheet: DeviceSheetSnapshot?
            /// Other meters of the same type, by name; "Replaces Another Meter…" shows for them.
            let mergeableMeters: [String]
            /// The open Replaced Meter sheet.
            let merge: MergeSnapshot?
        }

        struct DeviceSnapshot: Encodable, Sendable {
            /// `meters.openDevice` takes this.
            let index: Int
            let id: String
            let serialNumber: String?
            let integerDigits: Int
            let fractionDigits: Int
            /// `kilowattHour` or `megawattHour`; a meter counting liters ignores it.
            let displayUnit: String
            let installedAt: String
            let removedAt: String?
        }

        /// The device sheet, with what was typed.
        struct DeviceSheetSnapshot: Encodable, Sendable {
            let deviceID: String
            let serialNumber: String
            let barcode: String
            let integerDigits: Int
            let fractionDigits: Int
            /// The picker's `kilowattHour` or `megawattHour`; `nil` while it is hidden, for a meter counting liters.
            let displayUnit: String?
            let installedAt: String
            /// `nil` for the device on the wall.
            let removedAt: String?
            let canSave: Bool
            let canKeepAsSeparateMeter: Bool
            let confirmation: ConfirmationSnapshot?
            /// The title of the alert over the sheet, such as "Date Not Possible" for a refused date.
            let alert: String?
            let isSaving: Bool
            /// The stored reference photos.
            let referencePhotos: Int
            /// Photos picked in the sheet, stored as references on save.
            let newPhotos: Int
        }

        /// The Replaced Meter sheet.
        struct MergeSnapshot: Encodable, Sendable {
            struct Candidate: Encodable, Sendable {
                /// `meters.setMerge` takes this as `meter`.
                let index: Int
                let id: String
                let name: String
                let registers: [String]
            }

            let meters: [Candidate]
            let selectedMeter: String?
            /// Each register of the chosen meter, by name, to this meter's register it goes to;
            /// `nil` for a new register.
            let registers: [String: String?]
            let canSave: Bool
            let confirmation: ConfirmationSnapshot?
            let isSaving: Bool
            /// The title of the alert over the sheet, such as "Saving failed".
            let alert: String?
        }

        /// The Meter Replacement sheet, with what was typed, by register name.
        struct SwapSnapshot: Encodable, Sendable {
            /// `afterCurrent` or `cameBefore`.
            let position: String
            let date: String
            let serialNumber: String
            let integerDigits: Int
            let fractionDigits: Int
            /// The entered meter's display unit; `null` while the picker is hidden for a meter counting liters.
            let displayUnit: String?
            let removal: [String: String]
            let installation: [String: String]
            /// What saving moves to the entered device.
            let movesReadings: Int
            let movesPhotos: Int
            let movesSuggestions: Int
            /// The page shown: `when`, `oldMeter` or `newMeter`; Save sits on `lastStep`, Next on the others.
            let step: String
            let lastStep: String
            let canContinue: Bool
            let canSave: Bool
            /// The review's questions about this meter, for `meters.chooseSwapSuggestion`.
            let suggestions: [FoundMeterSnapshot]
            /// The index of the question the sheet answers.
            let selectedSuggestion: Int?
            let isPreparingSuggestion: Bool
            /// The numbers "Use Text from Photo" offers.
            let numberChoices: [String]
            /// The first step's history: the entries of the device the date falls into, oldest first,
            /// with or without a side folded away; `meters.openSwapEntry` takes an `index` of it.
            let entries: [SwapEntrySnapshot]
            /// `before` or `after` for a side that shows every entry.
            let expandedSides: [String]
            /// The dates of the entries next to the replacement, whose photos the cards show.
            let boundary: SwapBoundarySnapshot
            /// The `index` of the entry whose page is on top, `nil` without one.
            let openEntry: Int?
            /// The page "Found on Photos" pushes is on top.
            let isFoundMetersOpen: Bool
            /// The sentence under the step bar, `nil` without one.
            let hint: SwapHintSnapshot?
        }

        /// A reading instant or an open suggestion in the replacement's history.
        struct SwapEntrySnapshot: Encodable, Sendable {
            let index: Int
            /// `reading` or `suggestion`.
            let kind: String
            let date: String
            /// In the smallest unit, by register name; "" for a value whose register nobody could tell.
            let values: [String: Int]
            /// `before` or `after` the replacement.
            let side: String
            let hasPhoto: Bool
        }

        struct SwapBoundarySnapshot: Encodable, Sendable {
            let before: String?
            let after: String?
        }

        /// Why the sheet opened: `photos` for the review's question, `falling` for a falling reading.
        struct SwapHintSnapshot: Encodable, Sendable {
            let kind: String
            /// The question's photos and number, and whether they show the meter before.
            let photos: Int?
            let serialNumber: String?
            let isPreviousMeter: Bool?
            /// The falling reading's date.
            let date: String?
        }

        /// A number found on photos, as the sheets entering a meter offer it.
        struct FoundMeterSnapshot: Encodable, Sendable {
            let index: Int
            let id: String
            /// `nil` when the photos show several numbers, or none legible (`showsNoNumber`).
            let number: String?
            let showsNoNumber: Bool
            /// The meter the photos look like.
            let meter: String
            let photos: Int
            /// The oldest photo's.
            let capturedAt: String
            let isPreviousMeter: Bool
            let hasPhoto: Bool

            static func list(_ cards: [InboxRequest.ReplacementCard], photos: [InboxRequest.ReplacementCard.ID: Data]) -> [Self] {
                cards.enumerated().map { index, card in
                    Self(
                        index: index,
                        id: card.id.uuidString,
                        number: card.serialNumber,
                        showsNoNumber: card.showsNoNumber,
                        meter: card.meter.name,
                        photos: card.candidates.count,
                        capturedAt: card.earliest.capturedAt.iso8601,
                        isPreviousMeter: card.isPreviousMeter,
                        hasPhoto: photos[card.id] != nil
                    )
                }
            }
        }

        struct TariffSnapshot: Encodable, Sendable {
            let index: Int
            let id: String
            /// `nil` for a tariff that applies from the beginning.
            let validFrom: String?
            /// Every amount is in millionths of the currency unit, as stored.
            let baseFeePerMonth: Int
            /// Per kWh or m³, by register name.
            let prices: [String: Int]
        }

        /// The tariff sheet, with what was typed.
        struct TariffFormSnapshot: Encodable, Sendable {
            /// Edits a stored tariff; `false` while it adds one.
            let isEditing: Bool
            let hasStart: Bool
            let validFrom: String
            let baseFee: String
            /// By register name.
            let prices: [String: String]
            /// What `prices` are per, the current device's unit: "kWh", "MWh" or "m³"; `nil` without registers.
            let priceUnit: String?
            /// The register names whose "Feed-in Credit" switch is on.
            let feedIn: [String]
            let canSave: Bool
        }

        struct FallingReadingSnapshot: Encodable, Sendable {
            struct Neighbour: Encodable, Sendable {
                let id: String
                let value: Int
                let readAt: String
                /// The fall from the reading before, negative, in the smallest unit.
                let fall: Int?
                /// The consumption per day since the reading before, in the smallest unit.
                let perDay: Int?
            }

            let index: Int
            let id: String
            let register: String?
            let value: Int
            let readAt: String
            /// `replacement`, `typo` or `undecided`, which button the detail offers first.
            let verdict: String
            /// For a typo: the value the readings around it suggest.
            let expected: Int?
            /// Up to two readings before and after it, oldest first, the reading itself included.
            let neighbours: [Neighbour]
        }

        struct ReadingSnapshot: Encodable, Sendable {
            let index: Int
            let id: String
            let register: String?
            /// In the stored unit (Wh or liters), not the display's kWh, MWh or m³:
            /// `typedValueStored` of the reading sheet that saved it.
            let storedValue: Int
            let readAt: String
            let source: String
        }

        /// The Edit Meter sheet.
        struct EditForm: Encodable, Sendable {
            struct Register: Encodable, Sendable {
                let name: String
                /// Stored readings; `nil` for a register added in the sheet.
                let readings: Int?
            }

            let name: String
            let kind: String
            let selectableKinds: [String]
            /// The button reads "Unarchive Meter" while true.
            let isArchived: Bool
            let serialNumber: String
            /// Barcode and display only while the form creates the device; a stored one has its own sheet.
            let barcode: String?
            let integerDigits: Int?
            let fractionDigits: Int?
            /// The created device's display unit; `null` while the picker is hidden.
            let displayUnit: String?
            let registers: [Register]
            /// A photo picked for the device the form creates.
            let hasNewPhoto: Bool
            let confirmation: ConfirmationSnapshot?
            /// While adding: the review's questions, for `meters.chooseFormSuggestion`.
            let suggestions: [FoundMeterSnapshot]
            let selectedSuggestion: Int?
            let isPreparingSuggestion: Bool
        }

        /// The banner asking to import the previous version's data again.
        struct ReimportBanner: Encodable, Sendable {
            let isVisible: Bool
            /// The revision of the last full import; `nil` before revisions were stored.
            let importRevision: Int?
            let dismissedRevision: Int?
            let previousVersionFound: Bool
            let hasImportedReadings: Bool

            init(_ state: ReimportBannerFeature.State) {
                isVisible = state.isVisible
                importRevision = state.importRevision
                dismissedRevision = state.dismissedRevision
                previousVersionFound = state.previousVersionFound
                hasImportedReadings = state.hasImportedReadings
            }
        }

        let rows: [Row]
        let isAddMeterOpen: Bool
        /// The form `meters.add` opened.
        let addForm: EditForm?
        let reimportBanner: ReimportBanner

        @MainActor
        init(_ state: MetersFeature.State) {
            reimportBanner = ReimportBanner(state.reimportBanner)
            rows = state.rows.enumerated().map { index, row in
                Row(
                    index: index,
                    id: row.id.uuidString,
                    name: row.meter.name,
                    kind: row.meter.kind.rawValue,
                    isArchived: row.meter.isArchived,
                    registers: row.registers.map {
                        RegisterSnapshot(name: $0.register.name, latestStoredValue: $0.latestReading?.value, latestReadAt: $0.latestReading?.readAt.iso8601)
                    }
                )
            }
            isAddMeterOpen = state.destination?.add != nil
            addForm = state.destination?.add.map(EditForm.init)
        }

        /// The detail `meters.open` opened, read under its own key `meters.detail`.
        @MainActor
        static func detail(_ state: MetersFeature.State) -> Detail? {
            state.destination?.detail.map { detail in
                Detail(
                    meterID: detail.meterID.uuidString,
                    name: detail.detail.meter?.name,
                    serialNumbers: detail.detail.devices.compactMap(\.serialNumber),
                    readingsPerRegister: Dictionary(
                        uniqueKeysWithValues: detail.detail.registers.map { register in
                            (register.name, detail.detail.readings.count { $0.registerID == register.id })
                        }
                    ),
                    isEnterReadingOpen: detail.manualReading != nil,
                    readings: detail.detail.readings.enumerated().map { index, reading in
                        ReadingSnapshot(
                            index: index,
                            id: reading.id.uuidString,
                            register: detail.detail.registers.first { $0.id == reading.registerID }?.name,
                            storedValue: reading.value,
                            readAt: reading.readAt.iso8601,
                            source: reading.source.rawValue
                        )
                    },
                    expandedRegisters: detail.detail.registers.filter { detail.expandedRegisters.contains($0.id) }.map(\.name),
                    editedReadingID: detail.manualReading?.readingID?.uuidString,
                    editedReadingHasPhoto: detail.manualReading?.photo != nil,
                    editedReadingCanReturnToReview: detail.manualReading?.photoCloudIdentifier != nil,
                    edit: detail.edit.map(EditForm.init),
                    tariffs: detail.detail.tariffs.enumerated().map { index, priced in
                        TariffSnapshot(index: index, priced, registers: detail.detail.registers)
                    },
                    tariffForm: detail.tariffForm.map(TariffFormSnapshot.init),
                    devices: detail.detail.devices.enumerated().map { index, device in
                        DeviceSnapshot(
                            index: index,
                            id: device.id.uuidString,
                            serialNumber: device.serialNumber,
                            integerDigits: device.integerDigits,
                            fractionDigits: device.fractionDigits,
                            displayUnit: device.displayUnit.rawValue,
                            installedAt: device.installedAt.iso8601,
                            removedAt: device.removedAt?.iso8601
                        )
                    },
                    fallingReadings: detail.detail.fallingReadings.enumerated().map { index, reading in
                        FallingReadingSnapshot(index: index, reading, in: detail.detail)
                    },
                    swap: detail.swap.map(SwapSnapshot.init),
                    deviceSheet: detail.device.map(DeviceSheetSnapshot.init),
                    mergeableMeters: detail.detail.mergeableMeters.map(\.name),
                    merge: detail.merge.map(MergeSnapshot.init)
                )
            }
        }
    }

    extension MetersSnapshot.FallingReadingSnapshot {
        init(index: Int, _ reading: Reading, in detail: MeterDetailRequest.Value) {
            self.index = index
            id = reading.id.uuidString
            register = detail.registers.first { $0.id == reading.registerID }?.name
            value = reading.value
            readAt = reading.readAt.iso8601
            switch DeviceSwap.judge(reading, among: detail.readings) {
            case .replacement:
                verdict = "replacement"
                expected = nil

            case let .typo(value):
                verdict = "typo"
                expected = value

            case .undecided:
                verdict = "undecided"
                expected = nil
            }
            neighbours = detail.surroundings(of: reading).map { surrounding in
                var fall: Int?
                var perDay: Int?
                switch surrounding.change {
                case let .fall(amount): fall = amount
                case let .perDay(amount): perDay = amount
                case nil: break
                }
                return Neighbour(
                    id: surrounding.id.uuidString,
                    value: surrounding.reading.value,
                    readAt: surrounding.reading.readAt.iso8601,
                    fall: fall,
                    perDay: perDay
                )
            }
        }
    }

    extension MetersSnapshot.DeviceSheetSnapshot {
        @MainActor
        init(_ sheet: DeviceFeature.State) {
            deviceID = sheet.device.id.uuidString
            serialNumber = sheet.serialNumber
            barcode = sheet.barcode
            integerDigits = sheet.integerDigits
            fractionDigits = sheet.fractionDigits
            displayUnit = sheet.showsDisplayUnit ? sheet.displayUnit.rawValue : nil
            installedAt = sheet.installedAt.iso8601
            removedAt = sheet.removedAt?.iso8601
            canSave = sheet.canSave
            canKeepAsSeparateMeter = sheet.canKeepAsSeparateMeter
            confirmation = ConfirmationSnapshot(sheet.inspectorAlert)
            alert = sheet.alert.map { String(state: $0.title) }
            isSaving = sheet.isSaving
            referencePhotos = sheet.referenceImages.count
            newPhotos = sheet.newPhotos.count
        }
    }

    extension MetersSnapshot.MergeSnapshot {
        @MainActor
        init(_ sheet: MeterMergeFeature.State) {
            meters = sheet.candidates.enumerated().map { index, candidate in
                Candidate(index: index, id: candidate.id.uuidString, name: candidate.meter.name, registers: candidate.registers.map(\.name))
            }
            selectedMeter = sheet.selectedMeterID.flatMap { sheet.candidates[id: $0]?.meter.name }
            registers = Dictionary(
                sheet.choices.map { choice in (choice.name, choice.target.flatMap { id in sheet.registers.first { $0.id == id }?.name }) },
                uniquingKeysWith: { first, _ in first }
            )
            canSave = sheet.canSave
            confirmation = ConfirmationSnapshot(sheet.inspectorAlert)
            isSaving = sheet.isSaving
            alert = sheet.alert.map { String(state: $0.title) }
        }
    }

    extension MetersSnapshot.TariffSnapshot {
        init(index: Int, _ priced: PricedTariff, registers: [Register]) {
            self.index = index
            id = priced.id.uuidString
            validFrom = priced.tariff.validFrom?.iso8601
            baseFeePerMonth = priced.tariff.baseFeePerMonth
            var prices: [String: Int] = [:]
            for price in priced.prices {
                guard let register = registers.first(where: { $0.id == price.registerID }), prices[register.name] == nil else { continue }
                prices[register.name] = price.pricePerUnit
            }
            self.prices = prices
        }
    }

    extension MetersSnapshot.TariffFormSnapshot {
        init(_ form: TariffFormFeature.State) {
            isEditing = form.tariffID != nil
            hasStart = form.hasStart
            validFrom = form.validFrom.iso8601
            baseFee = form.baseFee
            var prices: [String: String] = [:]
            for field in form.prices where prices[field.register.name] == nil {
                prices[field.register.name] = field.text
            }
            self.prices = prices
            priceUnit = form.prices.first?.scale.symbol
            feedIn = form.prices.filter(\.isFeedIn).map(\.register.name)
            canSave = form.canSave
        }
    }

    extension MetersSnapshot.EditForm {
        @MainActor
        init(_ form: MeterFormFeature.State) {
            name = form.name
            kind = form.kind.rawValue
            selectableKinds = form.selectableKinds.map(\.rawValue)
            isArchived = form.isArchived
            serialNumber = form.createsDevice ? form.serialNumber : form.existing?.serialNumber ?? ""
            barcode = form.createsDevice ? form.barcode : nil
            integerDigits = form.createsDevice ? form.integerDigits : nil
            fractionDigits = form.createsDevice ? form.fractionDigits : nil
            displayUnit = form.showsDisplayUnit ? form.displayUnit.rawValue : nil
            registers = form.registers.map { draft in
                Register(name: draft.name, readings: form.existing?.readingCounts[draft.id])
            }
            hasNewPhoto = form.photo != nil
            confirmation = ConfirmationSnapshot(form.inspectorAlert)
            suggestions = MetersSnapshot.FoundMeterSnapshot.list(form.suggestions, photos: form.suggestionPhotos)
            selectedSuggestion = form.suggestions.firstIndex { $0.id == form.selectedSuggestion }
            isPreparingSuggestion = form.preparingSuggestion != nil
        }
    }

    private struct InboxSnapshot: Encodable, Sendable {
        struct Card: Encodable, Sendable {
            let index: Int
            let id: String
            let meter: String?
            let tier: String
            let capturedAt: String
            let values: [Value]
            let canConfirmWithOneTap: Bool
            let hasPhoto: Bool
        }

        struct Value: Encodable, Sendable {
            let register: String?
            /// In the smallest unit (Wh or liters), as stored.
            let value: Int
            let plausibility: String
        }

        struct Scan: Encodable, Sendable {
            let status: String
            let processed: Int?
            let total: Int?
            let newCandidates: Int?
            let failedPhotos: Int?
            let message: String?
            var photosWithoutCaptureDate: Int?
            var photosAlreadyInReview: Int?
            var photosAlreadyRead: Int?
        }

        let access: String
        let scan: Scan
        /// Photos picked by hand, which run next to a search.
        let pick: Scan
        let pendingPicks: Int
        let cards: [Card]
        let openPerMeter: [String: Int]
        let isEditOpen: Bool
        /// The open edit sheet, `nil` while it is closed.
        let edit: Edit?
        /// Questions about a new meter, oldest photo first; the `inbox.recordReplacement`,
        /// `inbox.addAsAnotherMeter` and `inbox.notMyMeter` actions take an `index` of this list.
        let replacementCards: [MetersSnapshot.FoundMeterSnapshot]
        /// An answer is reading its question's photo for the sheet it opens.
        let isPreparingReplacement: Bool
        /// The numbers the open choice offers, for `inbox.chooseSerialNumber`; `nil` while it is closed.
        let serialNumberChoices: [String]?
        /// The Meter Replacement sheet `inbox.recordReplacement` opened.
        let replacement: MetersSnapshot.SwapSnapshot?
        /// The meter form `inbox.addAsAnotherMeter` opened.
        let additionalMeter: AdditionalMeter?

        struct AdditionalMeter: Encodable, Sendable {
            let kind: String
            let serialNumber: String
            let hasPhoto: Bool
        }

        static func serialNumbers(_ dialog: ConfirmationDialogState<InboxFeature.SerialNumberChoice>) -> [String] {
            dialog.buttons.compactMap { button in
                guard case let .number(number) = button.action.action else { return nil }
                return number
            }
        }

        struct Edit: Encodable, Sendable {
            let showsRecognitionFeedback: Bool
            let isPreparingFeedback: Bool
            /// What the sheet presents over itself: `mail`, `share` or `alert`.
            let feedback: String?
        }

        @MainActor
        init(_ state: InboxFeature.State) {
            access = state.access.name
            switch state.scan {
            case .idle:
                scan = Scan(status: "idle", processed: nil, total: nil, newCandidates: nil, failedPhotos: nil, message: nil)

            case let .running(progress):
                scan = Scan(status: "running", processed: progress?.processed, total: progress?.total, newCandidates: nil, failedPhotos: nil, message: nil)

            case let .finished(summary):
                scan = Scan(
                    status: "finished",
                    processed: summary.scannedPhotos,
                    total: summary.scannedPhotos,
                    newCandidates: summary.newCandidates,
                    failedPhotos: summary.failedPhotos,
                    message: nil,
                    photosWithoutCaptureDate: summary.photosWithoutCaptureDate
                )

            case let .interrupted(progress):
                scan = Scan(status: "interrupted", processed: progress?.processed, total: progress?.total, newCandidates: nil, failedPhotos: nil, message: nil)

            case .noAccess:
                scan = Scan(status: "noAccess", processed: nil, total: nil, newCandidates: nil, failedPhotos: nil, message: nil)

            case let .failed(message):
                scan = Scan(status: "failed", processed: nil, total: nil, newCandidates: nil, failedPhotos: nil, message: message)
            }
            switch state.pick {
            case .idle:
                pick = Scan(status: "idle", processed: nil, total: nil, newCandidates: nil, failedPhotos: nil, message: nil)

            case let .running(progress):
                pick = Scan(status: "running", processed: progress?.processed, total: progress?.total, newCandidates: nil, failedPhotos: nil, message: nil)

            case let .added(summary):
                pick = Scan(
                    status: "added",
                    processed: summary.scannedPhotos,
                    total: summary.scannedPhotos + summary.failedPhotos,
                    newCandidates: summary.newCandidates,
                    failedPhotos: summary.failedPhotos,
                    message: nil,
                    photosWithoutCaptureDate: summary.photosWithoutCaptureDate,
                    photosAlreadyInReview: summary.photosAlreadyInReview,
                    photosAlreadyRead: summary.photosAlreadyRead
                )

            case let .failed(message):
                pick = Scan(status: "failed", processed: nil, total: nil, newCandidates: nil, failedPhotos: nil, message: message)
            }
            pendingPicks = state.pendingPicks.count
            cards = state.inbox.cards.enumerated().map { index, card in
                Card(
                    index: index,
                    id: card.id.uuidString,
                    meter: card.meter?.name,
                    tier: card.candidate.tier.rawValue,
                    capturedAt: card.candidate.capturedAt.iso8601,
                    values: card.values.map {
                        Value(register: $0.register?.name, value: $0.value, plausibility: String(describing: $0.plausibility))
                    },
                    canConfirmWithOneTap: card.isConfirmableWithOneTap,
                    hasPhoto: state.photos[card.id] != nil
                )
            }
            openPerMeter = Dictionary(uniqueKeysWithValues: state.inbox.countsPerMeter.map { ($0.meter.name, $0.openCandidates) })
            isEditOpen = state.destination?.edit != nil
            edit = state.destination?.edit.map { edit in
                let feedback: String?
                switch edit.destination {
                case .alert: feedback = "alert"
                case .mail: feedback = "mail"
                case .share: feedback = "share"
                case nil: feedback = nil
                }
                return Edit(
                    showsRecognitionFeedback: edit.showsRecognitionFeedback,
                    isPreparingFeedback: edit.isPreparingFeedback,
                    feedback: feedback
                )
            }
            replacementCards = MetersSnapshot.FoundMeterSnapshot.list(state.inbox.replacementCards, photos: state.photos)
            isPreparingReplacement = state.preparingReplacement != nil
            serialNumberChoices = state.destination?.serialNumberChoice.map(Self.serialNumbers)
            replacement = state.destination?.replacement.map(MetersSnapshot.SwapSnapshot.init)
            additionalMeter = state.destination?.additionalMeter.map { form in
                AdditionalMeter(kind: form.kind.rawValue, serialNumber: form.serialNumber, hasPhoto: form.photo != nil)
            }
        }
    }

    extension MetersSnapshot.SwapSnapshot {
        init(_ swap: MeterSwapFeature.State) {
            self.init(
                position: swap.position.rawValue,
                date: swap.date.iso8601,
                serialNumber: swap.serialNumber,
                integerDigits: swap.integerDigits,
                fractionDigits: swap.fractionDigits,
                displayUnit: swap.showsDisplayUnit ? swap.displayUnit.rawValue : nil,
                removal: Dictionary(swap.removal.map { ($0.name, $0.text) }, uniquingKeysWith: { first, _ in first }),
                installation: Dictionary(swap.installation.map { ($0.name, $0.text) }, uniquingKeysWith: { first, _ in first }),
                movesReadings: swap.moves.readings,
                movesPhotos: swap.moves.photos,
                movesSuggestions: swap.moves.suggestions,
                step: "\(swap.step)",
                lastStep: "\(swap.lastStep)",
                canContinue: swap.canContinue,
                canSave: swap.canSave,
                suggestions: MetersSnapshot.FoundMeterSnapshot.list(swap.suggestions, photos: swap.suggestionPhotos),
                selectedSuggestion: swap.suggestions.firstIndex { $0.id == swap.prefill.suggestionID },
                isPreparingSuggestion: swap.preparingSuggestion != nil,
                numberChoices: swap.serialNumberSuggestions,
                entries: swap.listedEntries.enumerated().map { index, entry in
                    MetersSnapshot.SwapEntrySnapshot(
                        index: index,
                        kind: entry.kind.rawValue,
                        date: entry.date.iso8601,
                        values: Dictionary(swap.registerValues(of: entry).map { ($0.register?.name ?? "", $0.value) }) { first, _ in first },
                        side: entry.date < swap.date ? MeterSwapFeature.Side.before.rawValue : MeterSwapFeature.Side.after.rawValue,
                        hasPhoto: swap.entryPhotos[entry.id] != nil
                    )
                },
                expandedSides: swap.expandedSides.map(\.rawValue).sorted(),
                boundary: MetersSnapshot.SwapBoundarySnapshot(
                    before: swap.boundaryEntry(on: .before)?.date.iso8601,
                    after: swap.boundaryEntry(on: .after)?.date.iso8601
                ),
                openEntry: swap.openEntry.flatMap { id in swap.listedEntries.firstIndex { $0.id == id } },
                isFoundMetersOpen: swap.path.last == .foundMeters,
                hint: swap.hint.map(MetersSnapshot.SwapHintSnapshot.init)
            )
        }
    }

    extension MetersSnapshot.SwapHintSnapshot {
        init(_ hint: MeterSwapFeature.Hint) {
            switch hint {
            case let .photos(count, serialNumber, isPreviousMeter):
                self.init(kind: "photos", photos: count, serialNumber: serialNumber, isPreviousMeter: isPreviousMeter, date: nil)

            case let .falling(date):
                self.init(kind: "falling", photos: nil, serialNumber: nil, isPreviousMeter: nil, date: date.iso8601)
            }
        }
    }

    private struct StatisticsSnapshot: Encodable, Sendable {
        struct Series: Encodable, Sendable {
            let register: String
            /// Consumption in the smallest unit (Wh or liters) over the shown month and year.
            let monthTotal: Int
            let yearTotal: Int
        }

        struct MeterRow: Encodable, Sendable {
            let index: Int
            let name: String
            let hasConsumption: Bool
        }

        /// A span no device of the shown meter covers: its days have no consumption and no costs.
        struct Gap: Encodable, Sendable {
            let start: String
            let end: String
        }

        /// What the costs mode shows: each meter with a tariff, in millionths of the currency unit.
        struct CostsSnapshot: Encodable, Sendable {
            struct CostMeter: Encodable, Sendable {
                let name: String
                let monthTotal: Int
                let yearTotal: Int
            }

            let year: Int?
            let month: String?
            let meters: [CostMeter]
            /// The meter whose tariff form `statistics.addTariff` opens; `nil` while every meter is archived.
            let tariffMeter: String?
        }

        /// `consumption` or `costs`.
        let mode: String
        let costs: CostsSnapshot
        let meters: [MeterRow]
        let meter: String?
        let years: [Int]
        let year: Int?
        let month: String?
        let day: String?
        let deviceSwaps: [String]
        let gaps: [Gap]
        let series: [Series]
        /// The shown month's readings, newest first; `statistics.editReading` takes an `index` of this list.
        let readings: [MetersSnapshot.ReadingSnapshot]
        /// The reading the open Edit Reading sheet corrects.
        let editedReadingID: String?

        @MainActor
        init(_ state: StatisticsFeature.State) {
            mode = state.mode.rawValue
            costs = CostsSnapshot(
                year: state.costYear,
                month: state.costMonth?.iso8601,
                meters: state.costMeters.map { meter in
                    CostsSnapshot.CostMeter(
                        name: meter.meter.name,
                        monthTotal: state.costs(meter.monthlyCosts, in: state.costMonthInterval).total,
                        yearTotal: state.costs(meter.monthlyCosts, in: state.costYearInterval).total
                    )
                },
                tariffMeter: state.tariffMeter?.meter.name
            )
            meters = state.statistics.enumerated().map { index, statistics in
                MeterRow(index: index, name: statistics.meter.name, hasConsumption: !statistics.years.isEmpty)
            }
            meter = state.meter?.meter.name
            years = state.meter?.years ?? []
            year = state.year
            month = state.month?.iso8601
            day = state.day?.iso8601
            deviceSwaps = (state.meter?.deviceSwaps ?? []).map(\.iso8601)
            gaps = (state.meter?.gaps ?? []).map { Gap(start: $0.start.iso8601, end: $0.end.iso8601) }
            series = (state.meter?.series ?? []).map { series in
                Series(
                    register: series.register.name,
                    monthTotal: state.values(series.daily, in: state.monthInterval).reduce(0) { $0 + $1.value },
                    yearTotal: state.values(series.monthly, in: state.yearInterval).reduce(0) { $0 + $1.value }
                )
            }
            readings = state.monthReadings.enumerated().map { index, item in
                MetersSnapshot.ReadingSnapshot(
                    index: index,
                    id: item.id.uuidString,
                    register: item.register.name,
                    storedValue: item.reading.value,
                    readAt: item.reading.readAt.iso8601,
                    source: item.reading.source.rawValue
                )
            }
            editedReadingID = state.manualReading?.readingID?.uuidString
        }
    }

    private struct SettingsSnapshot: Encodable, Sendable {
        struct Import: Encodable, Sendable {
            struct Alert: Encodable, Sendable {
                let title: String
                let message: String?

                init(_ alert: AlertState<some Any>) {
                    title = String(state: alert.title)
                    message = alert.message.map { String(state: $0) }
                }
            }

            struct Counts: Encodable, Sendable {
                let meters: Int
                let readings: Int
                let tariffs: Int
                let readingPhotos: Int
                let referencePhotos: Int
            }

            /// An imported reading below the one before; `settings.recordReplacement` takes its `index`.
            struct PossibleReplacement: Encodable, Sendable {
                let index: Int
                let meter: String
                let register: String
                let readingID: String
                let readAt: String
                /// In the smallest unit, Wh or liters.
                let value: Int
            }

            struct Report: Encodable, Sendable {
                let added: Counts
                let alreadyPresent: Counts
                let possibleMeterReplacements: [PossibleReplacement]
                /// Single low values taken for typos.
                let readingsNotImported: Int
                let referencePhotosNotImported: Int
                let tariffsNotImported: Int
                /// The Import Backup written before the import, in `Documents/Backups/`.
                let importBackup: String?
                /// The Meter Replacement sheet opened from the report, as `meters.detail.swap`.
                let replacement: MetersSnapshot.SwapSnapshot?
            }

            struct PreviousVersion: Encodable, Sendable {
                struct Store: Encodable, Sendable {
                    let path: String
                    let modifiedAt: String
                    let size: Int
                }

                struct AutomaticBackup: Encodable, Sendable {
                    let path: String
                    let createdAt: String
                }

                struct ShareableBackup: Encodable, Sendable {
                    let path: String
                    let createdAt: String
                    /// In bytes; `nil` when the size could not be read.
                    let size: Int?
                }

                /// `nil` hides "Import Database".
                let store: Store?
                /// Newest first; empty hides "Import Automatic Backup".
                let automaticBackups: [AutomaticBackup]
                /// The rows of "Automatic Backups", newest first; the share sheet itself cannot be driven.
                let shareableBackups: [ShareableBackup]
            }

            /// Whether the import area is pushed.
            let isOpen: Bool
            /// What the previous version left; `nil` until the import area appeared.
            let previousVersion: PreviousVersion?
            /// `database`, `automaticBackup` or `file` while an import runs.
            let importing: String?
            let isFileImporterOpen: Bool
            /// "Only Add Tariffs": an import adds nothing but tariffs.
            let onlyTariffs: Bool
            /// The confirmation or the failure, whichever is open.
            let alert: Alert?
            let confirmation: ConfirmationSnapshot?
            let report: Report?
        }

        struct Backup: Encodable, Sendable {
            struct Counts: Encodable, Sendable {
                let meters: Int
                let devices: Int
                let registers: Int
                let readings: Int
                let tariffs: Int
                let readingPhotos: Int
                let referencePhotos: Int
                let suggestions: Int

                init(_ report: BackupReport, _ count: KeyPath<BackupReport.Counts, Int>) {
                    meters = report.meters[keyPath: count]
                    devices = report.meterDevices[keyPath: count]
                    registers = report.registers[keyPath: count]
                    readings = report.readings[keyPath: count]
                    tariffs = report.tariffs[keyPath: count]
                    readingPhotos = report.readingPhotos[keyPath: count]
                    referencePhotos = report.meterReferences[keyPath: count]
                    suggestions = report.photoCandidates[keyPath: count]
                }
            }

            /// The backup or ZIP archive just written, until the picker moved it.
            let file: String?
            let isCreating: Bool
            let isExporting: Bool
            let isImporting: Bool
            let isFileImporterOpen: Bool
            let isFileMoverOpen: Bool
            let alert: Import.Alert?
            let added: Counts?
            let alreadyPresent: Counts?
        }

        struct Support: Encodable, Sendable {
            let isPreparing: Bool
            let isMailOpen: Bool
            /// The report file in the open share sheet.
            let sharedReport: String?
            let alert: Import.Alert?
        }

        struct DeleteAllData: Encodable, Sendable {
            let confirmation: ConfirmationSnapshot?
            let isDeleting: Bool
            /// The settings screen's alert, which `support.alert` shows too.
            let alert: Import.Alert?
        }

        struct Sync: Encodable, Sendable {
            /// Whether the sync screen is pushed.
            let isOpen: Bool
            /// The switch; what the app starts the engine with at launch.
            let isEnabled: Bool
            /// `available`, `noAccount`, `restricted`, `temporarilyUnavailable` or
            /// `couldNotDetermine`; `nil` until the sync screen read it.
            let accountStatus: String?
            let isStarting: Bool
            let isSynchronizing: Bool
            let isSyncingNow: Bool
            /// When the engine last finished an exchange with iCloud; `nil` before the first.
            let lastSyncedAt: Date?
            let alert: Import.Alert?
            /// The data section's rows; empty until the local records are loaded.
            let rows: [Row]
            /// `notChecked`, `checking`, `checked` or `failed`.
            let cloudCheck: String
            /// When the newest successful check against iCloud ran.
            let checkedAt: Date?
            /// The status line's case: `uploading`, `everythingInCloud`, `notInCloud` and so on.
            let status: String

            struct Row: Encodable, Sendable {
                let category: String
                let onDevice: Int
                let inCloud: Int?
                let toUpload: Int
                let toDownload: Int?
            }
        }

        let version: String
        let build: String
        let access: String
        let legacyImport: Import
        let backup: Backup
        let support: Support
        let deleteAllData: DeleteAllData
        let sync: Sync
        @MainActor
        init(_ state: SettingsFeature.State) {
            version = state.version
            build = state.build
            access = state.access.name
            let legacyImport = state.legacyImport
            let reportSheet = legacyImport.destination?.report
            let report = reportSheet?.report
            self.legacyImport = Import(
                isOpen: state.path.contains(.legacyImport),
                previousVersion: legacyImport.previousVersion.map { found in
                    Import.PreviousVersion(
                        store: found.store.map { Import.PreviousVersion.Store(path: $0.url.path(percentEncoded: false), modifiedAt: $0.modifiedAt.iso8601, size: $0.size) },
                        automaticBackups: found.automaticBackups.map {
                            Import.PreviousVersion.AutomaticBackup(path: $0.url.path(percentEncoded: false), createdAt: $0.createdAt.iso8601)
                        },
                        shareableBackups: legacyImport.shareableBackups.map {
                            Import.PreviousVersion.ShareableBackup(path: $0.url.path(percentEncoded: false), createdAt: $0.createdAt.iso8601, size: $0.size)
                        }
                    )
                },
                importing: legacyImport.importing.map { String(describing: $0) },
                isFileImporterOpen: legacyImport.isFileImporterPresented,
                onlyTariffs: legacyImport.onlyTariffs,
                alert: legacyImport.destination?.alert.map(Import.Alert.init),
                confirmation: ConfirmationSnapshot(legacyImport.inspectorAlert),
                report: report.map { report in
                    Import.Report(
                        added: Import.Counts(
                            meters: report.meters.inserted,
                            readings: report.readings.inserted,
                            tariffs: report.tariffs.inserted,
                            readingPhotos: report.readingPhotos.inserted,
                            referencePhotos: report.meterReferences.inserted
                        ),
                        alreadyPresent: Import.Counts(
                            meters: report.meters.skipped,
                            readings: report.readings.skipped,
                            tariffs: report.tariffs.skipped,
                            readingPhotos: report.readingPhotos.skipped,
                            referencePhotos: report.meterReferences.skipped
                        ),
                        possibleMeterReplacements: report.possibleDeviceSwaps.enumerated().map { index, swap in
                            Import.PossibleReplacement(
                                index: index,
                                meter: swap.meterName,
                                register: swap.registerName,
                                readingID: swap.readingID.uuidString,
                                readAt: swap.readAt.iso8601,
                                value: swap.value
                            )
                        },
                        readingsNotImported: report.skippedOutliers.count,
                        referencePhotosNotImported: report.skippedReferences.count,
                        tariffsNotImported: report.skippedTariffs.count,
                        importBackup: reportSheet?.importBackup?.path(percentEncoded: false),
                        replacement: reportSheet?.replacement.map(MetersSnapshot.SwapSnapshot.init)
                    )
                }
            )
            let backup = state.backup
            let backupReport = backup.destination?.report?.report
            self.backup = Backup(
                file: backup.fileToMove?.url.path(percentEncoded: false),
                isCreating: backup.isCreating,
                isExporting: backup.isExporting,
                isImporting: backup.isImporting,
                isFileImporterOpen: backup.isFileImporterPresented,
                isFileMoverOpen: backup.isFileMoverPresented,
                alert: backup.destination?.alert.map(Import.Alert.init),
                added: backupReport.map { Backup.Counts($0, \.inserted) },
                alreadyPresent: backupReport.map { Backup.Counts($0, \.skipped) }
            )
            support = Support(
                isPreparing: state.isPreparingSupportReport,
                isMailOpen: state.destination?.mail != nil,
                sharedReport: state.destination?.share?.url.path(percentEncoded: false),
                alert: state.destination?.alert.map(Import.Alert.init)
            )
            deleteAllData = DeleteAllData(
                confirmation: ConfirmationSnapshot(state.inspectorAlert),
                isDeleting: state.isDeletingAllData,
                alert: state.destination?.alert.map(Import.Alert.init)
            )
            let sync = state.cloudSync
            self.sync = Sync(
                isOpen: state.path.contains(.cloudSync),
                isEnabled: sync.isEnabled,
                accountStatus: sync.accountStatus?.rawValue,
                isStarting: sync.isStarting,
                isSynchronizing: sync.isSynchronizing,
                isSyncingNow: sync.isSyncingNow,
                lastSyncedAt: sync.lastSyncedAt,
                alert: sync.alert.map(Import.Alert.init),
                rows: sync.rows.map {
                    Sync.Row(category: $0.category.rawValue, onDevice: $0.onDevice, inCloud: $0.inCloud, toUpload: $0.toUpload, toDownload: $0.toDownload)
                },
                cloudCheck: sync.cloudCheck.name,
                checkedAt: sync.cloudCheck.lastChecked?.at,
                status: String(String(describing: sync.status).prefix { $0 != "(" })
            )
        }
    }

    extension Date {
        /// Readable in a state dump, where the default encoding is seconds since 2001.
        fileprivate var iso8601: String { formatted(.iso8601) }
    }

    extension PhotoAccess {
        fileprivate var name: String {
            switch self {
            case .unknown: return "unknown"
            case let .status(authorization): return authorization.rawValue
            case .unavailable: return "unavailable"
            }
        }
    }

    extension CloudSyncFeature.State.CloudCheck {
        fileprivate var name: String {
            switch self {
            case .notChecked: return "notChecked"
            case .checking: return "checking"
            case .checked: return "checked"
            case .failed: return "failed"
            }
        }
    }

    /// A confirmation a `confirm…` action answers, by its name in the state.
    enum ConfirmationName: String, Encodable, Sendable {
        case deleteReading, returnToReview, deleteMeter, keepDeviceSeparate, displayUnit, merge, `import`, deleteAllData, serialNumber
    }

    /// An alert or dialog the store holds open; `confirmation` is `nil` for one the inspector answers
    /// with no `confirm…` action, such as "Saving failed".
    struct OpenAlert: Sendable {
        let confirmation: ConfirmationName?
        let title: String

        init?<Action>(_ alert: AlertState<Action>?, _ name: (Action) -> ConfirmationName? = { _ in nil }) {
            guard let alert else { return nil }
            confirmation = alert.buttons.compactMap { $0.action.action.flatMap(name) }.first
            title = String(state: alert.title)
        }

        init?<Action>(_ dialog: ConfirmationDialogState<Action>?, _ name: (Action) -> ConfirmationName?) {
            guard let dialog else { return nil }
            confirmation = dialog.buttons.compactMap { $0.action.action.flatMap(name) }.first
            title = String(state: dialog.title)
        }
    }

    /// A screen's `confirmation`; absent while none is open, also while an alert with nothing to
    /// confirm shows, so `isReady` never invites a `confirm…` on such an alert.
    private struct ConfirmationSnapshot: Encodable, Sendable {
        let name: ConfirmationName
        /// UIKit has finished presenting this confirmation's alert, so its `confirm…` answers at once.
        let isReady: Bool

        @MainActor
        init?(_ alert: OpenAlert?) {
            guard let alert, let name = alert.confirmation else { return nil }
            self.name = name
            isReady = Confirmation.isShown(alert)
        }
    }

    /// UIKit aborts when an alert's state is cleared before its presentation committed (#71), which a
    /// `confirm…` or close sent right after the opening action did; so both wait here until UIKit shows it.
    @MainActor
    enum Confirmation {
        /// Under the inspector's 5 s settle timeout; an alert over a sheet still sliding in took 1.7 s.
        static let timeout: Duration = .seconds(3)

        /// Sends `answer` once the store holds confirmation `name` and UIKit shows its alert; `opener`
        /// is the action that opens it, `hint` what has to come before that.
        static func answer(
            _ name: ConfirmationName,
            opener: String,
            hint: String? = nil,
            open: @MainActor () -> OpenAlert?,
            answer: @MainActor () throws -> Void
        ) async throws {
            let missing = "no \(name.rawValue) confirmation is open, send \(opener) first" + (hint.map { " (\($0))" } ?? "")
            try check(open(), is: name, missing: missing)
            guard try await waitUntilShown(open) else {
                throw InspectorError(code: .badRequest, message: "the \(name.rawValue) confirmation did not appear on screen within \(timeout)")
            }
            try check(open(), is: name, missing: missing)
            try answer()
        }

        /// Sends `close` once UIKit shows the open alert, or after `timeout`: an alert still not on
        /// screen then waits behind another one, so closing it cannot race its presentation.
        static func close(open: @MainActor () -> OpenAlert?, close: @MainActor () -> Void) async throws {
            _ = try await waitUntilShown(open)
            close()
        }

        /// The top of the key window's presentation chain is this alert, with no transition running.
        static func isShown(_ alert: OpenAlert) -> Bool {
            guard let shown = TopSheet.top() as? UIAlertController, shown.title == alert.title else { return false }
            return shown.viewIfLoaded?.window != nil && !shown.isBeingPresented && !shown.isBeingDismissed
                && shown.transitionCoordinator == nil
        }

        /// `false` when the open alert is still not on screen after `timeout`.
        private static func waitUntilShown(_ open: @MainActor () -> OpenAlert?) async throws -> Bool {
            let deadline = ContinuousClock.now + timeout
            while let alert = open(), !isShown(alert) {
                guard ContinuousClock.now < deadline else { return false }
                // Polls: until UIKit adds the alert there is no transition coordinator to wait on.
                try await Task.sleep(for: .milliseconds(16))
            }
            return true
        }

        private static func check(_ alert: OpenAlert?, is name: ConfirmationName, missing: String) throws {
            guard let alert else { throw InspectorError(code: .badRequest, message: missing) }
            guard alert.confirmation == name else {
                throw InspectorError(code: .badRequest, message: "the alert \"\(alert.title)\" is open, not the \(name.rawValue) confirmation")
            }
        }
    }

    // Each screen's open alert, named for its snapshot and its `confirm…` and close actions.
    extension ManualReadingFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(alert) { action in
                switch action {
                case .deleteConfirmed: .deleteReading
                case .returnToReviewConfirmed: .returnToReview
                }
            }
        }
    }

    extension MeterFormFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(alert) { action in
                switch action {
                case .deleteConfirmed: .deleteMeter
                case .removeRegisterConfirmed: nil // No inspector action removes a register.
                }
            }
        }
    }

    extension DeviceFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(alert) { action in
                switch action {
                case .keepAsSeparateMeterConfirmed: .keepDeviceSeparate
                case .changeDisplayUnitConfirmed: .displayUnit
                }
            }
        }
    }

    extension MeterMergeFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(alert) { action in
                switch action {
                case .mergeConfirmed: .merge
                }
            }
        }
    }

    extension LegacyImportFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(destination?.alert) { action in
                switch action {
                case .importConfirmed: .import
                case .importCancelled: nil
                }
            }
        }
    }

    extension SettingsFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(destination?.confirmDeleteAllData) { action in
                switch action {
                case .delete: .deleteAllData
                }
            } ?? OpenAlert(destination?.alert)
        }
    }

    extension InboxFeature.State {
        fileprivate var inspectorAlert: OpenAlert? {
            OpenAlert(destination?.serialNumberChoice) { _ in .serialNumber } ?? OpenAlert(destination?.alert)
        }
    }

    /// One screen's state key, registered while the screen is open; see `registerWhileOpen`.
    @MainActor
    private final class ScreenRegistration<Value: Encodable & Sendable> {
        private let key: String
        private let read: @MainActor @Sendable () -> Value?
        private var registration: Registration?

        init(key: String, read: @escaping @MainActor @Sendable () -> Value?) {
            self.key = key
            self.read = read
        }

        /// Registers or removes the key for what the store shows now, and runs again on its next change.
        func track() {
            let isOpen = withObservationTracking {
                read() != nil
            } onChange: { [weak self] in
                Task { @MainActor in self?.track() }
            }
            if isOpen, registration == nil {
                registration = Inspector.shared.state(key) { @MainActor [read] in read() }
            } else if !isOpen {
                registration?.cancel()
                registration = nil
            }
        }
    }

    // MARK: - Deliberate error for logs.sh

    extension DebugInspector {
        /// `debug.logError` logs exactly one error through the app's logger and changes nothing
        /// else, so `logs.sh` has a known entry to show after a step.
        @MainActor
        fileprivate static func registerDeliberateError() {
            shared.action("debug.logError") { @MainActor in
                logger.error("Deliberate error for logs.sh", error: DeliberateError())
            }
        }
    }

    private struct DeliberateError: Error, CustomStringConvertible {
        var description: String { "sent by debug.logError" }
    }
#endif

// MARK: - Reading sheet

#if DEBUG
    extension DebugInspector {
        /// The Enter Reading or Edit Reading sheet, under its own key while it is open, so an
        /// agent typing into it reads back what it typed and what Save would store.
        @MainActor
        private static func registerReadingSheets(_ store: StoreOf<AppFeature>) {
            registerWhileOpen("meters.readingSheet") { @MainActor in
                store.meters.destination?.detail?.manualReading.map(ReadingSheetSnapshot.init)
            }
            registerWhileOpen("statistics.readingSheet") { @MainActor in
                store.statistics.manualReading.map(ReadingSheetSnapshot.init)
            }
        }
    }

    /// What the reading sheet shows and would save.
    private struct ReadingSheetSnapshot: Encodable, Sendable {
        /// `nil` while the sheet enters a new reading ("Enter Reading"); the stored reading's id while
        /// it corrects one ("Edit Reading").
        let readingID: String?
        let register: String?
        /// The reading field's text, as typed, in `displayUnit`.
        let typedValue: String
        /// The unit the field and the device's display show: kWh, MWh or m³ (ADR-010).
        let displayUnit: String
        /// What Save would store for `typedValue`, in the stored unit (Wh or liters), which is
        /// `typedValue` × `storedPerDisplayUnit`; `nil` while the text is no reading.
        let typedValueStored: Int?
        /// Stored units per display unit: 1,000 for kWh and m³, 1,000,000 for MWh.
        let storedPerDisplayUnit: Int
        let readAt: String
        /// Save is enabled.
        let canSave: Bool
        let isSaving: Bool
        /// The sheet has finished sliding in, nothing covers it and its reading field takes a tap:
        /// read from the presented view controllers, not from the store, which is ahead of the screen.
        let isReadyForInput: Bool
        let confirmation: ConfirmationSnapshot?
        /// The swipe that closes the sheet by dragging it down, in screen points for
        /// `swipe <x1> <y1> <x2> <y2>`: from its top edge to the bottom of the screen.
        /// `nil` until it is presented.
        let swipeToClose: SwipeSnapshot?

        @MainActor
        init(_ state: ManualReadingFeature.State) {
            readingID = state.readingID?.uuidString
            register = state.registers.first { $0.id == state.registerID }?.name
            typedValue = state.value
            displayUnit = state.displayScale.symbol
            typedValueStored = state.parsedValue
            storedPerDisplayUnit = state.displayScale.storedValue(1)
            readAt = state.readAt.iso8601
            canSave = state.parsedValue != nil && !state.isSaving
            isSaving = state.isSaving
            isReadyForInput = TopSheet.acceptsTextInput()
            confirmation = ConfirmationSnapshot(state.inspectorAlert)
            swipeToClose = TopSheet.swipeToClose()
        }
    }

    /// A drag for `swipe`, as `[x1, y1, x2, y2]`.
    private struct SwipeSnapshot: Encodable, Sendable {
        let fromX: Int
        let fromY: Int
        let toX: Int
        let toY: Int

        func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(contentsOf: [fromX, fromY, toX, toY])
        }
    }

    /// The top-most presented screen in UIKit, which lags the store while a sheet animates.
    @MainActor
    private enum TopSheet {
        /// A sheet is presented, no transition runs, and it holds an enabled text field in its window.
        static func acceptsTextInput() -> Bool {
            guard let top = settledSheet() else { return false }
            return hasTextField(top.view)
        }

        /// Starts just below the sheet's top edge, in its grabber's band above the navigation bar's
        /// buttons, and ends near the screen's bottom, far past the distance that dismisses it.
        static func swipeToClose() -> SwipeSnapshot? {
            guard let sheet = settledSheet(), let window = sheet.view.window else { return nil }
            let frame = sheet.view.convert(sheet.view.bounds, to: window)
            return SwipeSnapshot(
                fromX: Int(frame.midX),
                fromY: Int(frame.minY) + 8,
                toX: Int(frame.midX),
                toY: Int(window.bounds.maxY) - 40
            )
        }

        /// The top of the key window's presentation chain, where SwiftUI presents sheets and alerts.
        static func top() -> UIViewController? {
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            guard var top = window?.rootViewController else { return nil }
            while let presented = top.presentedViewController {
                top = presented
            }
            return top
        }

        /// The top-most presented view controller once no transition runs, `nil` without one.
        private static func settledSheet() -> UIViewController? {
            guard let top = top(), top.presentingViewController != nil, !top.isBeingPresented, !top.isBeingDismissed, top.transitionCoordinator == nil else {
                return nil
            }
            return top
        }

        private static func hasTextField(_ view: UIView) -> Bool {
            if let field = view as? UITextField, field.isEnabled, field.isUserInteractionEnabled, !field.isHidden, field.window != nil {
                return true
            }
            return view.subviews.contains { hasTextField($0) }
        }
    }
#endif
