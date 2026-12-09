import Foundation

/// 发现页的书源置顶偏好。
///
/// 只存「稳定键」数组（`BookSource.dedupeKey`，本质是书源地址），
/// 不碰 `BookSource` 的 `weight` / `order` 等原始字段，也不改书源排序。
/// 数组顺序就是用户置顶的先后顺序。
enum DiscoverPinnedSources {
    static let storageKey = "discover.pinnedSources"

    static func load(from defaults: UserDefaults = .standard) -> [String] {
        (defaults.array(forKey: storageKey) as? [String]) ?? []
    }

    static func save(_ keys: [String], to defaults: UserDefaults = .standard) {
        defaults.set(keys, forKey: storageKey)
    }

    /// 置顶 / 取消置顶。已存在则移除，不存在则追加到末尾（最新置顶排在最后，
    /// 展示时仍按记录顺序，因此「后置顶的排在已有置顶之后」）。
    static func toggled(_ key: String, in keys: [String]) -> [String] {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return keys }
        var updated = keys
        if let index = updated.firstIndex(of: trimmed) {
            updated.remove(at: index)
        } else {
            updated.append(trimmed)
        }
        return updated
    }

    /// 清理已被删除书源留下的记录；禁用书源仍在 `existingKeys` 里，记录保留。
    static func pruned(_ keys: [String], existingKeys: Set<String>) -> [String] {
        keys.filter { existingKeys.contains($0) }
    }
}
