#if canImport(MessageUI)
    import MessageUI
    import SwiftUI

    // SwiftUI has no mail composer that takes an attachment; `MFMailComposeViewController` is the
    // system's own (ADR-005).
    /// The system mail composer, addressed to support with the attachments added in order.
    struct SupportMailComposer: UIViewControllerRepresentable {
        let recipient: String
        let subject: String
        let attachments: [SupportReport]
        /// Called once the user sent, saved or discarded the mail, with the composer's error if any.
        let onFinish: ((any Error)?) -> Void

        func makeUIViewController(context: Context) -> MFMailComposeViewController {
            let composer = MFMailComposeViewController()
            composer.mailComposeDelegate = context.coordinator
            composer.setToRecipients([recipient])
            composer.setSubject(subject)
            for attachment in attachments {
                composer.addAttachmentData(attachment.data, mimeType: attachment.mimeType, fileName: attachment.fileName)
            }
            return composer
        }

        func updateUIViewController(_ composer: MFMailComposeViewController, context: Context) {}

        func makeCoordinator() -> Coordinator {
            Coordinator(onFinish: onFinish)
        }

        @MainActor
        final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
            private let onFinish: ((any Error)?) -> Void

            init(onFinish: @escaping ((any Error)?) -> Void) {
                self.onFinish = onFinish
            }

            func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
                onFinish(error)
            }
        }
    }

    // SwiftUI's `ShareLink` needs a tap of its own; the report is shared right after it is built.
    /// The system share sheet for files.
    struct ShareSheet: UIViewControllerRepresentable {
        let files: [URL]
        let onFinish: () -> Void

        func makeUIViewController(context: Context) -> UIActivityViewController {
            let controller = UIActivityViewController(activityItems: files, applicationActivities: nil)
            controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
            return controller
        }

        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }
#endif
