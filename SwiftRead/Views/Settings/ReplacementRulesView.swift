import SwiftUI
import UniformTypeIdentifiers

/// 替换净化规则管理中心：新建、编辑、启停、排序、删除与导入导出。
struct ReplacementRulesView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @ObservedObject private var store = AppStore.shared
    private var rules: [ReplacementRule] { store.rules }
    private var books: [Book] { store.books }

    @State private var editingRule: ReplacementRule?
    @State private var showNewRule = false
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var exportDocument: RulesArchiveDocument?
    @State private var alertMessage: String?
    @State private var editMode: EditMode = .inactive

    private var sortedRules: [ReplacementRule] {
        rules.sorted { lhs, rhs in
            let leftRank = lhs.scope == .global ? 0 : 1
            let rightRank = rhs.scope == .global ? 0 : 1
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.orderIndex != rhs.orderIndex { return lhs.orderIndex < rhs.orderIndex }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private var bookOptions: [RuleBookOption] {
        books.map { RuleBookOption(id: $0.id.uuidString, title: $0.title) }
    }

    private var bookTitleMap: [String: String] {
        Dictionary(uniqueKeysWithValues: books.map { ($0.id.uuidString, $0.title) })
    }

    var body: some View {
        Group {
            if rules.isEmpty {
                // iOS 16 没有 ContentUnavailableView，这里用等价的自定义空状态。
                VStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("还没有替换规则")
                        .font(.system(size: 19, weight: .semibold))
                    Text("创建规则可以清理广告文字、冗余空行或修正章节乱码，只作用于正文。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("新建规则") { showNewRule = true }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: appSettings.appAccentHex))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(sortedRules) { rule in
                            row(rule)
                        }
                        .onMove(perform: move)
                        .onDelete(perform: delete)
                    } footer: {
                        Text("全局规则先于当前书籍规则执行，同级按列表顺序依次执行。")
                    }
                }
                .listStyle(.insetGrouped)
                .environment(\.editMode, $editMode)
            }
        }
        .navigationTitle("替换净化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if !rules.isEmpty {
                    Button(editMode.isEditing ? "完成" : "排序") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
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
                        showImporter = true
                    } label: {
                        Label("导入规则", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        prepareExport()
                    } label: {
                        Label("导出规则", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $editingRule) { rule in
            ReplacementRuleEditorView(rule: rule, allBooks: bookOptions)
        }
        .sheet(isPresented: $showNewRule) {
            ReplacementRuleEditorView(defaultScope: .global, allBooks: bookOptions)
        }
        // 证书签名 IPA 下 SwiftUI fileImporter 选择文件后回调不触发，
        // 改用 UIKit 原生选择器；文件先复制进沙盒再读取。
        .sheet(isPresented: $showImporter) {
            UIKitDocumentPicker(types: [.json],
                                allowMultiple: false,
                                onPick: { files in
                                    showImporter = false
                                    guard let file = files.first else { return }
                                    importStaged(file)
                                },
                                onCancel: { showImporter = false })
        }
        .fileExporter(isPresented: $showExporter,
                      document: exportDocument,
                      contentType: .json,
                      defaultFilename: "替换净化规则") { result in
            switch result {
            case .success:
                alertMessage = "规则已导出。"
            case .failure(let error):
                alertMessage = "导出失败：\(error.localizedDescription)"
            }
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil },
                                          set: { if !$0 { alertMessage = nil } })) {
            Button("好") { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - 行

    private func row(_ rule: ReplacementRule) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                editingRule = rule
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(rule.name)
                            .font(.system(size: 15, weight: .medium))
                            .lineLimit(1)
                        badge(rule.matchType.title, color: rule.matchType == .regularExpression ? "#7A5AA8" : "#3C6E8F")
                        badge(rule.scope.title, color: rule.scope == .global ? "#B47A34" : appSettings.appAccentHex)
                    }
                    Text("查找：\(summary(rule.findText))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("替换：\(rule.replacementText.isEmpty ? "（删除匹配内容）" : summary(rule.replacementText))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let bookID = rule.bookID {
                        Text("仅对《\(bookTitleMap[bookID] ?? "未知书籍")》生效")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: appSettings.appAccentHex))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(get: { rule.isEnabled }, set: { value in
                rule.isEnabled = value
                rule.updatedAt = Date()
                store.save()
            }))
            .labelsHidden()
            .tint(Color(hex: appSettings.appAccentHex))
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                store.delete(rule)
                store.save()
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

    private func summary(_ text: String) -> String {
        let single = text
            .replacingOccurrences(of: "\n", with: "⏎")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(single.prefix(46))
    }

    // MARK: - 排序与删除

    private func move(from source: IndexSet, to destination: Int) {
        var ordered = sortedRules
        ordered.move(fromOffsets: source, toOffset: destination)
        for scope in ReplacementScope.allCases {
            let group = ordered.filter { $0.scope == scope }
            for (index, rule) in group.enumerated() {
                rule.orderIndex = index
                rule.updatedAt = Date()
            }
        }
        store.save()
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets where sortedRules.indices.contains(index) {
            store.delete(sortedRules[index])
        }
        store.save()
    }

    // MARK: - 导入 / 导出

    private func prepareExport() {
        let archive = RuleArchive(rules: sortedRules.map { RuleExport(rule: $0) })
        exportDocument = RulesArchiveDocument(archive: archive)
        showExporter = true
    }

    /// 读取已复制进沙盒的规则 JSON 并入库。
    private func importStaged(_ file: StagedImportFile) {
        do {
            let data = try Data(contentsOf: file.url)
            let archive = try JSONDecoder().decode(RuleArchive.self, from: data)
            var imported = 0
            for item in archive.rules {
                let bookID = item.scope == .currentBook ? item.bookID : nil
                let order = ReplacementRuleStore.nextOrderIndex(scope: item.scope,
                                                                bookID: bookID,
                                                                store: store)
                let rule = ReplacementRule(name: item.name,
                                           findText: item.findText,
                                           replacementText: item.replacementText,
                                           matchType: item.matchType,
                                           scope: item.scope,
                                           bookID: bookID,
                                           isEnabled: item.isEnabled,
                                           orderIndex: order)
                store.insert(rule)
                imported += 1
            }
            store.save()
            alertMessage = "已导入 \(imported) 条规则。"
        } catch {
            alertMessage = "无法读取规则文件，请确认是本应用导出的 JSON。"
        }
    }
}

// MARK: - 导入导出数据

struct RuleArchive: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var rules: [RuleExport]
}

struct RuleExport: Codable {
    var name: String
    var findText: String
    var replacementText: String
    var matchType: ReplacementMatchType
    var scope: ReplacementScope
    var bookID: String?
    var isEnabled: Bool

    init(rule: ReplacementRule) {
        name = rule.name
        findText = rule.findText
        replacementText = rule.replacementText
        matchType = rule.matchType
        scope = rule.scope
        bookID = rule.bookID
        isEnabled = rule.isEnabled
    }
}

struct RulesArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(archive: RuleArchive) {
        data = (try? JSONEncoder().encode(archive)) ?? Data()
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
