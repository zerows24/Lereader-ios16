import Foundation
import UIKit

/// 为 TXT 或缺少封面的 EPUB 生成有质感的默认封面。
enum CoverFactory {
    private struct Palette {
        let top: UIColor
        let bottom: UIColor
        let accent: UIColor
    }

    private static let palettes: [Palette] = [
        Palette(top: UIColor(hex: "#3E5C50"), bottom: UIColor(hex: "#22342C"), accent: UIColor(hex: "#C8B48A")),
        Palette(top: UIColor(hex: "#3B4A63"), bottom: UIColor(hex: "#1F2838"), accent: UIColor(hex: "#D3C3A1")),
        Palette(top: UIColor(hex: "#7A4B3C"), bottom: UIColor(hex: "#472920"), accent: UIColor(hex: "#E4CFAF")),
        Palette(top: UIColor(hex: "#5B4560"), bottom: UIColor(hex: "#33263A"), accent: UIColor(hex: "#DCC9CE")),
        Palette(top: UIColor(hex: "#4A5157"), bottom: UIColor(hex: "#282D31"), accent: UIColor(hex: "#CBBFA6")),
        Palette(top: UIColor(hex: "#8A7448"), bottom: UIColor(hex: "#4E4026"), accent: UIColor(hex: "#F1E3C2"))
    ]

    static func makeCover(title: String, author: String) -> UIImage {
        let size = CGSize(width: 600, height: 900)
        // 使用稳定的字符哈希，保证同一书名每次生成相同配色。
        let seed = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFF_FFFF }
        let palette = palettes[seed % palettes.count]
        let renderer = UIGraphicsImageRenderer(size: size)

        return renderer.image { context in
            let cg = context.cgContext
            let colors = [palette.top.cgColor, palette.bottom.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors,
                                         locations: [0, 1]) {
                cg.drawLinearGradient(gradient,
                                      start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: size.width, y: size.height),
                                      options: [])
            }

            // 纸张纹理：轻微的横向纹理
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.035).cgColor)
            cg.setLineWidth(1)
            var y: CGFloat = 0
            while y < size.height {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: size.width, y: y))
                y += 6
            }
            cg.strokePath()

            // 内描边
            let inset: CGFloat = 38
            let border = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
            cg.setStrokeColor(palette.accent.withAlphaComponent(0.45).cgColor)
            cg.setLineWidth(1.5)
            cg.stroke(border)

            // 装饰横线
            cg.setStrokeColor(palette.accent.withAlphaComponent(0.55).cgColor)
            cg.setLineWidth(2)
            cg.move(to: CGPoint(x: size.width / 2 - 34, y: 300))
            cg.addLine(to: CGPoint(x: size.width / 2 + 34, y: 300))
            cg.strokePath()

            let count = max(title.count, 1)
            let titleSize: CGFloat
            switch count {
            case ...4: titleSize = 112
            case ...6: titleSize = 92
            case ...10: titleSize = 72
            case ...16: titleSize = 60
            default: titleSize = 50
            }

            let titleFont = UIFont(name: "Songti SC", size: titleSize) ?? UIFont.systemFont(ofSize: titleSize, weight: .semibold)
            let authorFont = UIFont(name: "Songti SC", size: 26) ?? UIFont.systemFont(ofSize: 26, weight: .regular)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineSpacing = 14
            paragraph.lineBreakMode = .byCharWrapping

            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: UIColor(hex: "#F7F1E4"),
                .paragraphStyle: paragraph
            ]
            let titleRect = CGRect(x: 76, y: 316, width: size.width - 152, height: 340)
            (title as NSString).draw(in: titleRect,
                                     withAttributes: titleAttributes)

            // 标题下的细分隔线
            cg.setStrokeColor(palette.accent.withAlphaComponent(0.5).cgColor)
            cg.setLineWidth(1)
            cg.move(to: CGPoint(x: size.width / 2 - 20, y: 705))
            cg.addLine(to: CGPoint(x: size.width / 2 + 20, y: 705))
            cg.strokePath()

            let authorAttributes: [NSAttributedString.Key: Any] = [
                .font: authorFont,
                .foregroundColor: palette.accent.withAlphaComponent(0.92),
                .paragraphStyle: paragraph
            ]
            let authorRect = CGRect(x: 70, y: 726, width: size.width - 140, height: 60)
            (author as NSString).draw(in: authorRect, withAttributes: authorAttributes)
        }
    }

    static func saveGeneratedCover(title: String, author: String, bookID: UUID) -> String? {
        let image = makeCover(title: title, author: author)
        return BookFileStore.saveCover(image, bookID: bookID)
    }
}
