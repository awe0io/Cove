import SwiftUI
import UIKit

/// UIScrollView 做缩放：双指缩放、放大后拖动、边缘回弹都是系统的，手感和“照片”一样。
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let onTap: () -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap, onDismiss: onDismiss) }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        // 没放大时横着滑交给外面翻页。
        scrollView.isDirectionalLockEnabled = true
        scrollView.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        scrollView.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(tap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onDismiss = onDismiss
    }

    /// 图片按“整张缩进一屏”摆好，比屏幕小的那一边居中。
    final class CenteringScrollView: UIScrollView {
        weak var imageView: UIImageView?
        private var laidOutSize: CGSize = .zero

        override func accessibilityPerformEscape() -> Bool {
            guard let coordinator = delegate as? Coordinator else { return false }
            coordinator.onDismiss()
            return true
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let imageView, let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
            if laidOutSize != bounds.size {
                // 第一次、转屏：按新尺寸重新算“整张放下”的大小，缩放回到 1。
                laidOutSize = bounds.size
                zoomScale = 1
                let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
                imageView.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
                contentSize = imageView.frame.size
            }
            let offsetX = max((bounds.width - contentSize.width) / 2, 0)
            let offsetY = max((bounds.height - contentSize.height) / 2, 0)
            imageView.center = CGPoint(x: contentSize.width / 2 + offsetX, y: contentSize.height / 2 + offsetY)
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTap: () -> Void
        var onDismiss: () -> Void
        weak var scrollView: CenteringScrollView?

        init(onTap: @escaping () -> Void, onDismiss: @escaping () -> Void) {
            self.onTap = onTap
            self.onDismiss = onDismiss
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? CenteringScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { scrollView.setNeedsLayout() }

        /// 没放大时往下拉一段松手就关掉。
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01 else { return }
            if scrollView.contentOffset.y < -90 || (scrollView.contentOffset.y < -20 && velocity.y < -1.2) {
                onDismiss()
            }
        }

        @objc func tapped() { onTap() }

        /// 双击：没放大就放大到点的地方，放大了就还原。
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView = scrollView.imageView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let scale: CGFloat = 2.5
                let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
                scrollView.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: true)
            }
        }
    }
}
