@testable import AppUI
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    @Suite struct InboxRequestTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aPhotoThatAlreadyHasAReadingIsNoCard() throws {
            let before = try database.read { db in try InboxRequest().fetch(db) }
            #expect(before.cards.map(\.id).contains(UUID(-1)))

            // As a reading synced from another device arrives: the open candidate stays as it is.
            try database.write { db in
                try db.seed {
                    Reading(id: UUID(-9), registerID: UUID(-1), deviceID: UUID(-1), value: 1_300_000, readAt: .utc(2025, 3, 2), source: .photo, photoCloudIdentifier: "cloud-ht")
                }
            }

            let after = try database.read { db in try InboxRequest().fetch(db) }
            #expect(!after.cards.map(\.id).contains(UUID(-1)))
            #expect(after.cards.count == before.cards.count - 1)
        }

        @Test func photosWithAnotherNumberBecomeOneQuestionPerMeterAndNumber() throws {
            try database.write { db in
                try db.seed {
                    question(-10, at: .utc(2025, 3, 10), device: -1, number: "1ESY1160123456")
                    // The same number, formatted as printed and read with a slip.
                    question(-11, at: .utc(2025, 3, 12), device: -1, number: "1ESY 1160 1234 57")
                    question(-12, at: .utc(2025, 3, 11), device: -1, number: "9XYZ0000000000")
                    question(-13, at: .utc(2025, 3, 13), device: -1, number: nil)
                    question(-14, at: .utc(2025, 3, 14), device: -1, number: nil)
                    question(-15, at: .utc(2025, 3, 9), device: -2, number: "4471100815")
                    PhotoCandidate(id: UUID(-16), photoCloudIdentifier: "cloud-16", capturedAt: .utc(2025, 3, 15), deviceID: UUID(-1), readSerialNumber: "1ESY1160123456", tier: .newDevice, state: .dismissed)
                    question(-17, at: .utc(2025, 3, 16), device: -1, number: "1ESY1160123456")
                    // Confirmed on another device, which arrives as a reading.
                    Reading(id: UUID(-9), registerID: UUID(-1), deviceID: UUID(-1), value: 1_370_000, readAt: .utc(2025, 3, 16), source: .photo, photoCloudIdentifier: "cloud-17")
                }
            }

            let inbox = try database.read { db in try InboxRequest().fetch(db) }

            #expect(inbox.replacementCards.map(\.id) == [UUID(-15), UUID(-10), UUID(-12), UUID(-13)])
            #expect(inbox.replacementCards.map { $0.candidates.map(\.id) } == [[UUID(-15)], [UUID(-10), UUID(-11)], [UUID(-12)], [UUID(-13), UUID(-14)]])
            #expect(inbox.replacementCards.map(\.serialNumber) == ["4471100815", "1ESY1160123456", "9XYZ0000000000", nil])
            #expect(inbox.replacementCards.map(\.meter.name) == ["Water", "Electricity", "Electricity", "Electricity"])
            #expect(inbox.replacementCards[1].registers.map(\.name) == ["HT", "NT"])
            // Never among the one-tap cards, but counted with them.
            #expect(inbox.cards.map(\.id) == [UUID(-1), UUID(-3), UUID(-2)])
            #expect(inbox.count == 7)
            #expect(inbox.countsPerMeter.map(\.openCandidates) == [5, 2])
        }

        @Test func aValueWithoutARegisterOnAMeterWithSeveralRegistersKeepsTheValueAndNeedsAChoice() throws {
            try database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-20),
                        photoCloudIdentifier: "cloud-20",
                        capturedAt: .utc(2025, 3, 20),
                        deviceID: UUID(-1),
                        readSerialNumber: "1ESY1160123456",
                        readValues: [PhotoCandidate.ReadValue(registerID: nil, value: 1_400_000)],
                        tier: .certain,
                        state: .open
                    )
                }
            }

            let inbox = try database.read { db in try InboxRequest().fetch(db) }

            let card = try #require(inbox.cards.first { $0.id == UUID(-20) })
            #expect(card.registers.count > 1)
            #expect(card.values.map(\.register) == [nil])
            #expect(card.values.map(\.value) == [1_400_000])
            #expect(card.gap == .register)
            #expect(!card.isConfirmableWithOneTap)
            // After every card one tap confirms.
            #expect(inbox.cards.last?.id == UUID(-20))
        }

        @Test func aValueWhoseRegisterWasChosenByHistoryKeepsItAndSaysSoAndConfirmsWithOneTap() throws {
            try database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-21),
                        photoCloudIdentifier: "cloud-21",
                        capturedAt: .utc(2025, 3, 21),
                        deviceID: UUID(-1),
                        readSerialNumber: "1ESY1160123456",
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_400_000, registerChoice: .history)],
                        tier: .certain,
                        state: .open
                    )
                }
            }

            let inbox = try database.read { db in try InboxRequest().fetch(db) }

            let card = try #require(inbox.cards.first { $0.id == UUID(-21) })
            #expect(card.values.map(\.register?.id) == [UUID(-1)])
            #expect(card.values.map(\.registerChosenByHistory) == [true])
            #expect(card.gap == nil)
            #expect(card.isConfirmableWithOneTap)
        }

        @Test func aValueWithItsRegisterFromACodeDoesNotSayHistory() throws {
            try database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-22),
                        photoCloudIdentifier: "cloud-22",
                        capturedAt: .utc(2025, 3, 22),
                        deviceID: UUID(-1),
                        readSerialNumber: "1ESY1160123456",
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: "1.8.1", value: 1_400_000, registerChoice: .code)],
                        tier: .certain,
                        state: .open
                    )
                }
            }

            let inbox = try database.read { db in try InboxRequest().fetch(db) }

            #expect(try #require(inbox.cards.first { $0.id == UUID(-22) }).values.map(\.registerChosenByHistory) == [false])
        }

        private func question(_ id: Int, at date: Date, device: Int, number: String?) -> PhotoCandidate {
            PhotoCandidate(id: UUID(id), photoCloudIdentifier: "cloud\(id)", capturedAt: date, deviceID: UUID(device), readSerialNumber: number, tier: .newDevice, state: .open)
        }
    }
}
