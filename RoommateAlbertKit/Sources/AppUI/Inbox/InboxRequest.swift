import Foundation
import Logging
import Models
import SQLiteData

private let logger = Logger(label: "Inbox")

/// The open candidates as cards, each resolved to its meter, registers and plausibility.
public struct InboxRequest: FetchKeyRequest {
    public struct Value: Equatable, Sendable {
        /// One-tap cards first, then the rest; each group oldest photo first, so each confirmation
        /// becomes history the next card is checked against.
        public var cards: [CandidateCard] = []
        public var countsPerMeter: [MeterCount] = []
        /// Questions about a new meter, apart from `cards`: none of them confirms a reading.
        public var replacementCards: [ReplacementCard] = []

        public init() {}

        /// Every card waiting for the user, as the tab's badge counts them.
        public var count: Int {
            cards.count + replacementCards.count
        }
    }

    /// Photos that look like a meter's but show another number of its shape, oldest first: a swap
    /// nobody recorded, an additional meter, or a neighbour's (ADR-004).
    public struct ReplacementCard: Equatable, Identifiable, Sendable {
        /// Oldest photo first; the oldest is the latest the new meter can have been installed.
        public var candidates: [PhotoCandidate]
        /// The device the photos look like.
        public var device: MeterDevice
        public var meter: Meter
        /// The registers `device` shows, the choices for the new meter's first values.
        public var registers: [Register]
        /// The number on the photos, normalized; `nil` when they show several and none of the meter's.
        public var serialNumber: String?
        /// When the meter's history starts (`DeviceSwap.historyStart`).
        public var historyStart: Date?

        public var id: PhotoCandidate.ID { earliest.id }

        public var earliest: PhotoCandidate { candidates[0] }

        /// Suggestions whose photos show no legible number, from before the meter's history: only the
        /// Meter Replacement sheet offers them (``withoutNumberBeforeHistory(of:_:)``).
        public var showsNoNumber: Bool {
            earliest.tier == .probable
        }

        /// Every photo was taken before the meter's history starts: they show the meter before it,
        /// not one that replaced it.
        public var isPreviousMeter: Bool {
            guard let historyStart, let newest = candidates.map(\.capturedAt).max() else { return false }
            return newest < historyStart
        }
    }

    public struct CandidateCard: Equatable, Identifiable, Sendable {
        public var candidate: PhotoCandidate
        public var device: MeterDevice?
        public var meter: Meter?
        /// The meter's registers, the choices when a value names none.
        public var registers: [Register]
        public var values: [ProposedValue]

        public var id: PhotoCandidate.ID { candidate.id }

        /// The unit the device's display shows.
        var displayScale: DisplayScale {
            DisplayScale(of: device, for: registers)
        }

        /// One tap confirms only a complete proposal whose every value fits the history (ADR-004).
        public var isConfirmableWithOneTap: Bool {
            gap == nil
        }

        /// What keeps the card from one tap, the first that applies; the card's main action names it.
        public var gap: Gap? {
            if device == nil { return .meter }
            if values.isEmpty { return .value }
            if values.contains(where: { $0.register == nil }) { return .register }
            if values.contains(where: { $0.plausibility != .plausible }) { return .implausibleValue }
            return nil
        }

        public enum Gap: Equatable, Sendable {
            case meter
            case value
            case register
            case implausibleValue
        }
    }

    public struct ProposedValue: Equatable, Sendable {
        /// `nil` when the photo did not tell which register it shows.
        public var register: Register?
        /// The Register Code the photo showed next to the value, e.g. 1.8.0.
        public var registerCode: String?
        public var value: Int
        public var plausibility: Plausibility
        /// The search filed the value under `register` because only its history fits, not because
        /// the photo showed a Register Code (ADR-016).
        public var registerChosenByHistory = false
    }

    public struct MeterCount: Equatable, Identifiable, Sendable {
        public var meter: Meter
        public var openCandidates: Int

        public var id: Meter.ID { meter.id }
    }

    public init() {}

    public func fetch(_ db: Database) throws -> Value {
        // A photo another device confirmed arrives as a reading, while its candidate here stays
        // open: it is left out, else a second confirmation would make a second reading (ADR-008).
        let readPhotos = Set(try Reading.select(\.photoCloudIdentifier).fetchAll(db).compactMap(\.self))
        let candidates = try PhotoCandidate
            .where { $0.state.eq(PhotoCandidate.State.open) }
            // A list of the tiers one tap may confirm: a new tier must not slip into that path.
            .where { $0.tier.in([PhotoCandidate.Tier.certain, PhotoCandidate.Tier.probable]) }
            .order(by: \.capturedAt)
            .fetchAll(db)
            .filter { !readPhotos.contains($0.photoCloudIdentifier) }
        let devices = Dictionary(uniqueKeysWithValues: try MeterDevice.fetchAll(db).map { ($0.id, $0) })
        let meters = try Meter.order(by: \.name).fetchAll(db)
        let allRegisters = try Register.order(by: \.name).fetchAll(db)
        let registers = Dictionary(grouping: allRegisters, by: \.meterID)
        let readings = try Reading.fetchAll(db)
        let histories = Dictionary(grouping: readings, by: \.registerID)
        // Once per device, not per candidate: each scans every reading, and a search writes many candidates.
        let shownRegisters = Dictionary(
            uniqueKeysWithValues: Set(candidates.compactMap(\.deviceID)).compactMap { devices[$0] }.map { device in
                (device.id, Register.shown(by: device, registers: allRegisters, readings: readings))
            }
        )

        var value = Value()
        for candidate in candidates {
            let device = candidate.deviceID.flatMap { devices[$0] }
            let meter = device.flatMap { device in meters.first { $0.id == device.meterID } }
            let meterRegisters = device.flatMap { shownRegisters[$0.id] } ?? meter.flatMap { registers[$0.id] } ?? []
            var proposed: [ProposedValue] = []
            for readValue in candidate.readValues {
                // A value without a register, or with one removed since, has a single choice on a one-register meter.
                let register = readValue.registerID.flatMap { id in meterRegisters.first { $0.id == id } }
                    ?? (meterRegisters.count == 1 ? meterRegisters.first : nil)
                var plausibility = Plausibility.plausible
                if let register, let device {
                    plausibility = Plausibility.check(
                        value: readValue.value,
                        readAt: candidate.capturedAt,
                        deviceID: device.id,
                        history: histories[register.id] ?? []
                    )
                }
                proposed.append(
                    ProposedValue(
                        register: register,
                        registerCode: readValue.obisCode,
                        value: readValue.value,
                        plausibility: plausibility,
                        registerChosenByHistory: register != nil && readValue.registerID == register?.id && readValue.registerChosenByHistory
                    )
                )
            }
            value.cards.append(
                CandidateCard(candidate: candidate, device: device, meter: meter, registers: meterRegisters, values: proposed)
            )
        }
        value.cards = value.cards.filter(\.isConfirmableWithOneTap) + value.cards.filter { !$0.isConfirmableWithOneTap }

        let questions = try PhotoCandidate
            .where { $0.state.eq(PhotoCandidate.State.open) && $0.tier.eq(PhotoCandidate.Tier.newDevice) }
            .order(by: \.capturedAt)
            .fetchAll(db)
            .filter { !readPhotos.contains($0.photoCloudIdentifier) }
        value.replacementCards = try ReplacementCard.cards(questions, devices: devices, meters: meters, registers: allRegisters, readings: readings, db)

        value.countsPerMeter = meters.compactMap { meter in
            let count = value.cards.count { $0.meter?.id == meter.id } + value.replacementCards.count { $0.meter.id == meter.id }
            return count > 0 ? MeterCount(meter: meter, openCandidates: count) : nil
        }
        return value
    }
}

extension InboxRequest.ReplacementCard {
    /// The open questions about `meterID`'s photos, or about every meter's, as the review shows them.
    public static func load(meterID: Meter.ID?, _ db: Database) throws -> [Self] {
        let readPhotos = Set(try Reading.select(\.photoCloudIdentifier).fetchAll(db).compactMap(\.self))
        let devices = Dictionary(uniqueKeysWithValues: try MeterDevice.fetchAll(db).map { ($0.id, $0) })
        var open = PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.open) && $0.tier.eq(PhotoCandidate.Tier.newDevice) }
        if let meterID {
            let deviceIDs = devices.values.filter { $0.meterID == meterID }.map(\.id)
            open = open.where { $0.deviceID.in(deviceIDs.map(Optional.some)) }
        }
        let questions = try open
            .order(by: \.capturedAt)
            .fetchAll(db)
            .filter { !readPhotos.contains($0.photoCloudIdentifier) }
        let meterIDs = Array(Set(questions.compactMap { $0.deviceID.flatMap { devices[$0]?.meterID } }))
        let registers = try Register.where { $0.meterID.in(meterIDs) }.order(by: \.name).fetchAll(db)
        let readings = try Reading.where { $0.registerID.in(registers.map(\.id)) }.fetchAll(db)
        return try cards(
            questions,
            devices: devices,
            meters: try Meter.where { $0.id.in(meterIDs) }.order(by: \.name).fetchAll(db),
            registers: registers,
            readings: readings,
            db
        )
    }

    /// The meter's open suggestions without a legible number taken before its history starts, as one
    /// card: they may show the meter before the first one, whose number nobody could read.
    public static func withoutNumberBeforeHistory(of meterID: Meter.ID, _ db: Database) throws -> Self? {
        guard
            let meter = try Meter.find(meterID).fetchOne(db),
            let historyStart = try DeviceSwap.historyStart(of: meterID, db)
        else { return nil }
        let devices = try MeterDevice.where { $0.meterID.eq(meterID) }.order(by: \.installedAt).fetchAll(db)
        guard let first = devices.first else { return nil }
        let readPhotos = Set(try Reading.select(\.photoCloudIdentifier).fetchAll(db).compactMap(\.self))
        let candidates = try PhotoCandidate
            .where {
                $0.state.eq(PhotoCandidate.State.open) && $0.tier.eq(PhotoCandidate.Tier.probable)
                    && $0.deviceID.in(devices.map { Optional($0.id) }) && $0.capturedAt < historyStart
            }
            .order(by: \.capturedAt)
            .fetchAll(db)
            .filter { !readPhotos.contains($0.photoCloudIdentifier) }
        guard !candidates.isEmpty else { return nil }
        let registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
        let readings = try Reading.where { $0.registerID.in(registers.map(\.id)) }.fetchAll(db)
        return Self(
            candidates: candidates,
            device: first,
            meter: meter,
            registers: Register.shown(by: first, registers: registers, readings: readings),
            serialNumber: nil,
            historyStart: historyStart
        )
    }

    /// One card per meter and number for `questions`, oldest photo first.
    static func cards(
        _ questions: [PhotoCandidate],
        devices: [MeterDevice.ID: MeterDevice],
        meters: [Meter],
        registers: [Register],
        readings: [Reading],
        _ db: Database
    ) throws -> [Self] {
        var cards: [Self] = []
        for candidate in questions {
            guard
                let device = candidate.deviceID.flatMap({ devices[$0] }),
                let meter = meters.first(where: { $0.id == device.meterID })
            else { continue }
            let number = candidate.readSerialNumber.map(SerialNumber.normalized)
            // A slip of text recognition is the same number: one question for it, not two.
            let index = cards.firstIndex { card in
                guard card.meter.id == meter.id else { return false }
                guard let number, let cardNumber = card.serialNumber else { return number == nil && card.serialNumber == nil }
                return SerialNumber.distance(of: cardNumber, in: number) != nil
            }
            if let index {
                cards[index].candidates.append(candidate)
            } else {
                cards.append(
                    Self(
                        candidates: [candidate],
                        device: device,
                        meter: meter,
                        registers: Register.shown(by: device, registers: registers, readings: readings),
                        serialNumber: number,
                        historyStart: try DeviceSwap.historyStart(of: meter.id, db)
                    )
                )
            }
        }
        return cards
    }

    /// The numbers on the oldest photo shaped like the device's, for a card whose photos show several.
    func numbers(on processed: MeterFormFeature.ProcessedPhoto) -> [String] {
        MeterIdentification.newNumbers(
            texts: processed.photo.detectedTexts,
            barcodes: processed.barcode.map { [$0] } ?? [],
            lookalike: device,
            excluding: device.numbers
        )
    }

    /// The oldest photo, prepared as the reference photo of the meter it shows.
    ///
    /// The library's image carries no EXIF data, so the capture date is the suggestion's.
    func referencePhoto(photoLibrary: PhotoLibraryClient, recognizer: MeterRecognizer) async throws -> MeterFormFeature.ProcessedPhoto {
        guard let localIdentifier = try await photoLibrary.localIdentifier(earliest.photoCloudIdentifier) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var processed = try await MeterFormFeature.process(try await photoLibrary.image(localIdentifier, ReadingPhoto.maxPixelSize), recognizer: recognizer)
        processed.photo.capturedAt = earliest.capturedAt
        return processed
    }

    /// The oldest photo, small enough for a row of choices; `nil` when the library no longer has it.
    func thumbnail(photoLibrary: PhotoLibraryClient) async throws -> Data? {
        guard let localIdentifier = try await photoLibrary.localIdentifier(earliest.photoCloudIdentifier) else { return nil }
        return try await photoLibrary.image(localIdentifier, 300)
    }

    /// Hands each card's ``thumbnail(photoLibrary:)`` over as it loads; a photo that fails is logged
    /// and left out. Without access there are none: showing the choices never asks, only a tap does.
    static func loadThumbnails(of cards: [Self], photoLibrary: PhotoLibraryClient, loaded: (ID, Data) async -> Void) async {
        do {
            guard [.authorized, .limited].contains(try await photoLibrary.authorizationStatus()) else { return }
        } catch {
            logger.error("Reading the photo access failed", error: error)
            return
        }
        for card in cards {
            do {
                guard let data = try await card.thumbnail(photoLibrary: photoLibrary) else { continue }
                await loaded(card.id, data)
            } catch {
                logger.error("Loading a found meter's photo failed", error: error)
            }
        }
    }
}
