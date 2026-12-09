import Foundation
import os

/// 书源变量存储：每个书源一份独立的键值空间，落盘到磁盘，App 重启后仍在。
///
/// 阅读 3.0 里 `java.put(k, v)` / `java.get(k)` 与 `source.getVariable()` 共享同一份
/// 「书源变量」，常被用来缓存登录 token、动态域名、分类映射等。这里按书源地址
/// （bookSourceUrl）而不是 UUID 归档，重新导入同一书源时变量仍然可用。
final class BookSourceVariableStore {
    static let shared = BookSourceVariableStore()

    private let lock = NSLock()
    private var storage: [String: [String: String]] = [:]
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.swiftread.booksource.variables", qos: .utility)
    private let logger = Logger(subsystem: "com.swiftread.app", category: "BookSourceVars")

    /// `directory` 仅用于测试：指向同一目录即可模拟一次「App 重启后重新加载」。
    init(directory: URL? = nil) {
        let base: URL
        if let directory {
            base = directory
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("BookSources", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("variables.json")
        load()
    }

    // MARK: - 读写

    func variable(_ key: String, for sourceKey: String) -> String? {
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return storage[sourceKey]?[key]
    }

    @discardableResult
    func setVariable(_ value: String, key: String, for sourceKey: String) -> String {
        guard !key.isEmpty else { return value }
        lock.lock()
        storage[sourceKey, default: [:]][key] = value
        let snapshot = storage
        lock.unlock()
        persist(snapshot)
        if Self.isSensitive(key) {
            // 凭据类变量只记录「写了哪个键」，不落日志内容。
            logger.debug("写入敏感变量 \(key, privacy: .public)（值已隐藏）")
        }
        return value
    }

    func removeVariable(_ key: String, for sourceKey: String) {
        lock.lock()
        storage[sourceKey]?.removeValue(forKey: key)
        if storage[sourceKey]?.isEmpty == true { storage[sourceKey] = nil }
        let snapshot = storage
        lock.unlock()
        persist(snapshot)
    }

    func all(for sourceKey: String) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return storage[sourceKey] ?? [:]
    }

    /// 删除书源时清理它的变量空间。
    func clear(for sourceKey: String) {
        lock.lock()
        storage[sourceKey] = nil
        let snapshot = storage
        lock.unlock()
        persist(snapshot)
    }

    /// 书源地址被编辑后，把变量空间迁到新地址。
    ///
    /// 不迁的话，登录 token 与动态域名会留在旧作用域里，改完地址就像掉登录；
    /// 新地址已有变量时以新地址为准（正常情况下不会出现，地址在编辑时已做唯一校验）。
    func migrateScope(from oldKey: String, to newKey: String) {
        guard !oldKey.isEmpty, !newKey.isEmpty, oldKey != newKey else { return }
        lock.lock()
        if let values = storage[oldKey], !values.isEmpty, storage[newKey] == nil {
            storage[newKey] = values
        }
        storage[oldKey] = nil
        let snapshot = storage
        lock.unlock()
        persist(snapshot)
    }

    func allSourceKeys() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys)
    }

    // MARK: - 磁盘

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            return
        }
        storage = decoded
    }

    private func persist(_ snapshot: [String: [String: String]]) {
        let url = fileURL
        queue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 等待异步落盘完成（测试与退出前使用）。
    func flush() {
        queue.sync {}
    }

    /// Cookie / Token / 密码这类键不允许以明文出现在日志里。
    static func isSensitive(_ key: String) -> Bool {
        let lowered = key.lowercased()
        let markers = ["token", "cookie", "passwd", "password", "secret", "ticket", "session", "auth", "key"]
        return markers.contains { lowered.contains($0) }
    }
}
