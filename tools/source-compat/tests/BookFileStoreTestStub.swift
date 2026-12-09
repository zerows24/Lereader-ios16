import Foundation

// 测试专用替身：真实 BookFileStore 依赖 UIKit，无法在 macOS 离线测试中编译。
// 这里只记录 deleteFiles 的调用（按 bookID），用于断言删除范围；
// 文件路径安全校验本身由 BookFilePathSafety.swift（UIKit 无关）单独测试。
@MainActor
enum BookFileStore {
    nonisolated(unsafe) static var deletedBookIDs: [UUID] = []

    static func deleteFiles(for book: Book) {
        deletedBookIDs.append(book.id)
    }

    static func reset() {
        deletedBookIDs = []
    }
}

// Book.swift 引用的阅读设置在 App 里依赖 UIKit；离线测试用空实现代替。
struct ReadingSettings: Codable, Equatable, Sendable {}
