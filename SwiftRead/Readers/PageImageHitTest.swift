import Foundation
import UIKit

/// 正文插图命中检测。
///
/// 只认「点落在图片实际绘制的矩形内」，不做「点到这一行就算」的宽松判断，
/// 否则图片上下方的正文也会被当成可点击区域。
enum PageImageHitTest {
    struct Hit {
        let image: UIImage
        let source: String?
        let rect: CGRect
    }

    static func hit(at point: CGPoint, in textView: UITextView) -> Hit? {
        let storage = textView.textStorage
        guard storage.length > 0 else { return nil }
        // TXT 页没有附件，先做一次整体判断，避免每次点击都遍历所有文本段。
        guard storage.containsAttachments(in: NSRange(location: 0, length: storage.length)) else { return nil }
        var index = 0
        while index < storage.length {
            var effective = NSRange(location: index, length: 0)
            let value = storage.attribute(.attachment, at: index, effectiveRange: &effective)
            guard let attachment = value as? NSTextAttachment else {
                let next = NSMaxRange(effective)
                index = max(next, index + 1)
                continue
            }
            if let image = attachment.image,
               let rect = rect(for: effective, attachment: attachment, in: textView),
               rect.contains(point) {
                let source = storage.attribute(.srImageSource, at: index, effectiveRange: nil) as? String
                return Hit(image: image, source: source, rect: rect)
            }
            index = max(NSMaxRange(effective), index + 1)
        }
        return nil
    }

    /// 附件字符在视图坐标系里的矩形。`firstRect` 对附件有时只返回行片段的范围，
    /// 这里按附件自身尺寸做居中修正，保证点击区域与画出来的图片一致。
    private static func rect(for range: NSRange,
                             attachment: NSTextAttachment,
                             in textView: UITextView) -> CGRect? {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: max(1, range.length)),
              let textRange = textView.textRange(from: start, to: end) else { return nil }
        var rect = textView.firstRect(for: textRange)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }

        let bounds = attachment.bounds
        if bounds.width > 0, rect.width > bounds.width + 2 {
            rect.origin.x = rect.midX - bounds.width / 2
            rect.size.width = bounds.width
        }
        if bounds.height > 0, rect.height < bounds.height - 2 {
            rect.origin.y = rect.midY - bounds.height / 2
            rect.size.height = bounds.height
        }
        let visible = rect.intersection(textView.bounds.insetBy(dx: 0, dy: -4))
        return visible.isNull ? nil : visible
    }
}
