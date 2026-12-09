import SwiftUI

#if DEBUG
/// 临时性能埋点：统计搜索页 body 求值次数与范围解析（rawJSON 反序列化）耗时。
/// 只在 DEBUG 构建生效，定位完成后保留 body 计数、移除解析计时。
@MainActor
final class SearchPerfProbe {
    static let shared = SearchPerfProbe()
    var bodyEvals = 0
    var resolveCalls = 0
    var resolveTotalMS: Double = 0
    private var lastReportAt = Date()
    private var lastReportedBody = 0
    private var lastReportedResolveMS: Double = 0

    func noteBody() {
        bodyEvals += 1
        reportIfNeeded()
    }

    func measureResolve(_ block: () -> SearchScopeResolution) -> SearchScopeResolution {
        let start = Date()
        let result = block()
        resolveCalls += 1
        resolveTotalMS += Date().timeIntervalSince(start) * 1000
        reportIfNeeded()
        return result
    }

    private func reportIfNeeded() {
        let now = Date()
        let window = now.timeIntervalSince(lastReportAt)
        guard window >= 5 else { return }
        let bodyDelta = bodyEvals - lastReportedBody
        let parseDelta = resolveTotalMS - lastReportedResolveMS
        lastReportAt = now
        lastReportedBody = bodyEvals
        lastReportedResolveMS = resolveTotalMS
        print("[SearchPerf] body=\(bodyEvals) resolveCalls=\(resolveCalls)"
              + " window5s: bodies=\(bodyDelta) parse=\(Int(parseDelta))ms"
              + " parsePerBody=\(bodyDelta > 0 ? String(format: "%.1f", parseDelta / Double(bodyDelta)) : "0")ms")
    }
}
#endif

/// 全局搜索页。
///
/// 独立的 Tab 页面，不是发现页的子页：搜索范围默认「全部已启用书源」，
/// 从某个书源页进入时由 `TabRouter` 带着书源上下文切过来，范围自动锁定该书源。
///
/// 搜索执行全部复用 M15-B：`MultiSourceSearchEngine`（并发、限流、单源失败分类）
/// + `BookSourceService.search`（规则执行）。本页只负责状态、范围、精确过滤与展示。
struct GlobalSearchView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @EnvironmentObject private var router: TabRouter
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var store = BookSourceStore.shared
    @StateObject private var vm = GlobalSearchViewModel()

    @State private var showScopePicker = false
    @State private var detail: SearchDetailTarget?
    @FocusState private var inputFocused: Bool

    private var accent: Color { Color(hex: appSettings.appAccentHex) }
    /// 深色模式下主题色发暗，文字与胶囊统一用提亮后的版本。
    private var themeText: Color { accent.legibleOnDark(colorScheme == .dark) }

    /// 当前范围能真正请求到的书源（停用 / 删除 / 无搜索规则都会在这里被挡掉）。
    ///
    /// 缓存而非每次渲染现算：范围解析要对全部书源逐条执行规则探测，
    /// 而本页常驻 TabView 且订阅了 TabRouter / AppSettings，任何全局状态变化
    /// 都会触发重渲染——把解析放进渲染路径会让每次 Tab 切换都全量反序列化书源。
    /// 这里只在范围或书源集合真实变化时重算一次。
    @State private var resolution: SearchScopeResolution = SearchScopeResolution()
    @State private var scopeTitle = "全部书源"

    private func refreshScopeResolution() {
        #if DEBUG
        resolution = SearchPerfProbe.shared.measureResolve {
            SearchScopeResolver.resolve(vm.scope, all: store.sources)
        }
        #else
        resolution = SearchScopeResolver.resolve(vm.scope, all: store.sources)
        #endif
        scopeTitle = SearchScopeResolver.title(for: vm.scope, all: store.sources)
    }

    var body: some View {
        #if DEBUG
        let _ = SearchPerfProbe.shared.noteBody()
        #endif
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea()

                VStack(spacing: 0) {
                    scopeBar
                    Divider().opacity(0.4)
                    content
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            // 底部输入区跟着安全区走：键盘弹出时自动抬到键盘上方，列表高度同步收缩。
            .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
            .sheet(item: $detail) { target in
                RemoteBookDetailView(book: target.book, source: target.source)
                    .environmentObject(appSettings)
            }
            .sheet(isPresented: $showScopePicker) {
                SearchScopePickerView(sources: store.sources, scope: $vm.scope)
                    .environmentObject(appSettings)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .task {
                refreshScopeResolution()
                applyPendingScopeIfNeeded()
            }
            .onChange(of: router.searchScopeRequest) { _ in applyPendingScopeIfNeeded() }
            .onChange(of: vm.scope) { _ in refreshScopeResolution() }
            .onChange(of: store.sources) { _ in
                // 书源被删除：范围收回「全部书源」，不留一个指向已删除 ID 的选择。
                let sanitized = SearchScopeResolver.sanitized(vm.scope, all: store.sources)
                if sanitized != vm.scope { vm.scope = sanitized }
                refreshScopeResolution()
            }
        }
        .tint(accent)
    }

    // MARK: - 顶部：范围 + 精确搜索

    private var scopeBar: some View {
        HStack(spacing: 10) {
            Button {
                inputFocused = false
                showScopePicker = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: vm.scope == .allEnabled ? "square.stack.3d.up" : "books.vertical")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(scopeTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(resolution.isValid ? themeText : Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background((resolution.isValid ? themeText : Color.orange).opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索范围：\(scopeTitle)，轻点更改")

            Spacer(minLength: 0)

            Toggle(isOn: $vm.exactSearch) {
                Text("精确搜索")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize()
            .accessibilityLabel("精确搜索，只显示书名或作者与关键词完全一致的结果")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - 中间：结果

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                statusCard
                resultRows
                failureRows
            }
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder
    private var statusCard: some View {
        switch vm.phase {
        case .idle:
            idleCard
        case .searching:
            searchingCard
        case .finished, .cancelled:
            summaryCard
        }
    }

    private var idleCard: some View {
        card {
            if let issue = resolution.issue {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(issue.message)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                        HStack(spacing: 14) {
                            if vm.scope != .allEnabled {
                                Button("改用全部书源") { vm.scope = .allEnabled }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(themeText)
                            }
                            if issue == .noSources {
                                Button("去设置书源") { router.selection = .settings }
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(themeText)
                            }
                        }
                        .padding(.top, 1)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text(vm.scope == .allEnabled
                         ? "将同时搜索 \(resolution.sources.count) 个已启用书源"
                         : "只搜索《\(scopeTitle)》")
                        .font(.system(size: 13, weight: .medium))
                    Text("输入书名或作者后开始搜索。结果会标注来源书源，不同来源的同一本书各自保留。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                }
            }
        }
    }

    private var searchingCard: some View {
        card {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text("正在搜索 \(vm.totalCount) 个书源…（\(vm.completedCount)/\(vm.totalCount)）")
                        .font(.system(size: 13, weight: .medium))
                    Text(vm.rawHits.isEmpty
                         ? "首个书源返回后结果会立即出现"
                         : "已返回 \(vm.rawHits.count) 条结果，其余书源仍在请求")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button("取消") { vm.cancel() }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(themeText)
            }
        }
    }

    private var summaryCard: some View {
        card {
            VStack(alignment: .leading, spacing: 4) {
                Text(summaryHeadline)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(vm.summary?.allFailed == true ? Color.orange : Color.primary)
                Text(summaryDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }

    private var summaryHeadline: String {
        if vm.phase == .cancelled { return "搜索已取消，下面是已返回的结果" }
        guard let summary = vm.summary else { return "搜索完成" }
        if summary.allFailed { return "所有书源都没能完成搜索" }
        if vm.hits.isEmpty {
            return vm.exactSearch && vm.hiddenByExactCount > 0
                ? "精确搜索没有匹配的结果"
                : "没有找到相关书籍"
        }
        return "共 \(vm.hits.count) 条结果，来自 \(summary.succeeded) 个书源"
    }

    private var summaryDetail: String {
        guard let summary = vm.summary else { return "" }
        var parts: [String] = ["成功 \(summary.succeeded)"]
        if summary.failed > 0 { parts.append("失败 \(summary.failed)") }
        if summary.cancelled > 0 { parts.append("取消 \(summary.cancelled)") }
        let pending = summary.total - summary.succeeded - summary.failed - summary.cancelled
        if pending > 0 { parts.append("未开始 \(pending)") }
        if vm.exactSearch, vm.hiddenByExactCount > 0 {
            parts.append("精确匹配已过滤 \(vm.hiddenByExactCount) 条")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var resultRows: some View {
        if vm.phase != .idle {
            if vm.hits.isEmpty {
                emptyResultCard
            } else {
                ForEach(vm.hits) { hit in
                    VStack(spacing: 0) {
                        Button {
                            open(hit)
                        } label: {
                            SearchResultRow(hit: hit, accent: accent)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 83)
                    }
                }
            }
        }
    }

    private var emptyResultCard: some View {
        card {
            VStack(alignment: .leading, spacing: 5) {
                Text(vm.phase == .searching ? "还没有解析出结果…" : "没有匹配的书籍")
                    .font(.system(size: 13, weight: .medium))
                Text(emptyResultHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }

    private var emptyResultHint: String {
        if vm.phase == .searching { return "其余书源仍在请求，结果会自动补上。" }
        if vm.exactSearch, vm.hiddenByExactCount > 0 {
            return "已有 \(vm.hiddenByExactCount) 条结果因为书名或作者与关键词不完全一致被过滤；关闭精确搜索即可查看。"
        }
        if let summary = vm.summary, summary.allFailed {
            return "所有书源都请求失败。可以在下方查看每个书源的具体原因，或稍后重试。"
        }
        return "换个关键词试试，也可以检查当前范围里的书源是否可用。"
    }

    @ViewBuilder
    private var failureRows: some View {
        if !vm.failedResults.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(vm.failedResults.count) 个书源失败")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 6)

                ForEach(vm.failedResults) { result in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(result.sourceName)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(result.failure?.label ?? "失败")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                        if let text = result.errorText, !text.trimmed.isEmpty {
                            Text(text)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 12)
    }

    // MARK: - 底部：输入区

    private var inputBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.4)
            HStack(spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("书名或作者", text: $vm.keyword)
                        .font(.system(size: 14))
                        .focused($inputFocused)
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { submit() }

                    if !vm.keyword.isEmpty {
                        Button {
                            clearInput()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空输入")
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 38)
                .background(Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button {
                    submit()
                } label: {
                    Text("搜索")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 56, height: 38)
                        .background(vm.canSearch && resolution.isValid ? accent : Color.primary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(vm.canSearch && resolution.isValid ? Color.white : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!vm.canSearch || !resolution.isValid)
                .accessibilityLabel("搜索")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    // MARK: - 动作

    /// 键盘 Search 与按钮共用同一个入口，避免两套执行逻辑。
    private func submit() {
        guard vm.canSearch else { return }
        let resolved = resolution
        guard resolved.isValid else { return }
        inputFocused = false
        vm.search(sources: resolved.sources)
    }

    private func clearInput() {
        vm.keyword = ""
        vm.reset()
        inputFocused = true
    }

    private func open(_ hit: RemoteSearchHit) {
        guard let source = hit.resolvedSource(in: store.sources) else { return }
        detail = SearchDetailTarget(book: hit.book, source: source)
    }

    /// 从书源页跳过来时，把范围预置成那条书源（只做一次）。
    private func applyPendingScopeIfNeeded() {
        guard let request = router.searchScopeRequest else { return }
        vm.scope = .source(request.sourceID)
        router.consume(request)
        Task {
            try? await Task.sleep(for: .milliseconds(320))
            if router.selection == .search { inputFocused = true }
        }
    }
}
