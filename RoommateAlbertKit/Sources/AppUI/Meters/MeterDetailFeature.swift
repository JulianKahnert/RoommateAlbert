import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "MeterDetail")

/// One meter: its falling readings, its devices, its tariffs and the history of every register,
/// plus manual entry as a way out.
///
/// Editing or deleting the meter, editing one of its devices, recording a meter replacement, merging
/// in the meter this one replaced, correcting a reading and adding or editing a tariff start here too.
@Reducer
public struct MeterDetailFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Action.Alert>?
        @Presents public var device: DeviceFeature.State?
        @Presents public var edit: MeterFormFeature.State?
        @Presents public var manualReading: ManualReadingFeature.State?
        @Presents public var merge: MeterMergeFeature.State?
        @Presents public var swap: MeterSwapFeature.State?
        @Presents public var tariffForm: TariffFormFeature.State?
        public let meterID: Meter.ID
        @Fetch public var detail: MeterDetailRequest.Value
        /// Registers whose list shows every reading, not only the latest four.
        public var expandedRegisters: Set<Register.ID> = []

        public init(meterID: Meter.ID) {
            self.meterID = meterID
            _detail = Fetch(wrappedValue: MeterDetailRequest.Value(), MeterDetailRequest(meterID: meterID))
        }

        /// The register's readings the list shows, newest first.
        func shownReadings(of registerID: Register.ID) -> [Reading] {
            let readings = detail.readings.filter { $0.registerID == registerID }
            return expandedRegisters.contains(registerID) ? readings : Array(readings.prefix(Self.collapsedReadings))
        }

        /// A collapsed list keeps it short with several registers; a falling reading further down
        /// still shows on top of the detail.
        static let collapsedReadings = 4
    }

    public enum Action {
        case addReadingButtonTapped
        case addTariffButtonTapped
        case alert(PresentationAction<Alert>)
        case deleteFailed(any Error)
        case device(PresentationAction<DeviceFeature.Action>)
        case deviceTapped(MeterDevice.ID)
        case edit(PresentationAction<MeterFormFeature.Action>)
        case editButtonTapped
        case editFormLoaded(MeterFormFeature.State?)
        /// A reading below the one before on the current device: a replacement nobody recorded.
        case fallingReadingTapped(Reading.ID)
        case manualReading(PresentationAction<ManualReadingFeature.Action>)
        case merge(PresentationAction<MeterMergeFeature.Action>)
        case mergeButtonTapped
        case mergeSheetLoaded(MeterMergeFeature.State?)
        case readingTapped(Reading.ID)
        case readingsExpansionToggled(Register.ID)
        /// Handled by `AppFeature`, which adds the photos in the review tab with this meter as fallback.
        case photosPicked([String])
        case readingsDeleted([Reading.ID])
        case swap(PresentationAction<MeterSwapFeature.Action>)
        case swapButtonTapped
        case swapLoaded(MeterSwapFeature.State?)
        case swapLoadFailed(any Error)
        case tariffForm(PresentationAction<TariffFormFeature.Action>)
        case tariffTapped(Tariff.ID)
        case tariffsDeleted([Tariff.ID])

        @CasePathable
        public enum Alert: Equatable {}
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.date.now) var now

    public init() {}

    public var body: some ReducerOf<Self> {
        // Spelled out: inferring the closure's types next to the seven `ifLet`s times out.
        Reduce<State, Action> { state, action in
            switch action {
            case .addReadingButtonTapped:
                guard let device = state.detail.currentDevice, !state.detail.registers.isEmpty else { return .none }
                state.manualReading = ManualReadingFeature.State(
                    deviceID: device.id,
                    devices: state.detail.devices,
                    registers: Register.shown(by: device, registers: state.detail.registers, readings: state.detail.readings),
                    history: state.detail.readings,
                    readAt: now
                )
                return .none

            case .addTariffButtonTapped:
                guard let meter = state.detail.meter else { return .none }
                state.tariffForm = TariffFormFeature.State(
                    adding: state.meterID,
                    kind: meter.kind,
                    registers: state.detail.registers,
                    displayUnit: state.detail.currentDisplayUnit,
                    tariffs: state.detail.tariffs,
                    now: now
                )
                return .none

            case .edit(.presented(.delegate(.meterDeleted))):
                state.edit = nil
                return .run { [dismiss] _ in await dismiss() }

            case let .swapLoaded(sheet):
                // A second tap's load leaves the sheet the first one opened.
                guard state.swap == nil else { return .none }
                guard let sheet else {
                    state.alert = .replacementUnavailable(nil)
                    return .none
                }
                state.swap = sheet
                return .none

            case let .swapLoadFailed(error):
                state.alert = .replacementUnavailable(error)
                return .none

            case let .fallingReadingTapped(id):
                guard let reading = state.detail.readings.first(where: { $0.id == id }) else { return .none }
                return loadSwap(.falling(reading, among: state.detail.readings), state)

            case .swapButtonTapped:
                return loadSwap(MeterSwapFeature.Prefill(date: now), state)

            case .alert, .device, .edit, .manualReading, .merge, .photosPicked, .swap, .tariffForm:
                return .none

            case let .deleteFailed(error):
                state.alert = .deletingFailed(error)
                return .none

            case let .deviceTapped(id):
                guard let meter = state.detail.meter, let device = state.detail.devices.first(where: { $0.id == id }) else { return .none }
                state.device = DeviceFeature.State(
                    device: device,
                    meterName: meter.name,
                    canKeepAsSeparateMeter: state.detail.devices.count > 1,
                    showsDisplayUnit: state.detail.registers.contains { $0.unit == .wattHour },
                    readingCount: state.detail.readings.count { $0.deviceID == id }
                )
                return .none

            case .editButtonTapped:
                return .run { [database, meterID = state.meterID] send in
                    let form = try await database.read { db in try MeterFormFeature.State.editing(meterID, in: db) }
                    await send(.editFormLoaded(form))
                } catch: { error, _ in
                    logger.error("Loading the meter to edit failed", error: error)
                }

            case let .editFormLoaded(form):
                state.edit = form
                return .none

            case .mergeButtonTapped:
                return .run { [database, meterID = state.meterID] send in
                    let sheet = try await database.read { db in try MeterMergeFeature.State.loading(meterID, in: db) }
                    await send(.mergeSheetLoaded(sheet))
                } catch: { error, _ in
                    logger.error("Loading the meters to merge failed", error: error)
                }

            case let .mergeSheetLoaded(sheet):
                state.merge = sheet
                return .none

            case let .readingTapped(id):
                guard let reading = state.detail.readings.first(where: { $0.id == id }) else { return .none }
                state.manualReading = ManualReadingFeature.State(
                    editing: reading,
                    devices: state.detail.devices,
                    registers: state.detail.registers,
                    history: state.detail.readings
                )
                return .none

            case let .readingsExpansionToggled(id):
                if state.expandedRegisters.remove(id) == nil {
                    state.expandedRegisters.insert(id)
                }
                return .none

            case let .readingsDeleted(ids):
                return .run { [database] _ in
                    try await database.write { db in
                        try Reading.where { $0.id.in(ids) }.delete().execute(db)
                    }
                } catch: { error, send in
                    logger.error("Deleting readings failed", error: error)
                    await send(.deleteFailed(error))
                }

            case let .tariffTapped(id):
                guard let meter = state.detail.meter, let tariff = state.detail.tariffs.first(where: { $0.id == id }) else { return .none }
                state.tariffForm = TariffFormFeature.State(
                    editing: tariff,
                    kind: meter.kind,
                    registers: state.detail.registers,
                    displayUnit: state.detail.currentDisplayUnit,
                    tariffs: state.detail.tariffs
                )
                return .none

            case let .tariffsDeleted(ids):
                return .run { [database] _ in
                    // Their prices go with them (`ON DELETE CASCADE`).
                    try await database.write { db in
                        try Tariff.where { $0.id.in(ids) }.delete().execute(db)
                    }
                } catch: { error, send in
                    logger.error("Deleting tariffs failed", error: error)
                    await send(.deleteFailed(error))
                }
            }
        }
        .ifLet(\.$alert, action: \.alert)
        .ifLet(\.$device, action: \.device) {
            DeviceFeature()
        }
        .ifLet(\.$edit, action: \.edit) {
            MeterFormFeature()
        }
        .ifLet(\.$manualReading, action: \.manualReading) {
            ManualReadingFeature()
        }
        .ifLet(\.$merge, action: \.merge) {
            MeterMergeFeature()
        }
        .ifLet(\.$swap, action: \.swap) {
            MeterSwapFeature()
        }
        .ifLet(\.$tariffForm, action: \.tariffForm) {
            TariffFormFeature()
        }
    }

    // Read from the database: the history's start needs suggestions and references the detail does
    // not load.
    private func loadSwap(_ prefill: MeterSwapFeature.Prefill, _ state: State) -> Effect<Action> {
        .run { [database, meterID = state.meterID] send in
            await send(.swapLoaded(try await database.read { db in try MeterSwapFeature.State.recording(meterID, prefill: prefill, in: db) }))
        } catch: { error, send in
            logger.error("Opening the meter replacement failed", error: error)
            await send(.swapLoadFailed(error))
        }
    }
}

struct MeterDetailView: View {
    @Bindable var store: StoreOf<MeterDetailFeature>

    var body: some View {
        List {
            ForEach(store.detail.fallingReadings) { reading in
                fallingReadingSection(reading)
            }
            currentDevice
            earlierDevices
            tariffs
            ForEach(store.detail.registers) { register in
                readingsSection(register)
            }
        }
        .navigationTitle(store.detail.meter?.name ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.send(.editButtonTapped)
                } label: {
                    Label { Text("Edit", bundle: .module) } icon: { Image(systemName: "pencil") }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.send(.addReadingButtonTapped)
                } label: {
                    Label { Text("Enter Reading", bundle: .module) } icon: { Image(systemName: "plus") }
                }
                .disabled(store.detail.currentDevice == nil)
            }
        }
        .sheet(item: $store.scope(state: \.manualReading, action: \.manualReading)) { store in
            ManualReadingView(store: store)
        }
        .sheet(item: $store.scope(state: \.edit, action: \.edit)) { store in
            MeterFormView(store: store)
                .interactiveDismissDisabled()
        }
        .sheet(item: $store.scope(state: \.tariffForm, action: \.tariffForm)) { store in
            TariffFormView(store: store)
        }
        .sheet(item: $store.scope(state: \.swap, action: \.swap)) { store in
            MeterSwapView(store: store)
                .interactiveDismissDisabled()
        }
        .sheet(item: $store.scope(state: \.device, action: \.device)) { store in
            DeviceView(store: store)
                .interactiveDismissDisabled()
        }
        .sheet(item: $store.scope(state: \.merge, action: \.merge)) { store in
            MeterMergeView(store: store)
                .interactiveDismissDisabled()
        }
        .alert($store.scope(state: \.alert, action: \.alert))
    }

    /// The readings around a falling one, what they suggest, and both ways to resolve it, the likelier first.
    private func fallingReadingSection(_ reading: Reading) -> some View {
        let scale = store.detail.displayScale(of: reading)
        let fractionDigits = store.detail.fractionDigits(of: reading)
        let fall = DeviceSwap.judge(reading, among: store.detail.readings)
        let correctButton = Button {
            store.send(.readingTapped(reading.id))
        } label: {
            Label { Text("Correct Reading", bundle: .module) } icon: { Image(systemName: "pencil") }
        }
        let replacementButton = Button {
            store.send(.fallingReadingTapped(reading.id))
        } label: {
            Label { Text("Record Meter Replacement", bundle: .module) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
        }
        return Section {
            Text("The reading of \(reading.readAt, format: .dateTime.day().month().year()) is lower than the one before.", bundle: .module)
                .font(.headline)
            ForEach(store.detail.surroundings(of: reading)) { surrounding in
                SurroundingRow(surrounding: surrounding, isFalling: surrounding.id == reading.id, scale: scale, fractionDigits: fractionDigits)
            }
            FallVerdict(fall: fall, scale: scale, fractionDigits: fractionDigits)
            if case .typo = fall {
                correctButton
                replacementButton
            } else {
                replacementButton
                correctButton
            }
        }
    }

    /// The device on the wall with its newest reference photo, and the photo search for it.
    private var currentDevice: some View {
        Section {
            if let device = store.detail.currentDevice {
                Button {
                    store.send(.deviceTapped(device.id))
                } label: {
                    CurrentDeviceRow(device: device, image: store.detail.currentReferenceImage, photos: store.detail.currentReferenceCount)
                }
                .foregroundStyle(.primary)
            }
            PhotoPickerButton(
                titleKey: "Find Photos of This Meter",
                systemImage: "photo.badge.magnifyingglass",
                searchText: store.detail.currentDevice?.serialNumber
            ) { store.send(.photosPicked($0)) }
        } header: {
            Text("Device", bundle: .module)
        }
    }

    /// The devices replaced before, and the ways to record another replacement.
    private var earlierDevices: some View {
        let earlier = store.detail.devices.filter { $0.id != store.detail.currentDevice?.id }
        return Section {
            if earlier.isEmpty {
                Text("None", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            ForEach(earlier) { device in
                Button {
                    store.send(.deviceTapped(device.id))
                } label: {
                    DeviceRow(device: device)
                }
                .foregroundStyle(.primary)
            }
            Button {
                store.send(.swapButtonTapped)
            } label: {
                Label { Text("Record Meter Replacement", bundle: .module) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
            }
            .disabled(store.detail.currentDevice == nil)
            if !store.detail.mergeableMeters.isEmpty {
                Button {
                    store.send(.mergeButtonTapped)
                } label: {
                    Label { Text("Replaces Another Meter…", bundle: .module) } icon: { Image(systemName: "arrow.triangle.merge") }
                }
            }
        } header: {
            Text("Earlier Devices", bundle: .module)
        }
    }

    /// The register's readings newest first, the latest four until the user expands the list.
    private func readingsSection(_ register: Register) -> some View {
        let readings = store.detail.readings.filter { $0.registerID == register.id }
        let shown = store.state.shownReadings(of: register.id)
        // Every device's falls, not only the current one's that get a section on top.
        let falling = Set(DeviceSwap.fallingReadings(readings).map(\.id))
        return Section {
            if readings.isEmpty {
                Text("No readings yet", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { reading in
                Button {
                    store.send(.readingTapped(reading.id))
                } label: {
                    HStack {
                        StatusDot(isFalling: falling.contains(reading.id))
                        VStack(alignment: .leading) {
                            // Inside the row, so swiping to delete still counts rows, not separators.
                            if let replacedAt = store.detail.replacement(after: reading, in: readings) {
                                Text("Meter replaced on \(replacedAt, format: .dateTime.day().month().year())", bundle: .module)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ReadingRow(
                                reading: reading,
                                register: register,
                                scale: store.detail.displayScale(of: reading),
                                fractionDigits: store.detail.fractionDigits(of: reading)
                            )
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            .onDelete { offsets in
                store.send(.readingsDeleted(offsets.map { shown[$0].id }))
            }
            if readings.count > MeterDetailFeature.State.collapsedReadings {
                Button {
                    store.send(.readingsExpansionToggled(register.id))
                } label: {
                    if store.expandedRegisters.contains(register.id) {
                        Text("Show Less", bundle: .module)
                    } else {
                        Text("Show All \(readings.count) Readings", bundle: .module)
                    }
                }
            }
        } header: {
            Text(register.name)
        }
    }

    /// Newest first, with a button for the next one.
    private var tariffs: some View {
        let tariffs = store.detail.tariffs
        return Section {
            ForEach(tariffs) { tariff in
                Button {
                    store.send(.tariffTapped(tariff.id))
                } label: {
                    TariffRow(tariff: tariff, registers: store.detail.registers, displayUnit: store.detail.currentDisplayUnit)
                }
                .foregroundStyle(.primary)
            }
            .onDelete { offsets in
                store.send(.tariffsDeleted(offsets.map { tariffs[$0].id }))
            }
            Button {
                store.send(.addTariffButtonTapped)
            } label: {
                Label { Text("Add Tariff", bundle: .module) } icon: { Image(systemName: "plus.circle") }
            }
        } header: {
            Text("Tariffs", bundle: .module)
        } footer: {
            Text("A tariff applies from its start until the next one starts. Statistics shows what the consumption costs.", bundle: .module)
        }
    }
}

/// A tariff with its start, the price of each register and the base fee.
struct TariffRow: View {
    let tariff: PricedTariff
    let registers: [Register]
    /// The current device's, as the tariff form takes the prices.
    let displayUnit: MeterDevice.DisplayUnit
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let validFrom = tariff.tariff.validFrom {
                Text("From \(validFrom, format: .dateTime.day().month().year())", bundle: .module)
            } else {
                Text("From the Beginning", bundle: .module)
            }
            Group {
                ForEach(registers) { register in
                    if let price = tariff.price(of: register.id) {
                        priceLine(price, of: register)
                    } else {
                        missingPriceLine(of: register)
                    }
                }
                Text("Base fee \(MoneyValue.formatted(tariff.tariff.baseFeePerMonth, locale: locale)) per month", bundle: .module)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// The register's name only where the meter has more than one.
    private func priceLine(_ price: Int, of register: Register) -> some View {
        Text(Self.priceText(price, of: register, showsName: registers.count > 1, locale: locale, displayUnit: displayUnit))
    }

    /// A negative price is a feed-in credit and reads "credit per kWh".
    ///
    /// A resource with the environment's `locale`: `String(localized:locale:)` would translate by the
    /// process language instead, which is not what `Text` shows.
    static func priceText(
        _ price: Int,
        of register: Register,
        showsName: Bool,
        locale: Locale,
        displayUnit: MeterDevice.DisplayUnit
    ) -> LocalizedStringResource {
        let scale = DisplayScale(register.unit, displayUnit: displayUnit)
        let amount = MoneyValue.formatted(scale.displayPrice(Int(clamping: price.magnitude)), locale: locale, fractionDigits: 2...4)
        let symbol = scale.symbol
        let name = register.name
        let bundle = LocalizedStringResource.BundleDescription.atURL(Bundle.module.bundleURL)
        var text: LocalizedStringResource
        switch (price < 0, showsName) {
        case (true, true): text = LocalizedStringResource("\(name): \(amount) credit per \(symbol)", bundle: bundle)
        case (true, false): text = LocalizedStringResource("\(amount) credit per \(symbol)", bundle: bundle)
        case (false, true): text = LocalizedStringResource("\(name): \(amount) per \(symbol)", bundle: bundle)
        case (false, false): text = LocalizedStringResource("\(amount) per \(symbol)", bundle: bundle)
        }
        text.locale = locale
        return text
    }

    /// A register added after the tariff has no price and costs nothing until the tariff gets one.
    private func missingPriceLine(of register: Register) -> some View {
        Group {
            if registers.count > 1 {
                Text("\(register.name): no price", bundle: .module)
            } else {
                Text("No price", bundle: .module)
            }
        }
        .foregroundStyle(.orange)
    }
}

/// Green for a reading that follows on, red for one below the reading before it.
private struct StatusDot: View {
    let isFalling: Bool

    var body: some View {
        Circle()
            .fill(isFalling ? Color.red : Color.green)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

/// A reading around a falling one: its date, its value, and the change from the reading before.
private struct SurroundingRow: View {
    let surrounding: Surrounding
    let isFalling: Bool
    let scale: DisplayScale
    let fractionDigits: Int

    var body: some View {
        HStack {
            StatusDot(isFalling: isFalling)
            Text(surrounding.reading.readAt, format: .dateTime.day().month().year())
            Spacer()
            VStack(alignment: .trailing) {
                ReadingValueText(value: surrounding.reading.value, scale: scale, fractionDigits: fractionDigits)
                    .fontWeight(isFalling ? .semibold : nil)
                change
                    .font(.footnote)
                    .foregroundStyle(isFalling ? Color.red : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var change: some View {
        switch surrounding.change {
        case let .fall(amount):
            ReadingValueText(value: amount, scale: scale, fractionDigits: fractionDigits)

        case let .perDay(amount):
            Text("\(scale.measurement(amount), format: ReadingValue.style(fractionDigits: fractionDigits)) per day", bundle: .module)
                .monospacedDigit()

        case nil:
            EmptyView()
        }
    }
}

/// What the readings around a falling one suggest.
private struct FallVerdict: View {
    let fall: DeviceSwap.Fall
    let scale: DisplayScale
    let fractionDigits: Int

    var body: some View {
        Label {
            switch fall {
            case .replacement:
                Text("The readings after it go on from this value: the meter was probably replaced.", bundle: .module)

            case let .typo(expected):
                Text(
                    "The next reading is back above the one before: probably a typo. About \(scale.measurement(expected), format: ReadingValue.style(fractionDigits: fractionDigits)) would be expected.",
                    bundle: .module
                )

            case .undecided:
                Text("No reading after it shows yet whether the meter was replaced or the value is wrong.", bundle: .module)
            }
        } icon: {
            Image(systemName: "lightbulb")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

/// The device on the wall: its newest reference photo, its number and how many photos it has.
private struct CurrentDeviceRow: View {
    let device: MeterDevice
    let image: Data?
    let photos: Int

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image {
                    PhotoImage(data: image)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.fill.tertiary)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
            VStack(alignment: .leading) {
                SerialNumberText(serialNumber: device.serialNumber)
                Text("Photos: \(photos)", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A device's serial number in monospace, so similar characters stay apart.
struct SerialNumberText: View {
    let serialNumber: String?

    var body: some View {
        if let serialNumber {
            Text(serialNumber)
                .monospaced()
        } else {
            Text("No serial number", bundle: .module)
        }
    }
}

/// A device with its serial number and the span it was installed.
private struct DeviceRow: View {
    let device: MeterDevice

    var body: some View {
        VStack(alignment: .leading) {
            SerialNumberText(serialNumber: device.serialNumber)
            Group {
                if let removedAt = device.removedAt {
                    Text(device.installedAt..<removedAt, format: .interval.day().month().year())
                } else {
                    Text("Installed on \(device.installedAt, format: .dateTime.day().month().year())", bundle: .module)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview(traits: .previewCatalog) {
    NavigationStack {
        MeterDetailView(store: Store(initialState: MeterDetailFeature.State(meterID: UUID(2))) { MeterDetailFeature() })
    }
}
