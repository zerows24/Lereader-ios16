import Foundation
import Combine

/// 多书源搜索的展示状态。
///
/// 与视图分开：取消、竞态、增量结果这些行为都能离线测试，
/// 不需要真的发起网络请求。
@MainActor
final class MultiSourceSearchViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case searching
        case finished
        case cancelled
    }

    struct SourceGroup: Identifiable {
        let sourceURL: String
        let sourceName: String
        let hits: [RemoteSearchHit]
        var id: String { sourceURL }
    }

    @Published var keyword = ""
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [RemoteSearchSourceResult] = []
    @Published private(set) var hits: [RemoteSearchHit] = []
    @Published private(set) var summary: MultiSourceSearchSummary?
    @Published private(set) var totalCount = 0
    @Published private(set) var completedCount = 0

    private var task: Task<Void, Never>?
    /// 每次搜索自增；旧任务晚到的回调一律丢弃，避免旧结果覆盖新搜索。
    private var generation = 0

    private let searcher: MultiSourceSearchEngine.Searcher
    private let maxConcurrent: @Sendable () -> Int

    /// 默认走真实 `BookSourceService`；测试可注入假搜索器与固定并发数。
    init(searcher: @escaping MultiSourceSearchEngine.Searcher = { source, keyword in
            try await BookSourceService.shared.search(keyword: keyword, source: source)
        },
         maxConcurrent: @escaping @Sendable () -> Int = { BookSourceRuntime.shared.concurrentThreads }) {
        self.searcher = searcher
        self.maxConcurrent = maxConcurrent
    }

    var failedResults: [RemoteSearchSourceResult] {
        results.filter { !$0.isSuccess }
    }

    /// 按书源分组展示，保证不同来源的同名书各自成行。
    var sourceGroups: [SourceGroup] {
        let grouped = Dictionary(grouping: hits, by: \.sourceURL)
        return results.compactMap { result -> SourceGroup? in
            guard result.isSuccess, let items = grouped[result.sourceURL], !items.isEmpty else { return nil }
            return SourceGroup(sourceURL: result.sourceURL, sourceName: result.sourceName, hits: items)
        }
    }

    func source(for hit: RemoteSearchHit) -> BookSource? {
        let sources = BookSourceStore.shared.sources
        if let byID = sources.first(where: { $0.id == hit.sourceID }), byID.sourceURL == hit.sourceURL {
            return byID
        }
        return sources.first { $0.sourceURL == hit.sourceURL }
    }

    func search(sources: [BookSource]) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !MultiSourceSearchEngine.candidates(from: sources).isEmpty else { return }
        task?.cancel()
        generation += 1
        let generation = self.generation

        results = []
        hits = []
        summary = nil
        completedCount = 0
        totalCount = MultiSourceSearchEngine.candidates(from: sources).count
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

    func cancel() {
        task?.cancel()
        task = nil
        if phase == .searching { phase = .cancelled }
    }

    private func apply(_ result: RemoteSearchSourceResult, generation: Int) {
        guard generation == self.generation else { return }
        results.append(result)
        completedCount += 1
        hits = MultiSourceSearchEngine.hits(from: results)
    }

    private func finish(_ summary: MultiSourceSearchSummary, generation: Int) {
        guard generation == self.generation else { return }
        self.summary = summary
        // 以引擎汇总为准补齐（取消时可能还有书源未返回）。
        if results.count < summary.results.count {
            results = summary.results
        }
        hits = MultiSourceSearchEngine.hits(from: results)
        completedCount = min(totalCount, results.count)
        phase = summary.cancelled > 0 && phase == .cancelled ? .cancelled : .finished
        task = nil
    }
}
