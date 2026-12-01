import SwiftUI

/// A photo to pinch and pan, opening zoomed onto `focus` with room around it.
///
/// SwiftUI has no zooming scroll view, only `MagnifyGesture`; on iOS a `UIScrollView` does the
/// zooming. macOS shows the photo as it is.
struct ZoomableImage: View {
    let data: Data
    /// Normalized with the origin bottom left, like every box of `MeterRecognizer`.
    let focus: CGRect?

    var body: some View {
        #if os(iOS)
            if let image = UIImage(data: data) {
                ZoomingScrollViewRepresentable(image: image, focus: focus)
            }
        #else
            PhotoImage(data: data)
        #endif
    }

    /// The part of an image of `imageSize` shown first: `focus` flipped to a top-left origin, grown
    /// by `padding` times its height on every side, and kept inside the image.
    static func zoomRect(focus: CGRect, imageSize: CGSize, padding: CGFloat = 0.8) -> CGRect {
        let rect = CGRect(
            x: focus.minX * imageSize.width,
            y: (1 - focus.maxY) * imageSize.height,
            width: focus.width * imageSize.width,
            height: focus.height * imageSize.height
        )
        let margin = rect.height * padding
        return rect.insetBy(dx: -margin, dy: -margin).intersection(CGRect(origin: .zero, size: imageSize))
    }

    /// The part of an image of `imageSize` that a frame of `frameAspect`, its width over its height,
    /// shows around `focus`: ``zoomRect(focus:imageSize:padding:)`` grown to the frame's shape,
    /// shrunk where the image is too small for it, and moved inside the image.
    static func cropRect(focus: CGRect, imageSize: CGSize, frameAspect: CGFloat) -> CGRect {
        let zoom = zoomRect(focus: focus, imageSize: imageSize)
        var size = zoom.size
        if size.width / size.height < frameAspect {
            size.width = size.height * frameAspect
        } else {
            size.height = size.width / frameAspect
        }
        let fit = min(1, imageSize.width / size.width, imageSize.height / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        let origin = CGPoint(
            x: min(max(zoom.midX - size.width / 2, 0), imageSize.width - size.width),
            y: min(max(zoom.midY - size.height / 2, 0), imageSize.height - size.height)
        )
        return CGRect(origin: origin, size: size)
    }
}

#if os(iOS)
    private struct ZoomingScrollViewRepresentable: UIViewRepresentable {
        let image: UIImage
        let focus: CGRect?

        func makeUIView(context: Context) -> ZoomingScrollView {
            ZoomingScrollView(image: image, focus: focus)
        }

        func updateUIView(_ view: ZoomingScrollView, context: Context) {}
    }

    private final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
        private let imageView: UIImageView
        private let focus: CGRect?
        private var laidOutSize = CGSize.zero

        init(image: UIImage, focus: CGRect?) {
            imageView = UIImageView(image: image)
            self.focus = focus
            super.init(frame: .zero)
            delegate = self
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            addSubview(imageView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let imageSize = imageView.image?.size ?? .zero
            // Only a new size resets the zoom; later layout passes come from the user's own zooming.
            guard bounds.size != laidOutSize, bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else {
                return
            }
            laidOutSize = bounds.size
            zoomScale = 1
            imageView.frame = CGRect(origin: .zero, size: imageSize)
            contentSize = imageSize
            let fit = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            minimumZoomScale = fit
            maximumZoomScale = fit * 8
            zoomScale = fit
            if let focus {
                zoom(to: ZoomableImage.zoomRect(focus: focus, imageSize: imageSize), animated: false)
            }
            centerImage()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerImage()
        }

        // Keeps an image smaller than the view in its middle instead of its top-left corner.
        private func centerImage() {
            let horizontal = max(0, (bounds.width - contentSize.width) / 2)
            let vertical = max(0, (bounds.height - contentSize.height) / 2)
            contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        }
    }
#endif
