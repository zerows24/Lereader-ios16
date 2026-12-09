import Foundation
import Combine

/// 半屏换源的唯一状态源：详情页底部来源卡片和阅读器「更多 - 换源」共用。
///
/// 只做四件事：筛候选书源、复用 `MultiSourceSearchEngine` 并发搜索、维护结果行、
/// 记录用户选择与换源状态。换源本身由调用方注入（生产里是
/// `RemoteBookSourceSwitcher`，内部走 M16 的 prepare / commit），
/// 这里不碰章节匹配、进度迁移、缓存与回滚。
///
/// 本类型不依赖 SwiftData / SwiftUI，离线测试可以注入假搜索器、假目录加载器和假换源器。
@MainActor
final class RemoteBookSourceSearchViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case searching
        case completed
        case stopped
        case failed
        case switching
        case switchSucceeded
        case switchFailed
    }

    /// 一条结果只承载两个展示字段：书源名称 + 最新章节名称。
    /// `hit` 是执行换源时交给 M16 的原始搜索结果，不参与展示。
    struct Row: Identifiable, Equatable {
        let id: String
        let sourceURL: String
        let sourceName: String
        let isCurrent: Bool
        let hit: RemoteSearchHit?
        var latestChapter: String?
        var chapterMissing: Bool

        var chapterText: String {
            if let latestChapter, !latestChapter.isEmpty { return latestChapter }
            return chapterMissing ? "暂无章节信息" : "读取中…"
        }
    }

    typealias Searcher = MultiSourceSearchEngine.Searcher
    typealias TocLoader = @Sendable (RemoteSearchHit, BookSource) async throws -> [String]

    // MARK: - 对外状态

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var rows: [Row] = []
    /// 参与本轮搜索的书源数（不含当前来源）。
    @Published private(set) var totalCount = 0
    /// 已完成的书源搜索数。
    @Published private(set) var completedCount = 0
    /// 已找到的同书结果数（不含「当前」那一行）。
    @Published private(set) var foundCount = 0
    @Published private(set) var failureText: String?
    @Published private(set) var switchedSourceName: String?
    @Published private(set) var switchedChapterCount = 0
    @Published private(set) var switchingRowID: String?

    // MARK: - 输入

    let bookTitle: String
    let author: String
    let currentSourceURL: String
    let currentSourceName: String
    private let currentLatestChapter: String?

    private let searcher: Searcher
    private let tocLoader: TocLoader
    private let maxConcurrent: @Sendable () -> Int

    // MARK: - 内部

    private var searchTask: Task<Void, Never>?
    private var tocTasks: [String: Task<Void, Never>] = [:]
    private var sourcesByURL: [String: BookSource] = [:]
    private var seen = Set<String>()
    /// 每次搜索自增：旧任务晚到的回调一律丢弃，避免旧结果污染新一轮。
    private var generation = 0

    init(bookTitle: String,
         author: String,
         currentSourceURL: String,
         currentSourceName: String,
         currentLatestChapter: String? = nil,
         searcher: @escaping Searcher = { source, keyword in
             try await BookSourceService.shared.search(keyword: keyword, source: source)
         },
         tocLoader: @escaping TocLoader = { hit, source in
             let detail = try await BookSourceService.shared.detail(for: hit.book, source: source)
             return detail.chapters.map(\.name)
         },
         maxConcurrent: @escaping @Sendable () -> Int = { BookSourceRuntime.shared.concurrentThreads }) {
        self.bookTitle = bookTitle
        self.author = author
        self.currentSourceURL = currentSourceURL
        self.currentSourceName = currentSourceName
        self.currentLatestChapter = currentLatestChapter
        self.searcher = searcher
        self.tocLoader = tocLoader
        self.maxConcurrent = maxConcurrent
    }

    var isSearching: Bool { phase == .searching }
    var isSwitching: Bool { phase == .switching }

    var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(completedCount) / Double(totalCount), 0), 1)
    }

    var statusText: String {
        switch phase {
        case .idle:
            return "准备搜索…"
        case .searching:
            return "已找到 \(foundCount) 个，搜索中…"
        case .completed:
            return foundCount == 0 ? "没有找到匹配的书源" : "搜索完成，共 \(foundCount) 个结果"
        case .stopped:
            return "已停止搜索，保留 \(foundCount) 个结果"
        case .failed:
            return failureText ?? "搜索失败"
        case .switching:
            return "正在切换书源…"
        case .switchSucceeded:
            return "已切换到 \(switchedSourceName ?? "新书源")（\(switchedChapterCount) 章）"
        case .switchFailed:
            return failureText ?? "换源失败，已保留原书源"
        }
    }

    var isFailure: Bool {
        switch phase {
        case .failed, .switchFailed: return true
        default: return false
        }
    }

    /// 当前来源放在列表第一行，只做标识，不做换源目标。
    var currentRow: Row? {
        guard !currentSourceURL.isEmpty else { return nil }
        let chapter = currentLatestChapter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Row(id: "current#\(currentSourceURL)",
                   sourceURL: currentSourceURL,
                   sourceName: currentSourceName.isEmpty ? "当前书源" : currentSourceName,
                   isCurrent: true,
                   hit: nil,
                   latestChapter: chapter.isEmpty ? nil : chapter,
                   chapterMissing: chapter.isEmpty)
    }

    // MARK: - 搜索

    /// Sheet 首次出现时调用；重复调用不会重复发起请求。
    func begin(sources: [BookSource]) {
        guard phase == .idle else { return }
        restart(sources: sources)
    }

    /// 「重新搜索」：清掉本轮结果与进度后重新来一轮，不改当前书源与阅读进度。
    func restart(sources: [BookSource]) {
        searchTask?.cancel()
        searchTask = nil
        cancelChapterTasks()
        generation += 1
        let generation = self.generation

        failureText = nil
        switchedSourceName = nil
        switchedChapterCount = 0
        switchingRowID = nil
        seen.removeAll()
        sourcesByURL.removeAll()
        completedCount = 0
        foundCount = 0
        totalCount = 0
        rows = currentRow.map { [$0] } ?? []

        let candidates = sources.filter {
            RemoteSourceMatchPolicy.isSelectableSource(url: $0.sourceURL,
                                                       currentURL: currentSourceURL,
                                                       enabled: $0.enabled,
                                                       searchable: BookSourceMaintenance.canSearch($0))
        }
        for source in candidates { sourcesByURL[source.sourceURL] = source }
        totalCount = candidates.count

        guard !candidates.isEmpty else {
            phase = .failed
            failureText = "没有其他可用书源，已保留原书源"
            return
        }

        phase = .searching
        let keyword = bookTitle
        let limit = maxConcurrent()
        let searcher = self.searcher
        searchTask = Task { [weak self] in
            let summary = await MultiSourceSearchEngine.run(
                keyword: keyword,
                sources: candidates,
                limitPerSource: 10,
                maxConcurrent: limit,
                searcher: searcher,
                onSourceFinished: { result in
                    await MainActor.run {
                        self?.apply(result, generation: generation)
                    }
                })
            await MainActor.run {
                self?.finish(summary, generation: generation)
            }
        }
    }

    /// 「停止」：取消未完成的书源搜索，保留已经拿到的结果。
    func stop() {
        guard phase == .searching || phase == .idle else { return }
        searchTask?.cancel()
        searchTask = nil
        cancelChapterTasks()
        if phase == .searching { phase = .stopped }
    }

    /// Sheet 关闭：取消搜索与目录请求，后续回调因代次不符被丢弃。
    func cancelAll() {
        searchTask?.cancel()
        searchTask = nil
        cancelChapterTasks()
        generation += 1
        if phase == .searching { phase = .stopped }
    }

    // MARK: - 换源

    /// 用户点击某条结果。`switcher` 返回目标目录章节数；抛错即视为失败，保留原书源。
    func select(_ row: Row,
                switcher: @escaping @MainActor (RemoteSearchHit, BookSource) async throws -> Int) async {
        guard !row.isCurrent,
              let hit = row.hit,
              let source = sourcesByURL[hit.sourceURL],
              phase != .switching else { return }
        switchingRowID = row.id
        phase = .switching
        failureText = nil
        do {
            let count = try await switcher(hit, source)
            switchedSourceName = source.name
            switchedChapterCount = count
            phase = .switchSucceeded
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failureText = "换源失败，已保留原书源：\(text)"
            phase = .switchFailed
        }
        switchingRowID = nil
    }

    // MARK: - 逐书源结果

    private func apply(_ result: RemoteSearchSourceResult, generation: Int) {
        guard generation == self.generation else { return }
        completedCount += 1
        guard result.isSuccess else { return }

        for book in result.hits {
            guard RemoteSourceMatchPolicy.sameBook(title: bookTitle,
                                                   author: author,
                                                   otherTitle: book.name,
                                                   otherAuthor: book.author) else { continue }
            // 同一书源 + 同一本书只留一条；不同书源的同名书各自成行。
            let key = "\(result.sourceURL)|\(RemoteSourceMatchPolicy.normalizeTitle(book.name))|\(RemoteSourceMatchPolicy.normalizeAuthor(book.author))"
            guard seen.insert(key).inserted else { continue }

            let hit = RemoteSearchHit(book: book,
                                      sourceID: result.sourceID,
                                      sourceURL: result.sourceURL,
                                      sourceName: result.sourceName)
            let chapter = book.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
            let row = Row(id: hit.id,
                          sourceURL: result.sourceURL,
                          sourceName: result.sourceName,
                          isCurrent: false,
                          hit: hit,
                          latestChapter: chapter.isEmpty ? nil : chapter,
                          chapterMissing: false)
            rows.append(row)
            foundCount += 1

            // 搜索页没带最新章时才去拉一次目录，只取标题，不加载正文。
            if row.latestChapter == nil {
                loadLatestChapter(for: hit, rowID: hit.id, generation: generation)
            }
        }
    }

    private func loadLatestChapter(for hit: RemoteSearchHit, rowID: String, generation: Int) {
        guard let source = sourcesByURL[hit.sourceURL] else {
            markChapterMissing(rowID: rowID, generation: generation)
            return
        }
        tocTasks[rowID]?.cancel()
        let loader = tocLoader
        tocTasks[rowID] = Task { [weak self] in
            let titles = (try? await loader(hit, source)) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.applyChapter(titles, rowID: rowID, generation: generation)
            }
        }
    }

    private func applyChapter(_ titles: [String], rowID: String, generation: Int) {
        guard generation == self.generation else { return }
        tocTasks[rowID] = nil
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        let latest = titles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
        if let latest {
            rows[index].latestChapter = latest
            rows[index].chapterMissing = false
        } else {
            rows[index].chapterMissing = true
        }
    }

    private func markChapterMissing(rowID: String, generation: Int) {
        guard generation == self.generation,
              let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        rows[index].chapterMissing = true
    }

    private func finish(_ summary: MultiSourceSearchSummary, generation: Int) {
        guard generation == self.generation else { return }
        searchTask = nil
        guard phase == .searching else { return }
        if summary.cancelled == 0 {
            completedCount = totalCount
            phase = .completed
        } else {
            phase = .stopped
        }
    }

    private func cancelChapterTasks() {
        for task in tocTasks.values { task.cancel() }
        tocTasks.removeAll()
    }
}
