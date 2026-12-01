import SwiftUI

/// Encoded image data as a SwiftUI image, or nothing when the data does not decode.
struct PhotoImage: View {
    let data: Data

    var body: some View {
        #if os(iOS)
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        #else
            if let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            }
        #endif
    }
}
