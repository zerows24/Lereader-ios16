import SwiftUI

/// 目录规则管理：独立于替换净化，管理 TXT / EPUB 的章节识别与标题修正。
struct DirectoryRulesView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @ObservedObject private var store = DirectoryRuleStore.shared

    @State private var editingRule: DirectoryRule?
    @State private var showNewRule = false
    @State private var editMode: EditMode = .inactive
    @State private var showRestoreConfirm = false
    @State private var alertMessage: String?

    var body: some View {
        List {
            Section {
                ForEach(store.sortedRules) { rule in
                    row(rule)
                }
                .onMove { store.move(from: $0, to: $1) }
                .onDelete { offsets in
                    let ordered = store.sortedRules
                    for index in offsets where ordered.indices.contains(index) {
                        store.delete(ordered[index])
                    }
                }
            } footer: {
                Text("规则只影响显示与目录解析，不会修改书籍原始文件。")
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .navigationTitle("目录规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(editMode.isEditing ? "完成" : "排序") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showNewRule = true
                } label: {
                    Image(systemName: "plus")
                }
                Menu {
                    Button {
                        showRestoreConfirm = true
                    } label: {
                        Label("恢复默认规则", systemImage: "arrow.counterclockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear { store.loadIfNeeded() }
        .sheet(item: $editingRule) { rule in
            DirectoryRuleEditorView(rule: rule)
        }
        .sheet(isPresented: $showNewRule) {
            DirectoryRuleEditorView(rule: nil)
        }
        .confirmationDialog("恢复默认目录规则？",
                            isPresented: $showRestoreConfirm,
                            titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                store.restoreDefaults()
                alertMessage = "已恢复默认目录规则。TXT 书籍下次打开时会自动重建目录。"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("自定义规则会被移除，内置规则恢复启用。")
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil },
                                          set: { if !$0 { alertMessage = nil } })) {
            Button("好") { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func row(_ rule: DirectoryRule) -> some View {
        HStack(spacing: 10) {
            Button {
                editingRule = rule
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(rule.name)
                            .font(.system(size: 15, weight: .medium))
                            .lineLimit(1)
                        badge(rule.kind.title, color: rule.kind == .headingRecognition ? "#3C6E8F" : "#7A5AA8")
                        badge(rule.scope.title, color: "#6B7280")
                        if rule.kind == .headingRecognition {
                            Text("层级 \(rule.level)")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("规则：\(rule.pattern)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if rule.kind == .titleCorrection {
                        Text("替换：\(rule.replacement.isEmpty ? "（删除匹配内容）" : rule.replacement)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(get: { rule.isEnabled },
                                     set: { store.setEnabled($0, for: rule) }))
                .labelsHidden()
                .tint(Color(hex: appSettings.appAccentHex))
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                store.delete(rule)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func badge(_ text: String, color: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: color).opacity(0.12), in: Capsule())
            .foregroundStyle(Color(hex: color))
    }
}

/// 目录规则编辑与预览。
struct DirectoryRuleEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings
    @ObservedObject private var store = DirectoryRuleStore.shared

    private let rule: DirectoryRule?

    @State private var name: String
    @State private var pattern: String
    @State private var replacement: String
    @State private var level: Int
    @State private var kind: DirectoryRuleKind
    @State private var scope: DirectoryRuleScope
    @State private var isEnabled: Bool
    @State private var sample: String
    @State private var errorMessage: String?

    init(rule: DirectoryRule?) {
        self.rule = rule
        _name = State(initialValue: rule?.name ?? "")
        _pattern = State(initialValue: rule?.pattern ?? "")
        _replacement = State(initialValue: rule?.replacement ?? "")
        _level = State(initialValue: rule?.level ?? 1)
        _kind = State(initialValue: rule?.kind ?? .headingRecognition)
        _scope = State(initialValue: rule?.scope ?? .all)
        _isEnabled = State(initialValue: rule?.isEnabled ?? true)
        let initialKind = rule?.kind ?? .headingRecognition
        _sample = State(initialValue: initialKind == .titleCorrection ? "第12章 风起玉京城（最新章节）" : "第12章 风起玉京城")
    }

    private var draft: DirectoryRule {
        DirectoryRule(id: rule?.id ?? UUID(),
                      name: displayName,
                      pattern: pattern,
                      replacement: replacement,
                      level: level,
                      kind: kind,
                      scope: scope,
                      isEnabled: isEnabled,
                      order: rule?.order ?? 0,
                      isBuiltIn: rule?.isBuiltIn ?? false)
    }

    private var displayName: String {
        let trimmed = name.trimmed
        if !trimmed.isEmpty { return trimmed }
        return kind.title
    }

    private var preview: (output: String, matched: Bool, error: String?) {
        guard !pattern.isEmpty else { return (sample, false, nil) }
        return store.preview(rule: draft, sample: sample)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionCard("基本信息") {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("规则名称", text: $name)
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(Color(uiColor: .tertiarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Picker("规则类型", selection: $kind) {
                                ForEach(DirectoryRuleKind.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            Picker("适用范围", selection: $scope) {
                                ForEach(DirectoryRuleScope.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            Toggle("启用这条规则", isOn: $isEnabled)
                                .tint(Color(hex: appSettings.appAccentHex))
                        }
                    }

                    sectionCard(kind == .headingRecognition ? "章节识别" : "标题修正") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(kind == .headingRecognition ? "行首匹配正则" : "标题匹配正则")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextEditor(text: $pattern)
                                .font(.system(size: 13, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .frame(minHeight: 70)
                                .padding(6)
                                .background(Color(uiColor: .tertiarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            if kind == .headingRecognition {
                                HStack {
                                    Text("目录层级")
                                    Spacer()
                                    Stepper("\(level)", value: $level, in: 0...4)
                                        .labelsHidden()
                                    Text("\(level)")
                                        .font(.system(size: 13, weight: .medium))
                                        .frame(width: 18)
                                }
                                Text("层级 0 表示卷 / 集，1 表示章，2 表示节。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("替换内容（可用 $1 引用捕获组，留空表示删除）")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextEditor(text: $replacement)
                                    .font(.system(size: 13, design: .monospaced))
                                    .scrollContentBackground(.hidden)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .frame(minHeight: 54)
                                    .padding(6)
                                    .background(Color(uiColor: .tertiarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }

                    sectionCard("预览") {
                        VStack(alignment: .leading, spacing: 10) {
                            TextEditor(text: $sample)
                                .font(.system(size: 14))
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 60)
                                .padding(6)
                                .background(Color(uiColor: .tertiarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            HStack(spacing: 8) {
                                Text(preview.matched ? "匹配成功" : "未匹配")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(preview.matched ? Color(hex: appSettings.appAccentHex) : Color.secondary)
                                Spacer()
                                if let error = preview.error {
                                    Text(error)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(hex: "#B4453C"))
                                }
                            }

                            if kind == .titleCorrection {
                                Text("修正结果")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(preview.output.isEmpty ? "（结果为空）" : preview.output)
                                    .font(.system(size: 14))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(Color(uiColor: .tertiarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 34)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(rule == nil ? "新建目录规则" : "编辑目录规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(pattern.isEmpty)
                }
            }
            .alert("无法保存", isPresented: Binding(get: { errorMessage != nil },
                                                  set: { if !$0 { errorMessage = nil } })) {
                Button("好") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func sectionCard<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func save() {
        if let error = TextPurifierEngine.validateRegex(pattern) {
            errorMessage = error
            return
        }
        if let rule {
            store.update(draft)
        } else {
            store.add(draft)
        }
        dismiss()
    }
}
