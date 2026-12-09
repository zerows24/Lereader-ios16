import Foundation
import UIKit

/// 语义角色：解析器只负责标注结构，具体字号/颜色由 TypographyRenderer 按用户设置渲染。
enum TextRole: String {
    case title
    case heading1
    case heading2
    case heading3
    case body
    case quote
    case listItem
    case code
    case caption
}

extension NSAttributedString.Key {
    static let srRole = NSAttributedString.Key("SwiftRead.role")
    static let srBold = NSAttributedString.Key("SwiftRead.bold")
    static let srItalic = NSAttributedString.Key("SwiftRead.italic")
    static let srIndent = NSAttributedString.Key("SwiftRead.indent")
    static let srAlignment = NSAttributedString.Key("SwiftRead.alignment")
    static let srSpacingBefore = NSAttributedString.Key("SwiftRead.spacingBefore")
    static let srSpacingAfter = NSAttributedString.Key("SwiftRead.spacingAfter")
    static let srAnchor = NSAttributedString.Key("SwiftRead.anchor")
    static let srLink = NSAttributedString.Key("SwiftRead.link")
    static let srFontScale = NSAttributedString.Key("SwiftRead.fontScale")
    /// 插图相对正文宽度的比例（来自 EPUB CSS width 百分比）。
    static let srImageWidth = NSAttributedString.Key("SwiftRead.imageWidth")
    /// 插图在 EPUB 内的资源标识（解析后的路径或内嵌标识），用于按需取高清原图。
    static let srImageSource = NSAttributedString.Key("SwiftRead.imageSource")
    /// 该插图是加载失败后的占位图。
    static let srImageFailed = NSAttributedString.Key("SwiftRead.imageFailed")
}

struct SemanticRun {
    var text: String
    var bold: Bool = false
    var italic: Bool = false
    var code: Bool = false
    var scale: Double = 1

    var isValid: Bool { !text.isEmpty }
}

/// 把解析结果拼装成带语义属性的富文本，同时记录锚点位置。
final class SemanticTextBuilder {
    private let storage = NSMutableAttributedString()
    private(set) var anchors: [String: Int] = [:]

    var isEmpty: Bool { storage.length == 0 }

    func addParagraph(_ runs: [SemanticRun],
                      role: TextRole,
                      anchor: String? = nil,
                      indent: Int = 0,
                      alignment: ParagraphAlignment? = nil,
                      spacingBefore: Double? = nil,
                      spacingAfter: Double? = nil) {
        let merged = runs.compactMap { run -> SemanticRun? in
            var copy = run
            copy.text = copy.text.replacingOccurrences(of: "\u{00A0}", with: " ")
            if copy.code { return copy }
            copy.text = copy.text.whiteSpaceCollapsed()
            return copy.text.isEmpty ? nil : copy
        }
        guard !merged.isEmpty else { return }

        var attributes: [NSAttributedString.Key: Any] = [
            .srRole: role.rawValue
        ]
        if indent > 0 { attributes[.srIndent] = indent }
        if let alignment { attributes[.srAlignment] = alignment.rawValue }
        if let spacingBefore { attributes[.srSpacingBefore] = spacingBefore }
        if let spacingAfter { attributes[.srSpacingAfter] = spacingAfter }
        if let anchor { anchors[anchor] = storage.length }

        if storage.length > 0 {
            storage.append(NSAttributedString(string: "\n", attributes: attributes))
        }

        for run in merged {
            var runAttributes = attributes
            if run.bold { runAttributes[.srBold] = true }
            if run.italic { runAttributes[.srItalic] = true }
            if run.code { runAttributes[.srRole] = TextRole.code.rawValue }
            if abs(run.scale - 1) > 0.01 { runAttributes[.srFontScale] = run.scale }
            storage.append(NSAttributedString(string: run.text, attributes: runAttributes))
        }
    }

    func markAnchor(_ id: String) {
        guard !id.isEmpty else { return }
        anchors[id] = storage.length
    }

    func addImage(_ image: UIImage,
                  maxWidth: CGFloat,
                  widthFraction: CGFloat = 1,
                  source: String? = nil,
                  failed: Bool = false) {
        let maxHeight = maxWidth * 0.92
        let scale = min(1, maxWidth / max(image.size.width, 1), maxHeight / max(image.size.height, 1))
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        var attributes: [NSAttributedString.Key: Any] = [
            .srRole: TextRole.caption.rawValue,
            .srImageWidth: Double(min(max(widthFraction, 0.05), 1))
        ]
        if let source, !source.isEmpty {
            attributes[.srImageSource] = source
        }
        if failed {
            attributes[.srImageFailed] = true
        }
        if storage.length > 0 {
            storage.append(NSAttributedString(string: "\n", attributes: attributes))
        }
        // 图片作为独立段落插入，不把 alt 文本当作可见说明显示。
        let imageText = NSMutableAttributedString(attachment: attachment)
        imageText.addAttributes(attributes, range: NSRange(location: 0, length: imageText.length))
        storage.append(imageText)
    }

    func build() -> (attributed: NSAttributedString, anchors: [String: Int]) {
        (storage.copy() as? NSAttributedString ?? storage, anchors)
    }
}
