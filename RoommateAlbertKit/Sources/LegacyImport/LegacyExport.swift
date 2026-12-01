import Foundation

/// Everything one export of the old app holds, before it is mapped onto the new model (ADR-006).
///
/// The old app tied datapoints and tariffs to a meter by the `consumptionType` string, never by ID.
public struct LegacyExport: Equatable, Sendable {
    public var meters: [LegacyMeter]
    public var datapoints: [LegacyDatapoint]
    public var tariffs: [LegacyTariff]
    /// Photos named by the UUID of a datapoint this export does not carry, such as a folder
    /// export without its datapoints file. Each one attaches to the reading an import made from
    /// that datapoint.
    public var unattachedPhotos: [UUID: LegacyPhoto]
    /// Meters an export names only so its tariffs find their meter, such as the meters file of a
    /// folder export without datapoints; the import never creates a meter from them.
    public var tariffMeters: [LegacyMeter]

    public init(
        meters: [LegacyMeter] = [],
        datapoints: [LegacyDatapoint] = [],
        tariffs: [LegacyTariff] = [],
        unattachedPhotos: [UUID: LegacyPhoto] = [:],
        tariffMeters: [LegacyMeter] = []
    ) {
        self.meters = meters
        self.datapoints = datapoints
        self.tariffs = tariffs
        self.unattachedPhotos = unattachedPhotos
        self.tariffMeters = tariffMeters
    }
}

/// A meter of the old app. Datapoints and tariffs name it by `consumptionType`; its `id` survives
/// a rename of the type, so the import keys the new meter by it.
public struct LegacyMeter: Equatable, Sendable {
    public var id: UUID
    public var consumptionType: String
    public var unit: LegacyUnit
    /// The SF Symbol the user picked, such as `bolt`; it hints at the kind of a freely named type.
    public var symbol: String
    public var latitude: Double?
    public var longitude: Double?

    public init(id: UUID, consumptionType: String, unit: LegacyUnit, symbol: String, latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id
        self.consumptionType = consumptionType
        self.unit = unit
        self.symbol = symbol
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The unit an old meter counted in; the raw values are the old app's.
public enum LegacyUnit: String, CaseIterable, Decodable, Sendable {
    case kilowattHour = "kwh"
    case cubicMeter = "m3"
}

/// A reading of the old app: the absolute meter value as a `Double` in its meter's unit.
public struct LegacyDatapoint: Equatable, Sendable {
    /// `nil` for a CSV row typed without one; the import then matches on time and value.
    public var id: UUID?
    public var consumptionType: String
    public var date: Date
    public var value: Double
    public var photo: LegacyPhoto?
    /// Read for completeness; the new model has no place for it yet.
    public var comment: String

    public init(id: UUID?, consumptionType: String, date: Date, value: Double, photo: LegacyPhoto? = nil, comment: String) {
        self.id = id
        self.consumptionType = consumptionType
        self.date = date
        self.value = value
        self.photo = photo
        self.comment = comment
    }
}

/// Where a datapoint's photo lives. Files are read only when the import turns them into references,
/// so an export with hundreds of photos never sits in memory at once.
public enum LegacyPhoto: Equatable, Sendable {
    case data(Data)
    case file(URL)

    public func load() throws -> Data {
        switch self {
        case let .data(data):
            return data

        case let .file(url):
            return try Data(contentsOf: url)
        }
    }
}

/// A tariff of the old app: a price per unit and a base fee per month for the meters of one
/// `consumptionType`, valid over a span of time.
///
/// The old app chained the tariffs of a type into a list through `previous` and `next`. A tariff
/// applied from the start of `startDate` to the end of `endDate`; one without a date applied
/// without that limit.
public struct LegacyTariff: Equatable, Sendable {
    public var id: UUID
    public var consumptionType: String
    public var startDate: Date?
    public var endDate: Date?
    /// Currency per kWh or m³; the user of a gas meter folded the kWh conversion into it.
    public var pricePerUnit: Double
    /// Currency per month.
    public var basePrice: Double
    public var previous: UUID?
    public var next: UUID?

    public init(
        id: UUID,
        consumptionType: String,
        startDate: Date? = nil,
        endDate: Date? = nil,
        pricePerUnit: Double = 0,
        basePrice: Double = 0,
        previous: UUID? = nil,
        next: UUID? = nil
    ) {
        self.id = id
        self.consumptionType = consumptionType
        self.startDate = startDate
        self.endDate = endDate
        self.pricePerUnit = pricePerUnit
        self.basePrice = basePrice
        self.previous = previous
        self.next = next
    }
}
