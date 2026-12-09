import Foundation
import Combine
import UIKit

/// 纯本地数据仓，替代 SwiftData（SwiftData 仅 iOS 17 起可用）。
///
/// 数据规模很小：书籍记录、阅读进度、书签、笔记、替换规则各一份数组，
/// 因此直接以 JSON 文件存放在 Application Support/Data 下，不引入数据库。
/// 内部读写都在递归锁与串行队列里完成，任意线程都可以安全调用；
/// 变更通知统一派发到主线程，供 SwiftUI 刷新。
final class AppStore: ObservableObject {
    static let shared = AppStore()

    // MARK: - 内部状态

    private let lock = NSRecursiveLock()
    private let ioQueue = DispatchQueue(label: "com.swiftread.appstore.io", qos: .utility)

    private var _books: [Book] = []
    private var _progresses: [ReadingProgress] = []
    private var _bookmarks: [Bookmark] = []
    private var _highlights: [Highlight] = []
    private var _rules: [ReplacementRule] = []

    private var pendingData: [String: Data] = [:]
    private var flushScheduled = false
    private var batchDepth = 0
    private var lifecycleObservers: [NSObjectProtocol] = []

    private enum FileName {
        static let books = "Books.json"
        static let progresses = "Progresses.json"
        static let bookmarks = "Bookmarks.json"
        static let highlights = "Highlights.json"
        static let rules = "Rules.json"
    }

    private static var dataDirectory: URL {
        AppPaths.applicationSupport.appendingPathComponent("Data", isDirectory: true)
    }

    // MARK: - 生命周期

    private init() {
        AppPaths.ensure(Self.dataDirectory)
        load()
        registerLifecycleObservers()
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        let handler: (Notification) -> Void = { [weak self] _ in
            self?.flush()
        }
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                    object: nil,
                                                    queue: .main,
                                                    using: handler))
        lifecycleObservers.append(center.addObserver(forName: UIApplication.willTerminateNotification,
                                                    object: nil,
                                                    queue: .main,
                                                    using: handler))
    }

    // MARK: - 读取

    var books: [Book] { withLock { _books } }
    var progresses: [ReadingProgress] { withLock { _progresses } }
    var bookmarks: [Bookmark] { withLock { _bookmarks } }
    var highlights: [Highlight] { withLock { _highlights } }
    var rules: [ReplacementRule] { withLock { _rules } }

    /// 书架默认排序：最近添加在前。
    var booksByRecentlyAdded: [Book] {
        books.sorted { $0.addedDate > $1.addedDate }
    }

    /// 书签默认排序：最新在前。
    var bookmarksByNewest: [Bookmark] {
        bookmarks.sorted { $0.createdAt > $1.createdAt }
    }

    /// 笔记默认排序：最新在前。
    var highlightsByNewest: [Highlight] {
        highlights.sorted { $0.createdAt > $1.createdAt }
    }

    func book(id: UUID) -> Book? {
        withLock { _books.first { $0.id == id } }
    }

    func books(where predicate: (Book) -> Bool) -> [Book] {
        withLock { _books.filter(predicate) }
    }

    func bookmarks(where predicate: (Bookmark) -> Bool) -> [Bookmark] {
        withLock { _bookmarks.filter(predicate) }
    }

    func highlights(where predicate: (Highlight) -> Bool) -> [Highlight] {
        withLock { _highlights.filter(predicate) }
    }

    func rules(where predicate: (ReplacementRule) -> Bool) -> [ReplacementRule] {
        withLock { _rules.filter(predicate) }
    }

    func progress(for bookID: UUID) -> ReadingProgress? {
        withLock { _progresses.first { $0.bookID == bookID } }
    }

    // MARK: - 写入

    func insert(_ book: Book) {
        modify { storage in
            if !storage.books.contains(where: { $0.id == book.id }) {
                storage.books.append(book)
            }
        }
        save()
    }

    func insert(_ record: ReadingProgress) {
        modify { storage in
            if let index = storage.progresses.firstIndex(where: { $0.bookID == record.bookID }) {
                storage.progresses[index] = record
            } else {
                storage.progresses.append(record)
            }
        }
        save()
    }

    func insert(_ bookmark: Bookmark) {
        modify { storage in
            if !storage.bookmarks.contains(where: { $0.id == bookmark.id }) {
                storage.bookmarks.append(bookmark)
            }
        }
        save()
    }

    func insert(_ highlight: Highlight) {
        modify { storage in
            if !storage.highlights.contains(where: { $0.id == highlight.id }) {
                storage.highlights.append(highlight)
            }
        }
        save()
    }

    func insert(_ rule: ReplacementRule) {
        modify { storage in
            if !storage.rules.contains(where: { $0.id == rule.id }) {
                storage.rules.append(rule)
            }
        }
        save()
    }

    func delete(_ book: Book) {
        modify { storage in storage.books.removeAll { $0.id == book.id } }
        save()
    }

    func delete(_ record: ReadingProgress) {
        modify { storage in storage.progresses.removeAll { $0.bookID == record.bookID } }
        save()
    }

    func delete(_ bookmark: Bookmark) {
        modify { storage in storage.bookmarks.removeAll { $0.id == bookmark.id } }
        save()
    }

    func delete(_ highlight: Highlight) {
        modify { storage in storage.highlights.removeAll { $0.id == highlight.id } }
        save()
    }

    func delete(_ rule: ReplacementRule) {
        modify { storage in storage.rules.removeAll { $0.id == rule.id } }
        save()
    }

    /// 提交修改：刷新界面并排队落盘。
    ///
    /// 调用方通常是先原地修改了模型对象的属性再调用本方法，
    /// 因此这里显式发一次变更通知，让观察 AppStore 的视图重新取值。
    func save() {
        let shouldWrite = withLock { batchDepth == 0 }
        if shouldWrite {
            enqueueWrite(snapshotLocked())
        }
        notifyChanged()
    }

    /// 批量操作：期间的所有写入合并成一次落盘。
    func performBatch(_ body: () -> Void) {
        withLock { batchDepth += 1 }
        body()
        let finished = withLock { () -> Bool in
            batchDepth -= 1
            return batchDepth == 0
        }
        if finished { save() }
    }

    /// 立即把待写数据落盘（进入后台、退出前调用）。
    func flush() {
        ioQueue.async { [weak self] in
            self?.flushPending()
        }
    }

    // MARK: - 锁与快照

    @discardableResult
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private struct Storage {
        var books: [Book] = []
        var progresses: [ReadingProgress] = []
        var bookmarks: [Bookmark] = []
        var highlights: [Highlight] = []
        var rules: [ReplacementRule] = []
    }

    private func modify(_ body: (inout Storage) -> Void) {
        lock.lock()
        var storage = Storage(books: _books,
                              progresses: _progresses,
                              bookmarks: _bookmarks,
                              highlights: _highlights,
                              rules: _rules)
        body(&storage)
        _books = storage.books
        _progresses = storage.progresses
        _bookmarks = storage.bookmarks
        _highlights = storage.highlights
        _rules = storage.rules
        lock.unlock()
    }

    private func snapshotLocked() -> [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        let encoder = JSONEncoder()
        var payload: [String: Data] = [:]
        payload[FileName.books] = (try? encoder.encode(_books)) ?? Data("[]".utf8)
        payload[FileName.progresses] = (try? encoder.encode(_progresses)) ?? Data("[]".utf8)
        payload[FileName.bookmarks] = (try? encoder.encode(_bookmarks)) ?? Data("[]".utf8)
        payload[FileName.highlights] = (try? encoder.encode(_highlights)) ?? Data("[]".utf8)
        payload[FileName.rules] = (try? encoder.encode(_rules)) ?? Data("[]".utf8)
        return payload
    }

    // MARK: - 落盘

    private func enqueueWrite(_ payload: [String: Data]) {
        lock.lock()
        for (name, data) in payload {
            pendingData[name] = data
        }
        let needSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        guard needSchedule else { return }
        // 阅读翻页会高频触发保存，合并成一次写盘，避免频繁 IO。
        ioQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.flushPending()
        }
    }

    private func flushPending() {
        lock.lock()
        let payload = pendingData
        pendingData.removeAll()
        flushScheduled = false
        lock.unlock()
        guard !payload.isEmpty else { return }
        for (name, data) in payload {
            let url = Self.dataDirectory.appendingPathComponent(name)
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - 载入

    private func load() {
        _books = Self.decode([Book].self, fileName: FileName.books) ?? []
        _progresses = Self.decode([ReadingProgress].self, fileName: FileName.progresses) ?? []
        _bookmarks = Self.decode([Bookmark].self, fileName: FileName.bookmarks) ?? []
        _highlights = Self.decode([Highlight].self, fileName: FileName.highlights) ?? []
        _rules = Self.decode([ReplacementRule].self, fileName: FileName.rules) ?? []
    }

    private static func decode<T: Decodable>(_ type: T.Type, fileName: String) -> T? {
        let url = dataDirectory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // 文件损坏时保留一份备份，避免直接覆盖掉用户数据。
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: url, to: backup)
            return nil
        }
    }

    // MARK: - 通知

    private func notifyChanged() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
    }
}
