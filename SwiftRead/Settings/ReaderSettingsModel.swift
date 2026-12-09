import SwiftUI
import Combine
import UIKit

/// 阅读设置面板的唯一数据适配层。
/// 阅读器与设置 Tab 共用同一个面板，修改后统一写入 `AppSettings.defaults`。
@MainActor
final class ReaderSettingsModel: ObservableObject {
    @Published var settings: ReadingSettings
    @Published var systemIsDark: Bool
    /// 非空时面板强调色改用该色值。设置 Tab 打开面板时传入 App 主题色，
    /// 阅读器内保持为空，继续跟随当前阅读主题的强调色。
    @Published var accentOverrideHex: String?

    private let appSettings: AppSettings
    private let themeManager: ThemeManager
    private let onCommit: ((ReadingSettings) -> Void)?
    private let onRefresh: (() -> Void)?

    init(settings: ReadingSettings,
         systemIsDark: Bool,
         appSettings: AppSettings,
         themeManager: ThemeManager,
         accentOverrideHex: String? = nil,
         onCommit: ((ReadingSettings) -> Void)? = nil,
         onRefresh: (() -> Void)? = nil) {
        self.settings = settings
        self.systemIsDark = systemIsDark
        self.accentOverrideHex = accentOverrideHex
        self.appSettings = appSettings
        self.themeManager = themeManager
        self.onCommit = onCommit
        self.onRefresh = onRefresh
    }

    /// 当前生效的阅读主题（含夜间计划与跟随系统）。
    var theme: ReadingTheme {
        let id = appSettings.resolvedThemeID(for: settings, systemIsDark: systemIsDark)
        return themeManager.theme(withID: id)
    }

    /// 面板 UI 强调色（Tab、滑块、开关、选中态）。
    var accent: Color {
        accentOverrideHex.map { Color(hex: $0) } ?? theme.accent
    }

    func applySettings(_ mutate: (inout ReadingSettings) -> Void) {
        mutate(&settings)
        commitLiveSettings()
    }

    /// 面板直接修改 `settings` 后的提交：写入唯一数据源并通知阅读器重排。
    func commitLiveSettings() {
        appSettings.defaults = settings
        onCommit?(settings)
    }

    /// 夜间计划、系统外观变化后刷新主题预览。
    func refreshForThemeChange() {
        objectWillChange.send()
        onRefresh?()
    }
}

/// 从设置 Tab 打开阅读设置时的宿主：持有稳定模型并复用完全相同面板。
struct ReadingSettingsSheetHost: View {
    @ObservedObject var appSettings: AppSettings
    @ObservedObject var themeManager: ThemeManager
    @StateObject private var model: ReaderSettingsModel

    init(appSettings: AppSettings, themeManager: ThemeManager) {
        self.appSettings = appSettings
        self.themeManager = themeManager
        _model = StateObject(wrappedValue: ReaderSettingsModel(
            settings: appSettings.defaults,
            systemIsDark: UITraitCollection.current.userInterfaceStyle == .dark,
            appSettings: appSettings,
            themeManager: themeManager,
            accentOverrideHex: appSettings.appAccentHex
        ))
    }

    var body: some View {
        ReaderSettingsSheet(vm: model)
            .presentationDetents([.height(540), .large])
            .presentationBackgroundCompat(model.theme.background)
            .presentationDragIndicator(.visible)
            .onChange(of: appSettings.appAccentHex) { hex in
                model.accentOverrideHex = hex
            }
    }
}
