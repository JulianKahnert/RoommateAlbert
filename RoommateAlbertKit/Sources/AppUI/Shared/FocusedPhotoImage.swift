import Dependencies
import Models
import SwiftUI

/// A photo filling its frame with the part around `focus`, for a card that shows the reading at a
/// glance; without `focus`, or with an empty frame, the middle of the photo, like ``PhotoImage``.
struct FocusedPhotoImage: View {
    let data: Data
    /// Normalized with the origin bottom left, like every box of `MeterRecognizer`.
    let focus: CGRect?

    var body: some View {
        // An empty box has nothing to zoom onto; its crop would scale the photo infinitely.
        if let focus, !focus.isEmpty, let image = DecodedImage(data: data) {
            GeometryReader { proxy in
                if proxy.size.width > 0, proxy.size.height > 0 {
                    let crop = ZoomableImage.cropRect(focus: focus, imageSize: image.size, frameAspect: proxy.size.width / proxy.size.height)
                    let scale = proxy.size.width / crop.width
                    image.view
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .offset(x: -crop.minX * scale, y: -crop.minY * scale)
                }
            }
            .clipped()
        } else {
            PhotoImage(data: data)
        }
    }
}

/// Image data decoded once, with the pixel size the crop is measured in.
private struct DecodedImage {
    let view: Image
    let size: CGSize

    init?(data: Data) {
        #if os(iOS)
            guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            view = Image(uiImage: image)
            size = image.size
        #else
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            view = Image(nsImage: image)
            size = image.size
        #endif
    }
}

#Preview(traits: .previewCatalog) {
    @Previewable @State var photo: Data?
    // The card's frame on an iPhone: the middle of the photo above, the focused part below.
    VStack {
        if let photo {
            ForEach([nil, CGRect(x: 0.12, y: 0.5, width: 0.76, height: 0.17)], id: \.self) { focus in
                FocusedPhotoImage(data: photo, focus: focus)
                    .frame(width: 360, height: 180)
                    .clipShape(.rect(cornerRadius: 10))
            }
        }
    }
    .padding()
    .task {
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        guard let asset = try? await photoLibrary.assets(since: nil).first else { return }
        photo = try? await photoLibrary.image(asset.localIdentifier, 900)
    }
}
