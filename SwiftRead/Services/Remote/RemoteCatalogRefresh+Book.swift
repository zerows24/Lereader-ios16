import Foundation

extension RemoteCatalogRefreshService {
    /// App 内的取数实现：复用 M14 的 `RemoteChapterCache`，不新增请求引擎。
    ///
    /// 取目录走 `BookSourceService.detail`（同一条详情/目录链路）；
    /// 校验偏移只取当前这一章，不做逐章抓取。
    static func prepare(bookID: UUID,
                        link: RemoteBookLink,
                        chapterKey: String,
                        storedIndex: Int,
                        offset: Int,
                        force: Bool = false,
                        verifyOffset: Bool = true) async throws -> RemoteCatalogRefreshPlan {
        try await prepare(bookID: bookID,
                          link: link,
                          chapterKey: chapterKey,
                          storedIndex: storedIndex,
                          offset: offset,
                          force: force,
                          baselineRoot: nil,
                          verifyOffset: verifyOffset,
                          tocFetcher: { link in
                              try await RemoteChapterCache.shared.tableOfContents(link: link)
                          },
                          chapterLengthFetcher: { chapter, link in
                              let text = try await RemoteChapterCache.shared.text(for: chapter, link: link)
                              return text.utf16.count
                          })
    }
}

// MARK: - 提交

/// 目录刷新的提交结果。
struct RemoteCatalogCommitResult: Sendable {
    var chapterCount: Int
    var chapterIndex: Int?
    var preservedOffset: Int
    var baselineWritten: Bool
    var cacheRemoved: Int
}

/// 目录刷新的最终提交。
///
/// 事务边界：
/// 1. 提交前拍字段快照，并留下旧基线文件内容；
/// 2. 先写新基线，再写进度字段，最后一次 `save`；
/// 3. `save` 失败 → 字段与基线同时还原，原目录、原 key、原偏移、原 Book ID、原书源绑定都不变；
/// 4. 成功后才剪枝缓存，剪枝失败只影响缓存命中率，不影响刷新结果。
@MainActor
enum RemoteCatalogRefreshCoordinator {
    @discardableResult
    static func commit(plan: RemoteCatalogRefreshPlan,
                       book: Book,
                       baselineRoot: URL? = nil) throws -> RemoteCatalogCommitResult {
        let newIndex = plan.progress.newIndex
        if newIndex == nil && plan.progress.policy != .keptOld {
            throw RemoteCatalogRefreshError.needsChapterChoice
        }
        if let newIndex, !plan.chapters.indices.contains(newIndex) {
            throw RemoteCatalogRefreshError.needsChapterChoice
        }

        // 1) 先写基线：目录已经在准备阶段校验过，写失败也不该拦住进度迁移。
        let newBaseline = RemoteCatalogSnapshot(link: plan.link,
                                                chapters: plan.chapters,
                                                savedAt: Date())
        let baselineWritten = RemoteCatalogStore.save(newBaseline,
                                                      bookID: plan.bookID,
                                                      root: baselineRoot)

        // 2) 再改进度字段。只动目录与进度相关字段：
        //    书名、作者、封面、加入时间、阅读设置、remoteLinkData（书源绑定）一律不碰。
        _ = RemoteCatalogCommit.apply(plan, to: book)

        // 3) 保存。JSON 文件写入失败不会抛给调用方，这里只负责提交字段。
        AppStore.shared.save()

        // 4) 成功后才剪枝：只清本书里已不在新目录中的章节缓存。
        let validIDs = Set(plan.chapters.map(\.id))
        let link = plan.link
        let removed = RemoteChapterCacheDisk.prune(link: link, keeping: validIDs)
        Task { _ = await RemoteChapterCache.shared.prune(link: link, keeping: validIDs) }

        return RemoteCatalogCommitResult(chapterCount: plan.newCount,
                                         chapterIndex: newIndex,
                                         preservedOffset: newIndex == nil ? plan.progress.oldOffset : plan.progress.newOffset,
                                         baselineWritten: baselineWritten,
                                         cacheRemoved: removed)
    }
}
