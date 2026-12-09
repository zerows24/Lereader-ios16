import SwiftUI

struct TOCSheet: View {
    @ObservedObject var vm: ReaderViewModel
    let theme: ReadingTheme
    let onSelect: (TOCItem) -> Void

    @State private var query = ""

    private var items: [TOCItem] {
        if let epub = vm.document as? EPUBDocument, !epub.toc.isEmpty {
            return epub.toc
        }
        return vm.chapters
            .filter { !$0.isContinuation }
            .map { TOCItem(title: $0.title, href: $0.href ?? "", level: $0.level, chapterIndex: $0.index) }
    }

    private var filteredItems: [TOCItem] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(keyword) }
    }

    /// 当前阅读章节对应的目录项。
    ///
    /// 以阅读器真实状态 `vm.currentChapter`（章节索引）为准——TXT / EPUB / 在线书
    /// 都映射到同一章节数组；匹配用稳定索引而不是标题，避免同名章节误定位。
    private var currentItem: TOCItem? {
        guard vm.chapters.indices.contains(vm.currentChapter) else { return nil }
        return items.first { $0.chapterIndex == vm.currentChapter }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if filteredItems.isEmpty {
                        Text(items.isEmpty ? "这本书没有可用的目录" : "没有匹配的章节")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(filteredItems) { item in
                        tocRow(item)
                    }
                }
                .listStyle(.plain)
                .searchable(text: $query,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "搜索章节")
                .autocorrectionDisabled()
                .onAppear {
                    locateCurrentChapter(proxy)
                    Task { await vm.refreshTOCCacheStates() }
                }
                // 章节列表异步补全（在线书动态加载）后，目录数据到位时再定位一次。
                .onChange(of: items.count) { _ in
                    locateCurrentChapter(proxy)
                }
                // 目录打开期间章节被切换（如搜索跳章）时同步移动定位。
                .onChange(of: vm.currentChapter) { _ in
                    locateCurrentChapter(proxy)
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// 单行目录项。未缓存正文的章节用次级灰显示，当前章保持选中样式优先。
    @ViewBuilder
    private func tocRow(_ item: TOCItem) -> some View {
        let isCurrent = item.chapterIndex == vm.currentChapter
        // 本地书 / 缓存状态未知的章节视为已缓存；只有明确查到「无正文缓存」才置灰。
        let cached = item.chapterIndex == nil || vm.cachedChapterIndexes.contains(item.chapterIndex!)
        Button {
            onSelect(item)
        } label: {
            HStack(spacing: 8) {
                if isCurrent {
                    Capsule()
                        .fill(theme.accent)
                        .frame(width: 3, height: 14)
                }
                Text(item.title)
                    .font(.system(size: 14, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? theme.accent : (cached ? .primary : .secondary))
                    .lineLimit(2)
                    .padding(.leading, CGFloat(min(item.level, 3)) * 14)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isCurrent ? theme.accent.opacity(0.08) : Color.clear)
    }

    /// 把目录滚动到当前阅读章节，并尽量停在可视区域中间。
    ///
    /// - 只在未输入搜索词时定位，避免打断用户正在筛选的列表。
    /// - `anchor: .center` 让目标行落在可视区中部，而不是贴顶。
    /// - `onAppear` 里先派发到下一个 runloop，等 List 完成首次布局再滚动，
    ///   否则长目录下 scrollTo 可能被布局吞掉。
    private func locateCurrentChapter(_ proxy: ScrollViewProxy) {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let target = currentItem else { return }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(target.id, anchor: .center)
            }
        }
    }
}
