import Foundation
import UIKit
import SwiftUI

/// 分页引擎：优先使用 TextKit 2（NSTextLayoutManager）行列测量，
/// 并在测量结果可疑时自动回退到 TextKit 1（NSLayoutManager）以保证正确性。
@MainActor
enum Paginator {
    /// 分页。`firstPageTopInset` 用于「章节标题上边距」：
    /// 没有 Logo 的章节里标题是文本首段，TextKit 会丢弃首段的段前距，
    /// 因此第一页的可用高度需要扣掉这段留白，保证分页与渲染完全一致。
    static func pageRanges(for attributed: NSAttributedString,
                           pageSize: CGSize,
                           firstPageTopInset: CGFloat = 0) -> [NSRange] {
        let width = max(40, pageSize.width)
        let height = max(40, pageSize.height)
        guard attributed.length > 0 else { return [] }
        let topInset = max(0, min(firstPageTopInset, height - 40))

        // 正文由 TextKit 2 渲染，分页也必须使用 TextKit 2，否则行高累计差异会导致
        // 页面底部内容被裁切（尤其标题样式放大行高后更明显）。
        let modern = textKit2Ranges(attributed, width: width, height: height, firstPageTopInset: topInset)
        if isValid(modern, length: attributed.length), !modern.isEmpty {
            return modern
        }
        // TextKit 2 结果异常时回退到 TextKit 1。
        let legacy = textKit1Ranges(attributed, width: width, height: height, firstPageTopInset: topInset)
        if isValid(legacy, length: attributed.length), !legacy.isEmpty {
            return legacy
        }
        return [NSRange(location: 0, length: attributed.length)]
    }

    private static func isValid(_ ranges: [NSRange], length: Int) -> Bool {
        guard !ranges.isEmpty else { return false }
        var previousEnd = 0
        for range in ranges {
            if range.location < previousEnd { return false }
            if NSMaxRange(range) > length { return false }
            if range.length == 0 { return false }
            previousEnd = NSMaxRange(range)
        }
        if let last = ranges.last, NSMaxRange(last) < length - 1 { return false }
        return true
    }

    private static func textKit2Ranges(_ attributed: NSAttributedString,
                                       width: CGFloat,
                                       height: CGFloat,
                                       firstPageTopInset: CGFloat) -> [NSRange] {
        guard attributed.length > 0 else { return [] }
        let contentStorage = NSTextContentStorage()
        contentStorage.attributedString = attributed
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)

        let container = NSTextContainer(size: CGSize(width: width, height: 10_000_000))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.textContainer = container
        layoutManager.usesFontLeading = true
        layoutManager.ensureLayout(for: contentStorage.documentRange)

        let documentStart = contentStorage.documentRange.location
        var breaks: [Int] = [0]
        // 从负的页面顶端开始计，等价于第一页的可用高度少了 firstPageTopInset。
        var pageTop: CGFloat = -firstPageTopInset

        // `.standard` 段按行返回相对整篇文档的绝对文本范围，避免行内相对偏移带来的断页错误。
        layoutManager.enumerateTextSegments(in: contentStorage.documentRange,
                                            type: .standard,
                                            options: []) { textRange, frame, _, _ in
            guard let textRange else { return true }
            let start = layoutManager.offset(from: documentStart, to: textRange.location)
            let end = layoutManager.offset(from: documentStart, to: textRange.endLocation)
            guard end > start else { return true }
            let top = frame.minY
            let bottom = frame.maxY
            if bottom - pageTop > height + 0.5,
               let lastBreak = breaks.last,
               start > lastBreak {
                breaks.append(start)
                pageTop = top
            }
            return true
        }

        var ranges: [NSRange] = []
        for (index, start) in breaks.enumerated() {
            let end = index + 1 < breaks.count ? breaks[index + 1] : attributed.length
            if end > start {
                ranges.append(NSRange(location: start, length: end - start))
            }
        }
        return ranges
    }

    private static func textKit1Ranges(_ attributed: NSAttributedString,
                                       width: CGFloat,
                                       height: CGFloat,
                                       firstPageTopInset: CGFloat) -> [NSRange] {
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        storage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var glyphIndex = 0
        var isFirstPage = true
        var guardCount = 0

        while glyphIndex < layoutManager.numberOfGlyphs && guardCount < 10_000 {
            guardCount += 1
            let pageHeight = isFirstPage ? max(40, height - firstPageTopInset) : height
            let size = CGSize(width: width, height: pageHeight)
            let container = NSTextContainer(size: size)
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = 0
            container.widthTracksTextView = false
            layoutManager.addTextContainer(container)

            let glyphRange = layoutManager.glyphRange(for: container)
            guard glyphRange.length > 0 else { break }
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let start = min(charRange.location, attributed.length)
            let end = min(NSMaxRange(charRange), attributed.length)
            if end > start {
                ranges.append(NSRange(location: start, length: end - start))
            }
            glyphIndex = NSMaxRange(glyphRange)
            isFirstPage = false
        }
        return ranges
    }

}
