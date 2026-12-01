import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// A swap ends the meter's device at a date and moves everything from that date on to the new one.
    @Suite struct DeviceSwapTests {
        @Dependency(\.defaultDatabase) var database
        @Dependency(\.uuid) var uuid

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "OLD-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
                    Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 1_100_000, readAt: .utc(2025, 2, 1), source: .photo, photoCloudIdentifier: "cloud-1")
                    // Taken after the swap, still on the old device because nobody recorded it yet.
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 12_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-2")
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1]))
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data([1]), featurePrint: Data([1]), visionRevision: 2, capturedAt: .utc(2025, 2, 1))
                    MeterReference(id: UUID(-2), deviceID: UUID(-1), image: Data([2]), featurePrint: Data([2]), visionRevision: 2, capturedAt: .utc(2025, 4, 1))
                    MeterReference(id: UUID(-3), deviceID: UUID(-1), image: Data([3]), featurePrint: Data([3]), visionRevision: 2)
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud-3", capturedAt: .utc(2025, 2, 15), deviceID: UUID(-1), tier: .probable, state: .open)
                    PhotoCandidate(id: UUID(-2), photoCloudIdentifier: "cloud-4", capturedAt: .utc(2025, 4, 2), deviceID: UUID(-1), tier: .probable, state: .open)
                    PhotoCandidate(id: UUID(-3), photoCloudIdentifier: "cloud-2", capturedAt: .utc(2025, 4, 1), deviceID: UUID(-1), tier: .certain, state: .confirmed)
                }
            }
        }

        @Test func theDeviceInstalledAtADateEndsBeforeItsRemovalAndTheFirstCountsBeforeItsInstallation() {
            let first = device(-1, installedAt: .utc(2024, 1, 1), removedAt: .utc(2025, 3, 1))
            let second = device(-2, installedAt: .utc(2025, 3, 1))

            #expect(MeterDevice.installed(at: .utc(2020, 1, 1), among: [first, second]).map(\.id) == [UUID(-1)])
            #expect(MeterDevice.installed(at: .utc(2025, 2, 28), among: [first, second]).map(\.id) == [UUID(-1)])
            #expect(MeterDevice.installed(at: .utc(2025, 3, 1), among: [first, second]).map(\.id) == [UUID(-2)])
        }

        @Test func ofTwoDevicesInstalledAtOnceTheNewerOneCounts() {
            // What two phones recording one swap at once leave behind.
            let first = device(-1, installedAt: .utc(2024, 1, 1))
            let second = device(-2, installedAt: .utc(2025, 3, 1))

            #expect(MeterDevice.installed(at: .utc(2025, 6, 1), among: [first, second]).map(\.id) == [UUID(-2)])
        }

        @Test func ofTwoDevicesInstalledAtTheSameInstantEveryPhonePicksTheSameOne() throws {
            // Two phones recorded one swap from the same photo; each lists its own row first.
            let first = device(-1, installedAt: .utc(2024, 1, 1))
            let mine = device(-2, installedAt: .utc(2025, 3, 1))
            let theirs = device(-3, installedAt: .utc(2025, 3, 1))

            let here = MeterDevice.installed(at: .utc(2025, 6, 1), among: [first, mine, theirs]).map(\.id)
            let there = MeterDevice.installed(at: .utc(2025, 6, 1), among: [first, theirs, mine]).map(\.id)

            #expect(here == there)
            try database.write { db in try db.seed { mine; theirs } }
            #expect(try database.read { db in try MeterDevice.current(of: UUID(-1), db) }.map { [$0.id] } == here)
        }

        @Test func aDeviceShowsTheRegistersItHasReadingsOfAndThoseWithoutAny() {
            let old = device(-1, installedAt: .utc(2024, 1, 1), removedAt: .utc(2025, 3, 1))
            let new = device(-2, installedAt: .utc(2025, 3, 1))
            let registers = [register(-1, "HT"), register(-2, "NT"), register(-3, "Total"), register(-4, "Feed-in")]
            let readings = [
                reading(-1, register: -1, device: -1, value: 1_000),
                reading(-2, register: -2, device: -1, value: 500),
                reading(-3, register: -3, device: -2, value: 0)
            ]

            #expect(Register.shown(by: old, registers: registers, readings: readings).map(\.name) == ["HT", "NT", "Feed-in"])
            #expect(Register.shown(by: new, registers: registers, readings: readings).map(\.name) == ["Total", "Feed-in"])
        }

        @Test func aDeviceWithoutReadingsOfItsOwnShowsEveryRegister() {
            let new = device(-2, installedAt: .utc(2025, 3, 1))
            let registers = [register(-1, "HT"), register(-2, "NT")]

            #expect(Register.shown(by: new, registers: registers, readings: [reading(-1, register: -1, device: -1, value: 1)]).map(\.name) == ["HT", "NT"])
        }

        @Test func aSwapMovesEverythingFromItsDateOnAndWritesTheRemovalAndInstallationReadings() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 3, 1),
                        newDevice: newDevice(),
                        removal: [DeviceSwap.Value(registerID: UUID(-1), value: 1_150_000)],
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 0), DeviceSwap.Value(registerID: UUID(-2), value: 0)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let (devices, readings, references, candidates) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Reading.order { ($0.readAt, $0.deviceID) }.fetchAll(db),
                    try MeterReference.order(by: \.id).fetchAll(db),
                    try PhotoCandidate.order(by: \.id).fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 3, 1), nil])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 1, 1), .utc(2025, 3, 1)])
            let onOld = readings.filter { $0.deviceID == UUID(-1) }
            let onNew = readings.filter { $0.deviceID == UUID(10) }
            #expect(onOld.map(\.value) == [1_000_000, 1_100_000, 1_150_000])
            #expect(onOld.last?.readAt == .utc(2025, 3, 1))
            #expect(onNew.map(\.value) == [0, 0, 12_000])
            #expect(Set(onNew.filter { $0.readAt == .utc(2025, 3, 1) }.map(\.registerID)) == [UUID(-1), UUID(-2)])
            #expect(references.map(\.deviceID) == [UUID(-1), UUID(10), UUID(-1)])
            #expect(candidates.map(\.deviceID) == [UUID(-1), UUID(10), UUID(10)])
            #expect(try database.read { try ReadingPhoto.find(UUID(-1)).fetchOne($0)?.readingID } == UUID(-3))
        }

        @Test func aSwapBeforeTheOldDevicesInstallationMovesItsInstallationToItsFirstReading() throws {
            // A meter added in the app today, with readings typed in for last year.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.installedAt = #bind(.utc(2025, 6, 1)) }.execute(db)
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice()), uuid: uuid, db)
            }

            let old = try database.read { try MeterDevice.find(UUID(-1)).fetchOne($0) }
            #expect(old?.installedAt == .utc(2025, 1, 1))
            #expect(old?.removedAt == .utc(2025, 3, 1))
        }

        @Test func anExistingReadingAtTheSwapBecomesTheInstallationReading() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 1),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 12_000)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let readings = try database.read { db in
                try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 1)) }.fetchAll(db)
            }
            expectNoDifference(readings.map { [$0.id, $0.deviceID] }, [[UUID(-3), UUID(10)]])
        }

        @Test func aSwapFromASuggestionConfirmsItAndKeepsItsPhotoOnTheInstallationReading() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 2),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 200)],
                        photoCloudIdentifier: "cloud-4",
                        consumedCandidateIDs: [UUID(-2)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let (candidate, reading) = try database.read { db in
                (
                    try PhotoCandidate.find(UUID(-2)).fetchOne(db),
                    try Reading.where { $0.photoCloudIdentifier.eq("cloud-4") }.fetchOne(db)
                )
            }
            #expect(candidate?.state == .confirmed)
            #expect(candidate?.deviceID == UUID(10))
            #expect(reading?.deviceID == UUID(10))
            #expect(reading?.source == .photo)
        }

        @Test func theMovesPreviewCountsWhatASwapWouldMove() throws {
            let moves = try database.read { db in try DeviceSwap.moves(of: UUID(-1), at: .utc(2025, 3, 1), position: .afterCurrent, db) }

            #expect(moves == DeviceSwap.Moves(readings: 1, photos: 1, suggestions: 1))
        }

        @Test func aReplacementBeforeTheFirstDevicesHistoryIsRefused() throws {
            // Old photos of the meter that came before: the current device would hand over everything.
            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in
                    try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2023, 6, 1), newDevice: newDevice()), uuid: uuid, db)
                }
            }
            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in
                    try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2024, 1, 1), newDevice: newDevice()), uuid: uuid, db)
                }
            }
            #expect(try database.read { try MeterDevice.fetchCount($0) } == 1)
            #expect(try database.read { try Reading.where { $0.deviceID.eq(UUID(-1)) }.fetchCount($0) } == 3)
        }

        @Test func theHistoryStartsWithTheFirstDevicesInstallationOrEarlierData() throws {
            #expect(try database.read { try DeviceSwap.historyStart(of: UUID(-1), $0) } == .utc(2024, 1, 1))

            // A meter added in the app today, with readings typed in for last year.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.installedAt = #bind(.utc(2025, 6, 1)) }.execute(db)
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 7, 1), newDevice: newDevice()), uuid: uuid, db)
            }

            #expect(try database.read { try DeviceSwap.historyStart(of: UUID(-1), $0) } == .utc(2025, 1, 1))
            #expect(try database.read { try DeviceSwap.historyStart(of: UUID(-9), $0) } == nil)
        }

        @Test func aPreviousMeterEndsWhereTheHistoryStartsAndTakesThePhotosShowingItsNumber() throws {
            try database.write { db in
                try PhotoCandidate.insert {
                    question(-50, at: .utc(2023, 3, 1), number: "PREV-1")
                    question(-51, at: .utc(2023, 9, 1), number: "PREV-1")
                    PhotoCandidate(id: UUID(-52), photoCloudIdentifier: "cloud-52", capturedAt: .utc(2023, 5, 1), deviceID: UUID(-1), tier: .probable, state: .dismissed)
                }
                .execute(db)
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2024, 1, 1),
                        newDevice: newDevice(serialNumber: "PREV-1"),
                        removal: [DeviceSwap.Value(registerID: UUID(-1), value: 900_000)],
                        reference: MeterReference(id: UUID(-60), deviceID: UUID(-1), image: Data([6]), featurePrint: Data([6]), visionRevision: 2, capturedAt: .utc(2023, 9, 1)),
                        position: .cameBefore
                    ),
                    uuid: uuid,
                    db
                )
            }

            let (devices, readings, references, candidates) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Reading.order { ($0.readAt, $0.deviceID) }.fetchAll(db),
                    try MeterReference.order(by: \.id).fetchAll(db),
                    try PhotoCandidate.where { $0.id.in([UUID(-50), UUID(-51), UUID(-52)]) }.order(by: \.id).fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.id), [UUID(10), UUID(-1)])
            // Its span starts with the oldest photo that turned out to show it.
            expectNoDifference(devices.map(\.installedAt), [.utc(2023, 3, 1), .utc(2024, 1, 1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2024, 1, 1), nil])
            expectNoDifference(readings.map(\.deviceID), [UUID(10), UUID(-1), UUID(-1), UUID(-1)])
            #expect(readings.first?.value == 900_000)
            #expect(readings.first?.readAt == .utc(2024, 1, 1))
            expectNoDifference(
                Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0.deviceID) }),
                [UUID(-60): UUID(10), UUID(-1): UUID(-1), UUID(-2): UUID(-1), UUID(-3): UUID(-1)]
            )
            #expect(Set(candidates.map(\.deviceID)) == [UUID(10)])
            let tiers = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.tier) })
            expectNoDifference(tiers, [UUID(-50): .certain, UUID(-51): .certain, UUID(-52): .probable])
        }

        @Test func aProbablePhotoOfTheOldMeterNeitherMovesTheHistoryStartNorOpensAReplacementBeforeIt() throws {
            // Its number was illegible, so the scan put it on the device it looks like.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.installedAt = #bind(.utc(2025, 6, 1)) }.execute(db)
                try PhotoCandidate.insert {
                    PhotoCandidate(id: UUID(-53), photoCloudIdentifier: "cloud-53", capturedAt: .utc(2023, 1, 10), deviceID: UUID(-1), tier: .probable, state: .open)
                }
                .execute(db)
            }

            #expect(try database.read { try DeviceSwap.historyStart(of: UUID(-1), $0) } == .utc(2025, 1, 1))
            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in
                    try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2024, 6, 1), newDevice: newDevice()), uuid: uuid, db)
                }
            }
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 1, 1), newDevice: newDevice(serialNumber: "PREV-1"), position: .cameBefore),
                    uuid: uuid,
                    db
                )
            }
            #expect(try database.read { try PhotoCandidate.find(UUID(-53)).fetchOne($0)?.deviceID } == UUID(10))
        }

        @Test func aFirstDeviceWithoutIdentifiedDataCanBeReplacedAtAnyDate() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-9), name: "Gas", kind: .gas)
                    MeterDevice(id: UUID(-9), meterID: UUID(-9), serialNumber: "G-1", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 6, 1))
                    PhotoCandidate(id: UUID(-54), photoCloudIdentifier: "cloud-54", capturedAt: .utc(2024, 1, 1), deviceID: UUID(-9), tier: .probable, state: .open)
                }
            }

            let (start, history) = try database.read { db in
                (try DeviceSwap.currentDeviceStart(of: UUID(-9), db), try DeviceSwap.historyStart(of: UUID(-9), db))
            }
            #expect(start == nil)
            #expect(history == .utc(2025, 6, 1))
        }

        @Test func aNumberOneOfTheMetersDevicesHasIsRefused() throws {
            for position in [DeviceSwap.Position.afterCurrent, .cameBefore] {
                #expect(throws: DeviceSwap.Failure.knownSerialNumber) {
                    try database.write { db in
                        try DeviceSwap.record(
                            DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2024, 1, 1), newDevice: newDevice(serialNumber: "old 1"), position: position),
                            uuid: uuid,
                            db
                        )
                    }
                }
            }
        }

        @Test func photosOfAQuestionWithoutNumberBecomeSuggestionsOfTheDeviceOfTheirDate() throws {
            try database.write { db in
                try PhotoCandidate.insert {
                    question(-55, at: .utc(2023, 3, 1), number: nil)
                    question(-56, at: .utc(2023, 6, 1), number: nil)
                }
                .execute(db)
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2024, 1, 1),
                        newDevice: newDevice(serialNumber: "PREV-1"),
                        candidatesWithoutNumber: [UUID(-55), UUID(-56)],
                        position: .cameBefore
                    ),
                    uuid: uuid,
                    db
                )
            }

            let candidates = try database.read { db in try PhotoCandidate.where { $0.id.in([UUID(-55), UUID(-56)]) }.fetchAll(db) }
            #expect(candidates.count == 2)
            // Nobody read a number off them, so they ask nothing more and wait for a tap like any photo without one.
            #expect(candidates.allSatisfy { $0.deviceID == UUID(10) && $0.tier == .probable && $0.readSerialNumber == nil })
        }

        @Test func aPreviousMeterInsideTheDataTakesWhatCameBeforeItsDate() throws {
            // The old meter's number is known, while every reading sits on the device on the wall.
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 1),
                        newDevice: newDevice(serialNumber: "PREV-1"),
                        removal: [DeviceSwap.Value(registerID: UUID(-1), value: 1_150_000)],
                        position: .cameBefore
                    ),
                    uuid: uuid,
                    db
                )
            }

            let (devices, readings, references, candidates) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Reading.fetchAll(db),
                    try MeterReference.fetchAll(db),
                    try PhotoCandidate.fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.id), [UUID(10), UUID(-1)])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 1, 1), .utc(2025, 4, 1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 4, 1), nil])
            // The reading at the date is the first of the device that followed.
            expectNoDifference(
                Dictionary(uniqueKeysWithValues: readings.filter { $0.id != UUID(0) }.map { ($0.id, $0.deviceID) }),
                [UUID(-1): UUID(10), UUID(-2): UUID(10), UUID(-3): UUID(-1)]
            )
            let removal = try #require(readings.first { $0.id == UUID(0) })
            #expect((removal.deviceID, removal.value, removal.readAt) == (UUID(10), 1_150_000, .utc(2025, 4, 1)))
            expectNoDifference(
                Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0.deviceID) }),
                [UUID(-1): UUID(10), UUID(-2): UUID(-1), UUID(-3): UUID(-1)]
            )
            expectNoDifference(
                Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.deviceID) }),
                [UUID(-1): UUID(10), UUID(-2): UUID(-1), UUID(-3): UUID(-1)]
            )
        }

        @Test func aPreviousMeterBeforeAReplacedDeviceStartsAtThatReplacement() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 3, 1),
                        newDevice: newDevice(id: 20),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 5_000)]
                    ),
                    uuid: uuid,
                    db
                )
                try DeviceSwap.record(
                    DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 4, 1), newDevice: newDevice(serialNumber: "PREV-1"), position: .cameBefore),
                    uuid: uuid,
                    db
                )
            }

            let (devices, installation) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 3, 1)) }.fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.id), [UUID(-1), UUID(10), UUID(20)])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 1, 1), .utc(2025, 3, 1), .utc(2025, 4, 1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 3, 1), .utc(2025, 4, 1), nil])
            // The replacement that installed the device after it installed the entered one.
            expectNoDifference(installation.map(\.deviceID), [UUID(10)])
            #expect(installation.map(\.value) == [5_000])
        }

        @Test func aPreviousMeterAtTheReplacementThatInstalledItsSuccessorIsRefused() throws {
            try database.write { db in
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice(id: 20)), uuid: uuid, db)
            }

            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in
                    try DeviceSwap.record(
                        DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice(serialNumber: "PREV-1"), position: .cameBefore),
                        uuid: uuid,
                        db
                    )
                }
            }
            #expect(try database.read { try MeterDevice.fetchCount($0) } == 2)
        }

        @Test func aPreviousMeterAfterAnEmptyFirstDeviceTakesTheDataBeforeItsDate() throws {
            // An earlier "Came Before" at the history start left a device of one second in front.
            try database.write { db in
                try db.seed { device(30, installedAt: Date.utc(2024, 1, 1).addingTimeInterval(-1), removedAt: .utc(2024, 1, 1)) }
                try DeviceSwap.record(
                    DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 4, 1), newDevice: newDevice(serialNumber: "PREV-1"), position: .cameBefore),
                    uuid: uuid,
                    db
                )
            }

            let (devices, readings) = try database.read { db in
                (try MeterDevice.order(by: \.installedAt).fetchAll(db), try Reading.order(by: \.readAt).fetchAll(db))
            }
            expectNoDifference(devices.map(\.id), [UUID(30), UUID(10), UUID(-1)])
            expectNoDifference(devices.map(\.installedAt), [Date.utc(2024, 1, 1).addingTimeInterval(-1), .utc(2024, 1, 1), .utc(2025, 4, 1)])
            expectNoDifference(readings.map(\.deviceID), [UUID(10), UUID(10), UUID(-1)])
        }

        @Test func theMovesPreviewOfAPreviousMeterInsideTheDataCountsWhatCameBeforeIt() throws {
            let moves = try database.read { db in try DeviceSwap.moves(of: UUID(-1), at: .utc(2025, 4, 1), position: .cameBefore, db) }

            #expect(moves == DeviceSwap.Moves(readings: 2, suggestions: 1))
        }

        @Test func theMovesPreviewOfAPreviousMeterCountsTheSuggestionsBeforeIt() throws {
            try database.write { db in
                try PhotoCandidate.insert { question(-50, at: .utc(2023, 3, 1), number: "PREV-1") }.execute(db)
            }

            let moves = try database.read { db in try DeviceSwap.moves(of: UUID(-1), at: .utc(2024, 1, 1), position: .cameBefore, db) }

            #expect(moves == DeviceSwap.Moves(suggestions: 1))
        }

        @Test func aPreviousMetersRemovalMovesLikeAnyReplacement() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2024, 1, 1), newDevice: newDevice(serialNumber: "PREV-1"), position: .cameBefore),
                    uuid: uuid,
                    db
                )
                try DeviceSwap.moveSwapDate(of: UUID(-1), to: .utc(2023, 12, 1), db)
            }

            let devices = try database.read { db in try MeterDevice.order(by: \.installedAt).fetchAll(db) }
            expectNoDifference(devices.map(\.id), [UUID(10), UUID(-1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2023, 12, 1), nil])
            #expect(devices.last?.installedAt == .utc(2023, 12, 1))
        }

        @Test func movingTheSwapLaterHandsTheDaysBetweenBackToTheOldDevice() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 3, 1),
                        newDevice: newDevice(),
                        removal: [DeviceSwap.Value(registerID: UUID(-1), value: 1_150_000)],
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 0)]
                    ),
                    uuid: uuid,
                    db
                )
                try DeviceSwap.moveSwapDate(of: UUID(10), to: .utc(2025, 4, 2), db)
            }

            let (devices, swapReadings, moved, candidate) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 2)) }.order(by: \.value).fetchAll(db),
                    try Reading.find(UUID(-3)).fetchOne(db),
                    try PhotoCandidate.find(UUID(-3)).fetchOne(db)
                )
            }
            #expect(devices.map(\.removedAt) == [.utc(2025, 4, 2), nil])
            #expect(devices.last?.installedAt == .utc(2025, 4, 2))
            expectNoDifference(swapReadings.map { [$0.deviceID] }, [[UUID(10)], [UUID(-1)]])
            #expect(moved?.deviceID == UUID(-1))
            #expect(candidate?.deviceID == UUID(-1))
        }

        @Test func movingTheSwapEarlierHandsTheDaysBetweenToTheNewDevice() throws {
            try database.write { db in
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 4, 1), newDevice: newDevice()), uuid: uuid, db)
                try DeviceSwap.moveSwapDate(of: UUID(10), to: .utc(2025, 1, 15), db)
            }

            let (reading, candidate, reference) = try database.read { db in
                (
                    try Reading.find(UUID(-2)).fetchOne(db),
                    try PhotoCandidate.find(UUID(-1)).fetchOne(db),
                    try MeterReference.find(UUID(-1)).fetchOne(db)
                )
            }
            #expect(reading?.deviceID == UUID(10))
            #expect(candidate?.deviceID == UUID(10))
            #expect(reference?.deviceID == UUID(10))
        }

        @Test func aSwapDateBeyondTheNeighbouringSwapsIsRefused() throws {
            try database.write { db in
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice()), uuid: uuid, db)
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 5, 1), newDevice: newDevice(id: 11)), uuid: uuid, db)
            }

            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in try DeviceSwap.moveSwapDate(of: UUID(10), to: .utc(2025, 6, 1), db) }
            }
            #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                try database.write { db in try DeviceSwap.moveSwapDate(of: UUID(11), to: .utc(2025, 2, 1), db) }
            }
            #expect(throws: DeviceSwap.Failure.notASwap) {
                try database.write { db in try DeviceSwap.moveSwapDate(of: UUID(-1), to: .utc(2023, 1, 1), db) }
            }
        }

        @Test func aSwapMovedToOrBeforeTheFirstDevicesFirstDataIsRefused() throws {
            // The first device's data starts with its reading of 1 January 2025.
            try database.write { db in
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice()), uuid: uuid, db)
            }

            for date in [Date.utc(2025, 1, 1), .utc(2024, 6, 1)] {
                #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                    try database.write { db in try DeviceSwap.moveSwapDate(of: UUID(10), to: date, db) }
                }
            }
            #expect(try database.read { db in try Reading.where { $0.deviceID.eq(UUID(10)) }.fetchCount(db) } == 1)
        }

        @Test func aSwapMovedOntoAStoredReadingKeepsItInsteadOfTheSwapReading() throws {
            // HT's photo reading of 1 April lies on the new device; the swap moves onto that instant.
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 3, 1),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 0), DeviceSwap.Value(registerID: UUID(-2), value: 0)]
                    ),
                    uuid: uuid,
                    db
                )
                try DeviceSwap.moveSwapDate(of: UUID(10), to: .utc(2025, 4, 1), db)
            }

            let atSwap = try database.read { db in
                try Reading.where { $0.deviceID.eq(UUID(10)) && $0.readAt.eq(Date.utc(2025, 4, 1)) }.order(by: \.value).fetchAll(db)
            }
            // NT keeps its installation reading; HT has its photo reading there instead.
            expectNoDifference(atSwap.map(\.registerID), [UUID(-2), UUID(-1)])
            expectNoDifference(atSwap.map(\.id), [UUID(1), UUID(-3)])
        }

        @Test func aSwapAtOrBeforeTheCurrentDevicesInstallationIsRefused() throws {
            // The same import report row tapped twice, or two rows tapped newest first.
            try database.write { db in
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice()), uuid: uuid, db)
            }

            for date in [Date.utc(2025, 3, 1), .utc(2025, 2, 1)] {
                #expect(throws: DeviceSwap.Failure.dateOutsideNeighbours) {
                    try database.write { db in
                        try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: date, newDevice: newDevice(id: 11)), uuid: uuid, db)
                    }
                }
            }
            #expect(try database.read { try MeterDevice.fetchCount($0) } == 2)
        }

        @Test func aRegisterWithAReadingAtTheSwapKeepsItAsItsOnlyInstallationReading() throws {
            // Both registers fall at once; the banner opened the sheet for HT alone.
            try database.write { db in
                try Reading.insert {
                    Reading(id: UUID(-30), registerID: UUID(-2), deviceID: UUID(-1), value: 50, readAt: .utc(2025, 4, 1), source: .photo)
                }
                .execute(db)
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 1),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 12_000), DeviceSwap.Value(registerID: UUID(-2), value: 0)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let atSwap = try database.read { db in
                try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 1)) }.order(by: \.registerID).fetchAll(db)
            }
            expectNoDifference(atSwap.map(\.id), [UUID(-3), UUID(-30)])
            #expect(Set(atSwap.map(\.deviceID)) == [UUID(10)])
        }

        @Test func aRejectedPhotoComesBackOnlyWithExactlyItsDevicesNumber() throws {
            // A neighbour's meter from the same batch: its barcode lies one digit off the own number.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.serialNumber = #bind("1ESY1160123456") }.execute(db)
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-40),
                        photoCloudIdentifier: "cloud-40",
                        capturedAt: .utc(2025, 2, 20),
                        deviceID: UUID(-1),
                        readSerialNumber: "1ESY1160123457",
                        tier: .rejected,
                        state: .open
                    )
                }
                .execute(db)
                try DeviceSwap.reconcile(db)
            }

            #expect(try database.read { try PhotoCandidate.find(UUID(-40)).fetchOne($0)?.tier } == .rejected)
        }

        @Test func aDismissedSuggestionIsNoDataTheOldDeviceStartsWith() throws {
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.installedAt = #bind(.utc(2025, 6, 1)) }.execute(db)
                try PhotoCandidate.insert {
                    PhotoCandidate(id: UUID(-41), photoCloudIdentifier: "cloud-41", capturedAt: .utc(2023, 1, 1), deviceID: UUID(-1), tier: .probable, state: .dismissed)
                }
                .execute(db)
                try DeviceSwap.record(DeviceSwap.Swap(meterID: UUID(-1), date: .utc(2025, 3, 1), newDevice: newDevice()), uuid: uuid, db)
            }

            #expect(try database.read { try MeterDevice.find(UUID(-1)).fetchOne($0)?.installedAt } == .utc(2025, 1, 1))
        }

        @Test func anEditedInstallationValueCorrectsTheReadingAtTheSwap() throws {
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 1),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 13_000)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let reading = try database.read { db in try Reading.find(UUID(-3)).fetchOne(db) }
            #expect(reading?.value == 13_000)
            #expect(reading?.deviceID == UUID(10))
        }

        @Test func aStoredReadingAtAnotherDateIsNoInstallationReading() throws {
            // The user moved the date the import report prefilled.
            try database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-1),
                        date: .utc(2025, 4, 15),
                        newDevice: newDevice(),
                        installation: [DeviceSwap.Value(registerID: UUID(-1), value: 12_500)]
                    ),
                    uuid: uuid,
                    db
                )
            }

            let (stored, atSwap) = try database.read { db in
                (try Reading.find(UUID(-3)).fetchOne(db), try Reading.where { $0.readAt.eq(Date.utc(2025, 4, 15)) }.fetchAll(db))
            }
            #expect(stored?.deviceID == UUID(-1))
            #expect(atSwap.map(\.value) == [12_500])
            #expect(atSwap.map(\.deviceID) == [UUID(10)])
        }

        @Test func reconcilingPutsEachOpenSuggestionOnTheDeviceOfItsDateOnce() throws {
            // A swap synced from another phone: the rows arrive, the local suggestions stay put.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.removedAt = #bind(.utc(2025, 3, 1)) }.execute(db)
                try MeterDevice.insert { newDevice(installedAt: .utc(2025, 3, 1)) }.execute(db)
            }

            let changed = try database.write { db in try DeviceSwap.reconcile(db) }
            let again = try database.write { db in try DeviceSwap.reconcile(db) }

            #expect(changed == [UUID(-1), UUID(10)])
            #expect(again.isEmpty)
            let candidates = try database.read { db in try PhotoCandidate.order(by: \.id).fetchAll(db) }
            // The confirmed one stays where its reading is.
            #expect(candidates.map(\.deviceID) == [UUID(-1), UUID(10), UUID(-1)])
        }

        @Test func aSuggestionWithTheNumberOfTheDeviceOfItsDateBecomesCertainOnItOnce() throws {
            // Asked before the swap was recorded: the scan only knew the old device.
            try database.write { db in
                try db.seed {
                    question(-10, at: .utc(2025, 4, 5), number: "1ESY1160123456")
                    PhotoCandidate(id: UUID(-11), photoCloudIdentifier: "cloud-11", capturedAt: .utc(2025, 4, 6), deviceID: UUID(-1), readSerialNumber: "1ESY 1160 1234 56", tier: .rejected, state: .open)
                    question(-12, at: .utc(2025, 4, 7), number: "1ESY1160999999")
                    question(-13, at: .utc(2025, 4, 8), number: nil)
                    // Before the swap: the old device was installed then.
                    question(-14, at: .utc(2025, 2, 20), number: "1ESY1160123456")
                }
                try MeterDevice.find(UUID(-1)).update { $0.removedAt = #bind(.utc(2025, 3, 1)) }.execute(db)
                try MeterDevice.insert { newDevice(installedAt: .utc(2025, 3, 1), serialNumber: "1ESY1160123456") }.execute(db)
            }

            let changed = try database.write { db in try DeviceSwap.reconcile(db) }
            let again = try database.write { db in try DeviceSwap.reconcile(db) }

            #expect(changed == [UUID(-1), UUID(10)])
            #expect(again.isEmpty)
            let questions = try database.read { db in try PhotoCandidate.where { $0.id.in([UUID(-10), UUID(-11), UUID(-12), UUID(-13), UUID(-14)]) }.order(by: \.capturedAt).fetchAll(db) }
            #expect(questions.map(\.id) == [UUID(-14), UUID(-10), UUID(-11), UUID(-12), UUID(-13)])
            #expect(questions.map(\.deviceID) == [UUID(-1), UUID(10), UUID(10), UUID(10), UUID(10)])
            // Another number, or none read, still needs the user.
            #expect(questions.map(\.tier) == [.newDevice, .certain, .certain, .newDevice, .newDevice])
        }

        @Test func aSuggestionWithTheNumberOfAnotherMetersDeviceBecomesCertainThere() throws {
            // "Additional Meter" saved a meter for the number; added today, its device covers earlier photos too.
            try database.write { db in
                try db.seed {
                    question(-10, at: .utc(2025, 4, 5), number: "1ESY1160123456")
                    Meter(id: UUID(-2), name: "Heat Pump", kind: .electricity)
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "1ESY1160123456", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 7, 10))
                }
            }

            let changed = try database.write { db in try DeviceSwap.reconcile(db) }

            #expect(changed == [UUID(-1), UUID(-2)])
            let moved = try database.read { db in try PhotoCandidate.find(UUID(-10)).fetchOne(db) }
            #expect(moved?.deviceID == UUID(-2))
            #expect(moved?.tier == .certain)
        }

        @Test func aNumberTwoDevicesShareDecidesNothing() throws {
            try database.write { db in
                try db.seed {
                    question(-10, at: .utc(2025, 4, 5), number: "1ESY1160123456")
                    Meter(id: UUID(-2), name: "Heat Pump", kind: .electricity)
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "1ESY1160123456", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 1, 1))
                    Meter(id: UUID(-3), name: "Wallbox", kind: .electricity)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "1ESY1160123457", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 1, 1))
                }
            }

            #expect(try database.write { db in try DeviceSwap.reconcile(db) }.isEmpty)
            #expect(try database.read { db in try PhotoCandidate.find(UUID(-10)).fetchOne(db)?.tier } == .newDevice)
        }

        @Test func aReadingBelowTheOneBeforeOnItsDeviceFalls() {
            let readings = [
                reading(-1, register: -1, device: -1, value: 1_000, at: .utc(2025, 1, 1)),
                reading(-2, register: -1, device: -1, value: 1_100, at: .utc(2025, 2, 1)),
                reading(-3, register: -1, device: -1, value: 20, at: .utc(2025, 3, 1)),
                reading(-4, register: -1, device: -1, value: 30, at: .utc(2025, 4, 1)),
                // Another device starts low without falling.
                reading(-5, register: -1, device: -2, value: 5, at: .utc(2025, 5, 1))
            ]

            #expect(DeviceSwap.fallingReadings(readings).map(\.id) == [UUID(-3)])
        }

        @Test func aFallWhoseNextReadingIsBackAboveTheOneBeforeIsATypo() {
            let readings = [
                reading(-1, register: -1, device: -1, value: 8_571_800, at: .utc(2025, 5, 2)),
                reading(-2, register: -1, device: -1, value: 2_809_300, at: .utc(2025, 6, 1)),
                reading(-3, register: -1, device: -1, value: 9_050_600, at: .utc(2025, 7, 1))
            ]

            // Halfway between 2 May and 1 July lies halfway between their values.
            #expect(DeviceSwap.judge(readings[1], among: readings) == .typo(expected: 8_811_200))
        }

        @Test func aFallWhoseNextReadingStaysBelowTheOneBeforeIsAReplacement() {
            let readings = [
                reading(-1, register: -1, device: -1, value: 35_121_000, at: .utc(2024, 7, 2)),
                reading(-2, register: -1, device: -1, value: 213_000, at: .utc(2024, 7, 31)),
                reading(-3, register: -1, device: -1, value: 461_700, at: .utc(2024, 8, 31)),
                // Another register and another device judge nothing.
                reading(-4, register: -2, device: -1, value: 90_000_000, at: .utc(2024, 8, 1)),
                reading(-5, register: -1, device: -2, value: 90_000_000, at: .utc(2024, 8, 1))
            ]

            #expect(DeviceSwap.judge(readings[1], among: readings) == .replacement)
        }

        @Test func aFallWithoutAReadingAfterItIsUndecided() {
            let readings = [
                reading(-1, register: -1, device: -1, value: 35_121_000, at: .utc(2024, 7, 2)),
                reading(-2, register: -1, device: -1, value: 213_000, at: .utc(2024, 7, 31)),
                reading(-3, register: -2, device: -1, value: 90_000_000, at: .utc(2024, 8, 31))
            ]

            #expect(DeviceSwap.judge(readings[1], among: readings) == .undecided)
        }

        private func newDevice(id: Int = 10, installedAt: Date = .distantPast, serialNumber: String? = nil) -> MeterDevice {
            MeterDevice(id: UUID(id), meterID: UUID(-1), serialNumber: serialNumber ?? "NEW-\(id)", integerDigits: 6, fractionDigits: 0, installedAt: installedAt)
        }

        /// An open suggestion asking whether the old device was replaced by one with `number`.
        private func question(_ id: Int, at date: Date, number: String?) -> PhotoCandidate {
            PhotoCandidate(id: UUID(id), photoCloudIdentifier: "cloud\(id)", capturedAt: date, deviceID: UUID(-1), readSerialNumber: number, tier: .newDevice, state: .open)
        }

        private func device(_ id: Int, installedAt: Date, removedAt: Date? = nil) -> MeterDevice {
            MeterDevice(id: UUID(id), meterID: UUID(-1), integerDigits: 6, fractionDigits: 0, installedAt: installedAt, removedAt: removedAt)
        }

        private func register(_ id: Int, _ name: String) -> Register {
            Register(id: UUID(id), meterID: UUID(-1), name: name, unit: .wattHour)
        }

        private func reading(_ id: Int, register: Int, device: Int, value: Int, at date: Date = .utc(2025, 1, 1)) -> Reading {
            Reading(id: UUID(id), registerID: UUID(register), deviceID: UUID(device), value: value, readAt: date, source: .manual)
        }
    }
}
