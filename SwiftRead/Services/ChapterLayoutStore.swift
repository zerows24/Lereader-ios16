import Foundation

/// 章节分页缓存：把「书籍 + 排版指纹」下的分页范围持久化到磁盘。
///
/// 缓存键包含字体、字号、字重、行距、页边距、屏幕尺寸、章节标题开关与净化规则指纹，
/// 任一项变化都会命中新的键，绝不会用旧字体的分页结果渲染新字体。
/// 只有当一章的分页结果成功写入磁盘后，才会被标记为 `completed`。
enum ChapterLayoutStore {
    private struct Payload: Codable {
        var signature: String
        /// chapterIndex -> [[location, length], ...]
        var chapters: [String: [[Int]]]
    }

    private static let queue = DispatchQueue(label: "swiftread.chapterlayout", qos: .utility)
    /// 内存镜像，避免每次取分页都读盘。
    private static var cache: [UUID: (signature: String, chapters: [Int: [NSRange]])] = [:]
    private static let lock = NSLock()
    /// 单本最多缓存的章节数。
    private static let maxCachedChapters = 40

    private static func url(for bookID: UUID) -> URL {
        AppPaths.library.appendingPathComponent("\(bookID.uuidString).pages.json")
    }

    /// 读取某本书在当前排版指纹下的全部分页缓存。
    static func chapters(bookID: UUID, signature: String) -> [Int: [NSRange]] {
        lock.lock()
        if let cached = cache[bookID], cached.signature == signature {
            lock.unlock()
            return cached.chapters
        }
        lock.unlock()

        guard let data = try? Data(contentsOf: url(for: bookID)),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.signature == signature else {
            return [:]
        }
        var ranges: [Int: [NSRange]] = [:]
        for (key, value) in payload.chapters {
            guard let chapter = Int(key), !value.isEmpty else { continue }
            ranges[chapter] = value.compactMap { pair in
                guard pair.count == 2, pair[1] > 0 else { return nil }
                return NSRange(location: pair[0], length: pair[1])
            }
        }
        lock.lock()
        cache[bookID] = (signature, ranges)
        lock.unlock()
        return ranges
    }

    /// 记录某一章排版完成。只有真正落盘后才返回，调用方据此标记 completed。
    @discardableResult
    static func save(bookID: UUID, signature: String, chapter: Int, ranges: [NSRange]) -> Bool {
        guard !ranges.isEmpty else { return false }

        lock.lock()
        var entry = cache[bookID]
        if entry?.signature != signature {
            entry = (signature, [:])
        }
        entry?.chapters[chapter] = ranges
        // 只保留距离当前章节最近的若干章，避免缓存随阅读无限膨胀。
        if let chapters = entry?.chapters, chapters.count > maxCachedChapters {
            let kept = chapters.keys
                .sorted { abs($0 - chapter) < abs($1 - chapter) }
                .prefix(maxCachedChapters)
            entry?.chapters = chapters.filter { kept.contains($0.key) }
        }
        cache[bookID] = entry
        let snapshot = entry?.chapters ?? [:]
        lock.unlock()

        var serialized: [String: [[Int]]] = [:]
        for (key, value) in snapshot {
            serialized[String(key)] = value.map { [$0.location, $0.length] }
        }
        let payload = Payload(signature: signature, chapters: serialized)
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        do {
            try data.write(to: url(for: bookID), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 排版指纹变化时整本失效，避免不同字体/字号的分页结果混用。
    static func invalidateAll(bookID: UUID) {
        lock.lock()
        cache[bookID] = nil
        lock.unlock()
        queue.async {
            try? FileManager.default.removeItem(at: url(for: bookID))
        }
    }

    static func remove(bookID: UUID) {
        lock.lock()
        cache[bookID] = nil
        lock.unlock()
        queue.async {
            try? FileManager.default.removeItem(at: url(for: bookID))
        }
    }
}
