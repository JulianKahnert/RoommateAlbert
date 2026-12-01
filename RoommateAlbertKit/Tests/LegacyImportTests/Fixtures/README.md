# Legacy import fixtures

Synthetic exports of the old RoommateAlbert app (release 1.4.4), one data set in every format `LegacyImport` reads. No real user data. `make-fixtures.swift` writes all of them. The folder is copied into the test bundle as it is, the script included, and the tests read it through `Bundle.module`, because Xcode Cloud runs them without the checkout.

## Regenerate

```sh
cd RoommateAlbertKit/Tests/LegacyImportTests/Fixtures
swift make-fixtures.swift
```

The script needs macOS (Core Data, ImageIO). JSON, CSV and folder export come out byte-identical on every run. The Core Data store does not: Core Data writes a random store UUID, history rows and a random file name for the external photo. Commit the regenerated store together with its `.private_SUPPORT` folder, and re-run `swift test --filter LegacyImportTests` afterwards.

## The data set

| consumptionType | Meter | Datapoints | Photos |
|---|---|---|---|
| `electricity` | `kwh`, `bolt`, with location | 4; the last one falls from 1200.75 to 20.5 (a possible device swap) | 3: small, large (> 128 KiB), and one on the falling datapoint |
| `water` | `m3`, `drop` | 4; one comment contains a comma, and 10.75 between 105.5 and 110.25 is a typo the import skips | – |
| `Heizung` | `kwh`, `sun.max`, a freely named type | 1 | – |

Two linked electricity tariffs complete the set. One datapoint carries a sub-second timestamp, as a real `Date()` does; the CSV export drops the fraction.

## The formats

| Folder | Format as the old app wrote it |
|---|---|
| `JSONBackup/` | `BackupService`: `{ "datapoints", "meters", "tariffs" }`, dates as seconds since 2001-01-01, no photos, file named after its ISO 8601 date with `-` for `:` |
| `FolderExport/RoommateAlbertExport/` | `ConsumptionService.exportDataFolder()`: `RoommateAlbert-datapoints.json`, `-meters.json`, `-tariffs.json`, plus `<datapoint UUID>.jpeg` per photo |
| `CSV/RoommateAlbert.csv` | `CSVMapper.encode`: `id,date,type,value,comment`, ISO 8601 dates without fractions, CRLF, fields with a comma or quote in quotes |
| `CSV/handwritten.csv` | A file typed by hand: the three date spellings the old importer read (ISO 8601, `yyyy-MM-dd`, `dd.MM.yyyy`) and rows without an ID |
| `CoreData/` | `private.sqlite` of configuration `Private`, history tracking on; the large photo lies in `.private_SUPPORT/_EXTERNAL_DATA/` |

The old app wrote compact JSON; the fixtures are pretty-printed with sorted keys, which changes only whitespace and key order.

## Where the Core Data fixture differs from a real store

- The real app used `NSPersistentCloudKitContainer`, which adds CloudKit metadata tables named `ANSCK*`. The script uses `NSPersistentContainer`, because CloudKit needs an entitlement. The reader selects only the `Z…` entity tables and never touches the others.
- The real store runs in WAL mode, so recent writes can sit in `private.sqlite-wal`. The fixture is written with `journal_mode = DELETE` so that it is one file. The reader copies the store and its `-wal` file to a temporary folder before opening it.
- The real container also holds `public.sqlite` with feature flags, which the import ignores.

Facts the reader relies on, measured with this script on macOS 27: a UUID attribute is a 16-byte `BLOB`, a date is a `REAL` of seconds since 2001-01-01, and a binary attribute with external storage starts with one marker byte: `0x01` followed by the data itself, or `0x02` followed by the file name in `_EXTERNAL_DATA` and a NUL byte. Data up to 131,072 bytes (128 KiB) stays inline, anything larger goes to a file.
