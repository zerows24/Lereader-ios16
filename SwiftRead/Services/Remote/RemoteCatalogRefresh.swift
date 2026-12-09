import Foundation

// MARK: - 错误

/// 目录刷新失败的原因。请求、解析、校验、迁移、保存分开，避免都显示成「刷新失败」。
enum RemoteCatalogRefreshError: LocalizedError {
    case sourceMissing(String)
    case tocFailed(String)
    case tocEmpty(String)
    case tocIncomplete(String)
    case suspectedIncomplete(previous: Int, current: Int)
    case needsChapterChoice
    case saveFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .sourceMissing(let name):
            return "找不到书源「\(name)」，请在书源管理中确认它仍然存在并已启用。"
        case .tocFailed(let reason):
            return "获取目录失败：\(reason)"
        case .tocEmpty(let reason):
            return "没有取到目录：\(reason)"
        case .tocIncomplete(let reason):
            return "目录不完整：\(reason)"
        case .suspectedIncomplete(let previous, let current):
            return "新目录只有 \(current) 章，比原来的 \(previous) 章少了超过一半，可能是站点返回了残缺目录。确认无误后可继续。"
        case .needsChapterChoice:
            return "原阅读章节无法自动定位，请手动选择章节后再更新目录。"
        case .saveFailed(let reason):
            return "保存新目录失败：\(reason)"
        case .cancelled:
            return "目录刷新已取消。"
        }
    }

    /// 用户可以显式确认后继续的错误。
    var isForceable: Bool {
        if case .suspectedIncomplete = self { return true }
        return false
    }
}

// MARK: - 校验

/// 目录完整性校验结果。硬错误直接抛，软警告随计划带到 UI。
struct RemoteCatalogValidation: Sendable {
    var warnings: [String] = []
    var suspectedIncomplete = false
}

enum RemoteCatalogValidator {
    /// 最少章节数低于这个值时不做「腰斩」判断，避免 3 章变 1 章也被要求确认。
    static let incompleteThreshold = 10

    static func validate(chapters: [RemoteChapter], previousCount: Int) throws -> RemoteCatalogValidation {
        guard !chapters.isEmpty else {
            throw RemoteCatalogRefreshError.tocEmpty("站点返回了空目录")
        }
        var seen = Set<String>()
        var duplicated = 0
        var unnamed = 0
        for chapter in chapters {
            let name = chapter.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { unnamed += 1 }
            if !seen.insert(chapter.id).inserted { duplicated += 1 }
        }
        if unnamed > 0 {
            throw RemoteCatalogRefreshError.tocIncomplete("有 \(unnamed) 章没有章节名，无法定位")
        }
        if duplicated > 0 {
            throw RemoteCatalogRefreshError.tocIncomplete("有 \(duplicated) 个章节标识重复，无法区分")
        }

        var result = RemoteCatalogValidation()
        if previousCount >= incompleteThreshold,
           chapters.count * 2 < previousCount {
            result.suspectedIncomplete = true
            result.warnings.append("章数由 \(previousCount) 变为 \(chapters.count)，疑似目录不完整")
        }
        return result
    }
}

// MARK: - 进度迁移

/// 阅读进度在新目录中的落点方式。
enum ProgressMigrationPolicy: String, Sendable {
    /// 完全一致 / 规范化一致：章节内字符偏移保留。
    case preserved
    /// 模糊或手动匹配：定位到新章节开头。
    case dropped
    /// 原章节已删除，定位到原上一章开头。
    case locatedAtPrevious
    /// 原章节已删除，定位到原下一章开头。
    case locatedAtNext
    /// 无法自动定位，必须由用户选章。
    case needsChoice
    /// 用户明确选择保留旧进度（只更新目录基线，不动进度字段）。
    case keptOld

    var label: String {
        switch self {
        case .preserved: return "保留章内位置"
        case .dropped: return "定位到章节开头"
        case .locatedAtPrevious: return "已定位到原上一章"
        case .locatedAtNext: return "已定位到原下一章"
        case .needsChoice: return "需要手动选择章节"
        case .keptOld: return "保留旧进度"
        }
    }
}

/// 一次进度迁移的完整结果。
struct RemoteProgressMigration: Sendable {
    var oldIndex: Int
    var oldTitle: String
    var oldOffset: Int
    var oldCount: Int
    /// 原章节稳定 ID 是否仍存在于新目录。
    var originRemoved: Bool
    var match: ChapterMatchResult
    var newIndex: Int?
    var newOffset: Int
    var policy: ProgressMigrationPolicy
    /// exact/normalized 的偏移是否需要再校验（章节地址变了就有可能正文长度变化）。
    var offsetNeedsVerification: Bool
    /// 校验后正文字数（UTF-16）。未校验时为 nil。
    var verifiedLength: Int?
    var note: String
    var candidates: [Int]
}

enum RemoteProgressMigrationService {
    /// 纯计算：不联网、不改任何字段。
    ///
    /// 定位顺序：稳定章节 ID → 该 ID 在基线里的索引；基线缺失时才退回 `storedIndex`。
    /// 匹配一律走 `ChapterMatcher`，索引只作为同名候选的位置先验。
    static func migrate(oldEntries: [RemoteCatalogEntry]?,
                        newChapters: [RemoteChapter],
                        chapterKey: String,
                        storedIndex: Int,
                        offset: Int) -> RemoteProgressMigration {
        let newTitles = newChapters.map(\.name)
        let oldCount = oldEntries?.count ?? 0
        let keyTitle = SourceSwitchOrigin.title(fromChapterKey: chapterKey)

        // 原章节位置与标题
        var oldIndex = 0
        var oldTitle = keyTitle ?? "第 \(max(storedIndex, 0) + 1) 章"
        if let oldEntries, !oldEntries.isEmpty {
            if let matched = oldEntries.firstIndex(where: { $0.id == chapterKey }) {
                oldIndex = matched
                oldTitle = oldEntries[matched].name
            } else {
                oldIndex = min(max(storedIndex, 0), oldEntries.count - 1)
                oldTitle = keyTitle ?? oldEntries[oldIndex].name
            }
        } else {
            oldIndex = max(storedIndex, 0)
        }

        let previousTitle = oldEntries.flatMap { entries -> String? in
            guard entries.indices.contains(oldIndex - 1) else { return nil }
            return entries[oldIndex - 1].name
        }
        let nextTitle = oldEntries.flatMap { entries -> String? in
            guard entries.indices.contains(oldIndex + 1) else { return nil }
            return entries[oldIndex + 1].name
        }

        let originRemoved = !newChapters.contains { $0.id == chapterKey }
        let match = ChapterMatcher.match(originTitle: oldTitle,
                                         originIndex: oldIndex,
                                         originTotal: max(oldCount, storedIndex + 1, 1),
                                         previousTitle: previousTitle,
                                         nextTitle: nextTitle,
                                         targetTitles: newTitles)

        var result = RemoteProgressMigration(oldIndex: oldIndex,
                                             oldTitle: oldTitle,
                                             oldOffset: max(0, offset),
                                             oldCount: oldCount,
                                             originRemoved: originRemoved,
                                             match: match,
                                             newIndex: match.targetIndex,
                                             newOffset: 0,
                                             policy: .needsChoice,
                                             offsetNeedsVerification: false,
                                             verifiedLength: nil,
                                             note: match.reason,
                                             candidates: match.candidates)

        switch match.kind {
        case .exact, .normalized:
            let anchorSame = oldEntries.flatMap { entries -> Bool? in
                guard entries.indices.contains(oldIndex),
                      let newIndex = match.targetIndex,
                      newChapters.indices.contains(newIndex) else { return nil }
                return entries[oldIndex].anchor == RemoteCatalogEntry(newChapters[newIndex]).anchor
            } ?? false
            result.policy = .preserved
            result.newOffset = max(0, offset)
            // 同一次请求 = 同一段正文，偏移不用再校验；换了地址才需要按新正文长度校验。
            result.offsetNeedsVerification = !anchorSame && offset > 0
            if originRemoved {
                result.note = "章节地址已变化，按「\(match.kind.label)」找回"
            }
        case .fuzzy:
            result.policy = .dropped
            result.newOffset = 0
            result.note = "标题高度相似但不确定，定位到新章节开头"
        case .manual:
            result.policy = .dropped
            result.newOffset = 0
        case .ambiguous:
            result.policy = .needsChoice
            result.newIndex = nil
            result.note = match.reason
        case .unmatched:
            // 原章节没了：先看原上一章，再看原下一章，都不行就交给用户。
            if let previousTitle,
               let index = uniqueIndex(for: previousTitle, in: newTitles) {
                result.policy = .locatedAtPrevious
                result.newIndex = index
                result.newOffset = 0
                result.note = "原章节「\(oldTitle)」已不在新目录中，已定位到原上一章「\(newTitles[index])」开头"
            } else if let nextTitle,
                      let index = uniqueIndex(for: nextTitle, in: newTitles) {
                result.policy = .locatedAtNext
                result.newIndex = index
                result.newOffset = 0
                result.note = "原章节「\(oldTitle)」已不在新目录中，已定位到原下一章「\(newTitles[index])」开头"
            } else {
                result.policy = .needsChoice
                result.newIndex = nil
                result.note = "原章节「\(oldTitle)」已不在新目录中，且前后章节也无法对应，请手动选择"
            }
        }
        return result
    }

    /// 邻章兜底只认唯一同名，多个候选一律不下结论。
    static func uniqueIndex(for title: String, in titles: [String]) -> Int? {
        let core = ChapterMatcher.coreTitle(title)
        guard !core.isEmpty else { return nil }
        let hits = titles.indices.filter { ChapterMatcher.coreTitle(titles[$0]) == core }
        return hits.count == 1 ? hits[0] : nil
    }

    /// 章节变短时把偏移收进正文范围，避免落到章末空白之外。
    static func clampOffset(_ offset: Int, textLength: Int) -> Int {
        guard textLength > 0 else { return max(0, offset) }
        return min(max(0, offset), textLength)
    }
}

// MARK: - 计划

/// 一次目录刷新的全部准备结果。只有准备成功、用户确认后才允许提交。
struct RemoteCatalogRefreshPlan: Sendable {
    var bookID: UUID
    var link: RemoteBookLink
    var sourceName: String
    var chapters: [RemoteChapter]
    /// 基线缺失（第一次刷新）时为 nil。
    var diff: RemoteCatalogDiffResult?
    var baselineDate: Date?
    var previousCount: Int
    var progress: RemoteProgressMigration
    var warnings: [String]

    var newCount: Int { chapters.count }

    var matchedChapter: RemoteChapter? {
        guard let index = progress.newIndex, chapters.indices.contains(index) else { return nil }
        return chapters[index]
    }

    var canCommit: Bool {
        progress.newIndex != nil || progress.policy == .keptOld
    }

    /// 书架进度条用的粗估值：按章节位置比例，阅读器打开后会按实际分页重算。
    var estimatedProgress: Double {
        guard let index = progress.newIndex, newCount > 0 else { return 0 }
        return min(max(Double(index) / Double(newCount), 0), 1)
    }

    func overriding(progress: RemoteProgressMigration) -> RemoteCatalogRefreshPlan {
        var copy = self
        copy.progress = progress
        return copy
    }
}

// MARK: - 准备

enum RemoteCatalogRefreshService {
    typealias TocFetcher = @Sendable (RemoteBookLink) async throws -> RemoteBookDetail
    typealias ChapterLengthFetcher = @Sendable (RemoteChapter, RemoteBookLink) async throws -> Int

    /// 拉取新目录并算出差异与进度迁移。**不修改任何书籍字段、不写任何文件**。
    ///
    /// 取数方式由调用方注入：App 内传真实的书源取数（见 `RemoteCatalogRefresh+Book.swift`），
    /// 离线测试传假实现，保证这段逻辑不联网也能完整覆盖。
    static func prepare(bookID: UUID,
                        link: RemoteBookLink,
                        chapterKey: String,
                        storedIndex: Int,
                        offset: Int,
                        force: Bool = false,
                        baselineRoot: URL? = nil,
                        verifyOffset: Bool = true,
                        tocFetcher: @escaping TocFetcher,
                        chapterLengthFetcher: @escaping ChapterLengthFetcher) async throws -> RemoteCatalogRefreshPlan {
        let baseline = RemoteCatalogStore.load(bookID: bookID, root: baselineRoot)
        let oldEntries = baseline?.matches(link: link) == true ? baseline?.entries : nil
        let previousCount = oldEntries?.count ?? 0

        let detail: RemoteBookDetail
        do {
            detail = try await tocFetcher(link)
        } catch is CancellationError {
            throw RemoteCatalogRefreshError.cancelled
        } catch {
            if let remote = error as? RemoteReadError, case .sourceMissing = remote {
                throw RemoteCatalogRefreshError.sourceMissing(link.sourceName)
            }
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw RemoteCatalogRefreshError.tocFailed(text)
        }

        let validation = try RemoteCatalogValidator.validate(chapters: detail.chapters,
                                                            previousCount: previousCount)
        if validation.suspectedIncomplete && !force {
            throw RemoteCatalogRefreshError.suspectedIncomplete(previous: previousCount,
                                                                current: detail.chapters.count)
        }

        var progress = RemoteProgressMigrationService.migrate(oldEntries: oldEntries,
                                                             newChapters: detail.chapters,
                                                             chapterKey: chapterKey,
                                                             storedIndex: storedIndex,
                                                             offset: offset)

        // 只有「章节地址变了」的情况才校验偏移；同一次请求的正文必然一致，不必多打一次站点。
        if verifyOffset,
           progress.offsetNeedsVerification,
           let newIndex = progress.newIndex,
           detail.chapters.indices.contains(newIndex),
           progress.oldOffset > 0 {
            do {
                let length = try await chapterLengthFetcher(detail.chapters[newIndex], link)
                let clamped = RemoteProgressMigrationService.clampOffset(progress.oldOffset, textLength: length)
                progress.verifiedLength = length
                if clamped != progress.oldOffset {
                    progress.newOffset = clamped
                    progress.note += "；新章节正文较短，章内位置已收拢到 \(clamped) 字"
                }
            } catch is CancellationError {
                throw RemoteCatalogRefreshError.cancelled
            } catch {
                // 取不到正文不影响刷新：偏移照原样带走，由阅读器按实际分页落页。
                progress.note += "；未能校验新章节长度，章内位置按原值保留"
            }
            progress.offsetNeedsVerification = false
        }

        let diff = oldEntries.map { RemoteCatalogDiff.compare(old: $0, new: detail.chapters.map(RemoteCatalogEntry.init)) }

        return RemoteCatalogRefreshPlan(bookID: bookID,
                                        link: link,
                                        sourceName: link.sourceName,
                                        chapters: detail.chapters,
                                        diff: diff,
                                        baselineDate: baseline?.savedAt,
                                        previousCount: previousCount,
                                        progress: progress,
                                        warnings: validation.warnings)
    }

    /// 用户手动选章 / 从第一章开始。
    static func applyingManualSelection(_ plan: RemoteCatalogRefreshPlan,
                                        index: Int,
                                        reason: String) -> RemoteCatalogRefreshPlan {
        let titles = plan.chapters.map(\.name)
        guard titles.indices.contains(index) else { return plan }
        var progress = plan.progress
        progress.match = ChapterMatcher.manual(index: index, targetTitles: titles, reason: reason)
        progress.newIndex = index
        progress.newOffset = 0
        progress.policy = .dropped
        progress.note = reason
        progress.candidates = []
        return plan.overriding(progress: progress)
    }

    /// 用户明确选择「保留旧进度，只更新目录」。
    static func keepingOldProgress(_ plan: RemoteCatalogRefreshPlan) -> RemoteCatalogRefreshPlan {
        var progress = plan.progress
        progress.policy = .keptOld
        progress.newIndex = nil
        progress.newOffset = 0
        progress.note = "已按你的选择保留原阅读进度，新目录只作为之后的基线"
        return plan.overriding(progress: progress)
    }
}

// MARK: - 字段提交

/// 目录刷新的字段级写入（不依赖 SwiftData，便于离线验证与回滚）。
///
/// 只改目录与进度相关字段：书源绑定 `remoteLinkData`、书名、封面、加入时间、阅读设置都不动。
enum RemoteCatalogCommit {
    /// 返回提交前的字段快照，供保存失败时回滚。
    @discardableResult
    static func apply(_ plan: RemoteCatalogRefreshPlan, to book: any RemoteSwitchBook) -> RemoteSwitchSnapshot {
        let snapshot = RemoteSwitchCommit.capture(book)
        book.remoteChapterCount = plan.newCount
        if let index = plan.progress.newIndex, plan.chapters.indices.contains(index) {
            book.remoteChapterKey = plan.chapters[index].id
            book.lastReadChapter = index
            book.lastReadCharOffset = plan.progress.newOffset
            book.lastReadPage = 0
            book.totalProgress = plan.estimatedProgress
        }
        return snapshot
    }

    static func restore(_ snapshot: RemoteSwitchSnapshot, to book: any RemoteSwitchBook) {
        RemoteSwitchCommit.restore(snapshot, to: book)
    }
}

// MARK: - 并发保护

/// 同一本书同时只允许一个刷新流程。
///
/// UI 是模态的，正常点不出第二次；但入口可能从书架菜单和后续的阅读器菜单同时进来，
/// 这里做一层兜底，避免两次请求和两次提交互相覆盖。
@MainActor
enum RemoteCatalogRefreshGate {
    private static var running: Set<UUID> = []

    static func begin(_ bookID: UUID) -> Bool {
        guard !running.contains(bookID) else { return false }
        running.insert(bookID)
        return true
    }

    static func end(_ bookID: UUID) {
        running.remove(bookID)
    }

    static func isRunning(_ bookID: UUID) -> Bool {
        running.contains(bookID)
    }
}
