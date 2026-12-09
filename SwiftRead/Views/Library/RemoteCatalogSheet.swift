import SwiftUI

/// 远程书籍的完整目录。
///
/// 详情页只放「第一章 + 最新一章」两行，完整目录在这里按需展开：
/// 支持筛选、标出上次读到的一章，点任意章节直接进正文。
/// 入架与打开阅读器仍由详情页负责，这里只回传章节索引。
struct RemoteCatalogSheet: View {
    let chapters: [RemoteChapter]
    /// 书架里记录的当前章节（`RemoteChapter.id`）；对不上就不标，绝不猜。
    var currentChapterKey: String?
    var onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""

    private var accent: Color { Color(hex: appSettings.appAccentHex) }
    private var themeText: Color { accent.legibleOnDark(colorScheme == .dark) }

    private struct Item: Identifiable {
        let index: Int
        let chapter: RemoteChapter
        var id: String { "\(index)#\(chapter.id)" }
    }

    private var items: [Item] {
        let all = chapters.enumerated().map { Item(index: $0.offset, chapter: $0.element) }
        let key = query.trimmed
        guard !key.isEmpty else { return all }
        return all.filter { $0.chapter.name.localizedCaseInsensitiveContains(key) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        row(item)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("共 \(chapters.count) 章")
                        if !query.trimmed.isEmpty {
                            Text("· 筛出 \(items.count) 章")
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("点任意章节直接进入正文；章节内容由当前书源实时获取。")
                        .font(.system(size: 10.5))
                }
            }
            .listStyle(.plain)
            .searchable(text: $query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "筛选章节")
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .tint(themeText)
    }

    private func row(_ item: Item) -> some View {
        let isCurrent = currentChapterKey.map { $0 == item.chapter.id } ?? false
        return Button {
            onSelect(item.index)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Text(item.chapter.name)
                    .font(.system(size: 14, weight: isCurrent ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 6)

                if isCurrent {
                    Text("上次读到")
                        .font(.system(size: 10))
                        .foregroundStyle(themeText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(themeText.opacity(0.12), in: Capsule())
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}
