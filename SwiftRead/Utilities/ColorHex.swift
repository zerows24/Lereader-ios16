import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: String) {
        var string = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if string.hasPrefix("#") { string.removeFirst() }
        if string.hasPrefix("0x") || string.hasPrefix("0X") { string.removeFirst(2) }
        var value: UInt64 = 0
        Scanner(string: string).scanHexInt64(&value)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1

        switch string.count {
        case 3:
            r = CGFloat((value >> 8) & 0xF) / 15
            g = CGFloat((value >> 4) & 0xF) / 15
            b = CGFloat(value & 0xF) / 15
        case 4:
            r = CGFloat((value >> 12) & 0xF) / 15
            g = CGFloat((value >> 8) & 0xF) / 15
            b = CGFloat((value >> 4) & 0xF) / 15
            a = CGFloat(value & 0xF) / 15
        case 6:
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        case 8:
            r = CGFloat((value >> 24) & 0xFF) / 255
            g = CGFloat((value >> 16) & 0xFF) / 255
            b = CGFloat((value >> 8) & 0xFF) / 255
            a = CGFloat(value & 0xFF) / 255
        default:
            r = 0; g = 0; b = 0; a = 1
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
        let ri = Int(round(r * 255)), gi = Int(round(g * 255)), bi = Int(round(b * 255))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    /// 相对亮度，用于判断深浅并自动生成辅助色。
    var relativeLuminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func channel(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    /// 与另一个颜色按比例混合。
    func blended(with other: UIColor, ratio: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return self }
        let t = max(0, min(1, ratio))
        return UIColor(red: r1 + (r2 - r1) * t,
                       green: g1 + (g2 - g1) * t,
                       blue: b1 + (b2 - b1) * t,
                       alpha: a1 + (a2 - a1) * t)
    }
}

extension Color {
    init(hex: String) {
        self.init(uiColor: UIColor(hex: hex))
    }

    var hexString: String { UIColor(self).hexString }

    var isLight: Bool { UIColor(self).relativeLuminance > 0.5 }

    /// 将当前颜色与黑色/白色按比例混合，用于生成更柔和的辅助色。
    func blended(with other: Color, ratio: Double) -> Color {
        let a = UIColor(self), b = UIColor(other)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = CGFloat(max(0, min(1, ratio)))
        return Color(uiColor: UIColor(red: r1 + (r2 - r1) * t,
                                      green: g1 + (g2 - g1) * t,
                                      blue: b1 + (b2 - b1) * t,
                                      alpha: a1 + (a2 - a1) * t))
    }

    /// 深色底上使用的主题色：主题色本身偏暗时向白色提亮，保证文字可读。
    /// 浅色模式下原样返回，不改变现有观感。
    func legibleOnDark(_ isDark: Bool) -> Color {
        guard isDark else { return self }
        let luminance = UIColor(self).relativeLuminance
        return luminance < 0.35 ? blended(with: .white, ratio: 0.45) : self
    }
}
