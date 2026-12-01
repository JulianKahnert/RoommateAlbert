import CoreGraphics
import Dependencies
import Foundation
import Models

extension MeterSwapFeature {
    /// One element of the first step's history: the confirmed readings a device took at one instant,
    /// or an open suggestion with the values read off its photo. The swap instant decides which
    /// device it belongs to after saving; the sheet never confirms or changes one.
    public struct HistoryEntry: Equatable, Identifiable, Sendable {
        public enum ID: Hashable, Sendable {
            /// Every register's reading of a device at one instant.
            case readings(MeterDevice.ID, Date)
            case suggestion(PhotoCandidate.ID)
        }

        public enum Kind: String, Equatable, Sendable {
            case reading
            case suggestion
        }

        /// One register's value in its smallest unit; `nil` for a value whose register the scan
        /// could not tell.
        public struct Value: Equatable, Sendable {
            public var registerID: Register.ID?
            public var value: Int
        }

        public let id: ID
        public let deviceID: MeterDevice.ID
        public let date: Date
        public let values: [Value]
        /// The readings an entry of confirmed readings groups; the photo stored with one is the entry's.
        public let readingIDs: [Reading.ID]
        /// The library photo: a suggestion's, or the one a reading was confirmed from.
        public let photoCloudIdentifier: String?
        /// The number read off a suggestion's photo.
        public let readSerialNumber: String?
        /// Where a suggestion's first value stands in its photo.
        public let focus: CGRect?
        /// A suggestion whose photo shows another number of the device's shape (`newDevice`): it may
        /// show another meter than the one whose data it lies among.
        public var showsOtherNumber = false

        public var kind: Kind {
            switch id {
            case .readings: .reading
            case .suggestion: .suggestion
            }
        }

        /// The readings grouped by device and instant, and the suggestions, oldest first. At one
        /// instant readings come first, then the IDs decide, so the order never depends on the database.
        static func chronicle(readings: [Reading], candidates: [PhotoCandidate]) -> [Self] {
            let confirmed = Dictionary(grouping: readings) { ID.readings($0.deviceID, $0.readAt) }.map { id, readings in
                let sorted = readings.sorted { $0.id.uuidString < $1.id.uuidString }
                return Self(
                    id: id,
                    deviceID: sorted[0].deviceID,
                    date: sorted[0].readAt,
                    values: sorted.map { Value(registerID: $0.registerID, value: $0.value) },
                    readingIDs: sorted.map(\.id),
                    photoCloudIdentifier: sorted.lazy.compactMap(\.photoCloudIdentifier).first,
                    readSerialNumber: nil,
                    focus: nil
                )
            }
            let suggested = candidates.compactMap { candidate -> Self? in
                guard let deviceID = candidate.deviceID else { return nil }
                return Self(
                    id: .suggestion(candidate.id),
                    deviceID: deviceID,
                    date: candidate.capturedAt,
                    values: candidate.readValues.map { Value(registerID: $0.registerID, value: $0.value) },
                    readingIDs: [],
                    photoCloudIdentifier: candidate.photoCloudIdentifier,
                    readSerialNumber: candidate.readSerialNumber,
                    focus: candidate.readValues.first?.boundingBox,
                    showsOtherNumber: candidate.tier == .newDevice
                )
            }
            return (confirmed + suggested).sorted(by: isChronological)
        }

        static func isChronological(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.kind != rhs.kind { return lhs.kind == .reading }
            return lhs.tieBreaker < rhs.tieBreaker
        }

        private var tieBreaker: String {
            switch id {
            case let .readings(deviceID, _): deviceID.uuidString
            case let .suggestion(candidateID): candidateID.uuidString
            }
        }
    }

    /// Where an entry lies relative to the swap instant ``State/date``.
    public enum Side: String, CaseIterable, Hashable, Sendable {
        /// Taken before the swap: the device that ends there keeps it.
        case before
        /// Taken at the swap or later, as `DeviceSwap.record` moves it.
        case after
    }

    /// A page the sheet pushes over its first step. Both only show what the step holds, so they
    /// need no reducer of their own.
    public enum Route: Hashable, Sendable {
        case entry(HistoryEntry.ID)
        case foundMeters
    }

    /// Why the sheet opened, as one sentence under the step bar.
    public enum Hint: Equatable, Sendable {
        /// The review's question: how many photos show the number, and whether all of them predate
        /// the meter's history.
        case photos(count: Int, serialNumber: String?, isPreviousMeter: Bool)
        /// The reading at the sheet's date is below the one before.
        case falling(Date)
    }

    /// The meter a side of the swap belongs to after saving.
    public enum Role: Equatable, Sendable {
        /// The entered meter, which came before.
        case old
        /// The meter on the wall.
        case current
        /// The entered meter, which replaced the current one.
        case new
        /// A device between earlier replacements.
        case other
    }

    /// A photo of an entry, with where its value stands.
    public struct Photo: Equatable, Sendable {
        public var data: Data
        /// Normalized with the origin bottom left, like every box of `MeterRecognizer`.
        public var focus: CGRect?
    }

    /// The suggestion before the swap whose values filled in the final readings, and the text each
    /// register got, so a later boundary replaces only what nobody typed over.
    public struct RemovalPrefill: Equatable, Sendable {
        public var entryID: HistoryEntry.ID
        public var date: Date
        public var texts: [Register.ID: String]
    }

    /// One of an entry's values with its register; `nil` where the scan could not tell which.
    public struct RegisterValue: Equatable, Sendable {
        public var register: Register?
        public var value: Int
    }

    /// An entry next to another on the same side, with how its value changed from the one before.
    public struct Neighbour: Equatable, Identifiable, Sendable {
        public var entryID: HistoryEntry.ID
        public var kind: HistoryEntry.Kind
        public var date: Date
        public var value: Int
        /// `nil` for the first of the series, or one taken at the same instant as the one before.
        public var change: Surrounding.Change?

        public var id: HistoryEntry.ID { entryID }
    }
}

extension MeterSwapFeature.State {
    /// Entries each side shows next to the swap while it is collapsed.
    static let collapsedEntries = 2

    /// The device the swap instant falls into; the list shows its entries.
    public var listedDevice: MeterDevice {
        MeterDevice.installed(at: date, among: devices).first ?? firstDevice
    }

    /// The registers ``listedDevice`` shows.
    var listedRegisters: [Register] {
        listedDevice.id == currentDevice.id ? currentRegisters : meterRegisters
    }

    /// The entries of ``listedDevice``, from its installation, or from the beginning for the first
    /// device, up to the next device's installation, oldest first.
    public var listedEntries: [MeterSwapFeature.HistoryEntry] {
        let device = listedDevice
        let ordered = (devices.isEmpty ? [firstDevice] : devices).sorted(by: MeterDevice.installedBefore)
        let isFirst = device.id == ordered.first?.id
        let next = ordered.first { MeterDevice.installedBefore(device, $0) }
        return entries.filter { entry in
            entry.deviceID == device.id
                && (isFirst || entry.date >= device.installedAt)
                && (next.map { entry.date <= $0.installedAt } ?? true)
        }
    }

    /// The listed entries on one side of the swap, oldest first.
    public func sideEntries(on side: MeterSwapFeature.Side) -> [MeterSwapFeature.HistoryEntry] {
        listedEntries.filter { side == .before ? $0.date < date : $0.date >= date }
    }

    /// The entries a side shows: the two next to the swap, or every one once the side is expanded.
    public func shownEntries(on side: MeterSwapFeature.Side) -> [MeterSwapFeature.HistoryEntry] {
        let all = sideEntries(on: side)
        guard !expandedSides.contains(side), all.count > Self.collapsedEntries else { return all }
        return side == .before ? Array(all.suffix(Self.collapsedEntries)) : Array(all.prefix(Self.collapsedEntries))
    }

    /// The entries a collapsed side leaves behind its "show" row, oldest first.
    public func hiddenEntries(on side: MeterSwapFeature.Side) -> [MeterSwapFeature.HistoryEntry] {
        let all = sideEntries(on: side)
        let shown = shownEntries(on: side).count
        return side == .before ? Array(all.dropLast(shown)) : Array(all.dropFirst(shown))
    }

    /// The newest entry before the swap or the oldest from it on, whose photo the side's card shows.
    public func boundaryEntry(on side: MeterSwapFeature.Side) -> MeterSwapFeature.HistoryEntry? {
        side == .before ? sideEntries(on: .before).last : sideEntries(on: .after).first
    }

    /// The side the entered meter's data lies on: after the swap for a replacement, before it for
    /// a meter that came before.
    func isEntered(_ side: MeterSwapFeature.Side) -> Bool {
        (position == .afterCurrent) == (side == .after)
    }

    /// Whom a side's entries belong to after saving.
    public func role(of side: MeterSwapFeature.Side) -> MeterSwapFeature.Role {
        if isEntered(side) {
            return position == .afterCurrent ? .new : .old
        }
        return listedDevice.id == currentDevice.id ? .current : .other
    }

    /// The number of a side's meter: the one entered, or the listed device's own.
    public func meterNumber(of side: MeterSwapFeature.Side) -> String? {
        isEntered(side) ? serialNumber.trimmed.nilIfEmpty : listedDevice.serialNumber
    }

    /// The photo a side's card shows: its boundary entry's, else the entered photo or the listed
    /// device's newest reference photo.
    public func cardPhoto(of side: MeterSwapFeature.Side) -> MeterSwapFeature.Photo? {
        if let entry = boundaryEntry(on: side), let loaded = entryPhotos[entry.id] {
            return loaded
        }
        if isEntered(side) {
            return photo.map { MeterSwapFeature.Photo(data: $0.image, focus: nil) }
        }
        return referencePhotos[listedDevice.id].map { MeterSwapFeature.Photo(data: $0, focus: nil) }
    }

    /// The sentence under the step bar: the review's question the sheet answers, or the falling
    /// reading it opened at.
    public var hint: MeterSwapFeature.Hint? {
        if let id = prefill.suggestionID, let card = suggestions.first(where: { $0.id == id }) {
            return .photos(
                count: card.candidates.count,
                serialNumber: card.serialNumber ?? prefill.serialNumber.trimmed.nilIfEmpty,
                isPreviousMeter: card.isPreviousMeter
            )
        }
        return fallingReadingDate.map { .falling($0) }
    }

    /// The entry the pushed page shows, if one is on top.
    public var openEntry: MeterSwapFeature.HistoryEntry.ID? {
        guard case let .entry(id) = path.last else { return nil }
        return id
    }

    /// The entry's value of a register; a value without one belongs to the device's only register.
    func registerValue(of entry: MeterSwapFeature.HistoryEntry, register registerID: Register.ID) -> Int? {
        if let value = entry.values.first(where: { $0.registerID == registerID }) {
            return value.value
        }
        guard listedRegisters.count == 1, listedRegisters.first?.id == registerID else { return nil }
        return entry.values.first { $0.registerID == nil }?.value
    }

    /// One of the meter's devices; the current and the first one also where ``devices`` was not loaded.
    func device(_ id: MeterDevice.ID) -> MeterDevice? {
        (devices + [currentDevice, firstDevice]).first { $0.id == id }
    }

    /// The decimal places of the display an entry was read off.
    func displayFractionDigits(of entry: MeterSwapFeature.HistoryEntry) -> Int {
        (device(entry.deviceID) ?? listedDevice).fractionDigits
    }

    /// The unit of the display an entry was read off: kWh or MWh for a meter counting Wh.
    func displayScale(of entry: MeterSwapFeature.HistoryEntry) -> DisplayScale {
        DisplayScale(kind.unit, displayUnit: (device(entry.deviceID) ?? listedDevice).displayUnit)
    }

    /// An entry's values in one line, in the order of the meter's registers and with its device's
    /// decimal places, the unit once at the end: "HT 48,902.1 · NT 11,207.4 kWh". A value without a
    /// register has no name. `nil` without a value.
    public func valuesText(of entry: MeterSwapFeature.HistoryEntry, locale: Locale) -> String? {
        let values = registerValues(of: entry)
        guard !values.isEmpty else { return nil }
        let digits = displayFractionDigits(of: entry)
        let scale = displayScale(of: entry)
        let parts = values.map { value in
            let number = scale.measurement(value.value).value
                .formatted(.number.precision(.fractionLength(digits)).locale(locale))
            guard let register = value.register else { return number }
            return "\(register.name) \(number)"
        }
        return parts.joined(separator: " · ") + " " + scale.symbol
    }

    /// An entry's values with their registers, in the order of the meter's registers; values
    /// without one, or with one deleted since, last.
    public func registerValues(of entry: MeterSwapFeature.HistoryEntry) -> [MeterSwapFeature.RegisterValue] {
        let ranked = entry.values.enumerated().map { offset, value in
            let index = value.registerID.flatMap { id in meterRegisters.firstIndex { $0.id == id } }
            return (rank: index ?? meterRegisters.count, offset: offset, value: value)
        }
        return ranked
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map { item in
                MeterSwapFeature.RegisterValue(
                    register: meterRegisters.indices.contains(item.rank) ? meterRegisters[item.rank] : nil,
                    value: item.value.value
                )
            }
    }

    /// Up to two entries on each side of `entry` that show the register, on the same side of the
    /// swap, oldest first, each with its change from the one before; across the swap the consumption
    /// would say nothing.
    public func neighbours(of entry: MeterSwapFeature.HistoryEntry, register registerID: Register.ID) -> [MeterSwapFeature.Neighbour] {
        let side: MeterSwapFeature.Side = entry.date < date ? .before : .after
        let series = sideEntries(on: side).compactMap { other -> MeterSwapFeature.Neighbour? in
            guard let value = registerValue(of: other, register: registerID) else { return nil }
            return MeterSwapFeature.Neighbour(entryID: other.id, kind: other.kind, date: other.date, value: value, change: nil)
        }
        guard let index = series.firstIndex(where: { $0.entryID == entry.id }) else { return [] }
        return series.indices.filter { abs($0 - index) <= 2 }.map { position in
            var neighbour = series[position]
            if position > series.startIndex {
                let previous = series[position - 1]
                neighbour.change = Surrounding.Change.between(previous.value, at: previous.date, and: neighbour.value, at: neighbour.date)
            }
            return neighbour
        }
    }

    /// Fills the final readings with the values of the suggestion newest before the swap. A field
    /// still holding what the previous boundary filled in takes the new value, or empties when the
    /// boundary is a confirmed reading; a typed value stays.
    ///
    /// On the side of a device already in the meter's data, a suggestion with another number fills
    /// in nothing: it shows another meter. Nor does a value below the register's newest confirmed
    /// reading before the swap, which a misread or another meter's display would give.
    mutating func prefillRemoval() {
        @Dependency(\.locale) var locale
        let before = sideEntries(on: .before)
        let source = before.last.flatMap { entry in
            entry.kind == .suggestion && (isEntered(.before) || !entry.showsOtherNumber) ? entry : nil
        }
        var texts: [Register.ID: String] = [:]
        if let source {
            var confirmed: [Register.ID: Int] = [:]
            for entry in before where entry.kind == .reading {
                for value in entry.values {
                    if let registerID = value.registerID {
                        confirmed[registerID] = value.value
                    }
                }
            }
            // As in the review: a value without a register belongs to the only one, if there is one.
            let soleRegister = removalRegisters.count == 1 ? removalRegisters.first?.id : nil
            for value in source.values {
                guard let registerID = value.registerID ?? soleRegister, removal[id: registerID] != nil, texts[registerID] == nil else { continue }
                if let newest = confirmed[registerID], value.value < newest { continue }
                texts[registerID] = ReadingValue.text(value.value, scale: removalScale, locale: locale)
            }
        }
        let previous = removalPrefill?.texts ?? [:]
        for entry in removal where entry.text == previous[entry.id, default: ""] {
            removal[id: entry.id]?.text = texts[entry.id, default: ""]
        }
        removalPrefill = source.flatMap { entry in
            texts.isEmpty ? nil : MeterSwapFeature.RemovalPrefill(entryID: entry.id, date: entry.date, texts: texts)
        }
    }
}

extension Surrounding.Change {
    /// How a value changed from the one before it: a fall, or the consumption per day; `nil` for
    /// two values taken at the same instant.
    static func between(_ previous: Int, at previousDate: Date, and value: Int, at date: Date) -> Self? {
        let difference = value - previous
        if difference < 0 {
            return .fall(difference)
        }
        let days = date.timeIntervalSince(previousDate) / 86_400
        guard days > 0 else { return nil }
        return .perDay(Int((Double(difference) / days).rounded()))
    }
}
