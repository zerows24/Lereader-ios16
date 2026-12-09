import Foundation
import Combine

/// 目录刷新的状态机：取目录 → 看差异 → 确认提交。
///
/// 业务流程、取消与竞态防护都在这里；差异算法与事务提交在服务层。
@MainActor
final class RemoteCatalogRefreshViewModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case failed
        case committed
    }

    /// 差异列表的筛选条件。
    enum Filter: String, CaseIterable, Identifiable {
        case changes
        case added
        case removed
        case renamed
        case reordered
        case uncertain
        case all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .changes: return "变动"
            case .added: return "新增"
            case .removed: return "删除"
            case .renamed: return "标题"
            case .reordered: return "顺序"
            case .uncertain: return "不确定"
            case .all: return "全部"
            }
        }
    }

    let book: Book
    let link: RemoteBookLink

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var plan: RemoteCatalogRefreshPlan?
    @Published private(set) var errorMessage: String?
    @Published private(set) var canForce = false
    @Published private(set) var isCommitting = false
    @Published private(set) var commitResult: RemoteCatalogCommitResult?
    @Published private(set) var commitError: String?
    @Published var filter: Filter = .changes
    @Published private(set) var showAllNotice = false

    private var task: Task<Void, Never>?
    private var generation = 0
    private var holdsGate = false

    /// 差异列表最多渲染多少行（松鹤这类书未变化项上万，全部展开没有意义）。
    static let rowLimit = 300

    init(book: Book, link: RemoteBookLink) {
        self.book = book
        self.link = link
    }

    // MARK: - 生命周期

    func start() {
        guard phase != .committed else { return }
        load(force: false)
    }

    func retry() {
        load(force: false)
    }

    /// 用户确认「疑似目录不完整」后继续。
    func forceRefresh() {
        load(force: true)
    }

    private func load(force: Bool) {
        task?.cancel()
        generation += 1
        let generation = generation
        if !holdsGate {
            guard RemoteCatalogRefreshGate.begin(book.id) else {
                errorMessage = "这本书正在刷新目录，请稍候。"
                phase = .failed
                return
            }
            holdsGate = true
        }
        phase = .loading
        errorMessage = nil
        canForce = false
        showAllNotice = false

        let bookID = book.id
        let link = self.link
        let chapterKey = book.remoteChapterKey
        let storedIndex = book.lastReadChapter
        let offset = book.lastReadCharOffset

        task = Task { [weak self] in
            guard let self else { return }
            do {
                let plan = try await RemoteCatalogRefreshService.prepare(bookID: bookID,
                                                                         link: link,
                                                                         chapterKey: chapterKey,
                                                                         storedIndex: storedIndex,
                                                                         offset: offset,
                                                                         force: force)
                guard generation == self.generation, !Task.isCancelled else { return }
                self.plan = plan
                self.phase = .ready
                self.filter = plan.diff?.hasChanges == false ? .all : .changes
                self.task = nil
            } catch is CancellationError {
                guard generation == self.generation else { return }
                self.phase = .failed
                self.errorMessage = "目录刷新已取消。"
                self.releaseGate()
            } catch {
                guard generation == self.generation else { return }
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.errorMessage = text
                self.canForce = (error as? RemoteCatalogRefreshError)?.isForceable ?? false
                self.phase = .failed
                self.releaseGate()
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        generation += 1
        releaseGate()
    }

    /// 关闭页面时调用：取消请求并释放并发闸门。
    func close() {
        cancel()
    }

    private func releaseGate() {
        guard holdsGate else { return }
        holdsGate = false
        RemoteCatalogRefreshGate.end(book.id)
    }

    // MARK: - 进度调整

    func chooseChapter(index: Int, reason: String = "用户手动选择章节") {
        guard let plan else { return }
        self.plan = RemoteCatalogRefreshService.applyingManualSelection(plan, index: index, reason: reason)
        commitError = nil
    }

    func restartFromFirstChapter() {
        chooseChapter(index: 0, reason: "用户选择从第一章开始")
    }

    /// 无法定位时，用户可以明确选择「保留旧进度」，而不是被悄悄重置。
    func keepOldProgress() {
        guard let plan else { return }
        self.plan = RemoteCatalogRefreshService.keepingOldProgress(plan)
        commitError = nil
    }

    var canCommit: Bool {
        (plan?.canCommit ?? false) && !isCommitting
    }

    /// 需要用户做决定（歧义 / 未匹配）时才拦提交。
    var needsDecision: Bool {
        guard let progress = plan?.progress else { return false }
        return progress.newIndex == nil && progress.policy != .keptOld
    }

    // MARK: - 提交

    func commit() {
        guard let plan, !isCommitting, plan.canCommit else { return }
        isCommitting = true
        commitError = nil
        do {
            let result = try RemoteCatalogRefreshCoordinator.commit(plan: plan, book: book)
            commitResult = result
            phase = .committed
            releaseGate()
        } catch {
            commitError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isCommitting = false
    }

    // MARK: - 展示辅助

    var rows: [RemoteCatalogRow] {
        guard let diff = plan?.diff else { return [] }
        switch filter {
        case .changes:
            return diff.rows.filter { $0.kind != .unchanged || $0.isOrderChanged || $0.isUncertain }
        case .added:
            return diff.rows.filter { $0.kind == .added }
        case .removed:
            return diff.rows.filter { $0.kind == .removed }
        case .renamed:
            return diff.rows.filter { $0.kind == .renamed || $0.kind == .relocated }
        case .reordered:
            return diff.rows.filter { $0.isOrderChanged }
        case .uncertain:
            return diff.rows.filter { $0.isUncertain }
        case .all:
            return diff.rows
        }
    }

    var visibleRows: [RemoteCatalogRow] {
        Array(rows.prefix(Self.rowLimit))
    }

    var rowOverflow: Int {
        max(0, rows.count - Self.rowLimit)
    }

    func count(for filter: Filter) -> Int {
        guard let diff = plan?.diff else { return 0 }
        switch filter {
        case .changes:
            return diff.rows.filter { $0.kind != .unchanged || $0.isOrderChanged || $0.isUncertain }.count
        case .added: return diff.added.count
        case .removed: return diff.removed.count
        case .renamed: return diff.renamed.count + diff.relocated.count
        case .reordered: return diff.reordered.count
        case .uncertain: return diff.uncertain.count
        case .all: return diff.rows.count
        }
    }

    var baselineLabel: String {
        guard let date = plan?.baselineDate else { return "首次刷新，暂无历史目录基线" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "上次加载：" + formatter.string(from: date)
    }

    var currentSourceName: String {
        if let live = BookSourceStore.shared.sources.first(where: { $0.sourceURL == link.sourceURL }) {
            return live.name
        }
        return link.sourceName
    }

    var sourceMissing: Bool {
        !BookSourceStore.shared.sources.contains { $0.sourceURL == link.sourceURL }
    }
}
