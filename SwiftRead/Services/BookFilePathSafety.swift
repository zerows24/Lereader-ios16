import Foundation

/// 书籍文件删除的路径安全校验层。
///
/// 单本删除时只允许删除「书库目录内、以本书记录的文件名」命名的那个文件。
/// 远程书籍没有本地文件；任何空文件名、带路径分隔符、上级目录引用的记录
/// 一律拒绝删除，防止把整个书库目录（所有本地书 + 封面）误删。
enum BookFilePathSafety {
    /// 返回允许删除的书籍存储文件 URL；不满足安全条件时返回 nil（放弃删除文件）。
    static func storedFileDeletionURL(storedFileName: String,
                                      isRemote: Bool,
                                      libraryRoot: URL = AppPaths.library) -> URL? {
        guard !isRemote, !storedFileName.isEmpty else { return nil }
        guard isPlainFileName(storedFileName) else { return nil }
        let url = libraryRoot.appendingPathComponent(storedFileName)
        let root = libraryRoot.standardizedFileURL.path
        let target = url.standardizedFileURL.path
        // 路径归属验证：目标必须严格位于书库目录之内。
        guard target.hasPrefix(root + "/") else { return nil }
        return url
    }

    /// 封面文件名同样只接受纯文件名，且必须位于 Covers 目录之内。
    static func coverDeletionURL(coverFileName: String,
                                 coversRoot: URL = AppPaths.covers) -> URL? {
        guard !coverFileName.isEmpty, isPlainFileName(coverFileName) else { return nil }
        let url = coversRoot.appendingPathComponent(coverFileName)
        let root = coversRoot.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(root + "/") else { return nil }
        return url
    }

    /// 只接受纯文件名：拒绝空名、路径分隔符、`.`/`..` 与 `~` 展开。
    static func isPlainFileName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if name.contains("/") || name.contains("\\") { return false }
        let standardized = (name as NSString).standardizingPath
        return standardized == name && name != "." && name != ".."
    }
}
