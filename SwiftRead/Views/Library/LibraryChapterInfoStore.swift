import Foundation

/// 书架列表视图的章节信息缓存：每本书只解析一次目录，滚动时不再重复读取 EPUB。
@MainActor
final class LibraryChapterInfoStore: ObservableObject {
    struct Info: Equatable {
        /// 完整章节标题列表，索引与 Book.lastReadChapter 对应。
        let titles: [String]
        let lastTitle: String?
    }

    @Published private(set) var infos: [UUID: Info] = [:]
    @Published private(set) var loading: Set<UUID> = []
    private var failed: Set<UUID> = []

    func info(for id: UUID) -> Info? { infos[id] }
    func isLoading(_ id: UUID) -> Bool { loading.contains(id) }
    func hasFailed(_ id: UUID) -> Bool { failed.contains(id) }

    /// 只在首次出现时解析一次；失败也会记录，避免滚动时反复尝试。
    func load(for book: Book) {
        let id = book.id
        guard infos[id] == nil, !loading.contains(id), !failed.contains(id) else { return }
        loading.insert(id)
        Task { @MainActor in
            defer { loading.remove(id) }
            // 远程书籍的目录要联网（可能有上万章），书架滚动时绝不触发；
            // 章数用上次打开阅读器时记录的 remoteChapterCount。
            if book.isRemote {
                failed.insert(id)
                return
            }
            // TXT 只读已落盘的索引，不在书架列表里触发大文件重新解析。
            if book.format == .txt {
                guard let index = TXTIndexStore.load(bookID: id),
                      index.version == TXTIndexer.indexVersion,
                      !index.chapters.isEmpty else {
                    failed.insert(id)
                    return
                }
                let titles = index.chapters.map(\.title)
                let lastTitle = index.chapters.last(where: { !$0.isContinuation })?.title
                    ?? index.chapters.last?.title
                infos[id] = Info(titles: titles, lastTitle: lastTitle)
                return
            }
            do {
                let document = try await BookDocumentFactory.makeDocument(for: book)
                let chapters = document.chapters
                let lastTitle = chapters.last(where: { !$0.isContinuation })?.title
                    ?? chapters.last?.title
                infos[id] = Info(titles: chapters.map(\.title), lastTitle: lastTitle)
            } catch {
                failed.insert(id)
            }
        }
    }

    func clear() {
        infos.removeAll()
        loading.removeAll()
        failed.removeAll()
    }
}
