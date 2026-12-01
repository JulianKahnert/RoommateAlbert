import Dependencies
import Foundation
import Logging
import SQLiteData

private let logger = Logger(label: "DeviceSwap")

extension MeterDevice {
    /// The device each meter had installed at `date`, at most one per meter.
    ///
    /// `installedAt` counts, `removedAt` does not, so at a swap's instant the new device is the one.
    /// A meter's first device also counts before its `installedAt`: a meter added in the app gets
    /// the day it was added, and its older photos are what the user wants found. Of two devices
    /// installed at once, the later one by ``installedBefore(_:_:)`` counts.
    public static func installed(at date: Date, among devices: [MeterDevice]) -> [MeterDevice] {
        Dictionary(grouping: devices, by: \.meterID).values.compactMap { devices in
            let first = devices.min(by: installedBefore)?.id
            return devices
                .filter { ($0.installedAt <= date || $0.id == first) && $0.removedAt.map { date < $0 } ?? true }
                .max(by: installedBefore)
        }
    }

    /// Earlier installation first. Two phones recording one swap at once leave two devices installed
    /// at the same instant, and each lists its own row first; the ID decides, so both pick the same.
    public static func installedBefore(_ lhs: MeterDevice, _ rhs: MeterDevice) -> Bool {
        (lhs.installedAt, lhs.id.uuidString.lowercased()) < (rhs.installedAt, rhs.id.uuidString.lowercased())
    }

    /// The meter's device on the wall: of those without a removal date, the last installed.
    public static func current(of meterID: Meter.ID, _ db: Database) throws -> MeterDevice? {
        try MeterDevice
            .where { $0.meterID.eq(meterID) && $0.removedAt.is(nil) }
            .order { ($0.installedAt.desc(), $0.id.desc()) }
            .fetchOne(db)
    }

    /// The meter's first device.
    public static func first(of meterID: Meter.ID, _ db: Database) throws -> MeterDevice? {
        try MeterDevice.where { $0.meterID.eq(meterID) }.order { ($0.installedAt, $0.id) }.fetchOne(db)
    }
}

extension Register {
    /// The registers `device` shows: those with a reading on it, and those no device has a reading
    /// of yet; every register of its meter while the device has no reading at all (ADR-002).
    ///
    /// A swap from HT and NT to one total register thus offers the new device only "Total", and the
    /// old device never "Feed-in" that came with the new one.
    public static func shown(by device: MeterDevice, registers: [Register], readings: [Reading]) -> [Register] {
        let meterRegisters = registers.filter { $0.meterID == device.meterID }
        let registerIDs = Set(meterRegisters.map(\.id))
        let meterReadings = readings.filter { registerIDs.contains($0.registerID) }
        guard meterReadings.contains(where: { $0.deviceID == device.id }) else { return meterRegisters }
        let readDevices = Dictionary(grouping: meterReadings, by: \.registerID).mapValues { Set($0.map(\.deviceID)) }
        return meterRegisters.filter { readDevices[$0.id]?.contains(device.id) ?? true }
    }
}

/// A meter swap: the meter's device ends at a date, a new one starts there, and everything taken
/// from that date on moves to the new one (ADR-002).
public enum DeviceSwap {
    /// Where the entered device goes in the meter's history.
    public enum Position: String, Equatable, Sendable {
        /// It replaced the current device.
        case afterCurrent
        /// It came before the device installed at the swap's date and ends there: before the first
        /// one, as older photos with its number show, or inside the data, where its number is the known one.
        case cameBefore
    }

    /// What the user enters for a swap.
    public struct Swap: Equatable, Sendable {
        public var meterID: Meter.ID
        /// The removal and installation instant; data taken from it on belongs to the later device.
        public var date: Date
        /// The device the user enters; its `meterID`, `installedAt` and `removedAt` are set from the swap.
        public var newDevice: MeterDevice
        /// Registers the new device brings, such as feed-in.
        public var newRegisters: [Register]
        /// The old device's last values; a register left out has none, and its consumption up to
        /// the swap is missing.
        public var removal: [Value]
        /// The new device's first values; a register left out is not on the new device.
        public var installation: [Value]
        /// The photo the installation values were read from.
        public var photoCloudIdentifier: String?
        /// The new device's first reference image.
        public var reference: MeterReference?
        /// Suggestions the swap was recorded from; their photo is the installation reading's.
        public var consumedCandidateIDs: [PhotoCandidate.ID]
        /// Suggestions of the answered question whose photos show several numbers: they become
        /// `probable` suggestions of the device of their date, like photos with an illegible number.
        public var candidatesWithoutNumber: [PhotoCandidate.ID]
        /// Before the first device, only `removal` and `reference` apply: installation values, new
        /// registers and consumed suggestions belong to a device a replacement installs.
        public var position: Position

        public init(
            meterID: Meter.ID,
            date: Date,
            newDevice: MeterDevice,
            newRegisters: [Register] = [],
            removal: [Value] = [],
            installation: [Value] = [],
            photoCloudIdentifier: String? = nil,
            reference: MeterReference? = nil,
            consumedCandidateIDs: [PhotoCandidate.ID] = [],
            candidatesWithoutNumber: [PhotoCandidate.ID] = [],
            position: Position = .afterCurrent
        ) {
            self.meterID = meterID
            self.date = date
            self.newDevice = newDevice
            self.newRegisters = newRegisters
            self.removal = removal
            self.installation = installation
            self.photoCloudIdentifier = photoCloudIdentifier
            self.reference = reference
            self.consumedCandidateIDs = consumedCandidateIDs
            self.candidatesWithoutNumber = candidatesWithoutNumber
            self.position = position
        }
    }

    /// One register's value, in its smallest unit.
    public struct Value: Equatable, Sendable {
        public var registerID: Register.ID
        public var value: Int

        public init(registerID: Register.ID, value: Int) {
            self.registerID = registerID
            self.value = value
        }
    }

    /// What a swap at a date would move to the new device, for the user to check before saving.
    public struct Moves: Equatable, Sendable {
        public var readings: Int
        public var photos: Int
        public var suggestions: Int

        public init(readings: Int = 0, photos: Int = 0, suggestions: Int = 0) {
            self.readings = readings
            self.photos = photos
            self.suggestions = suggestions
        }
    }

    public enum Failure: Error, Equatable {
        /// The meter has no device without a removal date to end.
        case noCurrentDevice
        /// The device was not installed by a swap, so there is no swap date to move.
        case notASwap
        /// The date lies at or before the previous swap, or at or after the next.
        case dateOutsideNeighbours
        /// The entered serial number is one of the meter's devices already.
        case knownSerialNumber
    }

    /// What ``record(_:uuid:_:)`` would move to the entered device for a swap at `date`: from the
    /// current device what was taken from it on, or from the device installed at `date` what was taken before it.
    public static func moves(of meterID: Meter.ID, at date: Date, position: Position, _ db: Database) throws -> Moves {
        let device: MeterDevice?
        let span: Range<Date>
        switch position {
        case .afterCurrent:
            device = try MeterDevice.current(of: meterID, db)
            span = date..<Date.distantFuture

        case .cameBefore:
            device = MeterDevice.installed(at: date, among: try MeterDevice.where { $0.meterID.eq(meterID) }.fetchAll(db)).first
            span = Date.distantPast..<date
        }
        guard let device else { return Moves() }
        let readingIDs = try Reading
            .where { $0.deviceID.eq(device.id) && $0.readAt >= span.lowerBound && $0.readAt < span.upperBound }
            .select(\.id)
            .fetchAll(db)
        return Moves(
            readings: readingIDs.count,
            photos: try ReadingPhoto.where { $0.readingID.in(readingIDs) }.fetchCount(db),
            suggestions: try PhotoCandidate
                .where { $0.deviceID.eq(device.id) && $0.capturedAt >= span.lowerBound && $0.capturedAt < span.upperBound }
                .where { $0.state.eq(PhotoCandidate.State.open) }
                .fetchCount(db)
        )
    }

    /// When the meter's history starts: its first device's installation, or that device's first
    /// identified data if it lies before. `nil` without a device.
    ///
    /// A meter before the first device was removed at this instant at the latest.
    public static func historyStart(of meterID: Meter.ID, _ db: Database) throws -> Date? {
        try MeterDevice.first(of: meterID, db).map { try historyStart(of: $0, db) }
    }

    /// A replacement of the current device lies after this instant: the swap that installed it, or
    /// the first identified data of the meter's first device. `nil` when that device has none.
    public static func currentDeviceStart(of meterID: Meter.ID, _ db: Database) throws -> Date? {
        try MeterDevice.current(of: meterID, db).flatMap { try currentDeviceStart(of: $0, db) }
    }

    /// Records the swap at its position: after the current device (``Position/afterCurrent``) or
    /// before the device installed at its date (``Position/cameBefore``).
    ///
    /// The removal and installation readings share the swap's instant, so consumption spans the
    /// swap as the sum of both devices' parts. `uuid` names them; a database closure runs outside
    /// the task that set the caller's dependencies, so it is passed in.
    public static func record(_ swap: Swap, uuid: UUIDGenerator, _ db: Database) throws {
        if let number = swap.newDevice.serialNumber {
            let known = try MeterDevice.where { $0.meterID.eq(swap.meterID) }.select(\.serialNumber).fetchAll(db)
            guard !known.contains(where: { $0.map(SerialNumber.normalized) == SerialNumber.normalized(number) }) else {
                throw Failure.knownSerialNumber
            }
        }
        // The user chose a number from one photo only; the others show this meter, nobody read theirs.
        if !swap.candidatesWithoutNumber.isEmpty {
            try PhotoCandidate
                .where { $0.id.in(swap.candidatesWithoutNumber) && $0.tier.eq(PhotoCandidate.Tier.newDevice) }
                .update { $0.tier = PhotoCandidate.Tier.probable }
                .execute(db)
        }
        switch swap.position {
        case .afterCurrent:
            try recordAfterCurrent(swap, uuid: uuid, db)

        case .cameBefore:
            try recordCameBefore(swap, uuid: uuid, db)
        }
    }

    /// Ends the meter's current device at `swap.date`, installs the new one there and moves
    /// readings, references and suggestions taken from that date on to it.
    private static func recordAfterCurrent(_ swap: Swap, uuid: UUIDGenerator, _ db: Database) throws {
        guard let old = try MeterDevice.current(of: swap.meterID, db) else { throw Failure.noCurrentDevice }
        let date = swap.date
        // A device a swap installed ends only after its own installation, the first device only
        // after its first identified data: an earlier date would hand all of it to the new device.
        if let start = try currentDeviceStart(of: old, db), date <= start {
            throw Failure.dateOutsideNeighbours
        }
        var new = swap.newDevice
        new.meterID = swap.meterID
        new.installedAt = date
        new.removedAt = nil

        // The old device stays the meter's first and keeps what it saw before the swap, even when
        // the swap lies before the day it was added in the app.
        let earliest = try earliestData(of: old.id, before: date, db)
        let installedAt = min(old.installedAt, earliest ?? old.installedAt, date.addingTimeInterval(-1))
        try MeterDevice.insert { new }.execute(db)
        try move(from: old.id, to: new.id, in: date..<Date.distantFuture, db)
        try MeterDevice.find(old.id).update {
            $0.installedAt = installedAt
            $0.removedAt = #bind(date)
        }
        .execute(db)
        if !swap.newRegisters.isEmpty {
            try Register.insert { swap.newRegisters }.execute(db)
        }

        // A register that already has a reading at the swap, which the move above put on the new
        // device, keeps it as its installation reading with the value the user typed, instead of
        // getting a second one at the same instant.
        let atSwap = try Reading.where { $0.deviceID.eq(new.id) && $0.readAt.eq(date) }.fetchAll(db)
        let readAtSwap = Set(atSwap.map(\.registerID))
        for value in swap.installation {
            for reading in atSwap where reading.registerID == value.registerID && reading.value != value.value {
                try Reading.find(reading.id).update { $0.value = value.value }.execute(db)
            }
        }
        let removal = swap.removal.map { value in
            Reading(id: uuid(), registerID: value.registerID, deviceID: old.id, value: value.value, readAt: date, source: .manual)
        }
        let installation = swap.installation
            .filter { !readAtSwap.contains($0.registerID) }
            .map { value in
                Reading(
                    id: uuid(),
                    registerID: value.registerID,
                    deviceID: new.id,
                    value: value.value,
                    readAt: date,
                    source: swap.photoCloudIdentifier == nil ? .manual : .photo,
                    photoCloudIdentifier: swap.photoCloudIdentifier
                )
            }
        if !(removal + installation).isEmpty {
            try Reading.insert { removal + installation }.execute(db)
        }
        if var reference = swap.reference {
            reference.deviceID = new.id
            try MeterReference.insert { reference }.execute(db)
        }
        if !swap.consumedCandidateIDs.isEmpty {
            try PhotoCandidate.where { $0.id.in(swap.consumedCandidateIDs) }.update {
                $0.state = PhotoCandidate.State.confirmed
                $0.deviceID = #bind(new.id)
            }
            .execute(db)
            try PhotoCandidate.markSearched(swap.consumedCandidateIDs, db)
        }
        _ = try reconcile(db)
    }

    /// Puts the entered device before the one installed at `swap.date`: it ends at that date, where
    /// the following one now starts, and takes what the following one has from before it.
    ///
    /// Before the meter's history only suggestions move; inside the data, readings and dated
    /// references move too, as a replacement whose old meter's number is the known one.
    private static func recordCameBefore(_ swap: Swap, uuid: UUIDGenerator, _ db: Database) throws {
        let date = swap.date
        let devices = try MeterDevice.where { $0.meterID.eq(swap.meterID) }.fetchAll(db)
        guard let following = MeterDevice.installed(at: date, among: devices).first else { throw Failure.noCurrentDevice }
        let isFirst = following.id == devices.min(by: MeterDevice.installedBefore)?.id
        // The swap that installed the following device installs the entered one now, so it has to end later.
        guard isFirst || date > following.installedAt else { throw Failure.dateOutsideNeighbours }
        var previous = swap.newDevice
        previous.meterID = swap.meterID
        previous.installedAt = isFirst ? min(following.installedAt, date.addingTimeInterval(-1)) : following.installedAt
        previous.removedAt = date
        try MeterDevice.insert { previous }.execute(db)
        try move(from: following.id, to: previous.id, in: Date.distantPast..<date, db)
        try MeterDevice.find(following.id).update { $0.installedAt = date }.execute(db)
        let removal = swap.removal.map { value in
            Reading(id: uuid(), registerID: value.registerID, deviceID: previous.id, value: value.value, readAt: date, source: .manual)
        }
        if !removal.isEmpty {
            try Reading.insert { removal }.execute(db)
        }
        if var reference = swap.reference {
            reference.deviceID = previous.id
            try MeterReference.insert { reference }.execute(db)
        }
        _ = try reconcile(db)
        // As the first device its span starts with its oldest data, which `reconcile` may have found;
        // after another device it would overlap that one.
        if isFirst, let earliest = try earliestData(of: previous.id, before: date, db), earliest < previous.installedAt {
            try MeterDevice.find(previous.id).update { $0.installedAt = earliest }.execute(db)
        }
    }

    /// Moves the swap that installed `deviceID` to `date`, with its removal and installation
    /// readings, and hands the data between the old and the new date to the device it now belongs to.
    public static func moveSwapDate(of deviceID: MeterDevice.ID, to date: Date, _ db: Database) throws {
        guard let new = try MeterDevice.find(deviceID).fetchOne(db) else { throw Failure.notASwap }
        let swapDate = new.installedAt
        guard
            let old = try MeterDevice
                .where({ $0.meterID.eq(new.meterID) && $0.removedAt.eq(swapDate) && $0.id.neq(deviceID) })
                .fetchOne(db)
        else { throw Failure.notASwap }
        guard date != swapDate else { return }
        // The same bounds as `record`: an earlier date must not hand the old device all of its data.
        if let start = try currentDeviceStart(of: old, db), date <= start {
            throw Failure.dateOutsideNeighbours
        }
        guard new.removedAt.map({ date < $0 }) ?? true else { throw Failure.dateOutsideNeighbours }

        let removalIDs = try Reading.where { $0.deviceID.eq(old.id) && $0.readAt.eq(swapDate) }.select(\.id).fetchAll(db)
        let installationIDs = try Reading.where { $0.deviceID.eq(new.id) && $0.readAt.eq(swapDate) }.select(\.id).fetchAll(db)
        let swapReadingIDs = removalIDs + installationIDs
        if date > swapDate {
            try move(from: new.id, to: old.id, in: swapDate..<date, excluding: swapReadingIDs, db)
        } else {
            try move(from: old.id, to: new.id, in: date..<swapDate, excluding: swapReadingIDs, db)
        }
        try Reading.where { $0.id.in(swapReadingIDs) }.update { $0.readAt = date }.execute(db)
        // A register with a stored reading at the new date keeps it, as `record` does, rather than a
        // second reading beside it.
        for reading in try Reading.where({ $0.id.in(swapReadingIDs) }).fetchAll(db) {
            let stored = Reading.where {
                $0.deviceID.eq(reading.deviceID) && $0.registerID.eq(reading.registerID) && $0.readAt.eq(date) && !$0.id.in(swapReadingIDs)
            }
            if try stored.fetchCount(db) > 0 {
                try Reading.find(reading.id).delete().execute(db)
            }
        }
        let installedAt = try isFirst(old, db) ? min(old.installedAt, date.addingTimeInterval(-1)) : old.installedAt
        try MeterDevice.find(old.id).update {
            $0.installedAt = installedAt
            $0.removedAt = #bind(date)
        }
        .execute(db)
        try MeterDevice.find(new.id).update { $0.installedAt = date }.execute(db)
        _ = try reconcile(db)
    }

    /// Moves a device's installation to `date`: through ``moveSwapDate(of:to:_:)`` where a replacement
    /// installed it, else on its own, before its removal.
    public static func moveInstallation(of deviceID: MeterDevice.ID, to date: Date, _ db: Database) throws {
        guard let device = try MeterDevice.find(deviceID).fetchOne(db), device.installedAt != date else { return }
        do {
            try moveSwapDate(of: deviceID, to: date, db)
        } catch Failure.notASwap {
            guard device.removedAt.map({ date < $0 }) ?? true else { throw Failure.dateOutsideNeighbours }
            try MeterDevice.find(deviceID).update { $0.installedAt = date }.execute(db)
        }
    }

    /// Moves a removed device's removal to `date`: through the replacement that installed the next
    /// device there, else on its own, after its installation.
    public static func moveRemoval(of deviceID: MeterDevice.ID, to date: Date, _ db: Database) throws {
        guard let device = try MeterDevice.find(deviceID).fetchOne(db), let removedAt = device.removedAt, removedAt != date else { return }
        let next = MeterDevice.where { $0.meterID.eq(device.meterID) && $0.id.neq(deviceID) && $0.installedAt.eq(removedAt) }
        if let next = try next.fetchOne(db) {
            try moveSwapDate(of: next.id, to: date, db)
        } else {
            guard device.installedAt < date else { throw Failure.dateOutsideNeighbours }
            try MeterDevice.find(deviceID).update { $0.removedAt = #bind(date) }.execute(db)
        }
    }

    /// Puts every open suggestion on the device its meter had installed when the photo was taken.
    ///
    /// An open `newDevice` or `rejected` suggestion whose read number is that of exactly one device
    /// installed at its date, of any meter, becomes `certain` on it: the swap recorded since, or the
    /// meter added for that number. Stateless and idempotent, so it can run at launch, after a
    /// device row arrives through iCloud and after a search that wrote suggestions with the devices
    /// of its start. Returns the devices whose suggestions changed, the old and the new one of each.
    @discardableResult
    public static func reconcile(_ db: Database) throws -> Set<MeterDevice.ID> {
        let devices = try MeterDevice.fetchAll(db)
        let byID = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        let byMeter = Dictionary(grouping: devices, by: \.meterID)
        for (meterID, meterDevices) in byMeter where meterDevices.count(where: { $0.removedAt == nil }) > 1 {
            logger.warning("A meter has two devices without a removal date", metadata: ["meterID": "\(meterID)"])
        }
        let open = try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.open) && $0.deviceID.isNot(nil) }.fetchAll(db)
        var changed: Set<MeterDevice.ID> = []
        for candidate in open {
            guard
                let current = candidate.deviceID.flatMap({ byID[$0] }),
                let installed = MeterDevice.installed(at: candidate.capturedAt, among: byMeter[current.meterID] ?? []).first,
                installed.id != current.id
            else { continue }
            try PhotoCandidate.find(candidate.id).update { $0.deviceID = #bind(installed.id) }.execute(db)
            changed.formUnion([current.id, installed.id])
        }
        if !changed.isEmpty {
            logger.info("Moved suggestions to the device of their date", metadata: ["devices": "\(changed.count)"])
        }
        let identified = try identifyByNumber(devices: devices, db)
        if !identified.isEmpty {
            logger.info("Suggestions found their device by its number", metadata: ["devices": "\(identified.count)"])
        }
        return changed.union(identified)
    }

    private static func identifyByNumber(devices: [MeterDevice], _ db: Database) throws -> Set<MeterDevice.ID> {
        let unknown = try PhotoCandidate
            .where { $0.state.eq(PhotoCandidate.State.open) && $0.readSerialNumber.isNot(nil) }
            .where { $0.tier.in([PhotoCandidate.Tier.newDevice, PhotoCandidate.Tier.rejected]) }
            .fetchAll(db)
        var changed: Set<MeterDevice.ID> = []
        for candidate in unknown {
            guard let number = candidate.readSerialNumber else { continue }
            // A rejected number is a barcode the scan found within reach of a known one on purpose,
            // such as a neighbour's meter from the same batch: only the exact number brings it back.
            let matches: (String) -> Bool = candidate.tier == .rejected
                ? { SerialNumber.normalized($0) == SerialNumber.normalized(number) }
                : { SerialNumber.distance(of: $0, in: number) != nil }
            let matching = MeterDevice.installed(at: candidate.capturedAt, among: devices).filter { device in
                device.numbers.contains(where: matches)
            }
            guard matching.count == 1, let device = matching.first else { continue }
            try PhotoCandidate.find(candidate.id).update {
                $0.deviceID = #bind(device.id)
                $0.tier = PhotoCandidate.Tier.certain
            }
            .execute(db)
            changed.formUnion([candidate.deviceID, device.id].compactMap(\.self))
        }
        return changed
    }

    /// Readings below the one before them on the same device and register: a swap nobody recorded,
    /// or a misread value someone confirmed.
    public static func fallingReadings(_ readings: [Reading]) -> [Reading] {
        Dictionary(grouping: readings) { [$0.registerID, $0.deviceID] }.values.flatMap { series in
            let sorted = series.sorted { $0.readAt < $1.readAt }
            return zip(sorted, sorted.dropFirst()).compactMap { previous, reading in reading.value < previous.value ? reading : nil }
        }
        .sorted { $0.readAt < $1.readAt }
    }

    /// What a falling reading most likely is.
    public enum Fall: Equatable, Sendable {
        /// The readings after it go on from its value: another meter hangs there.
        case replacement
        /// The next reading is back at or above the one before: a misread value, `expected` the
        /// one the readings around it suggest.
        case typo(expected: Int)
        /// No reading after it tells yet.
        case undecided
    }

    /// Judges a falling reading by its neighbours on the same device and register, the rule the
    /// legacy import skips single outliers by.
    public static func judge(_ reading: Reading, among readings: [Reading]) -> Fall {
        let series = readings
            .filter { $0.registerID == reading.registerID && $0.deviceID == reading.deviceID }
            .sorted { $0.readAt < $1.readAt }
        guard let index = series.firstIndex(where: { $0.id == reading.id }), index > 0, index + 1 < series.count else {
            return .undecided
        }
        let previous = series[index - 1]
        let next = series[index + 1]
        guard next.value >= previous.value else { return .replacement }
        let span = next.readAt.timeIntervalSince(previous.readAt)
        let share = span > 0 ? reading.readAt.timeIntervalSince(previous.readAt) / span : 0
        return .typo(expected: previous.value + Int((Double(next.value - previous.value) * share).rounded()))
    }

    private static func isFirst(_ device: MeterDevice, _ db: Database) throws -> Bool {
        try MeterDevice.first(of: device.meterID, db)?.id == device.id
    }

    private static func historyStart(of device: MeterDevice, _ db: Database) throws -> Date {
        min(device.installedAt, try identifiedStart(of: device.id, db) ?? device.installedAt)
    }

    private static func currentDeviceStart(of device: MeterDevice, _ db: Database) throws -> Date? {
        try isFirst(device, db) ? try identifiedStart(of: device.id, db) : device.installedAt
    }

    /// The device's first data that surely shows it. A probable suggestion is left out: its number
    /// was illegible, and older photos of the meter before it land there.
    private static func identifiedStart(of deviceID: MeterDevice.ID, _ db: Database) throws -> Date? {
        try earliestData(of: deviceID, before: .distantFuture, openTiers: [.certain], db)
    }

    /// The earliest reading, suggestion or dated reference of the device before `date`; of the open
    /// suggestions, those of `openTiers`.
    ///
    /// A dismissed, rejected or new-meter suggestion is a photo the user or the scan said is not
    /// this device's, so it never stretches the device's span.
    static func earliestData(
        of deviceID: MeterDevice.ID,
        before date: Date,
        openTiers: [PhotoCandidate.Tier] = [.certain, .probable],
        _ db: Database
    ) throws -> Date? {
        let reading = try Reading.where { $0.deviceID.eq(deviceID) && $0.readAt < date }.select { $0.readAt.min() }.fetchOne(db)
        let candidate = try PhotoCandidate
            .where { $0.deviceID.eq(deviceID) && $0.capturedAt < date }
            .where { $0.state.eq(PhotoCandidate.State.confirmed) || ($0.state.eq(PhotoCandidate.State.open) && $0.tier.in(openTiers)) }
            .select { $0.capturedAt.min() }
            .fetchOne(db)
        let reference = try MeterReference
            .where { $0.deviceID.eq(deviceID) && $0.capturedAt < Date?.some(date) }
            .select { $0.capturedAt.min() }
            .fetchOne(db)
        return [reading, candidate, reference].compactMap { $0.flatMap(\.self) }.min()
    }

    // Reading photos follow their readings; candidates move in every state, since a confirmed one
    // and its reading teach the display spot only on the same device.
    private static func move(
        from source: MeterDevice.ID,
        to target: MeterDevice.ID,
        in span: Range<Date>,
        excluding readingIDs: [Reading.ID] = [],
        _ db: Database
    ) throws {
        try Reading
            .where { $0.deviceID.eq(source) && $0.readAt >= span.lowerBound && $0.readAt < span.upperBound && !$0.id.in(readingIDs) }
            .update { $0.deviceID = target }
            .execute(db)
        try MeterReference
            .where { $0.deviceID.eq(source) && $0.capturedAt >= Date?.some(span.lowerBound) && $0.capturedAt < Date?.some(span.upperBound) }
            .update { $0.deviceID = target }
            .execute(db)
        try PhotoCandidate
            .where { $0.deviceID.eq(source) && $0.capturedAt >= span.lowerBound && $0.capturedAt < span.upperBound }
            .update { $0.deviceID = #bind(target) }
            .execute(db)
    }
}
