import Foundation
import Combine

/// 外部文件统一入口。
/// File App「打开方式」、系统分享菜单、拖拽等场景都会通过 `onOpenURL` 把文件 URL 交给 App。
/// 统一收口到这里，再由书架页消费，保证无论当前停留在哪个 Tab 都能完成导入。
@MainActor
final class ExternalOpenCenter: ObservableObject {
    static let shared = ExternalOpenCenter()

    /// 待处理的文件 URL（按到达顺序）。
    @Published private(set) var pending: [URL] = []

    private init() {}

    func enqueue(_ url: URL) {
        guard url.isFileURL else { return }
        // 同一文件在短时间内可能被重复投递（冷启动 + onOpenURL），本地去重。
        guard !pending.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else { return }
        pending.append(url)
    }

    /// 取出全部待处理文件并清空队列。
    func drain() -> [URL] {
        let urls = pending
        pending.removeAll()
        return urls
    }
}
