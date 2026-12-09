import Foundation
import SwiftUI

@MainActor
final class ThemeManager: ObservableObject {
    @Published private(set) var customThemes: [ReadingTheme] = []

    private let storageKey = "swiftread.theme.custom"

    init() {
        load()
    }

    var allThemes: [ReadingTheme] { ReadingTheme.builtIn + customThemes }

    func theme(withID id: String) -> ReadingTheme {
        ReadingTheme.theme(withID: id, in: allThemes)
    }

    @discardableResult
    func addCustom(name: String,
                   background: String,
                   text: String,
                   secondary: String,
                   accent: String,
                   isDark: Bool? = nil,
                   backgroundImageName: String? = nil) -> ReadingTheme {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let theme = ReadingTheme(id: "custom-\(UUID().uuidString.prefix(8))",
                                 name: trimmed.isEmpty ? "自定义" : trimmed,
                                 backgroundHex: background,
                                 textHex: text,
                                 secondaryTextHex: secondary,
                                 accentHex: accent,
                                 isDark: isDark ?? (UIColor(hex: background).relativeLuminance < 0.42),
                                 isBuiltIn: false,
                                 backgroundImageName: backgroundImageName)
        customThemes.append(theme)
        persist()
        return theme
    }

    func update(_ theme: ReadingTheme) {
        guard let index = customThemes.firstIndex(where: { $0.id == theme.id }) else { return }
        customThemes[index] = theme
        persist()
    }

    func delete(_ theme: ReadingTheme) {
        if theme.backgroundImageName != nil {
            ThemeBackgroundStore.delete(named: theme.backgroundImageName)
        }
        customThemes.removeAll { $0.id == theme.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(customThemes) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let themes = try? JSONDecoder().decode([ReadingTheme].self, from: data) else { return }
        customThemes = themes
    }
}
