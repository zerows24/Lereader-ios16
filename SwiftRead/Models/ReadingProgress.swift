import Foundation

/// 某本书的阅读进度记录，每本书最多一条。
final class ReadingProgress: Codable {
    var bookID: UUID
    var chapterIndex: Int
    var pageIndex: Int
    var scrollOffset: Double
    var progress: Double
    var characterOffset: Int
    var lastUpdated: Date

    init(bookID: UUID,
         chapterIndex: Int = 0,
         pageIndex: Int = 0,
         scrollOffset: Double = 0,
         progress: Double = 0,
         characterOffset: Int = 0) {
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.scrollOffset = scrollOffset
        self.progress = progress
        self.characterOffset = characterOffset
        self.lastUpdated = Date()
    }
}

final class Bookmark: Identifiable, Codable {
    var id: UUID
    var bookID: UUID
    var chapterIndex: Int
    var pageIndex: Int
    var location: Int
    var chapterTitle: String
    var previewText: String
    var note: String
    var createdAt: Date

    init(bookID: UUID,
         chapterIndex: Int,
         pageIndex: Int,
         location: Int,
         chapterTitle: String,
         previewText: String,
         note: String = "") {
        self.id = UUID()
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.location = location
        self.chapterTitle = chapterTitle
        self.previewText = previewText
        self.note = note
        self.createdAt = Date()
    }
}

final class Highlight: Identifiable, Codable {
    var id: UUID
    var bookID: UUID
    var chapterIndex: Int
    var location: Int
    var length: Int
    var text: String
    var colorHex: String
    var note: String
    var createdAt: Date

    init(bookID: UUID,
         chapterIndex: Int,
         location: Int,
         length: Int,
         text: String,
         colorHex: String,
         note: String = "") {
        self.id = UUID()
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.location = location
        self.length = length
        self.text = text
        self.colorHex = colorHex
        self.note = note
        self.createdAt = Date()
    }

    var range: NSRange { NSRange(location: location, length: length) }
}

/// 全文搜索的一条命中结果。
struct SearchResult: Identifiable, Hashable {
    let id = UUID()
    let chapterIndex: Int
    let chapterTitle: String
    let location: Int
    let length: Int
    let snippet: String
    let matchText: String
}
