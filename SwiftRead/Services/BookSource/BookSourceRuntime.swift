import Foundation

/// 书源运行时参数（并发、超时、章节预缓存）。
///
/// 这些值不是纯 UI 设置：网络层、JS 同步桥、封面加载、章节预加载全部读这里，
/// 避免「改了数字但请求行为没变」。数值本身存取走 `ReaderPerformanceStore`
/// （高级设置页写入），这里只暴露分类后的读取接口与全局并发闸门。
final class BookSourceRuntime {
    static let shared = BookSourceRuntime()

    private let store = ReaderPerformanceStore.shared

    private let lock = NSLock()
    private var activeTasks = 0
    private var contentWaiters: [CheckedContinuation<Void, Never>] = []
    /// 预缓存等待者单独排队：正文请求永远排在预缓存之前（阅读优先）。
    private var preloadWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: - 参数（高级设置拆分后的语义）

    /// 跨书源搜索并发上限（搜索页传给 TaskGroup 的宽度）。
    var searchConcurrency: Int { store.settings.searchConcurrency }

    /// 搜索请求超时（秒）。
    var searchTimeout: Int { store.settings.searchTimeout }

    /// 单书源目录请求并发上限（分页目录等独立请求）。
    var catalogConcurrency: Int { store.settings.catalogConcurrency }

    /// 目录请求超时（秒）。
    var catalogTimeout: Int { store.settings.catalogTimeout }

    /// 正文请求全局并发上限（当前章节与预缓存共享这份预算）。
    var contentConcurrency: Int { store.settings.contentConcurrency }

    /// 正文请求超时（秒）。
    var contentTimeout: Int { store.settings.contentTimeout }

    /// 章节预缓存开关。
    var preloadEnabled: Bool { store.settings.preloadEnabled && store.settings.preloadCount > 0 }

    /// 预缓存章节数。
    var chapterPreload: Int { store.settings.preloadCount }

    /// 预缓存并发数（包含在正文并发预算内）。
    var preloadConcurrency: Int { store.settings.preloadConcurrency }

    // MARK: - 旧接口兼容

    /// 全局并发上限。历史调用方（搜索 ViewModel 的 maxConcurrent 闭包）读这里；
    /// 语义改为跨书源搜索并发，正文侧由 `withContentSlot` 单独限流。
    var concurrentThreads: Int { searchConcurrency }

    /// 网络超时（秒）。历史调用方（封面加载、JS 同步桥等）读这里；
    /// 取三类超时中最大的搜索超时，保证旧调用方不会拿到比设置页更短的超时。
    var requestTimeout: Int { max(searchTimeout, catalogTimeout) }

    /// JS 规则执行上限。脚本里可能同步发请求再解析上千章目录（如爱下电子 4000+ 章），
    /// 固定 8 秒会在网络抖动时直接判空，这里跟随网络超时并留出解析余量。
    var jsTimeout: Int { max(requestTimeout, 8) }

    // MARK: - 全局搜索并发闸门

    /// 在跨书源搜索并发上限内执行一段异步工作。
    ///
    /// 搜索任务都从这里进出，保证「搜索并发数」是真的上限，而不是每个页面各自开池。
    func withSearchSlot<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire(priority: .content)
        defer { release() }
        return try await operation()
    }

    /// 在正文并发上限内执行一段异步工作。
    ///
    /// 当前章节加载与预缓存共用这份预算；预缓存走 `withPreloadSlot`，
    /// 排在正文等待者之后，保证当前阅读优先。
    func withContentSlot<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire(priority: .content)
        defer { release() }
        return try await operation()
    }

    /// 预缓存专用入口：与正文共享闸门，但让位给正文等待者。
    func withPreloadSlot<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire(priority: .preload)
        defer { release() }
        return try await operation()
    }

    /// 单书源目录请求（分页目录等独立请求）的并发执行。
    ///
    /// 目录的分页顺序在 `BookSourceService` 的串行队列里保证，这里的并发只用于
    /// 批量场景下多个互相独立的目录请求（如检测页逐源检测、换源匹配）。
    func withCatalogSlot<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire(priority: .content)
        defer { release() }
        return try await operation()
    }

    private enum SlotPriority { case content, preload }

    private func withSlot<T>(_ operation: () async throws -> T) async throws -> T {
        await acquire(priority: .content)
        defer { release() }
        return try await operation()
    }

    private func acquire(priority: SlotPriority) async {
        lock.lock()
        if activeTasks < contentConcurrency {
            activeTasks += 1
            lock.unlock()
            return
        }
        lock.unlock()
        await withCheckedContinuation { continuation in
            lock.lock()
            if activeTasks < contentConcurrency {
                activeTasks += 1
                lock.unlock()
                continuation.resume()
            } else {
                // 正文请求排在预缓存前面：释放名额时优先唤醒正文等待者，
                // 保证「当前阅读 > 预缓存」的优先级语义。
                switch priority {
                case .content: contentWaiters.append(continuation)
                case .preload: preloadWaiters.append(continuation)
                }
                lock.unlock()
            }
        }
    }

    private func release() {
        lock.lock()
        if let next = contentWaiters.first {
            contentWaiters.removeFirst()
            lock.unlock()
            // 名额直接移交给等待者，activeTasks 不变。
            next.resume()
            return
        }
        if let next = preloadWaiters.first {
            preloadWaiters.removeFirst()
            lock.unlock()
            next.resume()
            return
        }
        activeTasks = max(0, activeTasks - 1)
        lock.unlock()
    }
}
