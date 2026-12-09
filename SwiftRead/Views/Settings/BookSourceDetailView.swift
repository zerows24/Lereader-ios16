import SwiftUI

/// 书源详情：规则概览与原始 JSON。
struct BookSourceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings
    @StateObject private var store = BookSourceStore.shared

    let source: BookSource
    @State private var showRaw = false
    @State private var showDeleteConfirm = false
    @State private var showExporter = false
    @State private var exportDocument: BookSourceArchiveDocument?
    @State private var exportMessage: String?

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    private var live: BookSource { store.source(id: source.id) ?? source }

    private var remoteBookCount: Int {
        RemoteShelfService.count(sourceURL: live.sourceURL)
    }

    private var capabilities: BookSourceCapabilities {
        BookSourceMaintenance.capabilities(of: live)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("基本信息") {
                    labeled("名称", live.name)
                    labeled("分组", live.displayGroup)
                    labeled("地址", live.sourceURL.isEmpty ? "（未填写）" : live.sourceURL)
                    labeled("来源", live.collectionName.map { "集合：\($0)" } ?? "单条书源")
                    labeled("状态", live.enabled ? "已启用" : "已禁用")
                }

                Section {
                    labeled("发现分类", "\(BookSourceService.shared.categories(for: live).count) 个")
                    capabilityRow("发现规则", capabilities.hasExplore)
                    capabilityRow("搜索规则", capabilities.hasSearch)
                    capabilityRow("详情规则", capabilities.hasBookInfo)
                    capabilityRow("目录规则", capabilities.hasToc)
                    capabilityRow("正文规则", capabilities.hasContent)
                } header: {
                    Text("规则概览")
                } footer: {
                    Text("规则「已配置」不代表站点可用，实际可用性请在兼容性检测中验证。")
                        .font(.system(size: 11))
                }

                if !live.comment.isEmpty {
                    Section("书源说明") {
                        Text(live.comment)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle("启用此书源", isOn: Binding(
                        get: { live.enabled },
                        set: { store.setEnabled($0, for: live.id) }
                    ))
                    .tint(accent)

                    Button {
                        showRaw = true
                    } label: {
                        Label("查看原始 JSON", systemImage: "curlybraces")
                    }

                    Button {
                        export()
                    } label: {
                        Label("导出书源", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除书源", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(live.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showRaw) {
                rawView
            }
            .fileExporter(isPresented: $showExporter,
                          document: exportDocument,
                          contentType: .json,
                          defaultFilename: BookSourceMaintenance.exportFilename(sources: [live])) { result in
                switch result {
                case .success:
                    exportMessage = "书源已导出，可再次导入。"
                case .failure(let error):
                    exportMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            .alert("删除书源？", isPresented: $showDeleteConfirm) {
                Button("删除", role: .destructive) {
                    store.delete(id: live.id)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(BookSourceMaintenance.deletionMessage(for: live, remoteBookCount: remoteBookCount))
            }
            .alert("提示", isPresented: Binding(get: { exportMessage != nil },
                                              set: { if !$0 { exportMessage = nil } })) {
                Button("好") { exportMessage = nil }
            } message: {
                Text(exportMessage ?? "")
            }
        }
        .tint(accent)
    }

    private func capabilityRow(_ title: String, _ configured: Bool) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(configured ? "已配置" : "未配置")
                .font(.system(size: 13))
                .foregroundStyle(configured ? Color.primary : Color.orange)
            Spacer(minLength: 0)
        }
    }

    private func export() {
        do {
            let data = try BookSourceMaintenance.exportData(sources: [live])
            exportDocument = BookSourceArchiveDocument(data: data)
            showExporter = true
        } catch {
            exportMessage = error.localizedDescription
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 13))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private var rawView: some View {
        NavigationStack {
            ScrollView {
                Text(prettyJSON)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .navigationTitle("原始 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showRaw = false }
                }
            }
        }
    }

    private var prettyJSON: String {
        guard let object = try? JSONSerialization.jsonObject(with: live.rawJSON),
              let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return String(data: live.rawJSON, encoding: .utf8) ?? ""
        }
        return text
    }
}

/// 导入预览：单条 / 集合、勾选、重复提示、确认写入。
struct BookSourceImportPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings
    @StateObject private var importer = BookSourceImporter.shared

    let preview: BookSourceImportPreview
    @State private var selected: Set<UUID>
    @State private var policy: BookSourceDuplicatePolicy = .skip

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    init(preview: BookSourceImportPreview) {
        self.preview = preview
        _selected = State(initialValue: Set(preview.sources.filter(\.isUsable).map(\.id)))
    }

    private var usable: [ParsedBookSource] { preview.sources.filter(\.isUsable) }
    private var broken: [ParsedBookSource] { preview.sources.filter { !$0.isUsable } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: preview.kind == .collection ? "square.stack.3d.up" : "book.pages")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(accent)
                            .frame(width: 38, height: 38)
                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preview.kind == .collection ? (preview.collectionName ?? "书源集合") : "单条书源")
                                .font(.system(size: 15, weight: .semibold))
                            Text("共 \(preview.sources.count) 条 · 可导入 \(usable.count) 条")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(preview.origin)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }

                if !preview.duplicateNames.isEmpty {
                    Section {
                        Label("其中有 \(preview.duplicateNames.count) 个书源已存在",
                              systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.orange)

                        Picker("重复处理", selection: $policy) {
                            ForEach(BookSourceDuplicatePolicy.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(policy.detail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("重复书源")
                    } footer: {
                        if policy == .overwrite {
                            Text("覆盖只更新书源规则；书源标识、启用状态、书架书籍与阅读进度保持不变。")
                        }
                    }
                }

                Section {
                    ForEach(usable) { item in
                        Button {
                            if selected.contains(item.id) { selected.remove(item.id) }
                            else { selected.insert(item.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(selected.contains(item.id) ? accent : Color.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        if !item.group.isEmpty {
                                            Text(item.group)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        if !item.sourceURL.isEmpty {
                                            Text(item.sourceURL)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text("待导入书源")
                        Spacer()
                        Button(selected.count == usable.count ? "取消全选" : "全选") {
                            if selected.count == usable.count { selected.removeAll() }
                            else { selected = Set(usable.map(\.id)) }
                        }
                        .font(.system(size: 12))
                        .disabled(usable.isEmpty)
                    }
                }

                if !broken.isEmpty {
                    Section("无法解析的条目") {
                        ForEach(broken) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name.isEmpty ? "未命名条目" : item.name)
                                    .font(.system(size: 13))
                                Text(item.error ?? "格式错误")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        importer.cancelPreview()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入 \(selected.count)") {
                        importer.commit(preview: preview, selected: selected, policy: policy)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
        .tint(accent)
    }
}
