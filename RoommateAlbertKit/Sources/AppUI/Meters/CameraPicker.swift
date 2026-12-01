#if os(iOS)
    import SwiftUI
    import UIKit

    // SwiftUI has no view that takes a photo with the camera; `UIImagePickerController` is the
    // system's own (ADR-005). `PhotosPicker` covers the library side.
    /// The system camera, handing the photo over as JPEG data.
    struct CameraPicker: UIViewControllerRepresentable {
        let onCapture: (Data) -> Void
        @Environment(\.dismiss) private var dismiss

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = context.coordinator
            return picker
        }

        func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

        func makeCoordinator() -> Coordinator {
            Coordinator(onCapture: onCapture) { dismiss() }
        }

        @MainActor
        final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
            private let onCapture: (Data) -> Void
            private let onFinish: () -> Void

            init(onCapture: @escaping (Data) -> Void, onFinish: @escaping () -> Void) {
                self.onCapture = onCapture
                self.onFinish = onFinish
            }

            func imagePickerController(
                _ picker: UIImagePickerController,
                didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
            ) {
                if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) {
                    onCapture(data)
                }
                onFinish()
            }

            func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
                onFinish()
            }
        }
    }
#endif
