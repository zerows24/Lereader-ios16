import Foundation

/// 提供给页面渲染的一页内容。
struct RenderedPage {
    let chapterIndex: Int
    let chapterTitle: String
    let pageIndex: Int
    let pageCountInChapter: Int
    let attributed: NSAttributedString
    let charOffset: Int
    let version: String

    var key: ReaderPageKey { ReaderPageKey(chapter: chapterIndex, page: pageIndex) }
}

struct ReaderPageKey: Hashable, Codable {
    var chapter: Int
    var page: Int
}

/// 阅读位置（跨分页与滚动模式统一使用）。
struct ReadingLocation: Equatable {
    var chapterIndex: Int
    var pageIndex: Int
    var characterOffset: Int
    var scrollRatio: Double

    static let start = ReadingLocation(chapterIndex: 0, pageIndex: 0, characterOffset: 0, scrollRatio: 0)
}
