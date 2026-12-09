import SwiftUI

struct AnnotationTarget {
    let chapter: Int
    let offset: Int
}

struct AnnotationsSheet: View {
    @ObservedObject var vm: ReaderViewModel
    let theme: ReadingTheme
    let onSelect: (AnnotationTarget) -> Void

    private enum Tab: String, CaseIterable, Identifiable {
        case bookmarks = "书签"
        case highlights = "笔记与高亮"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .bookmarks

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if tab == .bookmarks {
                    if vm.bookmarks.isEmpty {
                        emptyState(text: "还没有书签，点击右上角书签按钮添加")
                    } else {
                        List {
                            ForEach(vm.bookmarks) { bookmark in
                                Button {
                                    onSelect(AnnotationTarget(chapter: bookmark.chapterIndex, offset: bookmark.location))
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(bookmark.chapterTitle)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                        Text(bookmark.previewText)
                                            .font(.system(size: 13))
                                            .lineLimit(2)
                                            .foregroundStyle(.primary)
                                        Text(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        vm.deleteBookmark(bookmark)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                } else {
                    if vm.highlights.isEmpty {
                        emptyState(text: "长按正文选择文字，可添加高亮或笔记")
                    } else {
                        List {
                            ForEach(vm.highlights) { highlight in
                                Button {
                                    onSelect(AnnotationTarget(chapter: highlight.chapterIndex, offset: highlight.location))
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(Color(hex: highlight.colorHex))
                                                .frame(width: 3, height: 13)
                                            Text(highlight.text)
                                                .font(.system(size: 13))
                                                .lineLimit(3)
                                                .foregroundStyle(.primary)
                                        }
                                        if !highlight.note.isEmpty {
                                            Text(highlight.note)
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Text(highlight.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        vm.deleteHighlight(highlight)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                }
            }
            .navigationTitle("书签与笔记")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func emptyState(text: String) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "bookmark")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
    }
}

struct NoteEditorSheet: View {
    let draft: ReaderNoteDraft
    let theme: ReadingTheme
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var note = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(draft.text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                TextEditor(text: $note)
                    .font(.system(size: 15))
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 110)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if note.isEmpty {
                            Text("写下你的想法…")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary.opacity(0.7))
                                .padding(.top, 16)
                                .padding(.leading, 13)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .padding(16)
            .navigationTitle("阅读笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(note) }
                        .disabled(note.trimmed.isEmpty)
                }
            }
            .onAppear { focused = true }
        }
    }
}

struct ReadingStatisticsView: View {
    @ObservedObject var vm: ReaderViewModel

    var body: some View {
        NavigationStack {
            List {
                Section("本书") {
                    LabeledContent("书名", value: vm.book.title)
                    LabeledContent("累计阅读", value: vm.book.readingTimeLabel)
                    LabeledContent("阅读进度", value: vm.progressPercentText)
                    LabeledContent("章节数", value: "\(vm.chapters.count) 章")
                    LabeledContent("书签", value: "\(vm.bookmarks.count) 条")
                    LabeledContent("高亮与笔记", value: "\(vm.highlights.count) 条")
                    if let date = vm.book.lastReadDate {
                        LabeledContent("上次阅读", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Section("设置") {
                    LabeledContent("翻页方式", value: vm.settings.transitionType.title)
                    LabeledContent("阅读模式", value: vm.settings.readingMode.title)
                    LabeledContent("字体", value: vm.settings.fontID.displayName)
                    LabeledContent("字号", value: "\(Int(vm.settings.fontSize)) pt")
                }
            }
            .navigationTitle("阅读统计")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
