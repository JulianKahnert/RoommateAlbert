import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct ReadingsArchiveTests {
        @Dependency(\.defaultDatabase) var database

        @Test func theArchiveIsAZipFile() async throws {
            try await database.write { try seedReadings($0) }

            let archive = try await database.writeReadingsArchive(named: "RoommateAlbert 2025-07-10")

            #expect(archive.lastPathComponent == "RoommateAlbert 2025-07-10.zip")
            #expect(try Data(contentsOf: archive).prefix(4) == Data("PK\u{3}\u{4}".utf8))
        }

        @Test func theCSVListsEveryReadingWithThePriceInForceSortedByMeterRegisterAndDate() async throws {
            try await database.write { try seedReadings($0) }

            let csv = try await database.writeReadingsCSV(named: "RoommateAlbert 2025-07-10")

            #expect(csv.lastPathComponent == "RoommateAlbert 2025-07-10.csv")
            expectNoDifference(
                try String(contentsOf: csv, encoding: .utf8),
                """
                id,readAt,meter,kind,register,serialNumber,value,unit,source,pricePerUnit,baseFeePerMonth\r
                00000000-0000-0001-0000-000000000004,2024-01-01T00:00:00Z,Electricity,electricity,HT,1ESY1160123456,12345.678,kWh,photo,0.3012,12.50\r
                00000000-0000-0001-0000-000000000002,2024-02-01T12:30:15Z,Electricity,electricity,HT,1ESY1160123456,12400.001,kWh,import,0.30,9.99\r
                00000000-0000-0001-0000-000000000003,2024-01-01T00:00:00Z,Electricity,electricity,"NT
                night",1ESY1160123456,5.000,kWh,manual,-0.08,12.50\r
                00000000-0000-0001-0000-000000000005,2024-03-01T00:00:00Z,Electricity,electricity,"NT
                night",1ESY1160123456,7.000,kWh,manual,,9.99\r
                c0ffee12-3456-4789-abcd-ef0123456789,2024-03-01T00:00:00Z,"Water ""Cellar"", cold",coldWater,Kaltwasser Süd,,100.050,m³,manual,,\r

                """
            )
        }

        @Test func anEmptyDatabaseGivesTheCSVHeaderAlone() async throws {
            let csv = try await database.writeReadingsCSV(named: "Empty")

            #expect(try String(contentsOf: csv, encoding: .utf8) == "id,readAt,meter,kind,register,serialNumber,value,unit,source,pricePerUnit,baseFeePerMonth\r\n")
        }

        @Test(.dependencies {
            $0.date.now = .utc(2025, 7, 10, hour: 23, minute: 30)
            $0.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        })
        func theCSVIsNamedAfterTheLocalDay() async throws {
            let csv = try await BackupClient.liveValue.exportCSV()

            #expect(csv.lastPathComponent == "RoommateAlbert 2025-07-11.csv")
            #expect(FileManager.default.fileExists(atPath: csv.path(percentEncoded: false)))
        }

        // `ditto` unpacks the archive; iOS has no `Process`.
        #if os(macOS)
        @Test func theArchivesCSVAddsThePhotoAsItsLastColumn() async throws {
            try await database.write { try seedReadings($0) }

            let archive = try await database.writeReadingsArchive(named: "RoommateAlbert 2025-07-10")

            let folder = try unzip(archive).appending(path: "RoommateAlbert 2025-07-10")
            let csv = try String(contentsOf: folder.appending(path: "readings.csv"), encoding: .utf8)
            expectNoDifference(
                csv,
                """
                id,readAt,meter,kind,register,serialNumber,value,unit,source,pricePerUnit,baseFeePerMonth,photo\r
                00000000-0000-0001-0000-000000000004,2024-01-01T00:00:00Z,Electricity,electricity,HT,1ESY1160123456,12345.678,kWh,photo,0.3012,12.50,photos/2024-01-01T00-00-00Z_Electricity_HT_00000000.jpg\r
                00000000-0000-0001-0000-000000000002,2024-02-01T12:30:15Z,Electricity,electricity,HT,1ESY1160123456,12400.001,kWh,import,0.30,9.99,photos/2024-02-01T12-30-15Z_Electricity_HT_00000000.jpg\r
                00000000-0000-0001-0000-000000000003,2024-01-01T00:00:00Z,Electricity,electricity,"NT
                night",1ESY1160123456,5.000,kWh,manual,-0.08,12.50,\r
                00000000-0000-0001-0000-000000000005,2024-03-01T00:00:00Z,Electricity,electricity,"NT
                night",1ESY1160123456,7.000,kWh,manual,,9.99,\r
                c0ffee12-3456-4789-abcd-ef0123456789,2024-03-01T00:00:00Z,"Water ""Cellar"", cold",coldWater,Kaltwasser Süd,,100.050,m³,manual,,,photos/2024-03-01T00-00-00Z_Water-Cellar-cold_Kaltwasser-Sued_c0ffee12.jpg\r

                """
            )
        }

        @Test func everyPhotoIsTheStoredJPEG() async throws {
            try await database.write { try seedReadings($0) }

            let archive = try await database.writeReadingsArchive(named: "RoommateAlbert 2025-07-10")

            let photos = try unzip(archive).appending(path: "RoommateAlbert 2025-07-10/photos")
            let files = try FileManager.default.contentsOfDirectory(atPath: photos.path(percentEncoded: false)).sorted()
            #expect(files == [
                "2024-01-01T00-00-00Z_Electricity_HT_00000000.jpg",
                "2024-02-01T12-30-15Z_Electricity_HT_00000000.jpg",
                "2024-03-01T00-00-00Z_Water-Cellar-cold_Kaltwasser-Sued_c0ffee12.jpg"
            ])
            #expect(try Data(contentsOf: photos.appending(path: files[0])) == Data([0xFF, 0xD8, 1]))
            #expect(try Data(contentsOf: photos.appending(path: files[1])) == Data([0xFF, 0xD8, 3]))
            #expect(try Data(contentsOf: photos.appending(path: files[2])) == Data([0xFF, 0xD8, 4]))
        }

        @Test func anEmptyDatabaseGivesTheArchivesHeaderAlone() async throws {
            let archive = try await database.writeReadingsArchive(named: "Empty")

            let folder = try unzip(archive).appending(path: "Empty")
            let csv = try String(contentsOf: folder.appending(path: "readings.csv"), encoding: .utf8)
            #expect(csv == "id,readAt,meter,kind,register,serialNumber,value,unit,source,pricePerUnit,baseFeePerMonth,photo\r\n")
        }

        @Test(.dependencies {
            $0.date.now = .utc(2025, 7, 10, hour: 23, minute: 30)
            $0.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        })
        func theArchiveIsNamedAfterTheLocalDay() async throws {
            let archive = try await BackupClient.liveValue.exportArchive()

            #expect(archive.lastPathComponent == "RoommateAlbert 2025-07-11.zip")
            let folder = try unzip(archive).appending(path: "RoommateAlbert 2025-07-11/readings.csv")
            #expect(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        }
        #endif
    }
}

/// Electricity with a serial number, two registers (one with a line feed in its name) and four
/// readings, two without photo; water with a comma and quotes in its name, a device without serial
/// number, a liter register with an umlaut and an ID with hex letters. Rows go in out of the
/// expected order, so only the sort puts them there.
///
/// Electricity's tariffs: from the beginning HT at 0.3012 and NT fed in at -0.08 per kWh with a
/// base fee of 12.50; from February 2024 HT at 0.30 alone with 9.99, so NT then has no price. Water
/// has no tariff.
private func seedReadings(_ db: Database) throws {
    try db.seed {
        Meter(id: UUID(-1), name: #"Water "Cellar", cold"#, kind: .coldWater)
        MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2023, 1, 1))
        Register(id: UUID(-1), meterID: UUID(-1), name: "Kaltwasser Süd", unit: .liter)
        Reading(id: waterReadingID, registerID: UUID(-1), deviceID: UUID(-1), value: 100_050, readAt: .utc(2024, 3, 1), source: .manual)
        ReadingPhoto(id: UUID(-1), readingID: waterReadingID, image: Data([0xFF, 0xD8, 4]))

        Meter(id: UUID(-2), name: "Electricity", kind: .electricity)
        MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "1ESY1160123456", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2023, 1, 1))
        Register(id: UUID(-2), meterID: UUID(-2), name: "NT\nnight", unit: .wattHour)
        Register(id: UUID(-3), meterID: UUID(-2), name: "HT", unit: .wattHour)
        Reading(
            id: UUID(-2),
            registerID: UUID(-3),
            deviceID: UUID(-2),
            value: 12_400_001,
            readAt: .utc(2024, 2, 1, hour: 12, minute: 30).addingTimeInterval(15),
            source: .import
        )
        Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-2), value: 5_000, readAt: .utc(2024, 1, 1), source: .manual)
        Reading(id: UUID(-4), registerID: UUID(-3), deviceID: UUID(-2), value: 12_345_678, readAt: .utc(2024, 1, 1), source: .photo)
        Reading(id: UUID(-5), registerID: UUID(-2), deviceID: UUID(-2), value: 7_000, readAt: .utc(2024, 3, 1), source: .manual)
        ReadingPhoto(id: UUID(-2), readingID: UUID(-2), image: Data([0xFF, 0xD8, 3]))
        ReadingPhoto(id: UUID(-4), readingID: UUID(-4), image: Data([0xFF, 0xD8, 1]))
        Tariff(id: UUID(-1), meterID: UUID(-2), baseFeePerMonth: 12_500_000)
        TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-3), pricePerUnit: 301_200)
        TariffPrice(id: UUID(-2), tariffID: UUID(-1), registerID: UUID(-2), pricePerUnit: -80_000)
        Tariff(id: UUID(-2), meterID: UUID(-2), validFrom: .utc(2024, 2, 1), baseFeePerMonth: 9_990_000)
        TariffPrice(id: UUID(-3), tariffID: UUID(-2), registerID: UUID(-3), pricePerUnit: 300_000)
    }
}

private let waterReadingID = UUID(uuid: (0xC0, 0xFF, 0xEE, 0x12, 0x34, 0x56, 0x47, 0x89, 0xAB, 0xCD, 0xEF, 0x01, 0x23, 0x45, 0x67, 0x89))

#if os(macOS)
/// Unpacks `archive` with the system's `ditto` into a new temporary directory and returns it.
private func unzip(_ archive: URL, sourceLocation: SourceLocation = #_sourceLocation) throws -> URL {
    let directory = try FileManager.default.url(
        for: .itemReplacementDirectory,
        in: .userDomainMask,
        appropriateFor: .temporaryDirectory,
        create: true
    )
    let ditto = Process()
    ditto.executableURL = URL(filePath: "/usr/bin/ditto")
    ditto.arguments = ["-x", "-k", archive.path(percentEncoded: false), directory.path(percentEncoded: false)]
    try ditto.run()
    ditto.waitUntilExit()
    #expect(ditto.terminationStatus == 0, sourceLocation: sourceLocation)
    return directory
}
#endif
