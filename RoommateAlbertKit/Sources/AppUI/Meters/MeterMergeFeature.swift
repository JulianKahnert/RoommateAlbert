import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "ReplacedMeter")

/// The sheet behind "Replaces Another Meter…": picks the meter this one replaced and where each of
/// its registers goes, then merges it in with `MeterMerge.merge`.
///
/// The way back for a replacement kept as a second meter, such as a 1.x consumption type that
/// was started for the new meter.
@Reducer
public struct MeterMergeFeature {
    /// A meter of the same kind, with its registers by name.
    public struct Candidate: Equatable, Identifiable, Sendable {
        public var meter: Meter
        public var registers: [Register]

        public var id: Meter.ID { meter.id }
    }

    /// Where one register of the picked meter goes: one of this meter's, or `nil` for a new one.
    public struct RegisterChoice: Equatable, Identifiable, Sendable {
        public let id: Register.ID
        public var name: String
        public var target: Register.ID?
    }

    @ObservableState
    public struct State: Equatable, Sendable {
        @Presents public var alert: AlertState<Action.Alert>?
        public var candidates: IdentifiedArrayOf<Candidate>
        /// One per register of the picked meter.
        public var choices: IdentifiedArrayOf<RegisterChoice> = []
        public var isSaving = false
        public let meter: Meter
        /// This meter's registers, by name.
        public let registers: [Register]
        public var selectedMeterID: Meter.ID?

        public init(meter: Meter, registers: [Register], candidates: [Candidate]) {
            self.meter = meter
            self.registers = registers
            self.candidates = IdentifiedArray(uniqueElements: candidates)
        }

        /// The sheet for `meterID` with every other meter of its kind, or `nil` when the meter is gone.
        static func loading(_ meterID: Meter.ID, in db: Database) throws -> Self? {
            guard let meter = try Meter.find(meterID).fetchOne(db) else { return nil }
            let registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
            let others = try Meter.where { $0.kind.eq(meter.kind) && $0.id.neq(meterID) }.order(by: \.name).fetchAll(db)
            let otherRegisters = Dictionary(
                grouping: try Register.where { $0.meterID.in(others.map(\.id)) }.order(by: \.name).fetchAll(db),
                by: \.meterID
            )
            return Self(meter: meter, registers: registers, candidates: others.map { Candidate(meter: $0, registers: otherRegisters[$0.id] ?? []) })
        }

        /// Two registers sent to one would interleave their readings into one series.
        public var canSave: Bool {
            let targets = choices.compactMap(\.target)
            return selectedMeterID != nil && !isSaving && Set(targets).count == targets.count
        }
    }

    public enum Action: BindableAction {
        case alert(PresentationAction<Alert>)
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case meterTapped(Meter.ID)
        case saveButtonTapped
        case saveFailed(any Error)

        @CasePathable
        public enum Alert: Equatable, Sendable {
            case mergeConfirmed
        }
    }

    @Dependency(\.calendar) var calendar
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .alert(.presented(.mergeConfirmed)):
                guard let otherID = state.selectedMeterID else { return .none }
                state.isSaving = true
                let mapping = Dictionary(uniqueKeysWithValues: state.choices.compactMap { choice in choice.target.map { (choice.id, $0) } })
                return .run { [calendar, database, dismiss, uuid, meterID = state.meter.id] _ in
                    try await database.write { db in
                        try MeterMerge.merge(otherID, into: meterID, registers: mapping, calendar: calendar, uuid: uuid, db)
                    }
                    await dismiss()
                } catch: { error, send in
                    logger.error("Merging a replaced meter failed", error: error)
                    await send(.saveFailed(error))
                }

            case .alert, .binding:
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case let .meterTapped(id):
                guard let candidate = state.candidates[id: id] else { return .none }
                state.selectedMeterID = id
                let matched = MeterMerge.registersMatchedByName(candidate.registers, to: state.registers)
                state.choices = IdentifiedArray(uniqueElements: candidate.registers.map { register in
                    RegisterChoice(id: register.id, name: register.name, target: matched[register.id])
                })
                return .none

            case .saveButtonTapped:
                guard state.canSave, let other = state.selectedMeterID.flatMap({ state.candidates[id: $0] }) else { return .none }
                state.alert = .mergeMeters(other.meter.name, into: state.meter.name)
                return .none

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = .savingFailed(error)
                return .none
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }
}

extension AlertState where Action == MeterMergeFeature.Action.Alert {
    static func mergeMeters(_ other: String, into meter: String) -> Self {
        AlertState {
            TextState("Merge Meters?", bundle: .module)
        } actions: {
            ButtonState(role: .destructive, action: .mergeConfirmed) {
                TextState("Merge", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            TextState("“\(other)” is deleted after its devices, readings, photos and tariffs move to “\(meter)”.", bundle: .module)
        }
    }
}

struct MeterMergeView: View {
    @Bindable var store: StoreOf<MeterMergeFeature>

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.candidates) { candidate in
                        let isSelected = store.selectedMeterID == candidate.id
                        Button {
                            store.send(.meterTapped(candidate.id))
                        } label: {
                            HStack {
                                Text(candidate.meter.name)
                                Spacer()
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .opacity(isSelected ? 1 : 0)
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                } footer: {
                    Text("Choose the meter this one replaced. Its devices come before the ones here.", bundle: .module)
                }
                if !store.choices.isEmpty {
                    Section {
                        ForEach($store.choices) { $choice in
                            Picker(selection: $choice.target) {
                                Text("New Register", bundle: .module)
                                    .tag(Register.ID?.none)
                                ForEach(store.registers) { register in
                                    Text(register.name)
                                        .tag(Register.ID?.some(register.id))
                                }
                            } label: {
                                Text(choice.name)
                            }
                        }
                    } header: {
                        Text("Registers", bundle: .module)
                    } footer: {
                        Text("Each register's readings go to the register chosen here. Registers with the same name are matched already.", bundle: .module)
                    }
                }
            }
            .navigationTitle(Text("Replaced Meter", bundle: .module))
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
}

#Preview(traits: .previewCatalog) {
    let meter = Meter(id: UUID(1), name: "Electricity", kind: .electricity)
    let old = Meter(id: UUID(2), name: "Electricity old", kind: .electricity)
    let state = MeterMergeFeature.State(
        meter: meter,
        registers: [Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour), Register(id: UUID(2), meterID: UUID(1), name: "NT", unit: .wattHour)],
        candidates: [
            MeterMergeFeature.Candidate(
                meter: old,
                registers: [Register(id: UUID(3), meterID: UUID(2), name: "HT", unit: .wattHour), Register(id: UUID(4), meterID: UUID(2), name: "Day", unit: .wattHour)]
            )
        ]
    )
    MeterMergeView(store: Store(initialState: state) { MeterMergeFeature() })
}
