import Foundation

/// 单章的差异类型。
enum RemoteCatalogChangeKind: String, Sendable {
    case unchanged
    case added
    case removed
    /// 同一次请求（anchor 相同），章节名变了。
    case renamed
    /// 章节名能唯一对上，但章节地址 / 请求体变了。
    case relocated

    var label: String {
        switch self {
        case .unchanged: return "未变化"
        case .added: return "新增"
        case .removed: return "删除"
        case .renamed: return "标题修改"
        case .relocated: return "地址变化"
        }
    }
}

/// 差异列表的一行。
struct RemoteCatalogRow: Identifiable, Sendable {
    /// 稳定展示 id：新目录取新 id，删除项取旧 id。
    var id: String
    var kind: RemoteCatalogChangeKind
    /// 章节相对顺序是否被调整（与内容变化正交，可同时成立）。
    var isOrderChanged: Bool
    /// 是否存在同名多候选、无法确定是否为同一章。不确定项不会被合并。
    var isUncertain: Bool
    var oldIndex: Int?
    var newIndex: Int?
    var oldTitle: String
    var newTitle: String
    var note: String

    var displayIndex: Int? { newIndex ?? oldIndex }
    var displayTitle: String { newTitle.isEmpty ? oldTitle : newTitle }
}

/// 两个目录的差异结果。
struct RemoteCatalogDiffResult: Sendable {
    /// 新目录顺序在前，删除项按旧顺序追加在后。
    var rows: [RemoteCatalogRow]
    var oldCount: Int
    var newCount: Int

    var added: [RemoteCatalogRow] { rows.filter { $0.kind == .added } }
    var removed: [RemoteCatalogRow] { rows.filter { $0.kind == .removed } }
    var renamed: [RemoteCatalogRow] { rows.filter { $0.kind == .renamed } }
    var relocated: [RemoteCatalogRow] { rows.filter { $0.kind == .relocated } }
    var reordered: [RemoteCatalogRow] { rows.filter { $0.isOrderChanged } }
    var uncertain: [RemoteCatalogRow] { rows.filter { $0.isUncertain } }
    var unchangedCount: Int { rows.filter { $0.kind == .unchanged && !$0.isOrderChanged }.count }

    var hasChanges: Bool {
        !added.isEmpty || !removed.isEmpty || !renamed.isEmpty
            || !relocated.isEmpty || !reordered.isEmpty
    }

    var summary: String {
        if !hasChanges { return "目录没有变化" }
        var parts: [String] = []
        if !added.isEmpty { parts.append("新增 \(added.count)") }
        if !removed.isEmpty { parts.append("删除 \(removed.count)") }
        if !renamed.isEmpty { parts.append("标题变化 \(renamed.count)") }
        if !relocated.isEmpty { parts.append("地址变化 \(relocated.count)") }
        if !reordered.isEmpty { parts.append("顺序调整 \(reordered.count)") }
        if !uncertain.isEmpty { parts.append("不确定 \(uncertain.count)") }
        return parts.joined(separator: "、")
    }

    static func identical(count: Int) -> RemoteCatalogDiffResult {
        RemoteCatalogDiffResult(rows: [], oldCount: count, newCount: count)
    }
}

/// 目录差异算法。
///
/// 三级认领，越往后越不敢下结论：
/// 1. `id` 相同 —— 同一次请求、同一个标题，确定是同一章；
/// 2. `anchor` 相同（地址 + 请求体，不含标题）—— 同一次请求，只是标题变了；
/// 3. 规范化标题唯一 —— 章节换了地址，但两侧各只有一个同名候选；
/// 4. 剩下的才算删除 / 新增；同名但多候选的标成「不确定」，**不合并**。
///
/// 顺序变化用「已配对章节按旧索引排序后的新索引序列」的最长上升子序列判断：
/// 保留 LIS 就相当于「最少挪动多少章能让顺序一致」，末尾追加新章不会被误报成乱序。
enum RemoteCatalogDiff {
    static func compare(old: [RemoteCatalogEntry], new: [RemoteCatalogEntry]) -> RemoteCatalogDiffResult {
        var oldMatched = [Bool](repeating: false, count: old.count)
        var newMatched = [Bool](repeating: false, count: new.count)
        var pairing: [Int: Int] = [:]                       // newIndex -> oldIndex
        var kinds: [Int: RemoteCatalogChangeKind] = [:]

        // 1) id 完全一致
        var oldByID: [String: [Int]] = [:]
        for (index, entry) in old.enumerated() { oldByID[entry.id, default: []].append(index) }
        for (index, entry) in new.enumerated() {
            guard var candidates = oldByID[entry.id], !candidates.isEmpty else { continue }
            let matched = candidates.removeFirst()
            oldByID[entry.id] = candidates
            oldMatched[matched] = true
            newMatched[index] = true
            pairing[index] = matched
            kinds[index] = .unchanged
        }

        // 2) anchor 一致：同一次请求，标题变了
        var oldByAnchor: [String: [Int]] = [:]
        for (index, entry) in old.enumerated() where !oldMatched[index] {
            guard !entry.anchor.isEmpty else { continue }
            oldByAnchor[entry.anchor, default: []].append(index)
        }
        var newByAnchor: [String: [Int]] = [:]
        for (index, entry) in new.enumerated() where !newMatched[index] {
            guard !entry.anchor.isEmpty else { continue }
            newByAnchor[entry.anchor, default: []].append(index)
        }
        for (anchor, newIndices) in newByAnchor where newIndices.count == 1 {
            guard let oldIndices = oldByAnchor[anchor], oldIndices.count == 1 else { continue }
            let newIndex = newIndices[0]
            let oldIndex = oldIndices[0]
            oldMatched[oldIndex] = true
            newMatched[newIndex] = true
            pairing[newIndex] = oldIndex
            // 只差 &nbsp; / 全角空格这类空白时不算改标题，避免把站点噪声当成内容变化。
            kinds[newIndex] = old[oldIndex].normalizedTitle == new[newIndex].normalizedTitle
                ? .unchanged
                : .renamed
        }

        // 3) 规范化标题唯一：章节换址
        var oldByCore: [String: [Int]] = [:]
        for (index, entry) in old.enumerated() where !oldMatched[index] {
            let core = ChapterMatcher.coreTitle(entry.name)
            guard !core.isEmpty else { continue }
            oldByCore[core, default: []].append(index)
        }
        var newByCore: [String: [Int]] = [:]
        for (index, entry) in new.enumerated() where !newMatched[index] {
            let core = ChapterMatcher.coreTitle(entry.name)
            guard !core.isEmpty else { continue }
            newByCore[core, default: []].append(index)
        }
        for (core, newIndices) in newByCore where newIndices.count == 1 {
            guard let oldIndices = oldByCore[core], oldIndices.count == 1 else { continue }
            let newIndex = newIndices[0]
            let oldIndex = oldIndices[0]
            oldMatched[oldIndex] = true
            newMatched[newIndex] = true
            pairing[newIndex] = oldIndex
            kinds[newIndex] = .relocated
        }

        // 4) 顺序：已配对章节按旧索引排序，看新索引序列的最长上升子序列
        let orderedPairs = pairing.map { (newIndex: $0.key, oldIndex: $0.value) }
            .sorted { $0.oldIndex < $1.oldIndex }
        let keptNewIndices = longestIncreasingSubsequence(orderedPairs.map(\.newIndex))
        let movedNewIndices = Set(orderedPairs.map(\.newIndex)).subtracting(keptNewIndices)

        // 5) 剩余：新增 / 删除 + 同名多候选的「不确定」
        var addedRows: [Int: RemoteCatalogRow] = [:]
        var addedByCore: [String: [Int]] = [:]
        for index in new.indices where !newMatched[index] {
            let core = ChapterMatcher.coreTitle(new[index].name)
            if !core.isEmpty { addedByCore[core, default: []].append(index) }
            addedRows[index] = RemoteCatalogRow(id: new[index].id,
                                                kind: .added,
                                                isOrderChanged: false,
                                                isUncertain: false,
                                                oldIndex: nil,
                                                newIndex: index,
                                                oldTitle: "",
                                                newTitle: new[index].name,
                                                note: "新目录中多出的章节")
        }

        var removedRows: [RemoteCatalogRow] = []
        for index in old.indices where !oldMatched[index] {
            let core = ChapterMatcher.coreTitle(old[index].name)
            let sameNameNew = addedByCore[core] ?? []
            var row = RemoteCatalogRow(id: old[index].id,
                                       kind: .removed,
                                       isOrderChanged: false,
                                       isUncertain: false,
                                       oldIndex: index,
                                       newIndex: nil,
                                       oldTitle: old[index].name,
                                       newTitle: "",
                                       note: "新目录中已不存在的章节")
            if !sameNameNew.isEmpty {
                // 同名但候选不唯一：可能是同一章改名/换址，也可能真的是两章，交给用户判断。
                row.isUncertain = true
                row.note = "有 \(sameNameNew.count) 个同名的新章节，无法确定是否为同一章，未合并"
                for newIndex in sameNameNew {
                    addedRows[newIndex]?.isUncertain = true
                    addedRows[newIndex]?.note = "有同名旧章节已消失，无法确定是否为同一章，未合并"
                }
            }
            removedRows.append(row)
        }

        var rows: [RemoteCatalogRow] = []
        for index in new.indices {
            if let oldIndex = pairing[index] {
                let kind = kinds[index] ?? .unchanged
                let isMoved = movedNewIndices.contains(index)
                var note: String
                switch kind {
                case .unchanged:
                    note = isMoved ? "内容未变，顺序被调整" : "未变化"
                case .renamed:
                    note = "同一次请求，章节名由「\(old[oldIndex].name)」变为「\(new[index].name)」"
                case .relocated:
                    note = "章节地址或请求参数变化"
                case .added, .removed:
                    note = ""
                }
                if isMoved && kind != .unchanged {
                    note += "；顺序也被调整"
                }
                rows.append(RemoteCatalogRow(id: new[index].id,
                                             kind: kind,
                                             isOrderChanged: isMoved,
                                             isUncertain: false,
                                             oldIndex: oldIndex,
                                             newIndex: index,
                                             oldTitle: old[oldIndex].name,
                                             newTitle: new[index].name,
                                             note: note))
            } else if let row = addedRows[index] {
                rows.append(row)
            }
        }
        rows.append(contentsOf: removedRows)

        return RemoteCatalogDiffResult(rows: rows, oldCount: old.count, newCount: new.count)
    }

    /// 返回最长上升子序列对应的元素（不是下标，是值）。
    /// 值唯一（章节新索引），可以直接用集合比较。
    static func longestIncreasingSubsequence(_ values: [Int]) -> Set<Int> {
        guard !values.isEmpty else { return [] }
        var tails: [Int] = []            // tails[k] = 长度为 k+1 的上升子序列的结尾最小值
        var tailsIndex: [Int] = []       // 对应的 values 下标
        var previous = [Int](repeating: -1, count: values.count)

        for (index, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if tails[mid] < value { low = mid + 1 } else { high = mid }
            }
            if low > 0 { previous[index] = tailsIndex[low - 1] }
            if low == tails.count {
                tails.append(value)
                tailsIndex.append(index)
            } else {
                tails[low] = value
                tailsIndex[low] = index
            }
        }

        var result = Set<Int>()
        var cursor = tailsIndex.last ?? -1
        while cursor >= 0 {
            result.insert(values[cursor])
            cursor = previous[cursor]
        }
        return result
    }
}
