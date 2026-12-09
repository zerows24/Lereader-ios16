import Foundation
import Combine

/// 全局搜索页的展示状态。
///
/// 只负责「这一次搜索」的生命周期：请求代次、增量结果、取消、精确过滤投影。
/// 真正的搜索执行（候选筛选、限流、单源失败分类）全部交给 M15-B 的
/// `MultiSourceSearchEngine`，这里不复制任何书源规则逻辑。
@MainActor
final class GlobalSearchViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case searching
        case finished
        case cancelled
    }

    // MARK: - 输入与范围

    @Published var keyword = ""
    @Published var exactSearch = false
    @Published var scope: SearchScope = .allEnabled

    // MARK: - 结果

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [RemoteSearchSourceResult] = []
    /// 未过滤的原始结果。精确搜索只在这份数据上做投影，不重新发请求。
    @Published private(set) var rawHits: [RemoteSearchHit] = []
    @Published private(set) var summary: MultiSourceSearchSummary?
    @Published private(set) var totalCount = 0
    @Published private(set) var completedCount = 0
    /// 当前结果对应的关键词。输入框内容可能已经被用户改过，过滤必须按它来。
    @Published private(set) var appliedKeyword = ""

    private var task: Task<Void, Never>?
    /// 每次搜索自增；旧任务晚到的回调一律丢弃，避免旧结果覆盖新搜索。
    private var generation = 0
    /// 本轮请求实际使用的范围，用于「同词同范围重复提交」去重。
    private var runningScope: SearchScope = .allEnabled

    private let searcher: MultiSourceSearchEngine.Searcher
    private let maxConcurrent: @Sendable () -> Int

    init(searcher: @escaping MultiSourceSearchEngine.Searcher = { source, keyword in
            try await BookSourceService.shared.search(keyword: keyword, source: source)
        },
         maxConcurrent: @escaping @Sendable () -> Int = { BookSourceRuntime.shared.concurrentThreads }) {
        self.searcher = searcher
        self.maxConcurrent = maxConcurrent
    }

    // MARK: - 展示投影

    /// 列表真正要显示的条目。
    ///
    /// 精确搜索只做本地重投影：结果里本来就带着原始书名与作者，
    /// 所以开关切换是即时的，不需要也不应该重新请求网络。
    var hits: [RemoteSearchHit] {
        guard exactSearch else { return rawHits }
        return ExactMatchPolicy.filter(rawHits, keyword: appliedKeyword)
    }

    /// 被精确搜索过滤掉的条数，用于告诉用户「不是没搜到，是过滤掉了」。
    var hiddenByExactCount: Int { max(0, rawHits.count - hits.count) }

    var failedResults: [RemoteSearchSourceResult] {
        results.filter { !$0.isSuccess }
    }

    var trimmedKeyword: String { keyword.trimmed }

    var canSearch: Bool { !trimmedKeyword.isEmpty }

    var isSearching: Bool { phase == .searching }

    // MARK: - 动作

    /// 发起搜索。`sources` 由调用方按搜索范围解析好后传入（已启用、可搜索）。
    func search(sources: [BookSource]) {
        let trimmed = keyword.trimmed
        guard !trimmed.isEmpty else { return }
        let candidates = MultiSourceSearchEngine.candidates(from: sources)
        guard !candidates.isEmpty else { return }

        // 连点按钮 / 键盘与按钮同时触发：同词同范围的重复提交直接忽略。
        // 换了关键词或范围则视为新请求，旧请求会被取消并作废。
        if phase == .searching, trimmed == appliedKeyword, scope == runningScope { return }

        task?.cancel()
        generation += 1
        let generation = self.generation
        runningScope = scope
        appliedKeyword = trimmed

        results = []
        rawHits = []
        summary = nil
        completedCount = 0
        totalCount = candidates.count
        phase = .searching

        task = Task { [weak self] in
            let summary = await MultiSourceSearchEngine.run(
                keyword: trimmed,
                sources: sources,
                limitPerSource: 30,
                maxConcurrent: maxConcurrent(),
                searcher: searcher,
                onSourceFinished: { [weak self] result in
                    await MainActor.run {
                        self?.apply(result, generation: generation)
                    }
                })
            await MainActor.run {
                self?.finish(summary, generation: generation)
            }
        }
    }

    /// 用户主动取消：停掉在途任务，保留已经返回的结果，状态停在「已取消」。
    func cancel() {
        guard phase == .searching else { return }
        task?.cancel()
        task = nil
        generation += 1
        phase = .cancelled
    }

    /// 清空输入时调用：结果与关键词必须一致，不能留着上一轮的结果配一个空输入框。
    func reset() {
        task?.cancel()
        task = nil
        generation += 1
        results = []
        rawHits = []
        summary = nil
        completedCount = 0
        totalCount = 0
        appliedKeyword = ""
        phase = .idle
    }

    // MARK: - 私有

    private func apply(_ result: RemoteSearchSourceResult, generation: Int) {
        guard generation == self.generation else { return }
        results.append(result)
        completedCount += 1
        rawHits = MultiSourceSearchEngine.hits(from: results)
    }

    private func finish(_ summary: MultiSourceSearchSummary, generation: Int) {
        guard generation == self.generation else { return }
        self.summary = summary
        // 以引擎汇总为准补齐（取消时可能还有书源未返回）。
        if results.count < summary.results.count {
            results = summary.results
        }
        rawHits = MultiSourceSearchEngine.hits(from: results)
        completedCount = min(totalCount, results.count)
        if phase != .cancelled {
            phase = .finished
        }
        task = nil
    }
}
