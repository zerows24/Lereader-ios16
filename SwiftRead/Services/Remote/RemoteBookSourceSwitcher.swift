import Foundation

/// 半屏换源 Sheet 与 M16 事务之间唯一的适配层。
///
/// 详情页和阅读器的「换源」都调用这里，不各自拼一套换源流程：
/// 组装原书阅读位置 → `RemoteSourceSwitchService.prepare`（拉详情、拉目录、匹配章节）
/// → 章节质量闸门 → `RemoteSourceSwitchCoordinator.commit`（写入、失败回滚、清旧缓存）。
@MainActor
enum RemoteBookSourceSwitcher {
    struct Outcome {
        var sourceName: String
        var chapterCount: Int
        var matchKind: ChapterMatchKind
    }

    enum Failure: LocalizedError {
        case notRemoteBook
        case weakMatch(ChapterMatchKind)
        case truncatedCatalog(target: Int, origin: Int)

        var errorDescription: String? {
            switch self {
            case .notRemoteBook:
                return "这本书没有远程来源，不能换源。"
            case .weakMatch(let kind):
                return "章节匹配为「\(kind.label)」，无法可靠迁移阅读进度，已保留原书源。"
            case .truncatedCatalog(let target, let origin):
                return "该来源只提供 \(target) 章（当前 \(origin) 章），目录不完整，已保留原书源。"
            }
        }
    }

    static func switchSource(book: Book,
                             hit: RemoteSearchHit,
                             source: BookSource) async throws -> Outcome {
        guard let link = book.remoteLink else { throw Failure.notRemoteBook }

        let origin = SourceSwitchOrigin(link: link,
                                        chapterKey: book.remoteChapterKey,
                                        chapterIndex: book.lastReadChapter,
                                        chapterCount: max(book.remoteChapterCount, 1),
                                        characterOffset: book.lastReadCharOffset)

        // prepare 只读：失败时原书、原进度、原缓存都不动。
        let plan = try await RemoteSourceSwitchService.prepare(origin: origin,
                                                               book: hit.book,
                                                               targetSource: source)
        guard plan.match.targetIndex != nil,
              RemoteSourceMatchPolicy.isConfidentMatch(plan.match.kind) else {
            throw Failure.weakMatch(plan.match.kind)
        }
        // 章节标题能对上不等于目录完整：只给前几百章的站点会把书「换短」。
        guard RemoteSourceMatchPolicy.isCatalogComplete(target: plan.targetChapterCount,
                                                        origin: origin.chapterCount) else {
            throw Failure.truncatedCatalog(target: plan.targetChapterCount, origin: origin.chapterCount)
        }

        try RemoteSourceSwitchCoordinator.commit(plan: plan,
                                                 book: book,
                                                 oldLink: link)
        return Outcome(sourceName: source.name,
                       chapterCount: plan.targetChapterCount,
                       matchKind: plan.match.kind)
    }
}
