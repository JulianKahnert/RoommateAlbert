import Charts
import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "Statistics")

/// The statistics tab: consumption per month for a year, and the days of a month, per meter; or,
/// in the costs mode, what the consumption costs at the meters' tariffs, all meters added up.
///
/// The pattern comes from the old app: pick a year, tap a month, tap a day.
@Reducer
public struct StatisticsFeature {
    /// What the tab shows; the year and month chosen stay when it changes.
    public enum Mode: String, CaseIterable, Equatable, Sendable {
        case consumption
        case costs
    }

    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Never>?
        @Presents public var manualReading: ManualReadingFeature.State?
        public let calendar: Calendar
        public var mode = Mode.consumption
        public var selectedDay: Date?
        public var selectedMeterID: Meter.ID?
        public var selectedMonth: Date?
        public var selectedYear: Int?
        @Fetch public var statistics: [StatisticsRequest.MeterStatistics]

        public init() {
            @Dependency(\.calendar) var calendar
            self.calendar = calendar
            _statistics = Fetch(wrappedValue: [], StatisticsRequest(calendar: calendar))
        }

        /// The chosen meter, or the first one with consumption, or the first one.
        public var meter: StatisticsRequest.MeterStatistics? {
            statistics.first { $0.id == selectedMeterID } ?? statistics.first { !$0.years.isEmpty } ?? statistics.first
        }

        /// The pickers read the meter shown, which is the default one until the user picks.
        public var meterID: Meter.ID? { meter?.id }

        /// The chosen year, or the latest one with consumption.
        public var year: Int? {
            guard let meter else { return nil }
            if let selectedYear, meter.years.contains(selectedYear) {
                return selectedYear
            }
            return meter.series
                .flatMap(\.monthly)
                .map { calendar.component(.year, from: $0.start) }
                .max()
        }

        /// The start of the chosen month, or of the latest month with consumption in ``year``, or
        /// with a reading where no month of ``year`` has consumption.
        public var month: Date? {
            guard let meter, let year else { return nil }
            if let selectedMonth, calendar.component(.year, from: selectedMonth) == year {
                return selectedMonth
            }
            let consumption = meter.series.flatMap(\.monthly).map(\.start)
            let readings = meter.series.flatMap(\.readings).compactMap { calendar.dateInterval(of: .month, for: $0.readAt)?.start }
            return latest(in: year, of: consumption) ?? latest(in: year, of: readings)
        }

        /// The chosen day, as long as it lies in ``month``.
        public var day: Date? {
            guard let selectedDay, let month, calendar.isDate(selectedDay, equalTo: month, toGranularity: .month) else {
                return nil
            }
            return selectedDay
        }

        public var yearInterval: DateInterval? {
            year.flatMap { calendar.date(from: DateComponents(year: $0)) }.flatMap { calendar.dateInterval(of: .year, for: $0) }
        }

        public var monthInterval: DateInterval? {
            month.flatMap { calendar.dateInterval(of: .month, for: $0) }
        }

        /// The shown meter's readings in ``monthInterval``, newest first, across its registers.
        public var monthReadings: [MonthReading] {
            guard let meter, let monthInterval else { return [] }
            return meter.series
                .flatMap { series in
                    series.readings
                        .filter { monthInterval.start <= $0.readAt && $0.readAt < monthInterval.end }
                        .map { MonthReading(reading: $0, register: series.register) }
                }
                .sorted { ($0.reading.readAt, $1.register.name) > ($1.reading.readAt, $0.register.name) }
        }

        public func values(_ values: [ConsumptionValue], in interval: DateInterval?) -> [ConsumptionValue] {
            guard let interval else { return [] }
            return values.filter { interval.start <= $0.start && $0.start < interval.end }
        }

        /// The meter "Add Tariff" opens: the first by name that is not archived.
        public var tariffMeter: StatisticsRequest.MeterStatistics? {
            statistics.first { !$0.meter.isArchived }
        }

        /// The meters with a tariff: the costs mode adds up what these cost, and leaves out the rest.
        public var costMeters: [StatisticsRequest.MeterStatistics] {
            statistics.filter { !$0.tariffs.isEmpty }
        }

        /// The cost meters with costs in `interval`, so a meter before its first tariff or after
        /// its last reading shows no row of zeros.
        public func costMeters(in interval: DateInterval?) -> [StatisticsRequest.MeterStatistics] {
            costMeters.filter { !costValues($0.monthlyCosts, in: interval).isEmpty }
        }

        /// Which shade of its kind's color each cost meter gets: 0 for the first meter of a kind, 1
        /// for the second, and so on, so two meters of one kind tell apart.
        public var costShades: [Meter.ID: Int] {
            var perKind: [Meter.Kind: Int] = [:]
            var shades: [Meter.ID: Int] = [:]
            for meter in costMeters {
                shades[meter.id] = perKind[meter.meter.kind, default: 0]
                perKind[meter.meter.kind, default: 0] += 1
            }
            return shades
        }

        /// From the first to the last day with costs in `interval`, across the cost meters, when
        /// these leave days of it out; `nil` when the costs cover it all or there are none. A day
        /// has costs only between two readings, so the latest month mostly ends early.
        public func partialCostDays(in interval: DateInterval) -> Range<Date>? {
            let days = costMeters.flatMap { costValues($0.dailyCosts, in: interval) }.map(\.start)
            guard let first = days.min(), let last = days.max(), let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) else {
                return nil
            }
            return first > interval.start || last < lastDay ? first..<last : nil
        }

        /// Every year in which a meter has costs, ascending.
        public var costYears: [Int] {
            Set(costMeters.flatMap(\.monthlyCosts).map { calendar.component(.year, from: $0.start) }).sorted()
        }

        /// The chosen year when a meter has costs in it, else the latest year with costs.
        public var costYear: Int? {
            if let selectedYear, costYears.contains(selectedYear) {
                return selectedYear
            }
            return costYears.last
        }

        /// The start of the chosen month when it lies in ``costYear``, else of the latest month in
        /// it with costs.
        public var costMonth: Date? {
            guard let costYear else { return nil }
            if let selectedMonth, calendar.component(.year, from: selectedMonth) == costYear {
                return selectedMonth
            }
            return costMeters
                .flatMap(\.monthlyCosts)
                .map(\.start)
                .filter { calendar.component(.year, from: $0) == costYear }
                .max()
        }

        public var costYearInterval: DateInterval? {
            costYear.flatMap { calendar.date(from: DateComponents(year: $0)) }.flatMap { calendar.dateInterval(of: .year, for: $0) }
        }

        public var costMonthInterval: DateInterval? {
            costMonth.flatMap { calendar.dateInterval(of: .month, for: $0) }
        }

        /// What a month of ``costYear`` costs on average: the sum of each meter's average over its
        /// days with costs. `nil` without any.
        public var costAveragePerMonth: Int? {
            let averages = costMeters.compactMap { Costs.averagePerMonth(of: costValues($0.dailyCosts, in: costYearInterval)) }
            return averages.isEmpty ? nil : averages.reduce(0, Money.adding)
        }

        /// ``costYear`` against the year before, over the days both have costs for, all meters added
        /// up. `nil` when no meter has costs on a day of both years.
        public var costComparison: CostComparison? {
            guard let costYear else { return nil }
            let comparisons = costMeters.compactMap { Costs.comparison(of: $0.dailyCosts, year: costYear, calendar: calendar) }
            return comparisons.first.map { first in comparisons.dropFirst().reduce(first, +) }
        }

        public func costValues(_ values: [CostValue], in interval: DateInterval?) -> [CostValue] {
            guard let interval else { return [] }
            return values.filter { interval.start <= $0.start && $0.start < interval.end }
        }

        /// The sum of the `values` that start in `interval`.
        public func costs(_ values: [CostValue], in interval: DateInterval?) -> CostValue {
            let inside = costValues(values, in: interval)
            return CostValue(
                start: interval?.start ?? .distantPast,
                usage: inside.reduce(0) { Money.adding($0, $1.usage) },
                baseFee: inside.reduce(0) { Money.adding($0, $1.baseFee) },
                feedIn: inside.reduce(0) { Money.adding($0, $1.feedIn) }
            )
        }

        private func latest(in year: Int, of months: [Date]) -> Date? {
            months.filter { calendar.component(.year, from: $0) == year }.max()
        }

        func swaps(in interval: DateInterval?) -> [Date] {
            guard let interval, let meter else { return [] }
            return meter.deviceSwaps.filter { interval.contains($0) }
        }

        /// The gaps of `meters` that overlap `interval`, for the footer that says what is missing.
        public func gaps(of meters: [StatisticsRequest.MeterStatistics], in interval: DateInterval?) -> [Gap] {
            guard let interval else { return [] }
            return meters.flatMap { meter in
                meter.gaps
                    .filter { $0.start < interval.end && interval.start < $0.end }
                    .map { Gap(meterName: meter.meter.name, interval: $0) }
            }
        }

        /// `values` cut where a day is missing, so the daily line does not bridge a gap.
        public func segments(of values: [ConsumptionValue]) -> [[ConsumptionValue]] {
            var segments: [[ConsumptionValue]] = []
            for value in values {
                if let last = segments.last?.last, calendar.date(byAdding: .day, value: 1, to: last.start) == value.start {
                    segments[segments.count - 1].append(value)
                } else {
                    segments.append([value])
                }
            }
            return segments
        }
    }

    /// A span no device of a meter covers (`Consumption.gaps`).
    public struct Gap: Hashable, Sendable {
        public var meterName: String
        public var interval: DateInterval
    }

    /// A reading of the chosen month with the register it counts.
    public struct MonthReading: Equatable, Identifiable, Sendable {
        public var reading: Reading
        public var register: Register

        public var id: Reading.ID { reading.id }
    }

    public enum Action {
        /// Handled by `AppFeature`, which opens the tariff form in the meters tab.
        case addTariffButtonTapped
        case alert(PresentationAction<Never>)
        case daySelected(Date?)
        case deleteFailed(any Error)
        case manualReading(PresentationAction<ManualReadingFeature.Action>)
        case meterSelected(Meter.ID?)
        case modeSelected(Mode)
        case monthSelected(Date?)
        case readingTapped(Reading.ID)
        case readingsDeleted([Reading.ID])
        case yearSelected(Int?)
    }

    @Dependency(\.defaultDatabase) var database

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            // Charts clears its selection when the finger lifts; the last tap stays chosen.
            case .daySelected(nil), .meterSelected(nil), .monthSelected(nil), .yearSelected(nil):
                return .none

            case let .daySelected(date?):
                state.selectedDay = state.calendar.startOfDay(for: date)
                return .none

            case .addTariffButtonTapped, .alert, .manualReading:
                return .none

            case let .deleteFailed(error):
                state.alert = .deletingFailed(error)
                return .none

            case let .meterSelected(id?):
                state.selectedMeterID = id
                state.selectedYear = nil
                state.selectedMonth = nil
                state.selectedDay = nil
                return .none

            case let .modeSelected(mode):
                state.mode = mode
                return .none

            case let .monthSelected(date?):
                let month = state.calendar.dateInterval(of: .month, for: date)?.start
                guard month != (state.mode == .costs ? state.costMonth : state.month) else { return .none }
                state.selectedMonth = month
                state.selectedDay = nil
                return .none

            case let .readingTapped(id):
                guard let meter = state.meter else { return .none }
                let history = meter.series.flatMap(\.readings)
                guard let reading = history.first(where: { $0.id == id }) else { return .none }
                state.manualReading = ManualReadingFeature.State(
                    editing: reading,
                    devices: meter.devices,
                    registers: meter.series.map(\.register),
                    history: history
                )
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

            case let .yearSelected(year?):
                state.selectedYear = year
                state.selectedMonth = nil
                state.selectedDay = nil
                return .none
            }
        }
        .ifLet(\.$alert, action: \.alert)
        .ifLet(\.$manualReading, action: \.manualReading) {
            ManualReadingFeature()
        }
    }
}

struct StatisticsView: View {
    @Bindable var store: StoreOf<StatisticsFeature>

    var body: some View {
        NavigationStack {
            List {
                modePicker
                switch store.mode {
                case .consumption:
                    consumption

                case .costs:
                    costs
                }
            }
            .overlay { emptyState }
            .navigationTitle(Text("Statistics", bundle: .module))
            .alert($store.scope(state: \.alert, action: \.alert))
            .sheet(item: $store.scope(state: \.manualReading, action: \.manualReading)) { store in
                ManualReadingView(store: store)
            }
        }
    }

    // Always shown, so the costs are easy to find before a tariff exists.
    private var modePicker: some View {
        Section {
            Picker(selection: $store.mode.sending(\.modeSelected)) {
                Text("Consumption", bundle: .module).tag(StatisticsFeature.Mode.consumption)
                Text("Costs", bundle: .module).tag(StatisticsFeature.Mode.costs)
            } label: {
                Text("Show", bundle: .module)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var consumption: some View {
        if let meter = store.meter {
            pickers(meter: meter)
        }
        // A row being removed re-renders once with the new state, so the charts get unwrapped
        // values: a nil interval there laid out a month axis over millennia and hung the app.
        if let meter = store.meter, let yearInterval = store.state.yearInterval, let month = store.month, let monthInterval = store.state.monthInterval {
            Section {
                MonthlyChart(store: store, meter: meter, yearInterval: yearInterval, month: month)
            } header: {
                Text("Consumption per Month", bundle: .module)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.state.swaps(in: yearInterval), id: \.self) { swap in
                        Text("Dashed line: meter replaced on \(swap, format: .dateTime.day().month().year())", bundle: .module)
                    }
                    Text("Tap a month to see its days.", bundle: .module)
                }
            }
            Section {
                DailyChart(store: store, meter: meter, monthInterval: monthInterval, day: store.day)
                ForEach(meter.series) { series in
                    LabeledContent {
                        ReadingValueText(
                            value: store.state.values(series.daily, in: monthInterval).reduce(0) { $0 + $1.value },
                            scale: DisplayScale(series.register.unit),
                            fractionDigits: meter.currentFractionDigits
                        )
                    } label: {
                        Text("Total \(series.register.name)", bundle: .module)
                    }
                }
                if !store.state.costValues(meter.monthlyCosts, in: monthInterval).isEmpty {
                    LabeledContent {
                        MoneyText(amount: store.state.costs(meter.monthlyCosts, in: monthInterval).total)
                    } label: {
                        Text("Costs", bundle: .module)
                    }
                }
            } header: {
                Text(month, format: .dateTime.month(.wide).year())
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    GapTexts(gaps: store.state.gaps(of: [meter], in: monthInterval))
                    Text("Dots mark days with a reading. Tap a day for its values.", bundle: .module)
                }
            }
            readings(meter: meter, month: month)
        }
    }

    // What the meters with a tariff cost, added up: the currency is the one unit they share.
    @ViewBuilder
    private var costs: some View {
        if !store.costMeters.isEmpty, let year = store.costYear, let yearInterval = store.state.costYearInterval, let month = store.costMonth, let monthInterval = store.state.costMonthInterval {
            costSections(year: year, yearInterval: yearInterval, month: month, monthInterval: monthInterval)
        }
    }

    // Over the list, as in Meters: a list row would put the view on a card and draw its button
    // as a plain row.
    @ViewBuilder
    private var emptyState: some View {
        switch store.mode {
        case .consumption:
            if store.meter == nil || store.state.yearInterval == nil || store.month == nil || store.state.monthInterval == nil {
                ContentUnavailableView {
                    Label { Text("No Readings Yet", bundle: .module) } icon: { Image(systemName: "chart.bar") }
                } description: {
                    Text("Consumption shows up once a meter has two readings.", bundle: .module)
                }
            }

        case .costs:
            if store.costMeters.isEmpty {
                ContentUnavailableView {
                    Label { Text("No Tariffs Yet", bundle: .module) } icon: { Image(systemName: "wallet.bifold.fill") }
                } description: {
                    Text("Add a tariff to a meter to see what its consumption costs.", bundle: .module)
                } actions: {
                    if store.tariffMeter != nil {
                        Button {
                            store.send(.addTariffButtonTapped)
                        } label: {
                            Text("Add Tariff", bundle: .module)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if store.costYear == nil || store.state.costYearInterval == nil || store.costMonth == nil || store.state.costMonthInterval == nil {
                ContentUnavailableView {
                    Label { Text("No Costs Yet", bundle: .module) } icon: { Image(systemName: "banknote") }
                } description: {
                    Text("Costs show up once a meter with a tariff has consumption.", bundle: .module)
                }
            }
        }
    }

    @ViewBuilder
    private func costSections(year: Int, yearInterval: DateInterval, month: Date, monthInterval: DateInterval) -> some View {
        let meters = store.costMeters
        let shades = store.costShades
        let comparison = store.state.costComparison?.change
        Section {
            Picker(selection: $store.costYear.sending(\.yearSelected)[fallback: year]) {
                ForEach(store.costYears, id: \.self) { year in
                    Text(verbatim: String(year)).tag(year)
                }
            } label: {
                Text("Year", bundle: .module)
            }
        }
        Section {
            CostsChart(store: store, meters: meters, shades: shades, yearInterval: yearInterval, month: month, average: store.costAveragePerMonth)
        } header: {
            Text("Costs per Month", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Tap a month to see what each meter cost.", bundle: .module)
                if store.costAveragePerMonth != nil {
                    Text("Dashed line: average per month.", bundle: .module)
                }
            }
        }
        Section {
            ForEach(store.state.costMeters(in: monthInterval)) { meter in
                CostMeterRow(
                    meter: meter.meter,
                    color: costColor(of: meter.meter, shade: shades[meter.id] ?? 0),
                    cost: store.state.costs(meter.monthlyCosts, in: monthInterval)
                )
            }
            LabeledContent {
                MoneyText(amount: meters.reduce(0) { Money.adding($0, store.state.costs($1.monthlyCosts, in: monthInterval).total) })
                    .fontWeight(.semibold)
            } label: {
                Text("Total", bundle: .module)
                    .fontWeight(.semibold)
            }
        } header: {
            Text(month, format: .dateTime.month(.wide).year())
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let days = store.state.partialCostDays(in: monthInterval) {
                    Text("Costs cover only \(days, format: .interval.day().month()), the days between two readings.", bundle: .module)
                }
                GapTexts(gaps: store.state.gaps(of: meters, in: monthInterval))
                Text("Meters without a tariff, and days before a meter's first tariff, are left out.", bundle: .module)
            }
        }
        Section {
            LabeledContent {
                MoneyText(amount: meters.reduce(0) { Money.adding($0, store.state.costs($1.monthlyCosts, in: yearInterval).total) })
            } label: {
                Text("Total", bundle: .module)
            }
            if let average = store.costAveragePerMonth {
                LabeledContent {
                    MoneyText(amount: average)
                } label: {
                    Text("Average per Month", bundle: .module)
                }
            }
            if let comparison {
                LabeledContent {
                    // No sign on a change that rounds to 0 %, which would read "-0 %" or "+0 %".
                    Text(comparison, format: .percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
                        .monospacedDigit()
                        .foregroundStyle(changeColor(comparison))
                } label: {
                    Text("Compared with \(String(year - 1))", bundle: .module)
                }
            }
        } header: {
            Text(verbatim: String(year))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if comparison != nil {
                    Text("Compares only the days both years have costs for.", bundle: .module)
                }
                Text("Costs are only estimates and can differ from your bill.", bundle: .module)
            }
        }
    }

    /// Orange when costs rose, green when they fell; a change that rounds to 0 % is neither.
    private func changeColor(_ change: Double) -> Color {
        guard abs(change) >= 0.005 else { return .secondary }
        return change > 0 ? .orange : .green
    }

    private func readings(meter: StatisticsRequest.MeterStatistics, month: Date) -> some View {
        let readings = store.state.monthReadings
        return Section {
            if readings.isEmpty {
                Text("No readings this month.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            ForEach(readings) { item in
                Button {
                    store.send(.readingTapped(item.id))
                } label: {
                    ReadingRow(
                        reading: item.reading,
                        register: item.register,
                        scale: DisplayScale(item.register.unit),
                        fractionDigits: meter.fractionDigits(of: item.reading),
                        showsRegisterName: meter.series.count > 1
                    )
                }
                .foregroundStyle(.primary)
            }
            .onDelete { offsets in
                store.send(.readingsDeleted(offsets.map { readings[$0].id }))
            }
        } header: {
            Text("Readings in \(month, format: .dateTime.month(.wide).year())", bundle: .module)
        }
    }

    // A row being removed re-renders once with the new state; the fallbacks keep its selection a
    // valid tag there, where `nil` logged "Picker: the selection "nil" is invalid".
    private func pickers(meter: StatisticsRequest.MeterStatistics) -> some View {
        Section {
            if store.statistics.count > 1 {
                Picker(selection: $store.meterID.sending(\.meterSelected)[fallback: meter.id]) {
                    ForEach(store.statistics) { statistics in
                        Label { Text(statistics.meter.name) } icon: { Image(systemName: statistics.meter.kind.systemImage) }
                            .tag(statistics.id)
                    }
                } label: {
                    Text("Meter", bundle: .module)
                }
            }
            if let year = store.year {
                Picker(selection: $store.year.sending(\.yearSelected)[fallback: year]) {
                    ForEach(meter.years, id: \.self) { year in
                        Text(verbatim: String(year)).tag(year)
                    }
                } label: {
                    Text("Year", bundle: .module)
                }
            }
        }
    }
}

/// Bars per month of the chosen year, one series per register, the chosen month highlighted.
private struct MonthlyChart: View {
    @Bindable var store: StoreOf<StatisticsFeature>
    let meter: StatisticsRequest.MeterStatistics
    let yearInterval: DateInterval
    // Passed in, not read from `store` in the marks: Charts reuses marks whose closures capture
    // unchanged values, and kept the previous month highlighted.
    let month: Date

    var body: some View {
        Chart {
            ForEach(meter.series) { series in
                ForEach(store.state.values(series.monthly, in: yearInterval), id: \.start) { value in
                    BarMark(
                        x: .value(Text("Month", bundle: .module), value.start, unit: .month),
                        y: .value(Text("Consumption", bundle: .module), DisplayScale(series.register.unit).measurement(value.value).value)
                    )
                    .foregroundStyle(by: .value(Text("Register", bundle: .module), series.register.name))
                    .position(by: .value(Text("Register", bundle: .module), series.register.name))
                    .opacity(value.start == month ? 1 : 0.35)
                }
            }
            ForEach(store.state.swaps(in: yearInterval), id: \.self) { swap in
                SwapMark(date: swap)
            }
        }
        .chartXScale(domain: yearInterval.start...yearInterval.end)
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { _ in
                AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
            }
        }
        .chartYAxisLabel(unitSymbol(meter))
        .chartLegend(meter.series.count > 1 ? .automatic : .hidden)
        .chartXSelection(value: $store.selectedMonth.sending(\.monthSelected))
        .frame(height: 220)
        .padding(.vertical, 8)
    }
}

/// The days of the chosen month as a line per register, days with a reading as dots, and a box
/// with the chosen day's values.
private struct DailyChart: View {
    @Bindable var store: StoreOf<StatisticsFeature>
    let meter: StatisticsRequest.MeterStatistics
    let monthInterval: DateInterval
    let day: Date?

    var body: some View {
        Chart {
            ForEach(meter.series) { series in
                let daily = store.state.values(series.daily, in: monthInterval)
                // A series per stretch of days: one line per register would be drawn across a gap.
                let segments: [[ConsumptionValue]] = store.state.segments(of: daily)
                ForEach(Array(segments.enumerated()), id: \.offset) { (index: Int, segment: [ConsumptionValue]) in
                    DailyLine(segment: segment, lineID: "\(series.register.id) \(index)", registerName: series.register.name, scale: DisplayScale(series.register.unit))
                }
                ForEach(readingDays(series, daily: daily), id: \.start) { value in
                    PointMark(
                        x: .value(Text("Day", bundle: .module), value.start, unit: .day),
                        y: .value(Text("Consumption", bundle: .module), DisplayScale(series.register.unit).measurement(value.value).value)
                    )
                    .foregroundStyle(by: .value(Text("Register", bundle: .module), series.register.name))
                    .symbolSize(60)
                }
            }
            ForEach(store.state.swaps(in: monthInterval), id: \.self) { swap in
                SwapMark(date: swap)
            }
            if let day {
                RuleMark(x: .value(Text("Day", bundle: .module), day, unit: .day))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        DayBox(day: day, meter: meter, calendar: store.calendar)
                    }
            }
        }
        .chartXScale(domain: monthInterval.start...monthInterval.end)
        .chartYAxisLabel(unitSymbol(meter))
        .chartLegend(meter.series.count > 1 ? .automatic : .hidden)
        .chartXSelection(value: $store.selectedDay.sending(\.daySelected))
        .frame(height: 220)
        .padding(.top, day == nil ? 8 : 72)
        .padding(.bottom, 8)
    }

    /// The day's consumption on each day that has a real reading.
    private func readingDays(_ series: StatisticsRequest.RegisterSeries, daily: [ConsumptionValue]) -> [ConsumptionValue] {
        let days = Set(series.readings.map { store.calendar.startOfDay(for: $0.readAt) })
        return daily.filter { days.contains($0.start) }
    }
}

/// Bars per month of the chosen year, one segment per meter, the chosen month highlighted, and a
/// legend of the meters' colors.
private struct CostsChart: View {
    @Bindable var store: StoreOf<StatisticsFeature>
    // Passed in, like `MonthlyChart`'s meter and month: a row being removed re-renders once with
    // the new state, and Charts reuses marks whose closures capture unchanged values.
    let meters: [StatisticsRequest.MeterStatistics]
    let shades: [Meter.ID: Int]
    let yearInterval: DateInterval
    let month: Date
    let average: Int?
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(meters) { meter in
                    ForEach(store.state.costValues(meter.monthlyCosts, in: yearInterval), id: \.start) { value in
                        bar(value, of: meter)
                    }
                }
                if let average {
                    RuleMark(y: .value(Text("Average per Month", bundle: .module), Double(average) / Double(Money.scale)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Color.secondary)
                        .accessibilityLabel(Text("Average per Month", bundle: .module))
                        .accessibilityValue(Text(verbatim: MoneyValue.formatted(average, locale: locale)))
                }
            }
            .chartForegroundStyleScale(domain: meters.map(\.id.uuidString), range: meters.map { costColor(of: $0.meter, shade: shades[$0.id] ?? 0) })
            .chartXScale(domain: yearInterval.start...yearInterval.end)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.narrow), centered: true)
                }
            }
            .chartYAxisLabel(MoneyValue.currencySymbol(locale))
            .chartLegend(.hidden)
            .chartXSelection(value: $store.selectedMonth.sending(\.monthSelected))
            .frame(height: 220)
            if meters.count > 1 {
                CostsLegend(meters: meters, shades: shades)
            }
        }
        .padding(.vertical, 8)
    }

    private func bar(_ value: CostValue, of meter: StatisticsRequest.MeterStatistics) -> some ChartContent {
        BarMark(
            x: .value(Text("Month", bundle: .module), value.start, unit: .month),
            y: .value(Text("Costs", bundle: .module), Double(value.total) / Double(Money.scale))
        )
        // By ID: two meters may share a name, and a series by name would merge them.
        .foregroundStyle(by: .value(Text("Meter", bundle: .module), meter.id.uuidString))
        .opacity(value.start == month ? 1 : 0.35)
        .accessibilityLabel(Text(value.start, format: .dateTime.month(.wide).year()))
        .accessibilityValue(Text(verbatim: "\(meter.meter.name), \(MoneyValue.formatted(value.total, locale: locale))"))
    }
}

/// The meters of ``CostsChart`` with their colors; its own, since the chart's legend would name
/// the series by their IDs.
private struct CostsLegend: View {
    let meters: [StatisticsRequest.MeterStatistics]
    let shades: [Meter.ID: Int]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var items: some View {
        ForEach(meters) { meter in
            HStack(spacing: 4) {
                CostSwatch(color: costColor(of: meter.meter, shade: shades[meter.id] ?? 0))
                Text(meter.meter.name)
            }
        }
    }
}

/// A meter's color in the costs mode, next to its name in the legend and in the month's rows.
private struct CostSwatch: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(color)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

/// A meter's color in the costs mode: its kind's color for the first meter of the kind, a darker
/// shade of it for each further one.
private func costColor(of meter: Meter, shade: Int) -> Color {
    shade == 0 ? meter.kind.color : meter.kind.color.mix(with: .black, by: min(0.25 * Double(shade), 0.6))
}

/// One meter's costs in the chosen month: the total, and what it is made of.
private struct CostMeterRow: View {
    let meter: Meter
    let color: Color
    let cost: CostValue
    @Environment(\.locale) private var locale

    var body: some View {
        LabeledContent {
            MoneyText(amount: cost.total)
        } label: {
            HStack(spacing: 12) {
                MeterKindIcon(kind: meter.kind)
                VStack(alignment: .leading) {
                    HStack(spacing: 4) {
                        CostSwatch(color: color)
                        Text(meter.name)
                    }
                    if cost.feedIn != 0 {
                        Text(
                            "Usage \(MoneyValue.formatted(cost.usage, locale: locale)) · Feed-in \(MoneyValue.formatted(cost.feedIn, locale: locale)) · Base fee \(MoneyValue.formatted(cost.baseFee, locale: locale))",
                            bundle: .module
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(
                            "Usage \(MoneyValue.formatted(cost.usage, locale: locale)) · Base fee \(MoneyValue.formatted(cost.baseFee, locale: locale))",
                            bundle: .module
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// One line per gap: which meter misses consumption, and when.
private struct GapTexts: View {
    let gaps: [StatisticsFeature.Gap]

    var body: some View {
        ForEach(gaps, id: \.self) { gap in
            Text(
                "Consumption of \(gap.meterName) is missing for \(gap.interval.start..<gap.interval.end, format: .interval.day().month().year()), between the old meter's last reading and the new one's first.",
                bundle: .module
            )
        }
    }
}

/// A dashed rule where a device replaced another.
/// One register's line across a stretch of days without a gap.
private struct DailyLine: ChartContent {
    let segment: [ConsumptionValue]
    let lineID: String
    let registerName: String
    let scale: DisplayScale

    var body: some ChartContent {
        ForEach(segment, id: \.start) { value in
            // Typed one by one: inside `LineMark(…)`, Xcode 26's compiler gives up on the generic values.
            let day: PlottableValue<Date> = .value(Text("Day", bundle: .module), value.start, unit: .day)
            let consumption: PlottableValue<Double> = .value(Text("Consumption", bundle: .module), scale.measurement(value.value).value)
            let line: PlottableValue<String> = .value(Text("Register", bundle: .module), lineID)
            let register: PlottableValue<String> = .value(Text("Register", bundle: .module), registerName)
            LineMark(x: day, y: consumption, series: line)
                .foregroundStyle(by: register)
                .interpolationMethod(.monotone)
        }
    }
}

private struct SwapMark: ChartContent {
    let date: Date

    var body: some ChartContent {
        // Explained in the section footer: an annotation above the plot is clipped in a List row.
        RuleMark(x: .value(Text("Meter replaced", bundle: .module), date))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .foregroundStyle(Color.secondary)
    }
}

/// The values of one day: consumption per register, and the reading when one was taken that day.
private struct DayBox: View {
    let day: Date
    let meter: StatisticsRequest.MeterStatistics
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(day, format: .dateTime.weekday().day().month())
                .font(.caption.weight(.semibold))
            ForEach(meter.series) { series in
                if let consumption = series.daily.first(where: { $0.start == day }) {
                    HStack {
                        Text(series.register.name)
                            .foregroundStyle(.secondary)
                        ReadingValueText(value: consumption.value, scale: DisplayScale(series.register.unit), fractionDigits: 1)
                    }
                    .font(.caption)
                }
                if let reading = series.readings.last(where: { calendar.isDate($0.readAt, inSameDayAs: day) }) {
                    HStack {
                        Image(systemName: "camera.metering.center.weighted")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Reading", bundle: .module))
                        ReadingValueText(value: reading.value, scale: DisplayScale(series.register.unit), fractionDigits: meter.fractionDigits(of: reading))
                    }
                    .font(.caption)
                }
            }
        }
        .padding(8)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.quaternary)
        }
        .accessibilityElement(children: .combine)
    }
}

private func unitSymbol(_ meter: StatisticsRequest.MeterStatistics) -> String {
    meter.series.first.map { DisplayScale($0.register.unit).symbol } ?? ""
}

extension Optional where Wrapped: Hashable {
    fileprivate subscript(fallback fallback: Wrapped) -> Wrapped {
        get { self ?? fallback }
        set { self = newValue }
    }
}

#Preview(traits: .previewCatalog) {
    StatisticsView(store: Store(initialState: StatisticsFeature.State()) { StatisticsFeature() })
}

#Preview("Costs", traits: .previewCatalog) {
    var state = StatisticsFeature.State()
    state.mode = .costs
    return StatisticsView(store: Store(initialState: state) { StatisticsFeature() })
}
