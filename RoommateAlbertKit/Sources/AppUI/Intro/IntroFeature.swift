import ComposableArchitecture
import Models
import SQLiteData
import SwiftUI

/// The introduction on first launch, in the shape of 1.4.4's: a page of what the app does, then
/// a page that sets up the first meter and, where the previous version left data on this device,
/// offers its import. ``AppFeature`` presents it while its `showIntro` flag is set and clears the
/// flag however the sheet closes, so it shows once; Settings opens it again.
@Reducer
public struct IntroFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var addMeter: MeterFormFeature.State?
        /// The meters stored so far; the setup page ticks off its first step once there is one.
        @Fetch(MeterNamesRequest()) public var meterNames = [String]()
        public var page = Page.features
        /// Whether the previous version's database or an automatic backup is on this device.
        public var previousVersionFound = false

        public init() {}
    }

    /// Raw values are the names the inspector reports.
    public enum Page: String, CaseIterable, Sendable {
        case features
        case setup
    }

    public enum Action: BindableAction {
        case addMeter(PresentationAction<MeterFormFeature.Action>)
        case addMeterButtonTapped
        case binding(BindingAction<State>)
        case continueButtonTapped
        case delegate(Delegate)
        case doneButtonTapped
        case importAreaButtonTapped
        case previousVersionChecked(found: Bool)
        case task

        @CasePathable
        public enum Delegate: Equatable, Sendable {
            /// The user wants the previous version's data; the intro closes into the import area.
            case importAreaRequested
        }
    }

    @Dependency(\.dismiss) var dismiss
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .addMeter, .binding, .delegate:
                return .none

            case .addMeterButtonTapped:
                state.addMeter = MeterFormFeature.State(firstRegisterID: uuid())
                return .none

            case .continueButtonTapped:
                state.page = .setup
                return .none

            case .doneButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .importAreaButtonTapped:
                return .send(.delegate(.importAreaRequested))

            case let .previousVersionChecked(found):
                state.previousVersionFound = found
                return .none

            case .task:
                return .run { send in
                    await send(.previousVersionChecked(found: LegacyImportFeature.previousVersionDataExists()))
                }
            }
        }
        .ifLet(\.$addMeter, action: \.addMeter) {
            MeterFormFeature()
        }
    }
}

/// The names of all meters, for the intro's setup page.
public struct MeterNamesRequest: FetchKeyRequest {
    public init() {}

    public func fetch(_ db: Database) throws -> [String] {
        try Meter.order(by: \.name).select(\.name).fetchAll(db)
    }
}

struct IntroView: View {
    @Bindable var store: StoreOf<IntroFeature>

    var body: some View {
        Group {
            #if os(iOS)
                // Pages swipe like 1.4.4's; the buttons say where to go, so no page dots.
                TabView(selection: $store.page) {
                    IntroFeaturesPage(store: store)
                        .tag(IntroFeature.Page.features)
                    IntroSetupPage(store: store)
                        .tag(IntroFeature.Page.setup)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            #else
                switch store.page {
                case .features:
                    IntroFeaturesPage(store: store)

                case .setup:
                    IntroSetupPage(store: store)
                }
            #endif
        }
        .fontDesign(.rounded)
        .task { await store.send(.task).finish() }
        .sheet(item: $store.scope(state: \.addMeter, action: \.addMeter)) { store in
            MeterFormView(store: store)
                .interactiveDismissDisabled()
        }
    }
}

/// What the app does, one row per idea, as 1.4.4's first page listed them.
private struct IntroFeaturesPage: View {
    let store: StoreOf<IntroFeature>

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 12) {
                    IntroEmblem()
                    Text("Roommate Albert", bundle: .module)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Meter readings from the photos you take anyway.", bundle: .module)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 24) {
                    IntroRow(systemImage: "camera.viewfinder", color: .blue) {
                        Text("Readings from photos", bundle: .module)
                    } description: {
                        Text("Take a photo of your meter as usual. Roommate Albert finds it in your library and reads the value.", bundle: .module)
                    }
                    IntroRow(systemImage: "checkmark.circle.fill", color: .green) {
                        Text("One tap to confirm", bundle: .module)
                    } description: {
                        Text("Every value is a suggestion. You confirm it with one tap or correct it.", bundle: .module)
                    }
                    IntroRow(systemImage: "gauge.with.dots.needle.33percent", color: .orange) {
                        Text("All your meters", bundle: .module)
                    } description: {
                        Text("Electricity, gas, water and heat, also with day and night registers.", bundle: .module)
                    }
                    IntroRow(systemImage: "chart.bar.xaxis", color: .yellow) {
                        Text("Statistics & costs", bundle: .module)
                    } description: {
                        Text("See your consumption per day, month and year, and what it costs with your own tariffs.", bundle: .module)
                    }
                    IntroRow(systemImage: "lock.shield.fill", color: .teal) {
                        Text("Stays on your device", bundle: .module)
                    } description: {
                        Text("Photos are read on your device. Backups and a ZIP export keep your data safe.", bundle: .module)
                    }
                    IntroRow(systemImage: "heart.fill", color: .pink) {
                        Text("Indie developer", bundle: .module)
                    } description: {
                        Text("Support and get support from an indie developer.", bundle: .module)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 48)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            IntroButtons {
                Button {
                    store.send(.continueButtonTapped, animation: .default)
                } label: {
                    Text("Let's get started 🚀", bundle: .module)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
        }
    }
}

/// The first steps, as 1.4.4's second page set up the first meter: here the meter form opens on
/// top, and the step is ticked off once a meter exists.
private struct IntroSetupPage: View {
    let store: StoreOf<IntroFeature>

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Get Started", bundle: .module)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Three steps, and your readings come in by themselves.", bundle: .module)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                if store.previousVersionFound {
                    IntroImportCard(store: store)
                }
                VStack(alignment: .leading, spacing: 24) {
                    IntroStep(number: 1, isDone: !store.meterNames.isEmpty) {
                        Text("Add a meter", bundle: .module)
                    } description: {
                        if store.meterNames.isEmpty {
                            Text("Give it a name and a photo. New photos of the meter are recognized by this photo and its serial number.", bundle: .module)
                        } else {
                            Text(store.meterNames.formatted(.list(type: .and)))
                        }
                    }
                    IntroStep(number: 2, isDone: false) {
                        Text("Photograph your meters", bundle: .module)
                    } description: {
                        Text("Whenever you read a meter, take a photo with the Camera app. That is all.", bundle: .module)
                    }
                    IntroStep(number: 3, isDone: false) {
                        Text("Confirm in Review", bundle: .module)
                    } description: {
                        Text("Roommate Albert finds the photos and proposes each value. One tap stores it.", bundle: .module)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 48)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            IntroButtons {
                if store.meterNames.isEmpty {
                    Button {
                        store.send(.addMeterButtonTapped)
                    } label: {
                        Text("Add Meter", bundle: .module)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    Button {
                        store.send(.doneButtonTapped)
                    } label: {
                        Text("Later", bundle: .module)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderless)
                } else {
                    Button {
                        store.send(.doneButtonTapped)
                    } label: {
                        Text("Done", bundle: .module)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
    }
}

/// Offered only where the previous version left data: its import, which the import area runs.
private struct IntroImportCard: View {
    let store: StoreOf<IntroFeature>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Data from the previous version found", bundle: .module)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.tint)
            }
            .font(.headline)
            Text("Import its meters, readings and tariffs and carry on where you left off. Nothing is imported until you confirm.", bundle: .module)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                store.send(.importAreaButtonTapped)
            } label: {
                Label { Text("Import Data", bundle: .module) } icon: { Image(systemName: "tray.and.arrow.down") }
            }
            .buttonStyle(.glassProminent)
            .padding(.top, 4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 24))
    }
}

/// The app icon's motif: a white house with a red bolt on ink.
struct IntroEmblem: View {
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat = 72) {
        _size = ScaledMetric(wrappedValue: size)
    }

    var body: some View {
        Image(systemName: "house.fill")
            .font(.system(size: size * 0.5))
            .foregroundStyle(.white)
            .overlay(alignment: .center) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.22))
                    .foregroundStyle(.red)
                    .offset(y: size * 0.05)
            }
            .frame(width: size, height: size)
            .background(Color(red: 0.11, green: 0.13, blue: 0.2).gradient, in: .rect(cornerRadius: size * 0.225))
            .accessibilityHidden(true)
    }
}

/// An idea of the features page: a tinted symbol, a title and a line or two.
private struct IntroRow<Title: View, Description: View>: View {
    let systemImage: String
    let color: Color
    @ViewBuilder let title: Title
    @ViewBuilder let description: Description
    @ScaledMetric private var size = 44

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(color.gradient, in: .rect(cornerRadius: size / 4))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.headline)
                description
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A numbered step of the setup page; a done step shows a checkmark instead of its number.
private struct IntroStep<Title: View, Description: View>: View {
    let number: Int
    let isDone: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let description: Description
    @ScaledMetric private var size = 36

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle()
                    .fill(isDone ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.accentColor.gradient))
                if isDone {
                    Image(systemName: "checkmark")
                        .font(.headline.bold())
                } else {
                    Text(number, format: .number)
                        .font(.headline)
                }
            }
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.headline)
                description
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isDone ? .isSelected : [])
    }
}

/// The page's buttons, pinned above the bottom edge in the system's large size.
private struct IntroButtons<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 12) {
            content
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: 560)
    }
}

#Preview(traits: .previewCatalog) {
    IntroView(store: Store(initialState: IntroFeature.State()) { IntroFeature() })
}
