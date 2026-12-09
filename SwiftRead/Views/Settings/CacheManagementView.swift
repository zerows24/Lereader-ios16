import SwiftUI

/// 缓存管理：展示占用、分类清理与一键清理，不触碰任何用户数据。
struct CacheManagementView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @State private var categories: [CacheCategory] = []
    @State private var isWorking = false
    @State private var showClearAllConfirm = false
    @State private var pendingCategory: CacheCategory?
    @State private var message: String?

    private var totalSize: Int64 { CacheManager.totalSize(categories) }

    /// 强调色跟随「外观 → 主题色」。
    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    var body: some View {
        List {
            Section {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(accent.opacity(0.1))
                            .frame(width: 54, height: 54)
                        Image(systemName: "internaldrive")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(accent)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("缓存总占用")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(CacheManager.formatted(totalSize))
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    Spacer()
                    Button {
                        showClearAllConfirm = true
                    } label: {
                        Text("一键清理")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking || categories.isEmpty)
                }
                .padding(.vertical, 4)
            } footer: {
                Text("清理范围仅包含可再生成的缓存。书籍原文件、阅读进度、书签、替换净化规则、目录规则、字体文件均不会被删除。")
            }

            Section {
                ForEach(categories) { category in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(category.title)
                                .font(.system(size: 15))
                            Text(category.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        Text(CacheManager.formatted(category.bytes))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button {
                            pendingCategory = category
                        } label: {
                            Text("清理")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isWorking)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("缓存分类")
            }

            if isWorking {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在清理…")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .confirmationDialog(clearAllTitle,
                            isPresented: $showClearAllConfirm,
                            titleVisibility: .visible) {
            Button("清理全部缓存", role: .destructive) {
                Task { await clearAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理封面图片、章节正文、网络响应、EPUB 解析、TXT 章节索引、临时文件和 Web 缓存。书籍与阅读数据不会受影响。")
        }
        .confirmationDialog(pendingCategory.map { "清理「\($0.title)」？" } ?? "清理缓存",
                            isPresented: Binding(get: { pendingCategory != nil },
                                                 set: { if !$0 { pendingCategory = nil } }),
                            titleVisibility: .visible) {
            Button("清理", role: .destructive) {
                guard let category = pendingCategory else { return }
                pendingCategory = nil
                Task { await clear(category) }
            }
            Button("取消", role: .cancel) { pendingCategory = nil }
        } message: {
            Text(pendingCategory?.detail ?? "")
        }
        .alert("提示", isPresented: Binding(get: { message != nil },
                                          set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private var clearAllTitle: String {
        "清理全部缓存（\(CacheManager.formatted(totalSize))）？"
    }

    private func refresh() async {
        categories = await CacheManager.categories()
    }

    private func clear(_ category: CacheCategory) async {
        isWorking = true
        await category.clear()
        await refresh()
        isWorking = false
        message = "「\(category.title)」已清理。"
    }

    private func clearAll() async {
        isWorking = true
        await CacheManager.clearAll(categories)
        await refresh()
        isWorking = false
        message = "全部缓存已清理，阅读器会在需要时重新生成。"
    }
}
