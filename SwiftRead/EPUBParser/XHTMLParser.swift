import Foundation
import UIKit

/// 解析章节 XHTML，尽量保留标题、段落、列表、引用与图片结构。
final class XHTMLParser {
    struct Output {
        let attributed: NSAttributedString
        let anchors: [String: Int]
        let hasHeading: Bool
        /// 成功载入的图片数。
        let imageCount: Int
        /// 引用存在但读不出来的图片数（已用占位图代替）。
        let failedImageCount: Int
        /// `<video>` / `<audio>` 元素数量。它们当前不播放，
        /// 但必须计入「这一章有内容」，否则会被当成空章节。
        let mediaCount: Int
    }

    private struct InlineState {
        let tag: String
        var bold = false
        var italic = false
        var code = false
        var hidden = false
        var previousScale: Double
    }

    /// 单张图片的载入结果。失败也要显式返回，不能静默丢弃，
    /// 否则纯图片章节会变成「空章节」。
    enum ImageLoadResult {
        case loaded(UIImage, source: String?)
        case failed(source: String)
        case ignored
    }

    private let baseStylesheet: CSSStylesheet
    private let maxImageWidth: CGFloat
    private let imageLoader: (String) -> ImageLoadResult
    /// 正文文本节点净化转换器。只作用于文本节点，不接触标签与属性。
    private let textTransform: ((String) -> String)?

    init(stylesheet: CSSStylesheet,
         maxImageWidth: CGFloat = 520,
         imageLoader: @escaping (String) -> ImageLoadResult,
         textTransform: ((String) -> String)? = nil) {
        self.baseStylesheet = stylesheet
        self.maxImageWidth = maxImageWidth
        self.imageLoader = imageLoader
        self.textTransform = textTransform
    }

    private static let blockTags: Set<String> = [
        "p", "div", "section", "article", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6",
        "li", "ul", "ol", "pre", "figure", "figcaption", "table", "tr", "td", "th",
        "header", "footer", "aside", "main", "nav", "body", "html", "center", "dl", "dt", "dd"
    ]

    private static let ignoredTags: Set<String> = ["head", "style", "script", "title"]
    private static let voidIgnoredTags: Set<String> = ["meta", "link", "base"]

    func parse(_ html: String) -> Output {
        let inlineCSS = Self.styleBlocks(html)
        let sheet = inlineCSS.isEmpty ? baseStylesheet : CSSStylesheet(css: baseStylesheet.rawCSS + "\n" + inlineCSS)
        let tokens = HTMLTokenizer.tokenize(html)

        let builder = SemanticTextBuilder()
        var runs: [SemanticRun] = []
        var role: TextRole = .body
        var alignment: ParagraphAlignment?
        var indent = 0
        var spacingBefore: Double?
        var spacingAfter: Double?
        var scale: Double = 1
        var pendingAnchor: String?
        var boldCount = 0
        var italicCount = 0
        var codeCount = 0
        var hiddenCount = 0
        var hiddenBlocks: [String] = []
        var ignoreDepth = 0
        var quoteDepth = 0
        var listDepth = 0
        var listStack: [(ordered: Bool, counter: Int)] = []
        var inlineStack: [InlineState] = []
        /// 当前块级容器的宽度比例，用于按 CSS 计算插图实际宽度。
        var widthScale: CGFloat = 1
        var widthStack: [CGFloat] = []
        var hasHeading = false
        var imageCount = 0
        var failedImageCount = 0
        var mediaCount = 0
        /// body 上的 CSS 背景图，仅在整章没有任何可显示内容时兜底使用。
        var bodyBackground: String?

        func appendText(_ text: String) {
            guard hiddenCount == 0, ignoreDepth == 0, !text.isEmpty else { return }
            if let last = runs.last,
               last.bold == (boldCount > 0),
               last.italic == (italicCount > 0),
               last.code == (codeCount > 0),
               abs(last.scale - scale) < 0.001 {
                runs[runs.count - 1].text += text
            } else {
                runs.append(SemanticRun(text: text,
                                        bold: boldCount > 0,
                                        italic: italicCount > 0,
                                        code: codeCount > 0,
                                        scale: scale))
            }
        }

        func flush() {
            guard !runs.isEmpty else { return }
            builder.addParagraph(runs,
                                 role: role,
                                 anchor: pendingAnchor,
                                 indent: indent + quoteDepth * 2,
                                 alignment: alignment,
                                 spacingBefore: spacingBefore,
                                 spacingAfter: spacingAfter)
            runs.removeAll()
            pendingAnchor = nil
        }

        func resetBlockStyle() {
            alignment = nil
            indent = 0
            spacingBefore = nil
            spacingAfter = nil
            scale = 1
            role = .body
        }

        for token in tokens {
            switch token {
            case .text(let text):
                // 只净化正文文本节点；代码块、隐藏内容与 head/script/style 保持原样。
                if let textTransform, codeCount == 0, hiddenCount == 0, ignoreDepth == 0, role != .code {
                    appendText(textTransform(text))
                } else {
                    appendText(text)
                }

            case .startTag(let name, let attributes, let selfClosing):
                if ignoreDepth > 0 {
                    if Self.ignoredTags.contains(name) { ignoreDepth += 1 }
                    continue
                }
                if Self.voidIgnoredTags.contains(name) { continue }
                if Self.ignoredTags.contains(name) {
                    ignoreDepth += 1
                    continue
                }

                let classes = Self.classes(of: attributes["class"])
                let style = sheet.style(for: name, classes: classes, identifier: attributes["id"])

                if name == "img" || name == "image" {
                    flush()
                    // 图片宽度 = 所在容器宽度比例 × 图片自身 CSS 宽度比例。
                    let fraction = widthScale * CGFloat(style.widthPercent ?? 1)
                    let src = attributes["src"] ?? attributes["xlink:href"] ?? attributes["href"]
                    if hiddenCount == 0, ignoreDepth == 0, let src, !src.isEmpty {
                        switch imageLoader(src) {
                        case .loaded(let image, let source):
                            builder.addImage(image,
                                             maxWidth: maxImageWidth,
                                             widthFraction: fraction,
                                             source: source)
                            imageCount += 1
                        case .failed(let source):
                            // 保留占位并标注来源，章节里「有图但读不出来」不再等于「没有内容」。
                            let width = maxImageWidth * min(max(fraction, 0.05), 1)
                            let placeholder = EPUBImageDecoder.placeholder(width: width,
                                                                           message: "图片无法显示")
                            builder.addImage(placeholder,
                                             maxWidth: maxImageWidth,
                                             widthFraction: fraction,
                                             source: source,
                                             failed: true)
                            failedImageCount += 1
                        case .ignored:
                            break
                        }
                    }
                    continue
                }
                if name == "video" || name == "audio" {
                    flush()
                    mediaCount += 1
                    // 多看等排版会把「宣传片」做成整章只有一个 <video> 的页面，
                    // 标题还藏在 display:none 的 h2 里。若不处理，这一章就是空白页。
                    // 当前不做播放，至少把 poster 当静态封面显示出来。
                    let fraction = widthScale * CGFloat(style.widthPercent ?? 1)
                    if name == "video", hiddenCount == 0, ignoreDepth == 0 {
                        let placeholderWidth = maxImageWidth * min(max(fraction, 0.05), 1)
                        let poster = attributes["poster"]
                        if let poster, !poster.isEmpty {
                            switch imageLoader(poster) {
                            case .loaded(let image, let source):
                                builder.addImage(image,
                                                 maxWidth: maxImageWidth,
                                                 widthFraction: fraction,
                                                 source: source)
                                imageCount += 1
                            case .failed(let source):
                                let placeholder = EPUBImageDecoder.placeholder(width: placeholderWidth,
                                                                               message: "视频封面无法显示")
                                builder.addImage(placeholder,
                                                 maxWidth: maxImageWidth,
                                                 widthFraction: fraction,
                                                 source: source,
                                                 failed: true)
                                failedImageCount += 1
                            case .ignored:
                                let placeholder = EPUBImageDecoder.placeholder(width: placeholderWidth,
                                                                               message: "视频内容")
                                builder.addImage(placeholder,
                                                 maxWidth: maxImageWidth,
                                                 widthFraction: fraction,
                                                 failed: true)
                                failedImageCount += 1
                            }
                        } else {
                            // 没有 poster 也不静默丢弃：给一张占位，章节仍然可见。
                            let placeholder = EPUBImageDecoder.placeholder(width: placeholderWidth,
                                                                           message: "视频内容")
                            builder.addImage(placeholder,
                                             maxWidth: maxImageWidth,
                                             widthFraction: fraction,
                                             failed: true)
                            failedImageCount += 1
                        }
                    }
                    continue
                }
                if name == "br" || name == "hr" {
                    flush()
                    continue
                }

                if Self.blockTags.contains(name) {
                    if name == "body", bodyBackground == nil {
                        bodyBackground = style.backgroundImageURL
                    }
                    if style.hidden {
                        hiddenCount += 1
                        hiddenBlocks.append(name)
                    }
                    flush()
                    widthStack.append(widthScale)
                    if let width = style.widthPercent {
                        widthScale = max(0.05, widthScale * CGFloat(width))
                    }
                    alignment = style.alignment
                    indent = Int((style.indentEm ?? 0).rounded())
                    spacingBefore = style.marginBeforeEm
                    spacingAfter = style.marginAfterEm
                    scale = 1
                    if let id = attributes["id"], !id.isEmpty { pendingAnchor = id }

                    switch name {
                    case "h1":
                        role = .heading1
                        hasHeading = true
                    case "h2", "h3":
                        role = .heading2
                        hasHeading = true
                    case "h4", "h5", "h6":
                        role = .heading3
                        hasHeading = true
                    case "blockquote":
                        role = .quote
                        quoteDepth += 1
                    case "pre":
                        role = .code
                    case "figcaption":
                        role = .caption
                    case "center":
                        role = .body
                        alignment = .center
                    case "li":
                        role = .listItem
                        if let lastIndex = listStack.indices.last {
                            let marker: String
                            if listStack[lastIndex].ordered {
                                marker = "\(listStack[lastIndex].counter). "
                                listStack[lastIndex].counter += 1
                            } else {
                                marker = "• "
                            }
                            runs.append(SemanticRun(text: marker))
                        } else {
                            runs.append(SemanticRun(text: "• "))
                        }
                        indent += max(0, listDepth - 1)
                    case "ul":
                        listDepth += 1
                        listStack.append((ordered: false, counter: 1))
                        role = .body
                    case "ol":
                        listDepth += 1
                        listStack.append((ordered: true, counter: 1))
                        role = .body
                    default:
                        role = .body
                    }
                    continue
                }

                if name == "a", let id = attributes["id"], !id.isEmpty {
                    builder.markAnchor(id)
                }

                var state = InlineState(tag: name, previousScale: scale)
                switch name {
                case "strong", "b":
                    boldCount += 1
                    state.bold = true
                case "em", "i":
                    italicCount += 1
                    state.italic = true
                case "code", "tt", "kbd", "samp":
                    codeCount += 1
                    state.code = true
                default:
                    break
                }
                if style.bold == true, !state.bold {
                    boldCount += 1
                    state.bold = true
                }
                if style.italic == true, !state.italic {
                    italicCount += 1
                    state.italic = true
                }
                if style.hidden, !state.hidden {
                    hiddenCount += 1
                    state.hidden = true
                }
                if let value = style.fontSizeScale { scale = value }
                if !selfClosing {
                    inlineStack.append(state)
                }

            case .endTag(let name):
                if Self.ignoredTags.contains(name) {
                    ignoreDepth = max(0, ignoreDepth - 1)
                    continue
                }
                if Self.blockTags.contains(name) {
                    flush()
                    if hiddenBlocks.last == name {
                        hiddenBlocks.removeLast()
                        hiddenCount = max(0, hiddenCount - 1)
                    }
                    widthScale = widthStack.popLast() ?? 1
                    switch name {
                    case "blockquote":
                        quoteDepth = max(0, quoteDepth - 1)
                    case "ul", "ol":
                        listDepth = max(0, listDepth - 1)
                        if !listStack.isEmpty { listStack.removeLast() }
                    default:
                        break
                    }
                    resetBlockStyle()
                    continue
                }
                if let index = inlineStack.lastIndex(where: { $0.tag == name }) {
                    let state = inlineStack.remove(at: index)
                    if state.bold { boldCount = max(0, boldCount - 1) }
                    if state.italic { italicCount = max(0, italicCount - 1) }
                    if state.code { codeCount = max(0, codeCount - 1) }
                    if state.hidden { hiddenCount = max(0, hiddenCount - 1) }
                    if abs(state.previousScale - scale) > 0.001 { scale = state.previousScale }
                }
            }
        }

        flush()

        // 整章没有任何可显示内容时，用 body 的 CSS 背景图兜底。
        // 只在「真空白」时启用，避免把正常章节的纸纹背景塞成一张大图。
        if builder.isEmpty, imageCount == 0, failedImageCount == 0, mediaCount == 0,
           let background = bodyBackground {
            switch imageLoader(background) {
            case .loaded(let image, let source):
                // 平铺用的小纹理不算内容，插进去反而像一块脏斑。
                if image.size.width >= 300, image.size.height >= 300 {
                    builder.addImage(image,
                                     maxWidth: maxImageWidth,
                                     widthFraction: 1,
                                     source: source)
                    imageCount += 1
                }
            case .failed, .ignored:
                // 兜底失败保持原样（这一章本来就是空章），不额外制造占位噪声。
                break
            }
        }

        let result = builder.build()
        return Output(attributed: result.attributed,
                      anchors: result.anchors,
                      hasHeading: hasHeading,
                      imageCount: imageCount,
                      failedImageCount: failedImageCount,
                      mediaCount: mediaCount)
    }

    static func classes(of raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
    }

    static func styleBlocks(_ html: String) -> String {
        guard html.contains("<style") else { return "" }
        let pattern = "(?is)<style[^>]*>(.*?)</style>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "" }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        return matches.map { ns.substring(with: $0.range(at: 1)) }.joined(separator: "\n")
    }
}
