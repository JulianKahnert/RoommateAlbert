#!/usr/bin/env swift
// Regenerates every legacy import fixture from one synthetic data set, in the formats the old app
// (release 1.4.4) wrote. Usage: `swift make-fixtures.swift [output directory]`; see README.md.

import CoreData
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - The old app's model, copied from release 1.4.4

struct Location: Codable {
    let latitude: Double
    let longitude: Double
}

struct Meter: Codable {
    var id: UUID
    var consumptionType: String
    var unit: String
    var color: String
    var symbol: String
    var location: Location?
    var comment: String
}

struct Datapoint: Codable {
    let id: UUID
    var consumptionType: String
    let date: Date
    let value: Double
    let imageData: Data?
    let comment: String
}

struct Tariff: Codable {
    var id: UUID
    var consumptionType: String
    var startDate: Date?
    var endDate: Date?
    var pricePerUnit: Double
    var basePrice: Double
    var previous: UUID?
    var next: UUID?
}

struct BackupData: Codable {
    let datapoints: [Datapoint]
    let meters: [Meter]
    let tariffs: [Tariff]
}

// MARK: - The synthetic data set

func uuid(_ string: String) -> UUID {
    guard let uuid = UUID(uuidString: string) else { preconditionFailure("Invalid UUID \(string)") }
    return uuid
}

func utc(_ string: String) -> Date {
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: string.contains("."))
    guard let date = try? style.parse(string) else { preconditionFailure("Invalid date \(string)") }
    return date
}

/// A JPEG of a gradient; `noise` makes it incompressible enough to pass Core Data's 128 KiB
/// threshold for external storage.
func jpeg(width: Int, height: Int, seed: UInt64, noise: Bool) throws -> Data {
    var state = seed
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for pixel in 0..<(width * height) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let jitter = noise ? state : 0
        pixels[pixel * 4] = UInt8(truncatingIfNeeded: (pixel % width) * 200 / width) &+ UInt8(truncatingIfNeeded: jitter >> 56)
        pixels[pixel * 4 + 1] = UInt8(truncatingIfNeeded: (pixel / width) * 200 / height) &+ UInt8(truncatingIfNeeded: jitter >> 48)
        pixels[pixel * 4 + 2] = UInt8(truncatingIfNeeded: seed &* 40) &+ UInt8(truncatingIfNeeded: jitter >> 40)
    }
    let output = NSMutableData()
    guard
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ),
        let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
}

let electricity = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A61")
let water = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A62")
let heating = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A63")

let meters = [
    Meter(id: electricity, consumptionType: "electricity", unit: "kwh", color: "yellow", symbol: "bolt", location: Location(latitude: 52.5000, longitude: 13.4000), comment: "Cellar"),
    Meter(id: water, consumptionType: "water", unit: "m3", color: "blue", symbol: "drop", location: nil, comment: ""),
    // A type the user named freely; the old app allowed any string.
    Meter(id: heating, consumptionType: "Heizung", unit: "kwh", color: "red", symbol: "sun.max", location: nil, comment: "")
]

let tariffOne = uuid("7C0D1E2F-3A4B-4C5D-8E6F-708192A3B4C1")
let tariffTwo = uuid("7C0D1E2F-3A4B-4C5D-8E6F-708192A3B4C2")
let tariffs = [
    Tariff(id: tariffOne, consumptionType: "electricity", startDate: utc("2023-01-01T00:00:00Z"), endDate: utc("2023-06-30T00:00:00Z"), pricePerUnit: 0.32, basePrice: 12.5, previous: nil, next: tariffTwo),
    Tariff(id: tariffTwo, consumptionType: "electricity", startDate: utc("2023-07-01T00:00:00Z"), endDate: nil, pricePerUnit: 0.35, basePrice: 13.0, previous: tariffOne, next: nil)
]

let smallPhoto = try jpeg(width: 64, height: 48, seed: 1, noise: false)
let largePhoto = try jpeg(width: 400, height: 300, seed: 2, noise: true)
let swapPhoto = try jpeg(width: 64, height: 48, seed: 3, noise: false)
precondition(largePhoto.count > 131_072, "The large photo must be stored externally by Core Data")

let datapoints = [
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000001"), consumptionType: "electricity", date: utc("2023-01-01T08:00:00Z"), value: 1000.5, imageData: smallPhoto, comment: ""),
    // Sub-second precision like a real `Date()`; the CSV export drops it.
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000002"), consumptionType: "electricity", date: utc("2023-02-01T08:00:00.250Z"), value: 1100.25, imageData: nil, comment: ""),
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000003"), consumptionType: "electricity", date: utc("2023-03-01T08:00:00Z"), value: 1200.75, imageData: largePhoto, comment: "Foto unscharf"),
    // Falls below its predecessor and stays low: the import keeps it and reports a possible device swap.
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000004"), consumptionType: "electricity", date: utc("2023-04-01T08:00:00Z"), value: 20.5, imageData: swapPhoto, comment: "neuer Zähler?"),
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000005"), consumptionType: "water", date: utc("2023-01-01T08:00:00Z"), value: 100.123, imageData: nil, comment: ""),
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000006"), consumptionType: "water", date: utc("2023-02-01T08:00:00Z"), value: 105.5, imageData: nil, comment: "Ablesung, nachgetragen"),
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000007"), consumptionType: "Heizung", date: utc("2023-01-15T12:00:00Z"), value: 5000.0, imageData: nil, comment: ""),
    // A digit dropped: one low value, and the next one is back above the one before it. The import
    // skips it as a typo.
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000008"), consumptionType: "water", date: utc("2023-02-15T08:00:00Z"), value: 10.75, imageData: nil, comment: ""),
    Datapoint(id: uuid("D0000001-0000-4000-8000-000000000009"), consumptionType: "water", date: utc("2023-03-01T08:00:00Z"), value: 110.25, imageData: nil, comment: "")
]

// MARK: - Writers

let fileManager = FileManager.default
let root = CommandLine.arguments.count > 1
    ? URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
    : URL(filePath: #filePath).deletingLastPathComponent()

func recreate(_ directory: String) throws -> URL {
    let url = root.appending(path: directory, directoryHint: .isDirectory)
    if fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
        try fileManager.removeItem(at: url)
    }
    try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// Backups and the folder export strip the photos, exactly like `BackupService` and
// `ConsumptionService.exportDataFolder()`.
func withoutPhotos(_ datapoints: [Datapoint]) -> [Datapoint] {
    datapoints.map { Datapoint(id: $0.id, consumptionType: $0.consumptionType, date: $0.date, value: $0.value, imageData: nil, comment: $0.comment) }
}

// The old app used a plain `JSONEncoder()`: compact, dates as seconds since 2001. Pretty printing
// and sorted keys only change whitespace and order, so regenerating leaves an empty diff.
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

func writeJSONBackup() throws {
    let directory = try recreate("JSONBackup")
    let backup = BackupData(datapoints: withoutPhotos(datapoints), meters: meters, tariffs: tariffs)
    // `BackupService` names a backup after its ISO 8601 date with ":" replaced by "-".
    try encoder.encode(backup).write(to: directory.appending(path: "2023-04-02T10-00-00Z.json"))
}

func writeFolderExport() throws {
    let directory = try recreate("FolderExport").appending(path: "RoommateAlbertExport", directoryHint: .isDirectory)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    try encoder.encode(withoutPhotos(datapoints)).write(to: directory.appending(path: "RoommateAlbert-datapoints.json"))
    try encoder.encode(meters).write(to: directory.appending(path: "RoommateAlbert-meters.json"))
    try encoder.encode(tariffs).write(to: directory.appending(path: "RoommateAlbert-tariffs.json"))
    for datapoint in datapoints {
        guard let imageData = datapoint.imageData else { continue }
        try imageData.write(to: directory.appending(path: "\(datapoint.id.uuidString).jpeg"))
    }
}

/// `CSVMapper.encode(datapoints:)` of the old app: quotes only fields with a comma or a quote.
func csvExport(_ datapoints: [Datapoint]) -> String {
    var rows = [["id", "date", "type", "value", "comment"]]
    for datapoint in datapoints {
        rows.append([datapoint.id.uuidString, datapoint.date.ISO8601Format(), datapoint.consumptionType, "\(datapoint.value)", datapoint.comment])
    }
    return rows.map { fields in
        fields.map { field in
            field.contains(",") || field.contains("\"")
                ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                : field
        }
        .joined(separator: ",")
    }
    .joined(separator: "\r\n")
}

func writeCSV() throws {
    let directory = try recreate("CSV")
    try Data(csvExport(datapoints).utf8).write(to: directory.appending(path: "RoommateAlbert.csv"))
    // What a user types by hand: all three date spellings the old importer read, rows without an
    // ID, and a quoted comment. Date-only values are midnight in the importing device's time zone.
    let handwritten = """
        id,date,type,value,comment
        ,2023-05-01T06:30:00Z,gas,4711.25,ISO 8601 without ID
        ,2023-06-01,gas,4750.5,
        ,01.07.2023,gas,4801.0,"Ablesung, geschätzt"
        6D2F03A8-D669-47B3-987B-0651BA493F65,2023-08-01,gas,4850.0,with ID

        """
    try Data(handwritten.utf8).write(to: directory.appending(path: "handwritten.csv"))
}

// MARK: - Core Data store, entity descriptions copied from `DB*.createEntityDescription()`

func attribute(_ name: String, _ type: NSAttributeDescription.AttributeType, external: Bool = false) -> NSAttributeDescription {
    let attribute = NSAttributeDescription()
    attribute.name = name
    attribute.type = type
    attribute.isOptional = true
    attribute.allowsExternalBinaryDataStorage = external
    return attribute
}

func entity(_ name: String, _ properties: [NSAttributeDescription]) -> NSEntityDescription {
    let entity = NSEntityDescription()
    entity.name = name
    // The old app's classes do not exist here; the class name never reaches the SQLite schema.
    entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
    entity.properties = properties
    return entity
}

func writeCoreDataStore() throws {
    let directory = try recreate("CoreData")
    let datapointEntity = entity("DBDatapoint", [
        attribute("id", .uuid),
        attribute("consumptionType", .string),
        attribute("date", .date),
        attribute("value", .double),
        attribute("image", .binaryData, external: true),
        attribute("comment", .string)
    ])
    let tariffEntity = entity("DBTariff", [
        attribute("id", .uuid),
        attribute("consumptionType", .string),
        attribute("startDate", .date),
        attribute("endDate", .date),
        attribute("pricePerUnit", .double),
        attribute("basePrice", .double),
        attribute("previous", .uuid),
        attribute("next", .uuid)
    ])
    let meterEntity = entity("DBMeter", [
        attribute("id", .uuid),
        attribute("consumptionType", .string),
        attribute("unit", .string),
        attribute("color", .string),
        attribute("symbol", .string),
        attribute("latitude", .double),
        attribute("longitude", .double),
        attribute("comment", .string)
    ])
    let weatherEntity = entity("DBWeatherData", [
        attribute("id", .string),
        attribute("date", .date),
        attribute("latitude", .double),
        attribute("longitude", .double),
        attribute("isForecast", .boolean),
        attribute("temperatureInCelsius", .double)
    ])
    let privateEntities = [datapointEntity, tariffEntity, meterEntity, weatherEntity]
    let model = NSManagedObjectModel()
    model.entities = privateEntities
    model.setEntities(privateEntities, forConfigurationName: "Private")

    // `CloudKitContainer.swift` uses `NSPersistentCloudKitContainer`; the plain container writes
    // the same tables without the CloudKit metadata (`ANSCK*`), which needs an entitlement.
    let container = NSPersistentContainer(name: "CoreDataSPM", managedObjectModel: model)
    let description = NSPersistentStoreDescription(url: directory.appending(path: "private.sqlite"))
    description.configuration = "Private"
    description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
    // The real store runs in WAL mode; one self-contained file is easier to commit.
    description.setOption(["journal_mode": "DELETE"] as NSDictionary, forKey: NSSQLitePragmasOption)
    container.persistentStoreDescriptions = [description]
    var loadError: (any Error)?
    container.loadPersistentStores { _, error in loadError = error }
    if let loadError { throw loadError }

    let context = container.viewContext
    for meter in meters {
        let object = NSManagedObject(entity: meterEntity, insertInto: context)
        object.setValue(meter.id, forKey: "id")
        object.setValue(meter.consumptionType, forKey: "consumptionType")
        object.setValue(meter.unit, forKey: "unit")
        object.setValue(meter.color, forKey: "color")
        object.setValue(meter.symbol, forKey: "symbol")
        object.setValue(meter.location?.latitude, forKey: "latitude")
        object.setValue(meter.location?.longitude, forKey: "longitude")
        object.setValue(meter.comment, forKey: "comment")
    }
    for tariff in tariffs {
        let object = NSManagedObject(entity: tariffEntity, insertInto: context)
        object.setValue(tariff.id, forKey: "id")
        object.setValue(tariff.consumptionType, forKey: "consumptionType")
        object.setValue(tariff.startDate, forKey: "startDate")
        object.setValue(tariff.endDate, forKey: "endDate")
        object.setValue(tariff.pricePerUnit, forKey: "pricePerUnit")
        object.setValue(tariff.basePrice, forKey: "basePrice")
        object.setValue(tariff.previous, forKey: "previous")
        object.setValue(tariff.next, forKey: "next")
    }
    for datapoint in datapoints {
        let object = NSManagedObject(entity: datapointEntity, insertInto: context)
        object.setValue(datapoint.id, forKey: "id")
        object.setValue(datapoint.consumptionType, forKey: "consumptionType")
        object.setValue(datapoint.date, forKey: "date")
        object.setValue(datapoint.value, forKey: "value")
        object.setValue(datapoint.imageData, forKey: "image")
        object.setValue(datapoint.comment, forKey: "comment")
    }
    try context.save()
    for store in container.persistentStoreCoordinator.persistentStores {
        try container.persistentStoreCoordinator.remove(store)
    }
}

try writeJSONBackup()
try writeFolderExport()
try writeCSV()
try writeCoreDataStore()
