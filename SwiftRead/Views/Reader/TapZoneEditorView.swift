import SwiftUI

/// 全屏九宫格翻页区域编辑器。
///
/// 模拟真实阅读页：当前主题背景 + 3×3 网格，每个区域显示当前绑定操作。
/// 点击非中心区域弹出轻量操作选择；中间固定「菜单」，点击即保存退出。
struct TapZoneEditorView: View {
    @ObservedObject var vm: ReaderSettingsModel
    let theme: ReadingTheme
    @Environment(\.dismiss) private var dismiss

    /// 编辑中的草稿配置；点中间区域时一次性写回，避免半途状态污染已保存配置。
    @State private var draft: TapZoneSettings
    /// 当前正在选择操作的区域（轻量 popover 样式菜单的锚点）。
    @State private var pickingZone: TapZoneSettings.Zone?

    init(vm: ReaderSettingsModel, theme: ReadingTheme) {
        self.vm = vm
        self.theme = theme
        _draft = State(initialValue: vm.settings.tapZones)
    }

    var body: some View {
        ZStack {
            ThemeBackgroundView(theme: theme)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Spacer(minLength: 0)
                grid
                Spacer(minLength: 0)
                Text("点击中间区域保存并退出")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryColor)
                    .padding(.bottom, 24)
            }
        }
        .navigationTitle("翻页区域")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(pickingZone.map { "「\($0.title)」执行" } ?? "",
                            isPresented: Binding(get: { pickingZone != nil },
                                                 set: { if !$0 { pickingZone = nil } }),
                            titleVisibility: .visible) {
            ForEach([TapZoneSettings.Action.previous, .next, .menu, .none2]) { action in
                Button(action.rawValue) {
                    if let zone = pickingZone {
                        draft.set(action, for: zone)
                    }
                    pickingZone = nil
                }
            }
        } message: {
            if let zone = pickingZone {
                Text("当前：\(draft.action(for: zone).rawValue)")
            }
        }
    }

    // MARK: - 九宫格

    private var grid: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height) * 0.92
            VStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { col in
                            let zone = TapZoneSettings.Zone.allCases[row * 3 + col]
                            cell(zone)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func cell(_ zone: TapZoneSettings.Zone) -> some View {
        let action = draft.action(for: zone)
        let isCenter = zone == .center
        Button {
            if isCenter {
                save()
            } else {
                pickingZone = zone
            }
        } label: {
            VStack(spacing: 6) {
                Text(zone.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.secondaryColor)
                Text(action.rawValue)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isCenter ? theme.accent : theme.textColor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isCenter ? theme.accent.opacity(0.14) : theme.textColor.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.textColor.opacity(0.12), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 保存

    private func save() {
        vm.applySettings { $0.tapZones = draft }
        dismiss()
    }
}
