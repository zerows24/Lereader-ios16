import SwiftUI

/// 统一的玻璃底：系统支持 Liquid Glass 时用系统实现，低版本退回兼容材质。
///
/// iOS 26 走 `glassEffect`（折射、高光由系统负责）；
/// 更低版本用 `Material` + 高光描边模拟，注释与调用方都不把它称作系统 Liquid Glass。
struct GlassSurface: ViewModifier {
    var corner: CGFloat = 18
    var material: Material = .regularMaterial

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: corner))
        } else {
            content
                .background(material, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05)],
                                           startPoint: .topLeading,
                                           endPoint: .bottomTrailing),
                            lineWidth: 0.8)
                }
        }
    }
}

extension View {
    /// 玻璃卡片底。`corner` 与调用处圆角保持一致，避免系统玻璃与兼容材质看起来不一样。
    func glassSurface(corner: CGFloat = 18, material: Material = .regularMaterial) -> some View {
        modifier(GlassSurface(corner: corner, material: material))
    }
}
