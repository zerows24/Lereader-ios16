import SwiftUI
import UIKit

/// 正文插图被点开时的信息。
struct ReaderImagePreview: Identifiable {
    let id = UUID()
    /// 内联已经解码好的图，先显示它，避免打开时白屏。
    let image: UIImage
    /// 高清资源标识；nil 表示这张图没有可再读取的来源（例如 base64 内嵌）。
    let source: String?
}

/// 全屏图片查看器：单指拖动查看、双指缩放、双击放大、点按关闭。
///
/// 用 `UIScrollView` 承载而不是 SwiftUI 手势：缩放+拖动+惯性滚动这套组合
/// 只有 UIScrollView 能做到和系统相册一致的跟手程度。
struct FullScreenImageViewer: View {
    let preview: ReaderImagePreview
    /// 按需取更高分辨率的版本；回调返回 nil 时继续用内联图。
    let loadHighResolution: (String?) async -> UIImage?
    let onClose: () -> Void

    @State private var image: UIImage
    @State private var didLoadHighResolution = false

    init(preview: ReaderImagePreview,
         loadHighResolution: @escaping (String?) async -> UIImage?,
         onClose: @escaping () -> Void) {
        self.preview = preview
        self.loadHighResolution = loadHighResolution
        self.onClose = onClose
        _image = State(initialValue: preview.image)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            ZoomableImageView(image: image) {
                onClose()
            }
            .ignoresSafeArea()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.trailing, 16)
            .accessibilityLabel("关闭图片")
        }
        .statusBarHidden()
        .task {
            guard !didLoadHighResolution else { return }
            didLoadHighResolution = true
            guard preview.source != nil else { return }
            if let high = await loadHighResolution(preview.source) {
                image = high
            }
        }
    }
}

// MARK: - 缩放容器

private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let onSingleTap: () -> Void

    func makeUIView(context: Context) -> ZoomingScrollView {
        let view = ZoomingScrollView()
        view.onSingleTap = onSingleTap
        view.setImage(image)
        return view
    }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        if view.currentImage !== image {
            view.setImage(image)
        }
    }
}

/// 适配屏幕、可缩放、可拖动、双击放大的图片容器。
final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private(set) var currentImage: UIImage?
    var onSingleTap: (() -> Void)?

    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bouncesZoom = true
        decelerationRate = .fast
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage) {
        currentImage = image
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image.size)
        contentSize = image.size
        lastBoundsSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = currentImage, image.size.width > 0, image.size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return }

        // 尺寸变化（旋转、分屏）时重新计算适配比例；已经放大过则保持当前放大倍数。
        guard bounds.size != lastBoundsSize else {
            centerContentIfNeeded()
            return
        }
        let wasFitted = lastBoundsSize == .zero || abs(zoomScale - minimumZoomScale) < 0.01
        lastBoundsSize = bounds.size

        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        minimumZoomScale = min(1, fit)
        maximumZoomScale = max(3, fit * 3)
        if wasFitted {
            zoomScale = minimumZoomScale
        }
        centerContentIfNeeded()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContentIfNeeded()
    }

    /// 图片小于视口时居中，避免缩放后停在左上角。
    private func centerContentIfNeeded() {
        let horizontal = max(0, (bounds.width - contentSize.width * zoomScale) / 2)
        let vertical = max(0, (bounds.height - contentSize.height * zoomScale) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let target = min(maximumZoomScale, max(minimumZoomScale * 2.5, minimumZoomScale + 0.5))
        let width = bounds.width / target
        let height = bounds.height / target
        let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
        zoom(to: rect, animated: true)
    }

    @objc private func handleSingleTap() {
        // 放大状态下点一下先复位，避免误关；已经适配屏幕时再点才关闭。
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        onSingleTap?()
    }
}
