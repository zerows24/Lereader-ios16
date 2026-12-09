import Foundation

/// 书架管理模式的选择状态：网格与列表共用同一份，按书籍唯一 ID 记录，
/// 不依赖数组下标，因此排序、刷新、切换视图都不会错位。
@MainActor
final class LibrarySelectionModel: ObservableObject {
    /// 是否处于书籍管理模式。
    @Published private(set) var isManaging = false
    /// 已选中的书籍 ID（稳定标识，不随排序变化）。
    @Published private(set) var selectedIDs: Set<UUID> = []

    var count: Int { selectedIDs.count }
    var hasSelection: Bool { !selectedIDs.isEmpty }

    /// 进入管理模式，同时清空上一次可能残留的选择。
    func enter() {
        selectedIDs.removeAll()
        isManaging = true
    }

    /// 退出管理模式，临时选择一并清空。
    func exit() {
        isManaging = false
        selectedIDs.removeAll()
    }

    func isSelected(_ book: Book) -> Bool {
        selectedIDs.contains(book.id)
    }

    func toggle(_ book: Book) {
        if selectedIDs.contains(book.id) {
            selectedIDs.remove(book.id)
        } else {
            selectedIDs.insert(book.id)
        }
    }

    /// 全选当前范围内的书籍；若这些书籍已全部选中，则取消它们的选择。
    func toggleSelectAll(in books: [Book]) {
        let ids = Set(books.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedIDs) {
            selectedIDs.subtract(ids)
        } else {
            selectedIDs.formUnion(ids)
        }
    }

    /// 当前范围内的书籍是否已全部选中（空范围视为未全选）。
    func allSelected(in books: [Book]) -> Bool {
        guard !books.isEmpty else { return false }
        return books.allSatisfy { selectedIDs.contains($0.id) }
    }

    /// 只保留仍在当前展示范围内的书籍，避免「看不见的书籍」被批量删除。
    /// 搜索、只看收藏、书籍数量变化时调用。
    func prune(keeping books: [Book]) {
        guard !selectedIDs.isEmpty else { return }
        selectedIDs.formIntersection(Set(books.map(\.id)))
    }

    func clear() {
        selectedIDs.removeAll()
    }
}
