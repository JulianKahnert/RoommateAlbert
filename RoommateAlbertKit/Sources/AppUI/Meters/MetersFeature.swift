import ComposableArchitecture
import Models
import SQLiteData
import SwiftUI

/// The meters tab: every metering point with the latest reading of each register.
@Reducer
public struct MetersFeature {
    @Reducer
    public enum Destination {
        case add(MeterFormFeature)
        case detail(MeterDetailFeature)
    }

    @ObservableState
    public struct State: Equatable {
        @Presents public var destination: Destination.State?
        public var reimportBanner = ReimportBannerFeature.State()
        @Fetch(MeterListRequest()) public var rows = [MeterListRequest.Row]()

        public init() {}
    }

    public enum Action {
        case addButtonTapped
        case destination(PresentationAction<Destination.Action>)
        case meterTapped(Meter.ID)
        case reimportBanner(ReimportBannerFeature.Action)
    }

    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        Scope(state: \.reimportBanner, action: \.reimportBanner) {
            ReimportBannerFeature()
        }
        Reduce { state, action in
            switch action {
            case .addButtonTapped:
                state.destination = .add(MeterFormFeature.State(firstRegisterID: uuid()))
                return .none

            case .destination, .reimportBanner:
                return .none

            case let .meterTapped(id):
                state.destination = .detail(MeterDetailFeature.State(meterID: id))
                return .none
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }
}

extension MetersFeature.Destination.State: Equatable {}

struct MetersView: View {
    @Bindable var store: StoreOf<MetersFeature>

    var body: some View {
        NavigationStack {
            List {
                ReimportBannerSection(store: store.scope(state: \.reimportBanner, action: \.reimportBanner))
                ForEach(store.rows.filter { !$0.meter.isArchived }) { row in
                    meterButton(row)
                        .foregroundStyle(.primary)
                }
                let archived = store.rows.filter(\.meter.isArchived)
                if !archived.isEmpty {
                    Section {
                        ForEach(archived) { row in
                            meterButton(row)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Archived", bundle: .module)
                    }
                }
            }
            .overlay {
                // It would cover the reimport banner, which stays above any empty state.
                if store.rows.isEmpty, !store.reimportBanner.isVisible {
                    ContentUnavailableView {
                        Label { Text("No Meters", bundle: .module) } icon: { Image(systemName: "gauge.with.dots.needle.33percent") }
                    } description: {
                        Text("Add a meter with a photo, and readings in new photos of it are found for you.", bundle: .module)
                    } actions: {
                        Button {
                            store.send(.addButtonTapped)
                        } label: {
                            Text("Add Meter", bundle: .module)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle(Text("Meters", bundle: .module))
            .task { await store.send(.reimportBanner(.task)).finish() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.send(.addButtonTapped)
                    } label: {
                        Label { Text("Add Meter", bundle: .module) } icon: { Image(systemName: "plus") }
                    }
                }
            }
            .navigationDestination(item: $store.scope(state: \.destination?.detail, action: \.destination.detail)) { store in
                MeterDetailView(store: store)
            }
            .sheet(item: $store.scope(state: \.destination?.add, action: \.destination.add)) { store in
                MeterFormView(store: store)
                    .interactiveDismissDisabled()
            }
        }
    }

    private func meterButton(_ row: MeterListRequest.Row) -> some View {
        Button {
            store.send(.meterTapped(row.id))
        } label: {
            MeterRow(row: row)
        }
    }
}

/// A meter with its kind, and the latest reading and its date for every register.
private struct MeterRow: View {
    let row: MeterListRequest.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            MeterKindIcon(kind: row.meter.kind)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.meter.name)
                    .font(.headline)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
                ForEach(row.registers) { status in
                    RegisterStatusLine(status: status, showsName: row.registers.count > 1)
                }
            }
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct RegisterStatusLine: View {
    let status: MeterListRequest.RegisterStatus
    let showsName: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if showsName {
                Text(status.register.name)
                    .foregroundStyle(.secondary)
            }
            if let reading = status.latestReading {
                ReadingValueText(value: reading.value, scale: status.displayScale, fractionDigits: status.fractionDigits)
                Spacer()
                Text(reading.readAt, format: .dateTime.day().month().year())
                    .foregroundStyle(.secondary)
            } else {
                Text("No readings yet", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }
}

#Preview(traits: .previewCatalog) {
    MetersView(store: Store(initialState: MetersFeature.State()) { MetersFeature() })
}
