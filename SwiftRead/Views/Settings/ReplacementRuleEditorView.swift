import SwiftUI

struct RuleBookOption: Identifiable, Hashable {
    let id: String
    let title: String
}

/// 替换净化规则编辑界面：支持普通文本 / 正则、作用域、关联书籍与实时预览。
struct ReplacementRuleEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AppStore.shared
    @EnvironmentObject private var appSettings: AppSettings

    private let rule: ReplacementRule?
    private let currentBook: Book?
    private let allBooks: [RuleBookOption]
    private let theme: ReadingTheme?

    @State private var name: String
    @State private var findText: String
    @State private var replacementText: String
    @State private var matchType: ReplacementMatchType
    @State private var scope: ReplacementScope
    @State private var selectedBookID: String?
    @State private var isEnabled: Bool
    @State private var sampleText: String
    @State private var errorMessage: String?

    init(rule: ReplacementRule? = nil,
         initialFind: String = "",
         sampleText: String = "",
         defaultScope: ReplacementScope = .global,
         currentBook: Book? = nil,
         allBooks: [RuleBookOption] = [],
         theme: ReadingTheme? = nil) {
        self.rule = rule
        self.currentBook = currentBook
        self.allBooks = allBooks
        self.theme = theme
        _name = State(initialValue: rule?.name ?? "")
        _findText = State(initialValue: rule?.findText ?? initialFind)
        _replacementText = State(initialValue: rule?.replacementText ?? "")
        _matchType = State(initialValue: rule?.matchType ?? .plainText)
        _scope = State(initialValue: rule?.scope ?? defaultScope)
        _selectedBookID = State(initialValue: rule?.bookID ?? currentBook?.id.uuidString)
        _isEnabled = State(initialValue: rule?.isEnabled ?? true)
        _sampleText = State(initialValue: sampleText.isEmpty ? Self.defaultSample : sampleText)
    }

    private static let defaultSample = "示例正文：本章内容来自网络转载，仅供阅读交流，请勿用于商业用途。"

    private var accent: Color {
        theme?.accent ?? Color(hex: appSettings.appAccentHex)
    }

    private var previewOutcome: PurificationOutcome {
        guard !findText.isEmpty else { return .passthrough(sampleText) }
        let payload = ReplacementRulePayload(id: rule?.id ?? UUID(),
                                             name: displayName,
                                             findText: findText,
                                             replacementText: replacementText,
                                             matchType: matchType,
                                             scope: scope,
                                             bookID: resolvedBookID,
                                             orderIndex: 0,
                                             updatedAt: Date())
        return TextPurifierEngine(rules: [payload]).apply(to: sampleText)
    }

    private var displayName: String {
        let trimmed = name.trimmed
        if !trimmed.isEmpty { return trimmed }
        guard !findText.isEmpty else { return "未命名规则" }
        return String(findText.prefix(12))
    }

    private var resolvedBookID: String? {
        if let currentBook { return currentBook.id.uuidString }
        return selectedBookID
    }

    private var bookTitle: String? {
        if let currentBook { return currentBook.title }
        guard let selectedBookID else { return nil }
        return allBooks.first(where: { $0.id == selectedBookID })?.title
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    basicSection
                    matchSection
                    scopeSection
                    previewSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 34)
            }
            .background(theme?.background ?? Color(uiColor: .systemGroupedBackground))
            .foregroundStyle(theme?.textColor ?? Color.primary)
            .navigationTitle(rule == nil ? "新建净化规则" : "编辑净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(findText.isEmpty)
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

    // MARK: - 基础

    private var basicSection: some View {
        sectionCard("基本信息") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("规则名称，例如：清除广告", text: $name)
                    .textFieldStyle(.plain)
                    .padding(10)
                    .background(fieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Toggle("启用这条规则", isOn: $isEnabled)
                    .tint(accent)
            }
        }
    }

    // MARK: - 匹配

    private var matchSection: some View {
        sectionCard("查找与替换") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("匹配模式", selection: $matchType) {
                    ForEach(ReplacementMatchType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    Text("查找内容")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    multilineEditor($findText, minHeight: 76)
                    Text(matchType == .regularExpression
                         ? "使用 NSRegularExpression 语法，可写 (?m) 开启多行模式。"
                         : "按普通文本精确匹配，支持中文与多行内容。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("替换内容")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    multilineEditor($replacementText, minHeight: 66)
                    Text(matchType == .regularExpression
                         ? "可用 $1、$2 引用捕获组；留空表示删除匹配内容。"
                         : "留空表示删除匹配内容。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 作用域

    private var scopeSection: some View {
        sectionCard("作用范围") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("作用域", selection: $scope) {
                    ForEach(ReplacementScope.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if scope == .currentBook {
                    if let bookTitle {
                        Label("仅对《\(bookTitle)》生效", systemImage: "book.closed")
                            .font(.system(size: 12))
                            .foregroundStyle(accent)
                    } else if allBooks.isEmpty {
                        Text("没有可关联的书籍，请先导入书籍。")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: "#B4453C"))
                    } else {
                        Picker("关联书籍", selection: Binding(get: { selectedBookID ?? allBooks.first?.id ?? "" },
                                                          set: { selectedBookID = $0 })) {
                            ForEach(allBooks) { book in
                                Text(book.title).tag(book.id)
                            }
                        }
                    }
                } else {
                    Label("该规则会应用于阅读器内所有书籍", systemImage: "globe")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: "#B4453C"))
                }
            }
        }
    }

    // MARK: - 预览

    private var previewSection: some View {
        sectionCard("实时预览") {
            VStack(alignment: .leading, spacing: 12) {
                Text("用于预览的原文")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                multilineEditor($sampleText, minHeight: 80)

                HStack(spacing: 8) {
                    Text("匹配 \(previewOutcome.matchCount) 处")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(previewOutcome.matchCount > 0 ? accent : Color.secondary)
                    Spacer()
                    if let error = previewErrorMessage {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: "#B4453C"))
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Text("处理后的文本")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(previewOutcome.text.isEmpty ? "（结果为空）" : previewOutcome.text)
                        .font(.system(size: 14))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 110)
                .padding(10)
                .background(fieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var previewErrorMessage: String? {
        if matchType == .regularExpression, !findText.isEmpty,
           let message = TextPurifierEngine.validateRegex(findText) {
            return message
        }
        return previewOutcome.errorMessage
    }

    // MARK: - 组件

    private var fieldBackground: Color {
        Color(uiColor: theme == nil ? .tertiarySystemBackground : .secondarySystemBackground)
    }

    private func sectionCard<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme?.secondaryColor ?? Color.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(theme?.background ?? Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private func multilineEditor(_ text: Binding<String>, minHeight: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(size: 14))
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(minHeight: minHeight)
            .padding(6)
            .background(fieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 保存

    private func save() {
        guard !findText.isEmpty else {
            errorMessage = "查找内容不能为空。"
            return
        }
        guard matchType != .regularExpression || TextPurifierEngine.validateRegex(findText) == nil else {
            errorMessage = TextPurifierEngine.validateRegex(findText)
            return
        }
        let finalBookID: String?
        if scope == .currentBook {
            guard let id = resolvedBookID else {
                errorMessage = "当前书籍规则需要先选择关联书籍。"
                return
            }
            finalBookID = id
        } else {
            finalBookID = nil
        }

        if let rule {
            rule.name = displayName
            rule.findText = findText
            rule.replacementText = replacementText
            rule.matchType = matchType
            rule.scope = scope
            rule.bookID = finalBookID
            rule.isEnabled = isEnabled
            rule.updatedAt = Date()
        } else {
            let order = ReplacementRuleStore.nextOrderIndex(scope: scope,
                                                            bookID: finalBookID,
                                                            store: store)
            let newRule = ReplacementRule(name: displayName,
                                          findText: findText,
                                          replacementText: replacementText,
                                          matchType: matchType,
                                          scope: scope,
                                          bookID: finalBookID,
                                          isEnabled: isEnabled,
                                          orderIndex: order)
            store.insert(newRule)
        }
        store.save()
        dismiss()
    }
}
