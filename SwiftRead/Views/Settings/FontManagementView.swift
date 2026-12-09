import SwiftUI

/// 字体管理：与阅读设置共用 `FontRegistry`，负责导入、预览、删除与默认字体设置。
///
/// 展示单位是「字族」而不是「文件」：一个 TTC 或一组同族文件会归并成一行，
/// 并如实列出字体里真实存在的字重（独立字面 / 可变轴），不凭文件名臆造。
struct FontManagementView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @ObservedObject private var fontRegistry = FontRegistry.shared

    @State private var showImporter = false
    @State private var message: String?
    @State private var deleteTarget: FontFamilyInfo?

    private var presetFonts: [ReaderFontStyle] {
        ReaderFontStyle.selectablePresets
    }

    /// 强调色跟随「外观 → 主题色」。
    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    private var families: [FontFamilyInfo] {
        fontRegistry.families
    }

    var body: some View {
        List {
            Section {
                if families.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有导入字体")
                            .font(.system(size: 14, weight: .medium))
                        Text("支持 TTF、OTF、TTC、OTC 文件。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(families) { family in
                        importedRow(family)
                    }
                }
            } header: {
                Text("已导入字体")
            } footer: {
                Text("删除正在使用的字体会自动恢复系统字体。")
            }

            Section {
                ForEach(presetFonts) { font in
                    presetRow(font)
                }
            } header: {
                Text("系统预设字体")
            } footer: {
                Text("预设字体缺失时自动回退系统字体。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("字体管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Label("导入字体", systemImage: "plus")
                }
            }
        }
        .onAppear { fontRegistry.loadIfNeeded() }
        // 证书签名 IPA 下 SwiftUI fileImporter 选择文件后回调不触发，
        // 改用 UIKit 原生选择器；文件先复制进沙盒再交给字体注册器。
        .sheet(isPresented: $showImporter) {
            UIKitDocumentPicker(types: FontRegistry.importContentTypes,
                                allowMultiple: false,
                                onPick: { files in
                                    showImporter = false
                                    guard let file = files.first else { return }
                                    if fontRegistry.importFont(from: file.url) {
                                        message = "字体已导入，可在阅读设置或本页设为默认阅读字体。"
                                    } else {
                                        message = fontRegistry.lastImportError
                                            ?? "字体导入失败，请确认文件为有效的 TTF/OTF 字体。"
                                    }
                                },
                                onCancel: { showImporter = false })
        }
        .alert("提示", isPresented: Binding(get: { message != nil },
                                          set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog(deleteTarget.map { "删除字体「\($0.name)」？" } ?? "删除字体",
                            isPresented: Binding(get: { deleteTarget != nil },
                                                 set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let family = deleteTarget { delete(family) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            if let family = deleteTarget, isCurrent(family) {
                Text("该字体正在作为默认阅读字体，删除后将自动恢复系统字体。")
            } else {
                Text("字体文件会从本机删除，此操作不可撤销。")
            }
        }
    }

    /// 已导入字族：展示真实字重情况，预览按当前字重渲染。
    private func importedRow(_ family: FontFamilyInfo) -> some View {
        let face = fontRegistry.representativeFace(for: family)
        let postScript = face?.postScriptName ?? family.faces.first?.postScriptName ?? ""
        let current = isCurrent(family)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(family.name)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                    if current {
                        Text("使用中")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.12), in: Capsule())
                            .foregroundStyle(accent)
                    }
                }
                Text("天地玄黄，宇宙洪荒。字体预览 Aa 123")
                    .font(Font(FontProvider.customFace(
                        postScriptName: postScript,
                        size: 17,
                        weight: UIFont.Weight(rawValue: CGFloat(appSettings.defaults.fontWeight))
                    ) as CTFont))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                Text(family.weightSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                apply(family: family)
            } label: {
                Text(current ? "已默认" : "设为默认")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(current ? accent.opacity(0.12) : Color.primary.opacity(0.06),
                                in: Capsule())
                    .foregroundStyle(current ? accent : Color.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 3)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteTarget = family
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func presetRow(_ font: ReaderFontStyle) -> some View {
        let available = isAvailable(font)
        let selected = appSettings.defaults.fontID == font
        return Button {
            apply(fontID: font, postScript: nil)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(font.displayName)
                        .font(.system(size: 15))
                        .foregroundStyle(.primary)
                    if !available {
                        Text("系统未安装，将使用回退字体")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func isCurrent(_ family: FontFamilyInfo) -> Bool {
        guard appSettings.defaults.fontID == .custom,
              let selected = appSettings.defaults.customFontPostScriptName else { return false }
        return family.faces.contains { $0.postScriptName == selected }
    }

    private func isAvailable(_ font: ReaderFontStyle) -> Bool {
        guard font != .system else { return true }
        guard let primary = font.familyCandidates.first else { return false }
        return !UIFont.fontNames(forFamilyName: primary).isEmpty
    }

    private func apply(fontID: ReaderFontStyle, postScript: String?) {
        appSettings.defaults.fontID = fontID
        appSettings.defaults.customFontPostScriptName = postScript
    }

    /// 选择字族时保存「代表字面」，具体字面在渲染时按用户选的字重再挑。
    private func apply(family: FontFamilyInfo) {
        let face = fontRegistry.representativeFace(for: family)
        apply(fontID: .custom, postScript: face?.postScriptName ?? family.faces.first?.postScriptName)
    }

    private func delete(_ family: FontFamilyInfo) {
        var affected = false
        if isCurrent(family) {
            appSettings.defaults.fontID = .system
            appSettings.defaults.customFontPostScriptName = nil
            affected = true
        }
        let names = Set(family.faces.map(\.postScriptName))
        let title = appSettings.defaults.chapterTitle
        if !title.followsBodyFont,
           title.resolvedTitleFontID == .custom,
           let titleName = title.titleCustomFontPostScriptName,
           names.contains(titleName) {
            appSettings.defaults.chapterTitle.followsBodyFont = true
            appSettings.defaults.chapterTitle.titleCustomFontPostScriptName = nil
            affected = true
        }
        for entry in fontRegistry.fonts where names.contains(entry.postScriptName) {
            fontRegistry.removeFont(entry)
        }
        message = affected
            ? "字体已删除，正在使用该字体的正文或标题已自动恢复为系统 / 跟随正文字体。"
            : "字体已删除。"
    }
}
