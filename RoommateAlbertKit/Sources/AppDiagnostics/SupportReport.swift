import Dependencies
import Diagnostics
import Foundation
import Models
import SQLiteData

/// The file a support mail attaches: Diagnostics' HTML report with a chapter about this app.
public struct SupportReportFile: Sendable {
    public let data: Data
    public let mimeType: String
    public let fileName: String

    /// Diagnostics' default chapters, the log file among them, plus "Roommate Albert".
    public static func create() async -> SupportReportFile {
        let environment: BuildEnvironment
        do {
            environment = try await BuildEnvironment.detect()
        } catch {
            environment = .unknown
        }
        let chapter = AppChapter(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            environment: environment,
            applicationSupport: .applicationSupportDirectory
        )
        // The logs chapter trips an assertion when the log file was never set up.
        let hasLog = DiagnosticsLogger.isSetUp()
        var reporters = DiagnosticsReporter.DefaultReporter.allCases.filter { hasLog || $0 != .logs }.map(\.reporter)
        reporters.insert(chapter, at: 1)
        let report = await DiagnosticsReporter.create(using: reporters)
        return SupportReportFile(data: report.data, mimeType: report.mimeType.rawValue, fileName: report.filename)
    }
}

/// The report's "Roommate Albert" chapter: what a support question needs beyond the device.
struct AppChapter: DiagnosticsReporting {
    let version: String
    let build: String
    let environment: BuildEnvironment
    /// Where the previous version kept `private.sqlite`.
    let applicationSupport: URL

    func report() async -> DiagnosticsChapter {
        DiagnosticsChapter(title: "Roommate Albert", diagnostics: await diagnostics())
    }

    func diagnostics() async -> [String: String] {
        let previousStore = applicationSupport.appending(path: "private.sqlite").path(percentEncoded: false)
        // The revision `LegacyImportFeature` stores after a full import (`AppUI` owns the key); without
        // it the report cannot tell a device that never imported from one that did.
        @Dependency(\.defaultAppStorage) var defaults
        let importRevision = defaults.object(forKey: "legacyImportRevision") as? Int
        var diagnostics = [
            "Version": "\(version) (\(build))",
            "Build Environment": environment.rawValue,
            "Previous Version Store": FileManager.default.fileExists(atPath: previousStore) ? "present" : "absent",
            "Legacy Import Revision": importRevision.map { "\($0)" } ?? "none"
        ]
        @Dependency(\.defaultDatabase) var database
        do {
            let counts = try await database.read { try $0.rowCounts() }
            for (table, count) in counts {
                diagnostics["Rows: \(table)"] = "\(count)"
            }
        } catch {
            diagnostics["Rows"] = "Reading failed: \(error)"
        }
        diagnostics["Database Size"] = databaseSize(at: database.path)
        return diagnostics
    }

    // With WAL the latest writes sit in `-wal` until a checkpoint; the main file alone understates.
    private func databaseSize(at path: String) -> String {
        do {
            var size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64 ?? 0
            let wal = path + "-wal"
            if FileManager.default.fileExists(atPath: wal) {
                size += try FileManager.default.attributesOfItem(atPath: wal)[.size] as? Int64 ?? 0
            }
            return size.formatted(.byteCount(style: .file))
        } catch {
            return "Unreadable: \(error.localizedDescription)"
        }
    }
}
