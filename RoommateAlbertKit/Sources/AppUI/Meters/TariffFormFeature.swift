import ComposableArchitecture
import Models
import SQLiteData
import SwiftUI

/// The sheet that adds a tariff to a meter or edits a stored one: a price per unit for each
/// register, the base fee per month, and the day it starts.
///
/// A tariff applies until the next tariff of the meter starts, so a price change is a new tariff
/// that starts on the day it takes effect. Adding prefills the latest tariff, because that is
/// mostly a small edit.
@Reducer
public struct TariffFormFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Action.Alert>?
        /// In the currency unit, as typed; empty counts as 0.
        public var baseFee: String
        /// Whether the tariff starts on ``validFrom``; off, it applies from the beginning.
        public var hasStart: Bool
        public var isSaving = false
        /// A gas meter counts m³ while gas is billed per kWh, which the sheet explains.
        public let kind: Meter.Kind
        public let meterID: Meter.ID
        /// The starts of the meter's other tariffs, `nil` for one that applies from the beginning.
        public let otherStarts: [Date?]
        /// One field per register of the meter, each the price per unit the current device shows.
        public var prices: IdentifiedArrayOf<PriceField>
        /// The stored tariff this sheet edits; `nil` while it adds one.
        public let tariffID: Tariff.ID?
        public var validFrom: Date

        /// A new tariff, prefilled from the latest of `tariffs`. The first one applies from the
        /// beginning, as an old tariff without dates did; the others start today.
        public init(
            adding meterID: Meter.ID,
            kind: Meter.Kind,
            registers: [Register],
            displayUnit: MeterDevice.DisplayUnit,
            tariffs: [PricedTariff],
            now: Date
        ) {
            @Dependency(\.calendar) var calendar
            @Dependency(\.locale) var locale
            let latest = Costs.sorted(tariffs).last
            self.baseFee = latest.map { MoneyValue.text($0.tariff.baseFeePerMonth, locale: locale) } ?? ""
            self.hasStart = !tariffs.isEmpty
            self.kind = kind
            self.meterID = meterID
            self.otherStarts = tariffs.map(\.tariff.validFrom)
            self.prices = Self.fields(registers, displayUnit: displayUnit, prices: latest, keepsIDs: false, locale: locale)
            self.tariffID = nil
            self.validFrom = calendar.startOfDay(for: now)
        }

        /// A stored tariff, which the start of the others keeps it from sharing.
        public init(
            editing tariff: PricedTariff,
            kind: Meter.Kind,
            registers: [Register],
            displayUnit: MeterDevice.DisplayUnit,
            tariffs: [PricedTariff]
        ) {
            @Dependency(\.calendar) var calendar
            @Dependency(\.date.now) var now
            @Dependency(\.locale) var locale
            self.baseFee = MoneyValue.text(tariff.tariff.baseFeePerMonth, locale: locale)
            self.hasStart = tariff.tariff.validFrom != nil
            self.kind = kind
            self.meterID = tariff.tariff.meterID
            self.otherStarts = tariffs.filter { $0.id != tariff.id }.map(\.tariff.validFrom)
            self.prices = Self.fields(registers, displayUnit: displayUnit, prices: tariff, keepsIDs: true, locale: locale)
            self.tariffID = tariff.id
            self.validFrom = tariff.tariff.validFrom ?? calendar.startOfDay(for: now)
        }

        /// One field per register with the price `tariff` has for it; `keepsIDs` ties each field to
        /// that price's row, which saving then updates.
        private static func fields(
            _ registers: [Register],
            displayUnit: MeterDevice.DisplayUnit,
            prices tariff: PricedTariff?,
            keepsIDs: Bool,
            locale: Locale
        ) -> IdentifiedArrayOf<PriceField> {
            IdentifiedArray(
                uniqueElements: registers.map { register in
                    let price = tariff?.prices.first { $0.registerID == register.id }
                    let scale = DisplayScale(register.unit, displayUnit: displayUnit)
                    return PriceField(
                        register: register,
                        scale: scale,
                        // `magnitude`, not `abs`: a corrupt `Int.min` row must not trap the sheet.
                        text: price.map { MoneyValue.text(scale.displayPrice(Int(clamping: $0.pricePerUnit.magnitude)), locale: locale) } ?? "",
                        isFeedIn: (price?.pricePerUnit ?? 0) < 0,
                        priceID: keepsIDs ? price?.id : nil
                    )
                }
            )
        }

        /// `nil` when the text is no amount; empty is a base fee of 0.
        var parsedBaseFee: Int? {
            @Dependency(\.locale) var locale
            return baseFee.trimmed.isEmpty ? 0 : MoneyValue.parse(baseFee, locale: locale)
        }

        /// `nil` unless every field holds an amount: a missing price would cost nothing without saying so.
        var parsedPrices: [Register.ID: Int]? {
            @Dependency(\.locale) var locale
            var parsed: [Register.ID: Int] = [:]
            for field in prices {
                // The cap holds for the price as stored, so every storable price saves again per MWh.
                let maximum = field.scale.displayPrice(Money.maximum)
                guard let typed = MoneyValue.parse(field.text, locale: locale, maximum: maximum) else { return nil }
                let price = field.scale.storedPrice(typed)
                parsed[field.id] = field.isFeedIn ? -price : price
            }
            return parsed
        }

        /// The start of the first day the tariff applies, `nil` from the beginning.
        var start: Date? {
            @Dependency(\.calendar) var calendar
            return hasStart ? calendar.startOfDay(for: validFrom) : nil
        }

        /// Two tariffs starting on one day would leave it open which one applies. Days, not
        /// instants: a start stored in another time zone is another instant of the same day.
        var startsWithAnotherTariff: Bool {
            @Dependency(\.calendar) var calendar
            let ownStart = start
            return otherStarts.contains { other in
                guard let other, let ownStart else { return other == nil && ownStart == nil }
                return calendar.isDate(other, inSameDayAs: ownStart)
            }
        }

        /// Only electricity has a feed-in register; a stored credit on another kind still shows its switch.
        var showsFeedInSwitch: Bool { kind == .electricity }

        public var canSave: Bool {
            !isSaving && parsedBaseFee != nil && parsedPrices != nil && !startsWithAnotherTariff
        }
    }

    /// The price of one register as typed.
    public struct PriceField: Equatable, Identifiable, Sendable {
        public var register: Register
        /// The current device's unit, which `text` is a price per; the stored price is per kWh or m³.
        public let scale: DisplayScale
        public var text: String
        /// A credit the register earns per unit: `text` is its rate, stored as a negative price.
        public var isFeedIn: Bool
        /// The stored price this field edits; `nil` for a new tariff, or a register without one.
        public var priceID: TariffPrice.ID?

        public var id: Register.ID { register.id }
    }

    public enum Action: BindableAction {
        case alert(PresentationAction<Alert>)
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case deleteButtonTapped
        case deleteFailed(any Error)
        case saveButtonTapped
        case saveFailed(any Error)

        @CasePathable
        public enum Alert: Equatable {
            case deleteConfirmed
        }
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .alert(.presented(.deleteConfirmed)):
                guard let id = state.tariffID else { return .none }
                state.isSaving = true
                return .run { [database, dismiss] _ in
                    // The prices go with it (`ON DELETE CASCADE`).
                    try await database.write { db in
                        try Tariff.find(id).delete().execute(db)
                    }
                    await dismiss()
                } catch: { error, send in
                    await send(.deleteFailed(error))
                }

            case .alert, .binding:
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .deleteButtonTapped:
                guard state.tariffID != nil else { return .none }
                state.alert = .deleteTariff
                return .none

            case let .deleteFailed(error):
                state.isSaving = false
                state.alert = .deletingFailed(error)
                return .none

            case .saveButtonTapped:
                guard state.canSave, let baseFee = state.parsedBaseFee, let prices = state.parsedPrices else { return .none }
                state.isSaving = true
                let write = saving(state, baseFee: baseFee, prices: prices)
                return .run { [database, dismiss] _ in
                    try await database.write(write)
                    await dismiss()
                } catch: { error, send in
                    await send(.saveFailed(error))
                }

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = .savingFailed(error)
                return .none
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    /// Inserts the tariff, or updates it and its prices, in one transaction.
    ///
    /// An edited price keeps its row's ID, so a backup merge finds it instead of adding the old
    /// price next to the new one; a register without a price gets a new row.
    private func saving(_ state: State, baseFee: Int, prices: [Register.ID: Int]) -> @Sendable (Database) throws -> Void {
        let tariff = Tariff(id: state.tariffID ?? uuid(), meterID: state.meterID, validFrom: state.start, baseFeePerMonth: baseFee)
        let isNew = state.tariffID == nil
        let updated = state.prices.compactMap { field in field.priceID.map { ($0, prices[field.id] ?? 0) } }
        let kept = updated.map(\.0)
        let inserted = state.prices.filter { $0.priceID == nil }.map { field in
            TariffPrice(id: uuid(), tariffID: tariff.id, registerID: field.id, pricePerUnit: prices[field.id] ?? 0)
        }
        return { db in
            if isNew {
                try Tariff.insert { tariff }.execute(db)
            } else {
                try Tariff.find(tariff.id).update {
                    $0.validFrom = tariff.validFrom
                    $0.baseFeePerMonth = tariff.baseFeePerMonth
                }
                .execute(db)
                // Rows without a field: a second price of a register, as an older merge left one.
                try TariffPrice.where { $0.tariffID.eq(tariff.id) && !$0.id.in(kept) }.delete().execute(db)
                for (id, price) in updated {
                    try TariffPrice.find(id).update { $0.pricePerUnit = price }.execute(db)
                }
            }
            if !inserted.isEmpty {
                try TariffPrice.insert { inserted }.execute(db)
            }
        }
    }
}

extension AlertState where Action == TariffFormFeature.Action.Alert {
    static var deleteTariff: Self {
        AlertState {
            TextState("Delete this tariff?", bundle: .module)
        } actions: {
            ButtonState(role: .destructive, action: .deleteConfirmed) {
                TextState("Delete Tariff", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        }
    }
}

struct TariffFormView: View {
    @Bindable var store: StoreOf<TariffFormFeature>
    @Environment(\.locale) private var locale

    var body: some View {
        NavigationStack {
            Form {
                ForEach($store.prices) { $field in
                    Section {
                        LabeledContent {
                            amountField(text: $field.text, label: priceLabel(field.scale))
                        } label: {
                            priceLabel(field.scale)
                        }
                        if store.showsFeedInSwitch || field.isFeedIn {
                            Toggle(isOn: $field.isFeedIn) {
                                Text("Feed-in Credit", bundle: .module)
                            }
                        }
                    } header: {
                        if store.prices.count > 1 {
                            Text(verbatim: field.register.name)
                        }
                    } footer: {
                        if field.isFeedIn {
                            Text("A feed-in credit is paid for every \(field.scale.symbol) the register counts and lowers the costs.", bundle: .module)
                        } else if store.kind == .gas {
                            Text(
                                "Gas is billed per kWh, but the meter counts m³. Enter the price per kWh × calorific value × z-number from your bill: about ten times the price per kWh.",
                                bundle: .module
                            )
                        }
                    }
                }
                Section {
                    LabeledContent {
                        amountField(text: $store.baseFee, label: Text("Base Fee per Month", bundle: .module))
                    } label: {
                        Text("Base Fee per Month", bundle: .module)
                    }
                }
                Section {
                    Toggle(isOn: $store.hasStart) {
                        Text("Start Date", bundle: .module)
                    }
                    if store.hasStart {
                        DatePicker(selection: $store.validFrom, displayedComponents: .date) {
                            Text("Valid From", bundle: .module)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Without a start date, the tariff applies to every day before the next one starts.", bundle: .module)
                        if store.startsWithAnotherTariff {
                            Label {
                                if store.hasStart {
                                    Text("Another tariff already starts on this day.", bundle: .module)
                                } else {
                                    Text("Another tariff already applies from the beginning.", bundle: .module)
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                            }
                            .foregroundStyle(.orange)
                        }
                    }
                }
                if store.tariffID != nil {
                    Section {
                        Button(role: .destructive) {
                            store.send(.deleteButtonTapped)
                        } label: {
                            Text("Delete Tariff", bundle: .module)
                        }
                        .disabled(store.isSaving)
                    }
                }
            }
            .navigationTitle(store.tariffID == nil ? Text("New Tariff", bundle: .module) : Text("Edit Tariff", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { store.send(.saveButtonTapped) } label: { Text("Save", bundle: .module) }
                        .disabled(!store.canSave)
                }
            }
            .alert($store.scope(state: \.alert, action: \.alert))
        }
    }

    /// A field for an amount in the currency unit, with the currency's symbol after it; `label`
    /// names it for VoiceOver.
    private func amountField(text: Binding<String>, label: some View) -> some View {
        HStack {
            TextField(text: text, prompt: Text(verbatim: "0")) {
                label
            }
            .multilineTextAlignment(.trailing)
            #if os(iOS)
                .keyboardType(.decimalPad)
            #endif
            Text(MoneyValue.currencySymbol(locale))
                .foregroundStyle(.secondary)
        }
    }

    private func priceLabel(_ scale: DisplayScale) -> some View {
        Text("Price per \(scale.symbol)", bundle: .module)
    }
}

#Preview(traits: .previewCatalog) {
    TariffFormView(
        store: Store(
            initialState: TariffFormFeature.State(
                adding: UUID(1),
                kind: .electricity,
                registers: [
                    Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour),
                    Register(id: UUID(2), meterID: UUID(1), name: "NT", unit: .wattHour)
                ],
                displayUnit: .kilowattHour,
                tariffs: [],
                now: Date(timeIntervalSince1970: 1_751_356_800)
            )
        ) {
            TariffFormFeature()
        }
    )
}
