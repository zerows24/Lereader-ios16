import Foundation
import UIKit
import ImageIO

/// EPUB 图片解码与占位图。
///
/// 内联显示走 ImageIO 降采样：一本书里常有 3000×4000 的插图，直接 `UIImage(data:)`
/// 会按原尺寸解码（约 50MB/张），翻几页就爆内存。全屏查看时才按需取更大的版本。
enum EPUBImageDecoder {
    /// 内联排版使用的最大像素边长：覆盖 3 倍屏的整页宽度仍有余量。
    static let inlineMaxPixelSize = 1800
    /// 全屏查看使用的最大像素边长。
    static let fullScreenMaxPixelSize = 4096

    /// 按最长边降采样解码。`maxPixelSize <= 0` 表示不限制。
    static func decode(_ data: Data, maxPixelSize: Int) -> UIImage? {
        guard !data.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        // 动图（GIF）保持原样，降采样会只剩第一帧。
        if isAnimated(source) {
            return UIImage(data: data)
        }

        guard maxPixelSize > 0 else { return UIImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: thumbnail)
        }
        // 极少数格式不支持缩略图（例如部分 SVG 渲染器），退回原图解码。
        return UIImage(data: data)
    }

    private static func isAnimated(_ source: CGImageSource) -> Bool {
        CGImageSourceGetCount(source) > 1
    }

    /// 图片读取失败时的占位图：让失败可见，而不是静默丢一张图导致整章空白。
    static func placeholder(width: CGFloat, message: String) -> UIImage {
        let size = CGSize(width: max(120, width), height: 132)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = UIScreen.main.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
            UIColor.secondarySystemFill.setFill()
            path.fill()
            UIColor.tertiaryLabel.setStroke()
            path.lineWidth = 1
            context.cgContext.setLineDash(phase: 0, lengths: [5, 4])
            path.stroke()

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: UIColor.secondaryLabel,
                .paragraphStyle: paragraph
            ]
            let text = message as NSString
            let textSize = text.size(withAttributes: attributes)
            text.draw(in: CGRect(x: 0,
                                 y: rect.midY - textSize.height / 2,
                                 width: size.width,
                                 height: textSize.height),
                      withAttributes: attributes)

            let symbol = UIImage(systemName: "photo.badge.exclamationmark")?
                .withTintColor(UIColor.tertiaryLabel, renderingMode: .alwaysOriginal)
            let symbolSize = CGSize(width: 26, height: 26)
            symbol?.draw(in: CGRect(x: (size.width - symbolSize.width) / 2,
                                    y: rect.midY - textSize.height / 2 - symbolSize.height - 6,
                                    width: symbolSize.width,
                                    height: symbolSize.height))
        }
    }
}
