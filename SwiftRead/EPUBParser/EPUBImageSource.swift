import Foundation

/// EPUB 里 `<img src>` / `<image xlink:href>` 的取值分类。
///
/// 纯 Foundation，便于离线测试：路径解析错误是「图片消失」最常见的原因，
/// 而这类错误在 UI 上往往表现为「这一段暂时无法显示」，很难反查。
enum EPUBImageLocation: Equatable {
    /// EPUB 内部资源，`key` 是相对 OPF 根目录解析后的完整路径。
    case bundled(key: String)
    /// 直接内嵌在 XHTML 里的 base64 图片。
    case inline(data: Data)
    /// 站外地址（EPUB 规范不允许，实际存在），无法离线读取。
    case remote(url: String)
    /// 空 src、脚本伪协议等无法处理的值。
    case invalid
}

enum EPUBImageSource {
    /// 常见图片后缀 → MIME。用于诊断与占位提示，不参与解码。
    private static let mimeTypes: [String: String] = [
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "jpe": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "bmp": "image/bmp",
        "heic": "image/heic",
        "heif": "image/heif",
        "avif": "image/avif",
        "svg": "image/svg+xml",
        "tif": "image/tiff",
        "tiff": "image/tiff"
    ]

    static func mimeType(forExtension pathExtension: String) -> String? {
        mimeTypes[pathExtension.lowercased()]
    }

    static func mimeType(forPath path: String) -> String? {
        mimeType(forExtension: (path as NSString).pathExtension)
    }

    static func isSupported(path: String) -> Bool {
        mimeType(forPath: path) != nil
    }

    /// 把 XHTML 里的原始取值解析成可读取的位置。
    ///
    /// - `baseFile` 是引用所在文件的 EPUB 内路径（例如 `OEBPS/text/c1.xhtml`）。
    /// - 支持相对路径、`../`、子目录、绝对路径、百分号编码、base64 内嵌。
    static func resolve(_ raw: String, baseFile: String) -> EPUBImageLocation {
        let source = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return .invalid }
        if source.hasPrefix("data:") {
            guard let data = dataURIPayload(source), !data.isEmpty else { return .invalid }
            return .inline(data: data)
        }
        let lowered = source.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            return .remote(url: source)
        }
        if lowered.hasPrefix("file:") {
            // file:// 在沙盒里没有意义，按无效处理而不是当成本地资源。
            return .invalid
        }
        if lowered.hasPrefix("javascript:") || source.hasPrefix("#") {
            return .invalid
        }
        let resolved = EPUBPath.resolve(source, relativeTo: baseFile)
        guard !resolved.isEmpty else { return .invalid }
        return .bundled(key: resolved)
    }

    /// `data:image/png;base64,xxxx` → 原始字节。非 base64 或格式不对时返回 nil。
    static func dataURIPayload(_ source: String) -> Data? {
        guard source.hasPrefix("data:"),
              let comma = source.firstIndex(of: ",") else { return nil }
        let header = source[source.startIndex..<comma].lowercased()
        let body = String(source[source.index(after: comma)...])
        guard header.contains(";base64") else { return nil }
        let cleaned = body.removingPercentEncoding ?? body
        return Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters])
    }
}

/// CSS `background` / `background-image` 声明里取图片地址。
///
/// 正文流不渲染 CSS 背景，但有些 EPUB（例如多看制作的视频页）整章内容
/// 就靠 body 的背景图承载。这里只负责把地址原文取出来，是否使用由调用方决定。
///
/// 注意：CSS 属性值里的大小写有意义（`Images/Video.webp` 与 `images/video.webp`
/// 在 zip 里是两个路径），因此不能对整段声明做 `lowercased()` 再取值。
enum CSSBackgroundImage {
    /// 取第一个 `url(...)` 的地址，支持带引号与不带引号两种写法。
    static func url(in value: String) -> String? {
        guard let keyword = value.range(of: "url", options: .caseInsensitive) else { return nil }
        var cursor = keyword.upperBound
        while cursor < value.endIndex, value[cursor].isWhitespace {
            cursor = value.index(after: cursor)
        }
        guard cursor < value.endIndex, value[cursor] == "(" else { return nil }
        cursor = value.index(after: cursor)
        while cursor < value.endIndex, value[cursor].isWhitespace {
            cursor = value.index(after: cursor)
        }
        guard cursor < value.endIndex else { return nil }

        let quote = value[cursor]
        if quote == "\"" || quote == "'" {
            cursor = value.index(after: cursor)
            guard let close = value[cursor...].firstIndex(of: quote) else { return nil }
            let raw = String(value[cursor..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }
        guard let close = value[cursor...].firstIndex(of: ")") else { return nil }
        let raw = String(value[cursor..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.lowercased().hasPrefix("none") else { return nil }
        return raw
    }
}

/// 章节里「有没有可显示内容」的判定。
///
/// 纯图片章节必须算作有内容；只有既没有文字、也没有任何图片（含失败占位）
/// 才应该走原来的 `emptyChapter` 保护。
/// 视频/音频这类媒体元素即使当前不播放，也说明这一章不是空章，
/// 否则会掉进「本段没有可显示的正文」而整章看不到。
struct ChapterRenderStats: Equatable {
    var textLength: Int
    var imageCount: Int
    var failedImageCount: Int
    /// `<video>` / `<audio>` 等媒体元素数量（不参与图片计数）。
    var mediaCount: Int

    init(textLength: Int = 0,
         imageCount: Int = 0,
         failedImageCount: Int = 0,
         mediaCount: Int = 0) {
        self.textLength = textLength
        self.imageCount = imageCount
        self.failedImageCount = failedImageCount
        self.mediaCount = mediaCount
    }

    /// 图片元素总数（成功的 + 失败的）。
    var imageElementCount: Int { imageCount + failedImageCount }

    var isEmpty: Bool {
        textLength == 0 && imageElementCount == 0 && mediaCount == 0
    }
}
