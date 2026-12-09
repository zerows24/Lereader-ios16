import SwiftUI
import os.log

@main
struct SwiftReadApp: App {
    @StateObject private var themeManager = ThemeManager()
    @StateObject private var appSettings = AppSettings()
    /// 纯本地数据仓（JSON 持久化，替代 SwiftData）。
    private let store = AppStore.shared

    init() {
        // 自定义字体只在当前进程内注册，冷启动后必须先注册再排版，
        // 否则打开书籍时 UIFont(name:) 取不到字体会被回退成系统字体。
        FontRegistry.shared.loadIfNeeded()
        // 书架自愈：移除「记录还在、书籍文件已不存在」的本地书，
        // 避免书架上残留一本打开即报「找不到书籍文件」的幽灵书。
        let removed = LibraryStore.purgeMissingLocalBooks()
        if removed > 0 {
            Logger(subsystem: "com.swiftread.app", category: "Library")
                .info("purged \(removed, privacy: .public) book(s) with missing files")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(themeManager)
                .environmentObject(appSettings)
                .environmentObject(store)
        }
    }
}
