import SwiftUI
import UIKit

// MARK: - 玻璃明暗取向

/// 阅读页玻璃材质的明暗取向。
///
/// 只由「当前阅读主题的实际背景亮度」决定，与 iOS 系统浅色/深色外观解耦：
/// 系统深色 + 纯白/米黄阅读主题时应得到浅色玻璃，系统浅色 + 夜间主题时应得到深色玻璃。
enum ReaderGlassTone: String, Equatable {
    case light
    case dark
}

/// 一套与阅读主题匹配的玻璃外观参数。
///
/// 材质本身用 `UIBlurEffect` 的 Light / Dark 固定变体（不随 traitCollection 变化），
/// 再叠一层与阅读背景同源的底色，保证玻璃色调始终与正文背景协调。
struct ReaderGlassAppearance: Equatable {
    let tone: ReaderGlassTone
    /// 玻璃底色：浅色主题取「阅读底色 → 白」的浅色，深色主题取阅读底色本身。
    let tint: Color
    /// 底色覆盖率（0…1）。透明度越高越通透，也越容易被系统材质带灰。
    let tintOpacity: Double
    /// 描边 / 分隔线颜色。
    let border: Color
    /// 图标与文字主色（已按玻璃底色做对比度补偿）。
    let foreground: Color
    /// 次级文字：页码、进度、辅助说明。
    let secondaryForeground: Color

    /// 固定明暗取向的原生毛玻璃样式，不受当前 traitCollection 影响。
    var blurStyle: UIBlurEffect.Style {
        switch tone {
        case .light: return .systemUltraThinMaterialLight
        case .dark: return .systemUltraThinMaterialDark
        }
    }

    /// 开启「降低透明度」辅助功能时改为接近不透明的底色，保证可读性。
    var resolvedTintOpacity: Double {
        UIAccessibility.isReduceTransparencyEnabled ? max(tintOpacity, 0.96) : tintOpacity
    }
}

// MARK: - 主题 → 玻璃

extension ReadingTheme {

    /// 阅读背景的等效感知亮度（0…1）。
    ///
    /// 有自定义背景图时，按「图片平均亮度 + 主题遮罩」的合成结果计算，
    /// 与 `ThemeBackgroundView` 的绘制方式保持一致。
    var renderedBackgroundLuminance: CGFloat {
        if let name = backgroundImageName, !name.isEmpty,
           let image = backgroundImage {
            return ThemeImageLuminance.compositedLuminance(imageName: name,
                                                           image: image,
                                                           tint: UIColor(hex: backgroundHex),
                                                           overlayAlpha: isDark ? 0.62 : 0.55)
        }
        return UIColor(hex: backgroundHex).relativeLuminance
    }

    /// 玻璃明暗：以阅读背景的实际亮度为准。
    ///
    /// - 「深色主题 + 实际很亮的背景」（例如用户在浅色底上勾了「深色主题」）→ 浅色玻璃；
    /// - 「浅色主题 + 实际很暗的背景」（例如深色背景图）→ 深色玻璃，保证图标可读；
    /// - 其余情况按背景亮度判定，绝不参考系统外观。
    var glassTone: ReaderGlassTone {
        let luminance = renderedBackgroundLuminance
        if isDark {
            return luminance < 0.55 ? .dark : .light
        }
        return luminance < 0.42 ? .dark : .light
    }

    /// 当前阅读主题对应的玻璃外观。
    var glassAppearance: ReaderGlassAppearance {
        let base = UIColor(hex: backgroundHex)
        switch glassTone {
        case .light:
            // 比正文底色再亮一点，玻璃才像「浮在纸面上」而不是一块灰板；
            // 纯白这类极亮底色无法继续提亮，改为向中性浅灰偏移，保证玻璃可辨识。
            let tint = base.relativeLuminance > 0.9
                ? base.blended(with: UIColor(white: 0.944, alpha: 1), ratio: 0.50)
                : base.blended(with: .white, ratio: 0.30)
            return ReaderGlassAppearance(tone: .light,
                                         tint: Color(uiColor: tint),
                                         tintOpacity: 0.80,
                                         border: Color(uiColor: readableLine(on: tint)),
                                         foreground: Color(uiColor: readableText(against: tint, minimumRatio: 4.5)),
                                         secondaryForeground: Color(uiColor: readableSecondaryText(against: tint)))
        case .dark:
            let tint = base.blended(with: .black, ratio: 0.10)
            return ReaderGlassAppearance(tone: .dark,
                                         tint: Color(uiColor: tint),
                                         tintOpacity: 0.68,
                                         border: Color(uiColor: UIColor.white.withAlphaComponent(0.10)),
                                         foreground: Color(uiColor: readableText(against: tint, minimumRatio: 4.5)),
                                         secondaryForeground: Color(uiColor: readableSecondaryText(against: tint)))
        }
    }

    // MARK: 前景色对比度补偿

    /// 玻璃上的主前景色：优先主题文字色，仅在其对比度低于 WCAG AA（4.5:1）时向黑/白递进。
    private func readableText(against background: UIColor, minimumRatio: CGFloat) -> UIColor {
        Self.adjust(UIColor(hex: textHex), on: background, minimumRatio: minimumRatio)
    }

    private func readableSecondaryText(against background: UIColor) -> UIColor {
        Self.adjust(UIColor(hex: secondaryTextHex), on: background, minimumRatio: 3.4)
    }

    private func readableLine(on background: UIColor) -> UIColor {
        background.relativeLuminance > 0.5
            ? UIColor.black.withAlphaComponent(0.07)
            : UIColor.white.withAlphaComponent(0.10)
    }

    /// 逐步把颜色推向黑或白，直到与底色达到最小对比度。
    private static func adjust(_ color: UIColor, on background: UIColor, minimumRatio: CGFloat) -> UIColor {
        let target: UIColor = background.relativeLuminance > 0.5 ? .black : .white
        if contrast(color, background) >= minimumRatio { return color }
        for step in stride(from: CGFloat(0.2), through: 1.0, by: 0.1) {
            let candidate = color.blended(with: target, ratio: step)
            if contrast(candidate, background) >= minimumRatio { return candidate }
        }
        return target
    }

    private static func contrast(_ a: UIColor, _ b: UIColor) -> CGFloat {
        let l1 = a.relativeLuminance
        let l2 = b.relativeLuminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

// MARK: - 背景图亮度

/// 背景图合成亮度的缓存计算：只做 8×8 缩略采样，避免整图遍历。
enum ThemeImageLuminance {
    private static let cache = NSCache<NSString, NSNumber>()

    static func compositedLuminance(imageName: String,
                                    image: UIImage,
                                    tint: UIColor,
                                    overlayAlpha: CGFloat) -> CGFloat {
        let key = "\(imageName)|\(tint.hexString)|\(String(format: "%.2f", overlayAlpha))" as NSString
        if let cached = cache.object(forKey: key) { return CGFloat(cached.doubleValue) }
        let value = compute(image: image, tint: tint, overlayAlpha: overlayAlpha)
        cache.setObject(NSNumber(value: Double(value)), forKey: key)
        return value
    }

    private static func compute(image: UIImage, tint: UIColor, overlayAlpha: CGFloat) -> CGFloat {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image.cgImage,
              let context = CGContext(data: &pixels,
                                      width: side,
                                      height: side,
                                      bitsPerComponent: 8,
                                      bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return tint.relativeLuminance
        }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total: CGFloat = 0
        for index in 0..<(side * side) {
            let offset = index * 4
            let color = UIColor(red: CGFloat(pixels[offset]) / 255,
                                green: CGFloat(pixels[offset + 1]) / 255,
                                blue: CGFloat(pixels[offset + 2]) / 255,
                                alpha: 1)
            total += color.relativeLuminance
        }
        let average = total / CGFloat(side * side)
        return tint.relativeLuminance * overlayAlpha + average * (1 - overlayAlpha)
    }
}

// MARK: - 原生毛玻璃

/// 明暗取向固定的原生毛玻璃。
///
/// `UIBlurEffect` 的 Light / Dark 变体是绝对材质，不会因为系统深色模式而变色，
/// 这正是「系统深色 + 浅色阅读主题」下避免玻璃发灰的关键。
struct ReaderBlurView: UIViewRepresentable {
    let style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        context.coordinator.appliedStyle = style
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        guard context.coordinator.appliedStyle != style else { return }
        context.coordinator.appliedStyle = style
        let effect = UIBlurEffect(style: style)
        if UIAccessibility.isReduceMotionEnabled {
            view.effect = effect
        } else {
            // 主题切换时让材质本身也交叉淡入，避免明暗突变。
            UIView.animate(withDuration: 0.24, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                view.effect = effect
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var appliedStyle: UIBlurEffect.Style?
    }
}

// MARK: - 玻璃容器

/// 阅读页统一玻璃底板：原生毛玻璃 + 主题底色 + 描边。
struct ReaderGlassBackground<Shape: InsettableShape>: View {
    let shape: Shape
    let appearance: ReaderGlassAppearance

    var body: some View {
        ZStack {
            ReaderBlurView(style: appearance.blurStyle)
            shape.fill(appearance.tint.opacity(appearance.resolvedTintOpacity))
        }
        .clipShape(shape)
        .animation(.easeInOut(duration: 0.24), value: appearance)
    }
}

extension View {
    /// 给工具栏套上跟随阅读主题的玻璃底板与描边。
    func readerGlass<Shape: InsettableShape>(in shape: Shape,
                                             appearance: ReaderGlassAppearance) -> some View {
        background {
            ReaderGlassBackground(shape: shape, appearance: appearance)
        }
        .overlay {
            shape.strokeBorder(appearance.border, lineWidth: 0.5)
        }
    }
}
