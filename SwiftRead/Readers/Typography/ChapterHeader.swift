import Foundation
import UIKit

/// 章节标题的语义部件。阅读器在解析阶段把「Logo / 章节序号 / 章节名称 / 标题文本」
/// 标记为独立组件，渲染阶段只处理这些标记，不会改动 EPUB 正文中的其它标题元素。
enum ChapterHeaderPart: String {
    case logo
    case number
    case name
    case title
}

extension NSAttributedString.Key {
    static let srChapterPart = NSAttributedString.Key("SwiftRead.chapterPart")
    /// 标题结构的第一个段落（用于 Logo 下方间距）。
    static let srChapterFirst = NSAttributedString.Key("SwiftRead.chapterFirst")
    /// 标题结构的最后一个段落（用于标题下方间距）。
    static let srChapterLast = NSAttributedString.Key("SwiftRead.chapterLast")
    /// 标题结构上方是否存在 Logo。
    static let srChapterHasLogo = NSAttributedString.Key("SwiftRead.chapterHasLogo")
    /// 序号与名称之间的空白（用于章节序号间距）。
    static let srChapterGap = NSAttributedString.Key("SwiftRead.chapterGap")
}

/// 识别并标记富文本开头的「Logo + 章节标题」结构。
/// 只作用于每章开头的一小段内容，正文中的 h1/h2/h3 不会被标记。
enum ChapterHeaderMarker {

    /// 章节标题结构信息，供渲染层决定「标题上边距」的参照物。
    /// - isMarked：本章开头是否存在阅读器标记的章节标题组件；
    /// - hasLogo：标题上方是否存在章节 Logo（决定参照 Logo 下边缘还是正文区域顶部）。
    static func headerInfo(in attributed: NSAttributedString) -> (isMarked: Bool, hasLogo: Bool) {
        guard attributed.length > 0 else { return (false, false) }
        var isMarked = false
        var hasLogo = false
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length),
                                       options: []) { attrs, _, stop in
            guard (attrs[.srChapterFirst] as? Bool) == true else { return }
            isMarked = true
            hasLogo = (attrs[.srChapterHasLogo] as? Bool) ?? false
            stop.pointee = true
        }
        return (isMarked, hasLogo)
    }

    private struct Paragraph {
        let lineRange: NSRange
        let contentRange: NSRange
        let text: String
        let role: TextRole?
        let hasImage: Bool

        var isHeading: Bool {
            switch role {
            case .title, .heading1, .heading2, .heading3: return true
            default: return false
            }
        }
    }

    private static let numberRegex = try! NSRegularExpression(
        pattern: #"^\s*(第[0-9０-９零〇一二三四五六七八九十百千万两]+[章节回卷篇部集]|Chapter\s*[0-9]+|[0-9]+)(.*)$"#
    )

    /// 没有原生标题时，用章节标题生成阅读器自己的标题组件（含换行结尾）。
    static func generatedHeader(title: String) -> NSAttributedString {
        let text = title.whiteSpaceCollapsed()
        guard !text.isEmpty else { return NSAttributedString() }
        let attributes: [NSAttributedString.Key: Any] = [.srRole: TextRole.heading1.rawValue]
        let header = NSMutableAttributedString(string: text + "\n", attributes: attributes)
        _ = markExistingHeader(in: header)
        return header
    }

    /// 标记富文本开头已有的 Logo 与标题段落；返回是否找到可标记的章节标题。
    @discardableResult
    static func markExistingHeader(in attributed: NSMutableAttributedString) -> Bool {
        let paragraphs = parseParagraphs(attributed)
        var index = 0
        while index < paragraphs.count, isBlank(paragraphs[index].text), !paragraphs[index].hasImage {
            index += 1
        }
        guard index < paragraphs.count else { return false }

        var logoRange: NSRange?
        if paragraphs[index].hasImage, isBlank(paragraphs[index].text) {
            logoRange = paragraphs[index].lineRange
            index += 1
        }
        guard index < paragraphs.count, paragraphs[index].isHeading else { return false }

        let headingRole = paragraphs[index].role
        var titleIndexes: [Int] = []
        while index < paragraphs.count,
              paragraphs[index].isHeading,
              paragraphs[index].role == headingRole {
            titleIndexes.append(index)
            index += 1
        }
        guard let firstIndex = titleIndexes.first, let lastIndex = titleIndexes.last else { return false }

        // 已经标记过的内容不重复处理。
        if attributed.attribute(.srChapterPart,
                                at: paragraphs[firstIndex].contentRange.location,
                                effectiveRange: nil) != nil {
            return true
        }

        if let logoRange {
            attributed.addAttribute(.srChapterPart,
                                    value: ChapterHeaderPart.logo.rawValue,
                                    range: logoRange)
        }
        for item in titleIndexes {
            attributed.addAttribute(.srChapterPart,
                                    value: ChapterHeaderPart.title.rawValue,
                                    range: paragraphs[item].lineRange)
        }

        let first = paragraphs[firstIndex]
        let nsText = first.text as NSString
        let textRange = NSRange(location: 0, length: nsText.length)
        if let match = numberRegex.firstMatch(in: first.text, options: [], range: textRange) {
            let numberRange = match.range(at: 1)
            let restRange = match.range(at: 2)
            let rest = nsText.substring(with: restRange).trimmingCharacters(in: .whitespacesAndNewlines)
            let numberInContent = NSRange(location: first.contentRange.location + numberRange.location,
                                          length: numberRange.length)
            attributed.addAttribute(.srChapterPart,
                                    value: ChapterHeaderPart.number.rawValue,
                                    range: numberInContent)

            if rest.isEmpty {
                if titleIndexes.count > 1 {
                    attributed.addAttribute(.srChapterPart,
                                            value: ChapterHeaderPart.name.rawValue,
                                            range: paragraphs[titleIndexes[1]].lineRange)
                }
            } else {
                var whitespace = 0
                while whitespace < restRange.length {
                    let ch = nsText.character(at: restRange.location + whitespace)
                    if ch == 32 || ch == 9 || ch == 0x3000 { whitespace += 1 } else { break }
                }
                let restStart = first.contentRange.location + restRange.location
                if whitespace > 0 {
                    let gapRange = NSRange(location: restStart, length: whitespace)
                    attributed.addAttribute(.srChapterPart,
                                            value: ChapterHeaderPart.title.rawValue,
                                            range: gapRange)
                    attributed.addAttribute(.srChapterGap, value: true, range: gapRange)
                } else if numberInContent.length > 0 {
                    // 序号与名称之间没有空白时，把间距加在序号最后一个字符之后。
                    let gapRange = NSRange(location: NSMaxRange(numberInContent) - 1, length: 1)
                    attributed.addAttribute(.srChapterGap, value: true, range: gapRange)
                }
                let nameLength = restRange.length - whitespace
                if nameLength > 0 {
                    attributed.addAttribute(.srChapterPart,
                                            value: ChapterHeaderPart.name.rawValue,
                                            range: NSRange(location: restStart + whitespace, length: nameLength))
                }
            }
        }

        attributed.addAttribute(.srChapterFirst, value: true, range: paragraphs[firstIndex].lineRange)
        attributed.addAttribute(.srChapterHasLogo, value: logoRange != nil, range: paragraphs[firstIndex].lineRange)
        attributed.addAttribute(.srChapterLast, value: true, range: paragraphs[lastIndex].lineRange)
        return true
    }

    private static func parseParagraphs(_ attributed: NSAttributedString) -> [Paragraph] {
        let ns = attributed.string as NSString
        guard ns.length > 0 else { return [] }
        var paragraphs: [Paragraph] = []
        var location = 0
        while location < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
            var contentLength = lineRange.length
            while contentLength > 0 {
                let ch = ns.character(at: lineRange.location + contentLength - 1)
                if ch == 10 || ch == 13 { contentLength -= 1 } else { break }
            }
            let contentRange = NSRange(location: lineRange.location, length: contentLength)
            var role: TextRole?
            var hasImage = false
            if contentRange.length > 0 {
                let attrs = attributed.attributes(at: contentRange.location, effectiveRange: nil)
                role = (attrs[.srRole] as? String).flatMap(TextRole.init(rawValue:))
                hasImage = attrs[.attachment] != nil
            }
            let text = contentRange.length > 0 ? ns.substring(with: contentRange) : ""
            paragraphs.append(Paragraph(lineRange: lineRange,
                                        contentRange: contentRange,
                                        text: text,
                                        role: role,
                                        hasImage: hasImage))
            location = NSMaxRange(lineRange)
        }
        return paragraphs
    }

    /// 图片段落的文本是 U+FFFC 对象替换字符，应视为空文本。
    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            CharacterSet.whitespacesAndNewlines.contains($0) || $0.value == 0xFFFC
        }
    }
}
