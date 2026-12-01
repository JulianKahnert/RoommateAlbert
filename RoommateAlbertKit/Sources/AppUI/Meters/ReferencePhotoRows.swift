import PhotosUI
import SwiftUI

/// A device's reference photos, which photo matching compares new photos against, and the ways to
/// add one from the library or the camera; every sheet that enters a device shows these rows.
struct ReferencePhotoRows: View {
    /// Newest first.
    let images: [Data]
    let isProcessing: Bool
    let isDisabled: Bool
    /// Only while adding a meter, whose location comes from the photo.
    var usesPhotoLocation: Binding<Bool>?
    let onPhoto: (Data) -> Void
    let onLoadFailed: (any Error) -> Void
    @State private var pickerItem: PhotosPickerItem?
    @State private var isShowingCamera = false
    @Environment(\.hasCamera) private var hasCamera

    var body: some View {
        if !images.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(images.indices, id: \.self) { index in
                        PhotoImage(data: images[index])
                            .frame(width: 120, height: 160)
                            .clipShape(.rect(cornerRadius: 8))
                            .accessibilityLabel(Text("Reference photo", bundle: .module))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        if let usesPhotoLocation {
            Toggle(isOn: usesPhotoLocation) {
                Text("Save Photo Location", bundle: .module)
            }
        }
        // `PhotosPicker` builds its label outside the main actor, so the flag is read here.
        let isProcessing = isProcessing
        PhotosPicker(selection: $pickerItem, matching: .images) {
            HStack {
                Label { Text("Choose Photo", bundle: .module) } icon: { Image(systemName: "photo.on.rectangle") }
                Spacer()
                ProgressView()
                    .opacity(isProcessing ? 1 : 0)
            }
        }
        .disabled(isDisabled || isProcessing)
        .task(id: pickerItem) { await pickerItemChanged() }
        #if os(iOS)
            if hasCamera ?? UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    isShowingCamera = true
                } label: {
                    Label { Text("Take Photo", bundle: .module) } icon: { Image(systemName: "camera") }
                }
                .disabled(isDisabled || isProcessing)
                .fullScreenCover(isPresented: $isShowingCamera) {
                    CameraPicker(onCapture: onPhoto)
                        .ignoresSafeArea()
                }
            }
        #endif
    }

    /// The rows in a section of their own, as adding a meter and the device sheet show them.
    var section: some View {
        Section {
            self
        } header: {
            Text("Reference Photos", bundle: .module)
        } footer: {
            Text("New photos in your library are compared with these to find readings of this meter.", bundle: .module)
        }
    }

    // A row's task restarts each time the row scrolls back into view, so a handled photo clears the
    // selection, and one whose load was cancelled that way stays selected and loads again.
    private func pickerItemChanged() async {
        guard let item = pickerItem else { return }
        do {
            let data = try await item.loadTransferable(type: Data.self)
            pickerItem = nil
            if let data {
                onPhoto(data)
            }
        } catch is CancellationError {
            return
        } catch {
            pickerItem = nil
            onLoadFailed(error)
        }
    }
}

#Preview {
    Form {
        ReferencePhotoRows(images: [], isProcessing: false, isDisabled: false, usesPhotoLocation: .constant(true)) { _ in } onLoadFailed: { _ in }
            .section
    }
}

extension EnvironmentValues {
    /// Overrides whether "Take Photo" is offered; `nil` asks the device. A simulator has a camera
    /// only on a Mac with one, so the snapshot tests pin it.
    @Entry var hasCamera: Bool?
}
