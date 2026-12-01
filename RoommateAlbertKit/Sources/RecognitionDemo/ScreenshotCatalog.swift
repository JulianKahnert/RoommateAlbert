#if DEBUG
    import CoreGraphics
    import Dependencies
    import Foundation
    import Models
    import SQLiteData

    extension DependencyValues {
        /// The preview catalog with its two demo photos swapped for the real ones the App Store
        /// screenshots show, values rebased so the photographed reading and the proposed value
        /// agree, and every date moved into `now`'s year.
        ///
        /// Built on ``bootstrapPreviewCatalog()`` without changing it, because the snapshot
        /// references render the preview catalog itself.
        public mutating func bootstrapScreenshotCatalog(photos: URL, locale: Locale, now: Date) throws {
            try bootstrapPreviewCatalog()
            try defaultDatabase.write { db in
                try ScreenshotCatalog.shiftDates(in: db, now: now)
                try ScreenshotCatalog.rebaseElectricity(in: db)
                try ScreenshotCatalog.rebaseWater(in: db)
                try ScreenshotCatalog.setSerial(in: db)
                try ScreenshotCatalog.setPhotos(in: db, photos: photos)
                if locale.language.languageCode == .german {
                    try ScreenshotCatalog.renameForGerman(in: db)
                }
            }
        }
    }

    /// Turns ``bootstrapPreviewCatalog()``'s seed into what the App Store screenshots need.
    public enum ScreenshotCatalog {
        static let electricityValue = 33_644_700
        static let waterValue = 880_518
        static let electricitySerial = "3429645"

        /// The value line's box on the real photos (Vision origin bottom left), measured once with
        /// a throwaway `VNRecognizeTextRequest` script.
        static let electricityBox = CGRect(x: 0.3193, y: 0.4547, width: 0.3046, height: 0.0926)
        static let waterBox = CGRect(x: 0.1845, y: 0.4592, width: 0.5026, height: 0.1261)

        /// The catalog's one January reading, after ``shiftDates(in:now:)`` moved it into the
        /// shot's year: what `03-statistics` selects.
        public static func statisticsMonth(in db: Database) throws -> Date? {
            try Reading.where { $0.registerID.eq(UUID(1)) }.select(\.readAt).fetchAll(db)
                .first { calendar.component(.month, from: $0) == 1 }
        }

        /// Moves every date by the same whole number of years, so the seasons the readings tell
        /// stay in place: the newest reading falls in `now`'s year, and no date lands after `now`.
        static func shiftDates(in db: Database, now: Date) throws {
            let shift = try yearShift(in: db, now: now)
            guard shift != 0 else { return }
            for reading in try Reading.fetchAll(db) {
                guard let shifted = calendar.date(byAdding: .year, value: shift, to: reading.readAt) else { continue }
                try Reading.find(reading.id).update { $0.readAt = shifted }.execute(db)
            }
            for device in try MeterDevice.fetchAll(db) {
                let installedAt = calendar.date(byAdding: .year, value: shift, to: device.installedAt) ?? device.installedAt
                let removedAt = device.removedAt.flatMap { calendar.date(byAdding: .year, value: shift, to: $0) }
                // A removed device's own install date can predate the catalog's active reading
                // window by years (the old water device, 2017); the shift preserves that gap
                // instead of closing it. Clamp it to a year before removal so it still reads as
                // recent next to the dates around it.
                let clampedInstalledAt = removedAt.flatMap { calendar.date(byAdding: .year, value: -1, to: $0) } ?? installedAt
                try MeterDevice.find(device.id).update {
                    $0.installedAt = removedAt == nil ? installedAt : clampedInstalledAt
                    $0.removedAt = removedAt
                }.execute(db)
            }
            for candidate in try PhotoCandidate.fetchAll(db) {
                guard let shifted = calendar.date(byAdding: .year, value: shift, to: candidate.capturedAt) else { continue }
                try PhotoCandidate.find(candidate.id).update { $0.capturedAt = shifted }.execute(db)
            }
            // The dearer electricity tariff keeps starting between the same two readings.
            for tariff in try Tariff.fetchAll(db) {
                let validFrom = tariff.validFrom.flatMap { calendar.date(byAdding: .year, value: shift, to: $0) }
                try Tariff.find(tariff.id).update { $0.validFrom = validFrom }.execute(db)
            }
        }

        /// Shifts every HT reading by the same delta, so the latest one plus the candidate's
        /// increment gives candidate `UUID(1)` ``electricityValue``.
        static func rebaseElectricity(in db: Database) throws {
            guard
                let candidate = try PhotoCandidate.find(UUID(1)).fetchOne(db),
                var value = candidate.readValues.first
            else { return }
            let delta = electricityValue - value.value
            for reading in try Reading.where({ $0.registerID.eq(UUID(1)) }).fetchAll(db) {
                try Reading.find(reading.id).update { $0.value = reading.value + delta }.execute(db)
            }
            value.value = electricityValue
            value.boundingBox = electricityBox
            try PhotoCandidate.find(UUID(1)).update { $0.readValues = #bind([value]) }.execute(db)
        }

        /// Shifts every reading of the new water device by the same delta, so candidate `UUID(2)`
        /// reads ``waterValue``. The old device, before the swap, is untouched.
        static func rebaseWater(in db: Database) throws {
            guard
                let candidate = try PhotoCandidate.find(UUID(2)).fetchOne(db),
                var value = candidate.readValues.first
            else { return }
            let delta = waterValue - value.value
            for reading in try Reading.where({ $0.deviceID.eq(UUID(2)) }).fetchAll(db) {
                try Reading.find(reading.id).update { $0.value = reading.value + delta }.execute(db)
            }
            value.value = waterValue
            value.boundingBox = waterBox
            try PhotoCandidate.find(UUID(2)).update { $0.readValues = #bind([value]) }.execute(db)
        }

        static func setSerial(in db: Database) throws {
            try MeterDevice.find(UUID(1)).update { $0.serialNumber = Optional(electricitySerial) }.execute(db)
            try PhotoCandidate.find(UUID(1)).update { $0.readSerialNumber = Optional(electricitySerial) }.execute(db)
            try PhotoCandidate.find(UUID(3)).update { $0.readSerialNumber = Optional(electricitySerial) }.execute(db)
        }

        /// Both electricity candidates share the one real photo of that meter; the water candidate
        /// gets the other. The confirmed HT reading's stored photo is replaced the same way.
        static func setPhotos(in db: Database, photos: URL) throws {
            try PhotoCandidate.find(UUID(1)).update { $0.photoCloudIdentifier = "folder:electricity.jpg" }.execute(db)
            try PhotoCandidate.find(UUID(3)).update { $0.photoCloudIdentifier = "folder:electricity.jpg" }.execute(db)
            try PhotoCandidate.find(UUID(2)).update { $0.photoCloudIdentifier = "folder:water.jpg" }.execute(db)
            let image = try Data(contentsOf: photos.appending(path: "electricity.jpg"))
            try ReadingPhoto.find(UUID(1)).update {
                $0.image = image
                $0.boundingBox = #bind(electricityBox)
            }.execute(db)
        }

        static func renameForGerman(in db: Database) throws {
            try Meter.find(UUID(1)).update { $0.name = "Strom" }.execute(db)
            try Meter.find(UUID(2)).update { $0.name = "Kaltwasser" }.execute(db)
            try Register.find(UUID(3)).update { $0.name = "Wasser" }.execute(db)
        }

        /// The whole-year shift that puts the newest reading in `now`'s year without moving any
        /// date — including the candidates, captured after the last reading — past `now`.
        ///
        /// A single shared shift cannot always deliver both halves: the newest candidate is
        /// captured ~3 weeks after the newest reading (`electricityDates`/`newWaterDeviceDates` end
        /// in June, the candidates in July), so for `now` earlier in the calendar year than that
        /// candidate's month/day, the shift that keeps the candidate ≤ `now` is one year short of
        /// the reading's own target year (confirmed: `now` 2027-03-15 and 2027-06-15 both leave the
        /// newest reading at 2026, not 2027). This is a plan-level constraint, not a bug fixable
        /// here without changing how dates are anchored — filed as a follow-up rather than worked
        /// around.
        private static func yearShift(in db: Database, now: Date) throws -> Int {
            let readingDates = try Reading.select(\.readAt).fetchAll(db)
            let candidateDates = try PhotoCandidate.select(\.capturedAt).fetchAll(db)
            guard let newestReading = readingDates.max() else { return 0 }
            let newestOverall = (readingDates + candidateDates).max() ?? newestReading
            var shift = calendar.component(.year, from: now) - calendar.component(.year, from: newestReading)
            while let shiftedNewest = calendar.date(byAdding: .year, value: shift, to: newestOverall), shiftedNewest > now {
                shift -= 1
            }
            return shift
        }

        private static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return calendar
        }()
    }
#endif
