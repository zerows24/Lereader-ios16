import Foundation

/// 目录中的一章。TXT 的章节由索引器切分，EPUB 的一章对应一个 spine item。
struct Chapter: Identifiable, Hashable, Codable {
    var index: Int
    var title: String
    /// 0 表示卷/部，1 表示章，2 表示节；仅影响目录缩进。
    var level: Int
    var charCount: Int
    /// 超长章节被自动切分出的续篇，不在目录中重复展示。
    var isContinuation: Bool
    /// EPUB 中指向的 href（含 fragment），TXT 中为空。
    var href: String?

    var id: Int { index }

    init(index: Int,
         title: String,
         level: Int = 1,
         charCount: Int = 0,
         isContinuation: Bool = false,
         href: String? = nil) {
        self.index = index
        self.title = title
        self.level = level
        self.charCount = charCount
        self.isContinuation = isContinuation
        self.href = href
    }
}

/// 一章排版后的内容。
struct ChapterContent {
    let chapterIndex: Int
    let title: String
    /// 已经带有语义角色属性（heading/quote/list…）的富文本。
    let attributed: NSAttributedString
    /// 纯文本，与 attributed.string 完全一致，便于全文搜索定位。
    let plainText: String
    /// EPUB 的锚点 id -> 富文本 UTF-16 偏移，用于目录精确跳转。
    let anchors: [String: Int]

    var characterCount: Int { plainText.utf16.count }
}

enum BookDocumentError: LocalizedError {
    case fileNotFound
    case unsupportedEncoding
    case corruptedFile(String)
    case unsupportedDRM
    case cancelled
    /// 章节范围内没有可显示的正文（例如只有一行章节标题）。
    case emptyChapter

    var errorDescription: String? {
        switch self {
        case .fileNotFound: return "找不到书籍文件，可能已被删除。"
        case .unsupportedEncoding: return "无法识别文件编码，请尝试转换为 UTF-8 后重新导入。"
        case .corruptedFile(let detail): return "文件已损坏或格式不受支持：\(detail)"
        case .unsupportedDRM: return "这本书带有 DRM 版权保护，暂不支持打开。"
        case .cancelled: return "操作已取消。"
        case .emptyChapter: return "本段没有可显示的正文。"
        }
    }
}
