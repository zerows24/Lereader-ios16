import Foundation
import Combine

/// 跨 Tab 的轻量路由。
///
/// 只解决一件事：从发现页的某个书源直接进入全局搜索，并把该书源带过去。
/// 这里刻意不持有搜索状态本身 —— 关键词、结果、滚动位置都留在搜索页自己身上，
/// 切 Tab 不会清空结果，也不需要把搜索状态做成全局单例。
///
/// 另外 `selection` 直接从 `RootTabView` 的 `TabView` 绑定过来，
/// 其他地方（书源页放大镜）才能安全地切换 Tab 而不影响各 Tab 自己的导航栈。
@MainActor
final class TabRouter: ObservableObject {
    @Published var selection: RootTab = .library
    /// 一次性请求：搜索页消费后立刻清空，避免重复应用同一个上下文。
    @Published private(set) var searchScopeRequest: SearchScopeRequest?

    /// 切到搜索 Tab，并把搜索范围预置成指定书源。
    func openSearch(scopedTo source: BookSource?) {
        if let source {
            searchScopeRequest = SearchScopeRequest(sourceID: source.id)
        }
        selection = .search
    }

    func consume(_ request: SearchScopeRequest) {
        guard searchScopeRequest?.id == request.id else { return }
        searchScopeRequest = nil
    }
}

/// 「带着书源上下文打开搜索」的一次性请求。
///
/// 只带稳定的书源 ID：书源改名后仍然指向同一条书源，删除后由搜索页做有效性校验。
struct SearchScopeRequest: Identifiable, Equatable {
    let id = UUID()
    let sourceID: UUID
}
