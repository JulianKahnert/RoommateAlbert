import Foundation
import Testing

/// App Store Connect rejects an upload whose code calls a required-reason API the app's privacy
/// manifest does not declare (ITMS-91053); nothing else notices before that upload.
private let kit = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let manifest = kit.deletingLastPathComponent().appending(path: "App/RoommateAlbert/PrivacyInfo.xcprivacy")

@Suite(.enabled(if: FileManager.default.fileExists(atPath: kit.appending(path: "Sources").path(percentEncoded: false)), "Reads the package sources, which a run without the checkout (Xcode Cloud) does not have"))
struct PrivacyManifestTests {

    @Test func theFileTimestampAPIsTheAppCallsAreDeclared() throws {
        // Apple's NSPrivacyAccessedAPICategoryFileTimestamp symbols as they appear in Swift here.
        let symbols = ["contentModificationDateKey", "creationDateKey", "fileModificationDate", ".creationDate]", ".modificationDate]"]
        let callers = try swiftSources().filter { file in
            let source = try String(contentsOf: file, encoding: .utf8)
            return symbols.contains { source.contains($0) }
        }
        try #require(!callers.isEmpty, "No file timestamp API found; the test would pass for any manifest")

        let reasons = try declaredReasons()["NSPrivacyAccessedAPICategoryFileTimestamp"]

        // C617.1: the previous version's store in the app container; 3B52.1: files the user picked.
        #expect(reasons == ["C617.1", "3B52.1"], "Called in \(callers.map(\.lastPathComponent))")
    }

    @Test func theUserDefaultsTheAppUsesAreDeclared() throws {
        // `@Shared(.appStorage)` reads and writes `UserDefaults.standard` in the app.
        let symbols = [".appStorage(", "UserDefaults"]
        let callers = try swiftSources().filter { file in
            let source = try String(contentsOf: file, encoding: .utf8)
            return symbols.contains { source.contains($0) }
        }
        try #require(!callers.isEmpty, "No user defaults API found; the test would pass for any manifest")

        let reasons = try declaredReasons()["NSPrivacyAccessedAPICategoryUserDefaults"]

        // CA92.1: values only the app itself reads.
        #expect(reasons == ["CA92.1"], "Called in \(callers.map(\.lastPathComponent))")
    }

    /// Every Swift file the app can link; the CLI never ships in it.
    private func swiftSources() throws -> [URL] {
        let sources = kit.appending(path: "Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.filter { $0.pathExtension == "swift" && !$0.path(percentEncoded: false).contains("/Sources/CLI/") }
    }

    private func declaredReasons() throws -> [String: [String]] {
        let data = try Data(contentsOf: manifest)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let types = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasons: [String: [String]] = [:]
        for type in types {
            let category = try #require(type["NSPrivacyAccessedAPIType"] as? String)
            reasons[category] = try #require(type["NSPrivacyAccessedAPITypeReasons"] as? [String])
        }
        return reasons
    }
}
