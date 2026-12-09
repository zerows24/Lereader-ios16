import Foundation
import Combine

/// 换源流程的状态机：选书源 → 搜索 → 比较 → 提交 → 完成。
///
/// 匹配算法与事务提交都在服务层，这里只负责流程、取消与竞态防护。
@MainActor
final class RemoteSourceSwitchViewModel: ObservableObject {
    enum Step: Int {
        case source
        case search
        case compare
        case done
    }

    enum SearchPhase: Equatable {
        case idle
        case searching
        case finished
        case cancelled
    }

    struct SuccessInfo {
        var sourceName: String
        var chapterCount: Int
        var matchKind: ChapterMatchKind
        var chapterTitle: String
        var chapterNumber: Int
        var preservedOffset: Int
        var estimatedProgress: Double
    }

    let book: Book
    let origin: SourceSwitchOrigin
    private let oldLink: RemoteBookLink
    private let searcher: MultiSourceSearchEngine.Searcher

    @Published private(set) var step: Step = .source
    @Published var keyword: String
    @Published private(set) var sources: [BookSource] = []
    @Published private(set) var selectedSource: BookSource?
    @Published private(set) var searchPhase: SearchPhase = .idle
    @Published private(set) var hits: [RemoteSearchHit] = []
    @Published private(set) var searchCompleted = 0
    @Published private(set) var plan: RemoteSourceSwitchPlan?
    @Published private(set) var isPreparing = false
    @Published private(set) var isCommitting = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var success: SuccessInfo?

    private var searchTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var prepareGeneration = 0

    init(book: Book,
         link: RemoteBookLink,
         searcher: @escaping MultiSourceSearchEngine.Searcher = { source, keyword in
             try await BookSourceService.shared.search(keyword: keyword, source: source)
         }) {
        self.book = book
        self.oldLink = link
        self.searcher = searcher
        self.keyword = link.bookName
        self.origin = SourceSwitchOrigin(link: link,
                                         chapterKey: book.remoteChapterKey,
                                         chapterIndex: book.lastReadChapter,
                                         chapterCount: book.remoteChapterCount,
                                         characterOffset: book.lastReadCharOffset)
        refreshSources()
    }

    // MARK: - 候选

    /// 目标书源：已启用、文本书源、有搜索规则，且不是当前来源。
    func refreshSources() {
        sources = RemoteSourceSwitchService.candidateSources(all: BookSourceStore.shared.sources,
                                                             excludingSourceURL: origin.sourceURL)
    }

    var currentSourceName: String {
        if let live = BookSourceStore.shared.sources.first(where: { $0.sourceURL == origin.sourceURL }) {
            return live.name
        }
        return origin.sourceName
    }

    var currentSourceMissing: Bool {
        !BookSourceStore.shared.sources.contains { $0.sourceURL == origin.sourceURL }
    }

    var canConfirm: Bool {
        plan?.match.targetIndex != nil && !isCommitting
    }

    // MARK: - 搜索

    func select(source: BookSource) {
        selectedSource = source
        step = .search
        searchPhase = .idle
        hits = []
        searchCompleted = 0
        errorMessage = nil
        plan = nil
        keyword = origin.bookTitle
        search()
    }

    func search() {
        guard let source = selectedSource else { return }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入书名或作者。"
            return
        }
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        searchPhase = .searching
        hits = []
        searchCompleted = 0
        errorMessage = nil
        plan = nil

        // 只搜当前选定的目标书源，不再扇出到全部书源。
        searchTask = Task { [weak self] in
            guard let self else { return }
            let summary = await MultiSourceSearchEngine.run(
                keyword: trimmed,
                sources: [source],
                limitPerSource: 50,
                maxConcurrent: 1,
                searcher: searcher)
            guard generation == self.searchGeneration else { return }
            self.hits = MultiSourceSearchEngine.hits(from: summary.results)
            self.searchCompleted = summary.results.count
            if let failure = summary.results.first(where: { !$0.isSuccess })?.failure {
                self.searchPhase = failure == .cancelled ? .cancelled : .finished
                if failure != .empty {
                    self.errorMessage = "搜索失败：\(failure.label)"
                }
            } else {
                self.searchPhase = summary.cancelled > 0 ? .cancelled : .finished
            }
            self.searchTask = nil
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        if searchPhase == .searching { searchPhase = .cancelled }
    }

    // MARK: - 准备（详情 + 目录 + 匹配）

    func choose(_ hit: RemoteSearchHit) {
        guard let source = selectedSource else { return }
        prepareTask?.cancel()
        prepareGeneration += 1
        let generation = prepareGeneration
        isPreparing = true
        errorMessage = nil
        plan = nil
        step = .compare

        prepareTask = Task { [weak self] in
            guard let self else { return }
            let origin = self.origin
            do {
                let plan = try await RemoteSourceSwitchService.prepare(origin: origin,
                                                                      book: hit.book,
                                                                      targetSource: source)
                guard generation == self.prepareGeneration else { return }
                self.plan = plan
                self.isPreparing = false
                self.prepareTask = nil
            } catch {
                guard generation == self.prepareGeneration else { return }
                self.isPreparing = false
                self.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.step = .search
                self.prepareTask = nil
            }
        }
    }

    /// 手动选章 / 从第一章开始。
    func selectChapter(index: Int, reason: String) {
        guard let plan else { return }
        self.plan = RemoteSourceSwitchService.applyManualSelection(plan, index: index, reason: reason)
        errorMessage = nil
    }

    func restartFromFirstChapter() {
        selectChapter(index: 0, reason: "用户选择从第一章开始")
    }

    func cancelPreparation() {
        prepareTask?.cancel()
        prepareTask = nil
        isPreparing = false
    }

    // MARK: - 提交

    func commit() {
        guard let plan, !isCommitting, plan.match.targetIndex != nil else { return }
        isCommitting = true
        errorMessage = nil
        // 同步执行：这里只更新几个字段，不会卡主线程。
        do {
            try RemoteSourceSwitchCoordinator.commit(plan: plan, book: book,
                                                     oldLink: oldLink)
            success = SuccessInfo(sourceName: plan.targetSourceName,
                                  chapterCount: plan.targetChapterCount,
                                  matchKind: plan.match.kind,
                                  chapterTitle: plan.match.targetTitle,
                                  chapterNumber: (plan.match.targetIndex ?? 0) + 1,
                                  preservedOffset: plan.preservedOffset,
                                  estimatedProgress: plan.estimatedProgress)
            step = .done
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isCommitting = false
    }

    func backToSources() {
        cancelAll()
        selectedSource = nil
        plan = nil
        errorMessage = nil
        step = .source
    }

    // MARK: - 退出

    func cancelAll() {
        searchTask?.cancel()
        prepareTask?.cancel()
        searchGeneration += 1
        prepareGeneration += 1
        searchTask = nil
        prepareTask = nil
    }
}
