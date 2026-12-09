import Foundation
import SwiftUI
import UIKit

struct ReadingTheme: Identifiable, Codable, Equatable, Hashable {
    var id: String
    var name: String
    var backgroundHex: String
    var textHex: String
    var secondaryTextHex: String
    var accentHex: String
    var isDark: Bool
    var isBuiltIn: Bool
    /// 自定义主题背景图文件名（可选，旧数据解码为 nil）。
    var backgroundImageName: String?

    init(id: String,
         name: String,
         backgroundHex: String,
         textHex: String,
         secondaryTextHex: String,
         accentHex: String,
         isDark: Bool,
         isBuiltIn: Bool = true,
         backgroundImageName: String? = nil) {
        self.id = id
        self.name = name
        self.backgroundHex = backgroundHex
        self.textHex = textHex
        self.secondaryTextHex = secondaryTextHex
        self.accentHex = accentHex
        self.isDark = isDark
        self.isBuiltIn = isBuiltIn
        self.backgroundImageName = backgroundImageName
    }

    var background: Color { Color(hex: backgroundHex) }
    var textColor: Color { Color(hex: textHex) }
    var secondaryColor: Color { Color(hex: secondaryTextHex) }
    var accent: Color { Color(hex: accentHex) }

    var divider: Color { secondaryColor.opacity(0.22) }
    var selection: Color { accent.opacity(0.22) }

    var backgroundImage: UIImage? {
        guard let backgroundImageName, !backgroundImageName.isEmpty else { return nil }
        return ThemeBackgroundStore.image(named: backgroundImageName)
    }

    var hasBackgroundImage: Bool { backgroundImage != nil }

    static let builtIn: [ReadingTheme] = [
        ReadingTheme(id: "white", name: "纯白",
                     backgroundHex: "#FFFFFF", textHex: "#1C1C1E",
                     secondaryTextHex: "#8A8A8E", accentHex: "#2F634F", isDark: false),
        ReadingTheme(id: "sepia", name: "米黄",
                     backgroundHex: "#F6EFE1", textHex: "#3B342A",
                     secondaryTextHex: "#8C8172", accentHex: "#7A5C3E", isDark: false),
        ReadingTheme(id: "parchment", name: "羊皮纸",
                     backgroundHex: "#EFE3CB", textHex: "#4A3B26",
                     secondaryTextHex: "#97866B", accentHex: "#8A6A3F", isDark: false),
        ReadingTheme(id: "mint", name: "浅绿",
                     backgroundHex: "#E6F0E4", textHex: "#233424",
                     secondaryTextHex: "#6F8470", accentHex: "#3D6B4A", isDark: false),
        ReadingTheme(id: "mist", name: "薄雾",
                     backgroundHex: "#E9EDF2", textHex: "#232830",
                     secondaryTextHex: "#717A87", accentHex: "#3B5B7A", isDark: false),
        ReadingTheme(id: "charcoal", name: "深灰",
                     backgroundHex: "#2B2B2E", textHex: "#D9D9DE",
                     secondaryTextHex: "#8F8F96", accentHex: "#9BB8A8", isDark: true),
        ReadingTheme(id: "night", name: "夜间",
                     backgroundHex: "#000000", textHex: "#D5D5D7",
                     secondaryTextHex: "#7A7A7E", accentHex: "#7E9C8C", isDark: true),
        ReadingTheme(id: "forest", name: "墨绿",
                     backgroundHex: "#1E2B25", textHex: "#E4E7DA",
                     secondaryTextHex: "#8FA394", accentHex: "#A9C3A2", isDark: true)
    ]

    static func theme(withID id: String, in themes: [ReadingTheme]) -> ReadingTheme {
        themes.first(where: { $0.id == id }) ?? builtIn[1]
    }
}

/// 阅读主题背景：纯色，或纯色 + 完整铺满的背景图。
struct ThemeBackgroundView: View {
    let theme: ReadingTheme

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                theme.background
                if let image = theme.backgroundImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                    // 叠加主题底色，压低图片对比度，保证正文可读性。
                    theme.background.opacity(theme.isDark ? 0.62 : 0.55)
                }
            }
        }
    }
}
