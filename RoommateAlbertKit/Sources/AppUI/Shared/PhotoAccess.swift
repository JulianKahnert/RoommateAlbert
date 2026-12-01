import Models
import SwiftUI

/// What the app knows about its access to the photo library.
public enum PhotoAccess: Equatable, Sendable {
    case unknown
    case status(PhotoLibraryAuthorization)
    /// Reading the authorization status failed.
    case unavailable

    /// Whether the user granted the photos a search may read; the others show the access row.
    var isGranted: Bool { self == .status(.authorized) || self == .status(.limited) }
}

/// The access row with the hint the concept asks for: limited access must be said out loud,
/// because the scan then quietly finds less.
struct PhotoAccessRow: View {
    let access: PhotoAccess
    /// Asks iOS for access; only a view that can ask passes it, and it shows while iOS has never asked.
    var onRequest: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                statusText
            } label: {
                Label { Text("Photo Access", bundle: .module) } icon: { Image(systemName: "photo.stack") }
            }
            hint
                .font(.footnote)
                .foregroundStyle(.secondary)
            if access == .status(.notDetermined), let onRequest {
                Button(action: onRequest) {
                    Text("Allow Access", bundle: .module)
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
            }
            #if os(iOS)
                if needsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: url) {
                        Text("Open Settings", bundle: .module)
                            .font(.footnote)
                    }
                }
            #endif
        }
    }

    private var needsSettings: Bool {
        access == .status(.limited) || access == .status(.denied)
    }

    @ViewBuilder
    private var statusText: some View {
        switch access {
        case .unknown: Text(verbatim: "…")
        case .status(.authorized): Text("Full Access", bundle: .module)
        case .status(.limited): Text("Limited Access", bundle: .module)
        case .status(.denied): Text("No Access", bundle: .module)
        case .status(.notDetermined): Text("Not Asked Yet", bundle: .module)
        case .unavailable: Text("Unavailable", bundle: .module)
        }
    }

    @ViewBuilder
    private var hint: some View {
        switch access {
        case .status(.limited):
            Text("Roommate Albert only sees the photos you selected. Meter photos outside that selection are not found.", bundle: .module)

        case .status(.denied):
            Text("Without access to your photos, no readings can be found in them.", bundle: .module)

        case .unavailable:
            Text("The photo library could not be read.", bundle: .module)

        case .status(.notDetermined):
            Text("Roommate Albert needs access to your photos to find meter readings in them.", bundle: .module)

        case .unknown, .status(.authorized):
            EmptyView()
        }
    }
}
