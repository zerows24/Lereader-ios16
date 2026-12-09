import Foundation

extension Book: RemoteSwitchBook {}

/// 换源的最终提交。
///
/// 只在目标详情、目录、章节匹配全部就绪后才调用；写入失败会回滚到提交前的字段，
/// 成功后才清理旧来源的章节缓存，清理失败不影响换源结果。
@MainActor
enum RemoteSourceSwitchCoordinator {
    static func commit(plan: RemoteSourceSwitchPlan,
                       book: Book,
                       oldLink: RemoteBookLink) throws {
        guard plan.match.targetIndex != nil else {
            throw RemoteSourceSwitchError.matchUnavailable(plan.match.kind)
        }
        _ = RemoteSwitchCommit.apply(plan, to: book)
        AppStore.shared.save()

        // 旧来源缓存只属于「旧书源地址 + 本书地址」，清它不会碰到其他书或其他书源。
        RemoteChapterCacheDisk.remove(link: oldLink)
        Task { await RemoteChapterCache.shared.removeCache(link: oldLink) }
    }
}
