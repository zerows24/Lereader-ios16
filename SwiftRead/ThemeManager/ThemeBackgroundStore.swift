import UIKit

/// 自定义主题背景图的存取。图片存放在 Application Support，主题只保存文件名。
enum ThemeBackgroundStore {
    static func save(image: UIImage) -> String? {
        let resized = resizedImage(image, maxDimension: 2200)
        guard let data = resized.jpegData(compressionQuality: 0.86) else { return nil }
        let name = "theme-\(UUID().uuidString.prefix(8)).jpg"
        let url = AppPaths.themeBackgrounds.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func image(named name: String) -> UIImage? {
        let url = AppPaths.themeBackgrounds.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func delete(named name: String?) {
        guard let name, !name.isEmpty else { return }
        let url = AppPaths.themeBackgrounds.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
    }

    private static func resizedImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
