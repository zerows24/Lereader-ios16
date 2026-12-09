import SwiftUI

/// 远程书籍刷新目录：取新目录 → 看差异 → 确认 → 完成。
///
/// 刻意不做成「一键刷新」：目录变化会牵动阅读进度，必须先让用户看清差异再提交。
struct RemoteCatalogRefreshView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings

    let book: Book
    @StateObject private var vm: RemoteCatalogRefreshViewModel

    @State private var showChapterPicker = false
    @State private var confirmNeedsAttention = false

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    init(book: Book) {
        self.book = book
        let link = book.remoteLink ?? RemoteBookLink(sourceID: UUID(),
                                                     sourceURL: "",
                                                     sourceName: book.publisher,
                                                     bookURL: book.identifier,
                                                     bookName: book.title,
                                                     author: book.author)
        _vm = StateObject(wrappedValue: RemoteCatalogRefreshViewModel(book: book, link: link))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch vm.phase {
                case .loading: loadingState
                case .failed: failedState
                case .ready: readyState
                case .committed: committedState
                }
            }
            .navigationTitle("刷新目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        vm.close()
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showChapterPicker) {
                ChapterPickerView(titles: vm.plan?.chapters.map(\.name) ?? [],
                                  selectedIndex: vm.plan?.progress.newIndex) { index in
                    vm.chooseChapter(index: index)
                    showChapterPicker = false
                }
            }
            .alert("确认更新目录？", isPresented: $confirmNeedsAttention) {
                Button("更新目录") { commit() }
                Button("再想想", role: .cancel) {}
            } message: {
                Text(attentionMessage)
            }
            .onAppear { vm.start() }
            .onDisappear { vm.close() }
        }
        .tint(accent)
    }

    // MARK: - 加载 / 失败

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("正在获取最新目录…")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text("只请求这一本书的原书源，不会重新搜索，也不会改动书架信息。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button("取消") { cancelAndClose() }
                .font(.system(size: 13))
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.orange)
            Text(vm.errorMessage ?? "刷新失败")
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Text("原目录与阅读进度都保持原样。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("重试") { vm.retry() }
                    .buttonStyle(.borderedProminent)
                if vm.canForce {
                    Button("仍要刷新") { vm.forceRefresh() }
                        .buttonStyle(.bordered)
                }
            }
            .font(.system(size: 13))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 预览

    private var readyState: some View {
        List {
            Section { headerCard.listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)) }
                .listRowBackground(Color.clear)

            if let diff = vm.plan?.diff, diff.hasChanges {
                Section("目录差异") {
                    statsGrid(diff)
                    filterChips(diff)
                    ForEach(vm.visibleRows) { row in
                        diffRow(row)
                    }
                    if vm.rowOverflow > 0 {
                        Text("还有 \(vm.rowOverflow) 条未显示，可用上方筛选缩小范围。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section("目录差异") {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(.green)
                        Text(vm.plan?.diff == nil ? "首次刷新，没有可对比的历史目录" : "目录内容与上次一致")
                            .font(.system(size: 13))
                    }
                }
            }

            Section("阅读进度") { progressCard }

            if let warnings = vm.plan?.warnings, !warnings.isEmpty {
                Section("提示") {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                Button {
                    requestCommit()
                } label: {
                    HStack {
                        Spacer()
                        if vm.isCommitting {
                            ProgressView().padding(.trailing, 4)
                        }
                        Text(vm.isCommitting ? "正在更新…" : "确认更新目录")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                    }
                }
                .disabled(!vm.canCommit)
                if let error = vm.commitError {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
                Button("取消刷新", role: .cancel) { cancelAndClose() }
                    .font(.system(size: 13))
            }
        }
        .listStyle(.insetGrouped)
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: 6) {
                Text("书源：\(vm.currentSourceName)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                if vm.sourceMissing {
                    Text("书源已删除")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
            }
            HStack(spacing: 8) {
                Text("\(vm.plan?.previousCount ?? 0) 章")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("\(vm.plan?.newCount ?? 0) 章")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
            }
            Text(vm.baselineLabel)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func statsGrid(_ diff: RemoteCatalogDiffResult) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                  spacing: 10) {
            statCell("新增", diff.added.count, .green)
            statCell("删除", diff.removed.count, .red)
            statCell("标题变化", diff.renamed.count + diff.relocated.count, .orange)
            statCell("顺序调整", diff.reordered.count, .blue)
            statCell("不确定", diff.uncertain.count, .purple)
            statCell("未变化", diff.unchangedCount, .secondary)
        }
        .padding(.vertical, 2)
    }

    private func statCell(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(value == 0 ? Color.secondary : color)
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func filterChips(_ diff: RemoteCatalogDiffResult) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(RemoteCatalogRefreshViewModel.Filter.allCases) { filter in
                    let count = vm.count(for: filter)
                    Button {
                        vm.filter = filter
                    } label: {
                        HStack(spacing: 3) {
                            Text(filter.title)
                            Text("\(count)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11.5, weight: vm.filter == filter ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(vm.filter == filter ? accent : Color.primary)
                        .background(vm.filter == filter ? accent.opacity(0.12) : Color.primary.opacity(0.05),
                                    in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(count == 0 && filter != .changes && filter != .all)
                    .opacity(count == 0 && filter != .changes && filter != .all ? 0.4 : 1)
                }
                .padding(.vertical, 2)
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func diffRow(_ row: RemoteCatalogRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(row.displayIndex.map { "\($0 + 1)" } ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.displayTitle)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    if row.kind == .removed {
                        Text("已删除")
                            .font(.system(size: 9.5))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.red.opacity(0.12), in: Capsule())
                            .foregroundStyle(.red)
                    }
                    if row.isUncertain {
                        Text("不确定")
                            .font(.system(size: 9.5))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.purple.opacity(0.12), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }
                if row.kind == .renamed {
                    Text(row.oldTitle)
                        .font(.system(size: 11))
                        .strikethrough()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if row.kind != .unchanged && !row.note.isEmpty {
                    Text(row.note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if row.isOrderChanged, let old = row.oldIndex, let new = row.newIndex, old != new {
                    Text("位置：第 \(old + 1) 章 → 第 \(new + 1) 章")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            kindBadge(row.kind)
        }
    }

    private func kindBadge(_ kind: RemoteCatalogChangeKind) -> some View {
        let color: Color
        switch kind {
        case .unchanged: color = .secondary
        case .added: color = .green
        case .removed: color = .red
        case .renamed: color = .orange
        case .relocated: color = .orange
        }
        return Text(kind.label)
            .font(.system(size: 9.5))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.1), in: Capsule())
    }

    // MARK: - 进度

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let progress = vm.plan?.progress {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "book.closed")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("原阅读章节")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(progress.oldTitle)
                            .font(.system(size: 13))
                            .lineLimit(2)
                        if progress.oldOffset > 0 {
                            Text("章内位置 \(progress.oldOffset) 字")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("新目录对应章节")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        if let chapter = vm.plan?.matchedChapter {
                            Text(chapter.name)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(2)
                            Text("第 \((vm.plan?.progress.newIndex ?? 0) + 1) 章 · \(progress.policy.label)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        } else if progress.policy == .keptOld {
                            Text("不改动阅读进度，只更新目录基线")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("还没有确定新章节")
                                .font(.system(size: 13))
                                .foregroundStyle(.orange)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(progress.match.kind.label)
                        .font(.system(size: 10))
                        .foregroundStyle(progress.match.kind.isReliable ? Color.green : Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((progress.match.kind.isReliable ? Color.green : Color.orange).opacity(0.12),
                                    in: Capsule())
                    Text("可信度 \(Int((progress.match.confidence * 100).rounded()))%")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    if progress.originRemoved {
                        Text("原章节已不存在")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }

                Text(offsetLabel(progress))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Text(progress.note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if vm.needsDecision {
                    HStack(spacing: 10) {
                        Button("选择章节") { showChapterPicker = true }
                            .buttonStyle(.borderedProminent)
                            .font(.system(size: 12))
                        Button("保留旧进度") { vm.keepOldProgress() }
                            .buttonStyle(.bordered)
                            .font(.system(size: 12))
                    }
                    .padding(.top, 2)
                    Text("保留旧进度不会静默重置阅读位置，但新目录里已没有这一章，之后打开可能停在相近位置。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if vm.plan?.progress.policy == .keptOld {
                    Button("改回自动定位") { vm.retry() }
                        .font(.system(size: 12))
                } else {
                    Button("重新选择章节") { showChapterPicker = true }
                        .font(.system(size: 12))
                }
            }
        }
    }

    private func offsetLabel(_ progress: RemoteProgressMigration) -> String {
        switch progress.policy {
        case .preserved:
            if let length = progress.verifiedLength {
                return "章内位置已按新正文（\(length) 字）校验，保留 \(progress.newOffset) 字"
            }
            return "保留章内位置 \(progress.newOffset) 字"
        case .dropped, .locatedAtPrevious, .locatedAtNext:
            return "定位到新章节开头"
        case .needsChoice:
            return "尚未确定章内位置"
        case .keptOld:
            return "保留原进度 \(progress.oldOffset) 字"
        }
    }

    // MARK: - 完成

    private var committedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.green)
            Text("目录已更新")
                .font(.system(size: 16, weight: .semibold))
            if let result = vm.commitResult {
                Text("现在共 \(result.chapterCount) 章")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                if let index = result.chapterIndex, let plan = vm.plan,
                   plan.chapters.indices.contains(index) {
                    Text("阅读位置：第 \(index + 1) 章 · \(plan.chapters[index].name)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                } else {
                    Text("阅读进度保持原样")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if result.cacheRemoved > 0 {
                    Text("已清理 \(result.cacheRemoved) 个失效章节缓存")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Button("完成") { dismiss() }
                .buttonStyle(.borderedProminent)
                .font(.system(size: 13))
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 动作

    private var attentionMessage: String {
        guard let progress = vm.plan?.progress else { return "" }
        if progress.match.kind == .fuzzy {
            return "章节是按标题相似度定位的（\(Int((progress.match.confidence * 100).rounded()))%），会从新章节开头开始阅读。"
        }
        return progress.note
    }

    private func requestCommit() {
        guard let progress = vm.plan?.progress else { return }
        let needsAttention = progress.match.kind == .fuzzy
            || progress.policy == .locatedAtPrevious
            || progress.policy == .locatedAtNext
        if needsAttention {
            confirmNeedsAttention = true
        } else {
            commit()
        }
    }

    private func commit() {
        vm.commit()
    }

    private func cancelAndClose() {
        vm.cancel()
        dismiss()
    }
}
