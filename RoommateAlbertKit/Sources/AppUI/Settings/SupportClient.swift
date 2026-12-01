import Dependencies
import DependenciesMacros
import Foundation

/// Builds the report a support mail attaches and says whether this device can send mail.
///
/// The app registers the live value, built on Diagnostics, which AppUI never imports.
@DependencyClient
public struct SupportClient: Sendable {
    /// `MFMailComposeViewController.canSendMail()`: false without a mail account.
    public var canSendMail: @MainActor @Sendable () -> Bool = { false }
    public var report: @Sendable () async throws -> SupportReport
}

extension SupportClient: TestDependencyKey {
    public static let testValue = SupportClient()

    public static let previewValue = SupportClient(
        canSendMail: { false },
        report: { SupportReport(data: Data("<html><body>Preview</body></html>".utf8), mimeType: "text/html", fileName: "Diagnostics-Report.html") }
    )
}

/// A support report as the mail composer attaches it.
public struct SupportReport: Equatable, Identifiable, Sendable {
    public var data: Data
    public var mimeType: String
    public var fileName: String

    public var id: String { fileName }

    public init(data: Data, mimeType: String, fileName: String) {
        self.data = data
        self.mimeType = mimeType
        self.fileName = fileName
    }
}

/// A file handed to the share sheet.
public struct SharedFile: Equatable, Identifiable, Sendable {
    public var url: URL

    public var id: URL { url }
}

/// A support mail's attachments, in the order the composer adds them.
public struct SupportMail: Equatable, Identifiable, Sendable {
    public var attachments: [SupportReport]

    public var id: [String] { attachments.map(\.fileName) }
}

/// Files handed to the share sheet together.
public struct SharedFiles: Equatable, Identifiable, Sendable {
    public var urls: [URL]

    public var id: [URL] { urls }
}
