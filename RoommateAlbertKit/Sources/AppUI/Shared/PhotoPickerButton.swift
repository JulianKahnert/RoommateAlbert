import PhotosUI
import SwiftUI

/// The system photo picker as a button; hands over the local identifiers of the picked photos.
///
/// The picker runs out of process and needs no photo access; reading the picked photos afterwards
/// does, through `PhotoLibraryClient`.
struct PhotoPickerButton: View {
    let titleKey: LocalizedStringKey
    let systemImage: String
    /// Prefills the picker's search field, from iOS 27 on; earlier the picker opens without it.
    var searchText: String?
    let onPick: ([String]) -> Void

    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        // Built outside the label closure, which is `@Sendable` while `LocalizedStringKey` is not.
        let title = Text(titleKey, bundle: .module)
        let systemImage = systemImage
        // Only a picker on the shared library returns asset identifiers (`PHPicker.h`).
        PhotosPicker(selection: $selection, matching: .images, photoLibrary: .shared()) {
            Label { title } icon: { Image(systemName: systemImage) }
        }
        .photosPickerSearchTextIfAvailable(searchText)
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            onPick(items.compactMap(\.itemIdentifier))
            selection = []
        }
    }
}

extension View {
    @available(iOS, deprecated: 27, message: "Call photosPickerSearchText(_:) directly")
    @available(macOS, deprecated: 27, message: "Call photosPickerSearchText(_:) directly")
    @ViewBuilder
    fileprivate func photosPickerSearchTextIfAvailable(_ searchText: String?) -> some View {
        // The search field came with the iOS 27 SDK (Xcode 27, Swift 6.4); CI's older toolchain lacks it.
        #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *) {
                photosPickerSearchText(searchText)
            } else {
                self
            }
        #else
            self
        #endif
    }
}

#Preview {
    List {
        PhotoPickerButton(titleKey: "Find Photos of This Meter", systemImage: "photo.badge.magnifyingglass", searchText: "1ESY1160123456") { _ in }
    }
}
