import Foundation
import UIKit
import CryptoKit
import UniformTypeIdentifiers
import os.log

struct ImportFailure: Identifiable {
    let id = UUID()
    let fileName: String
    let message: String
}

struct ImportReport {
    var imported: [Book] = []
    /// 命中已有书籍（内容相同）而跳过的条目。
    var reused: [Book] = []
    var failures: [ImportFailure] = []

    var summary: String {
        if failures.isEmpty {
            if imported.isEmpty, !reused.isEmpty {
                return "书籍已在书架中"
            }
            return "成功导入 \(imported.count) 本书"
        }
        if imported.isEmpty, reused.isEmpty {
            return failures.first?.message ?? "导入失败"
        }
        return "导入 \(imported.count) 本，\(failures.count) 本失败"
    }
}

/// 书籍导入的唯一入口：书架中间按钮、右上角菜单、书籍管理、系统「打开方式」全部走这里。
/// 文件复制、哈希、TXT 索引等重活放到后台任务，主线程只做数据写入。
@MainActor
enum BookImporter {
    /// 导入选择器支持的类型（TXT / EPUB）。所有入口共用同一份声明。
    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.plainText]
        for ext in ["txt", "text"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        if let epub = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        return types
    }

    static func importFiles(_ urls: [URL],
                            progress: @escaping (String, Double) -> Void) async -> ImportReport {
        var report = ImportReport()
        let total = max(urls.count, 1)

        for (index, url) in urls.enumerated() {
            if Task.isCancelled { break }
            progress(url.lastPathComponent, Double(index) / Double(total))
            do {
                let result = try await importSingle(url: url)
                if result.isNew {
                    report.imported.append(result.book)
                } else {
                    report.reused.append(result.book)
                }
                Logger(subsystem: "com.swiftread.app", category: "Import")
                    .info("import completed: \(url.lastPathComponent, privacy: .public)")
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Logger(subsystem: "com.swiftread.app", category: "Import")
                    .error("import failed (\(url.lastPathComponent, privacy: .public)): \(message, privacy: .public)")
                report.failures.append(ImportFailure(fileName: url.lastPathComponent, message: message))
            }
            progress(url.lastPathComponent, Double(index + 1) / Double(total))
        }
        return report
    }

    // MARK: - 单文件导入

    /// 后台阶段产物：只包含值类型，可安全跨线程传递。
    private struct StagedTXT {
        let bookID: UUID
        let destination: URL
        let contentHash: String
        let title: String
        let originalName: String
        let index: TXTIndex
    }

    private static func importSingle(url: URL) async throws -> (book: Book, isNew: Bool) {
        // 暂存文件在应用沙盒内，security scope 通常返回 false；保留调用以兼容
        // 外部打开（Open in）路径直接传入的外部 URL。
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let bookID = UUID()
        let baseTitle = url.deletingPathExtension().lastPathComponent
        let originalName = url.lastPathComponent
        let importLog = Logger(subsystem: "com.swiftread.app", category: "Import")
        importLog.info("parser input URL: \(url.path, privacy: .public)")
        guard FileManager.default.fileExists(atPath: url.path) else {
            // 到这里说明暂存文件在解析前就消失了（生命周期问题），给出明确错误。
            importLog.fault("parser input URL missing before parse")
            throw BookDocumentError.corruptedFile("文件在导入前丢失（\(originalName)），请重试")
        }
        importLog.info("parser started")

        // 目录规则只在主线程读取一次，后台索引使用不可变快照。
        let matcher = HeadingMatcher.current()
        let ruleVersion = DirectoryRuleStore.shared.versionToken
        let fallbackFormat = BookFormat.detect(from: url)

        let staged = try await Task.detached(priority: .userInitiated) { () throws -> StagedTXT? in
            let format = try Self.sniffFormat(at: url, fallback: fallbackFormat)
            guard format == .txt else { return nil }
            let destination = BookFileStore.destinationURL(bookID: bookID, format: .txt)
            guard try Self.copyFile(from: url, to: destination) else {
                throw BookDocumentError.corruptedFile("无法读取文件")
            }
            let hash = try Self.sha256(of: destination)
            do {
                let data = try Data(contentsOf: destination, options: .mappedIfSafe)
                let index = try TXTIndexer.index(data: data, matcher: matcher, ruleVersion: ruleVersion)
                TXTIndexStore.save(index, bookID: bookID)
                return StagedTXT(bookID: bookID,
                                 destination: destination,
                                 contentHash: hash,
                                 title: baseTitle,
                                 originalName: originalName,
                                 index: index)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }.value

        if let staged {
            if let existing = existingBook(withHash: staged.contentHash) {
                try? FileManager.default.removeItem(at: staged.destination)
                return (existing, false)
            }
            let coverName = await Task.detached(priority: .utility) {
                CoverFactory.saveGeneratedCover(title: staged.title, author: "", bookID: staged.bookID)
            }.value
            let book = Book(id: staged.bookID,
                            title: staged.title,
                            author: "",
                            publisher: "",
                            fileName: staged.originalName,
                            storedFileName: staged.destination.lastPathComponent,
                            format: .txt,
                            coverFileName: coverName,
                            identifier: "",
                            language: "",
                            totalCharacterCount: staged.index.totalCharacters,
                            contentHash: staged.contentHash)
            AppStore.shared.insert(book)
            return (book, true)
        }

        // EPUB：沿用现有的解析缓存流程（解析器依赖 UIKit，保持在主线程）。
        return try await importEPUB(url: url,
                                    bookID: bookID,
                                    baseTitle: baseTitle,
                                    originalName: originalName)
    }

    private static func importEPUB(url: URL,
                                   bookID: UUID,
                                   baseTitle: String,
                                   originalName: String) async throws -> (book: Book, isNew: Bool) {
        let destination = BookFileStore.destinationURL(bookID: bookID, format: .epub)
        let hash = try await Task.detached(priority: .userInitiated) { () throws -> String in
            guard try Self.copyFile(from: url, to: destination) else {
                throw BookDocumentError.corruptedFile("无法读取文件")
            }
            return try Self.sha256(of: destination)
        }.value

        if let existing = existingBook(withHash: hash) {
            try? FileManager.default.removeItem(at: destination)
            return (existing, false)
        }

        do {
            let document = try EPUBDocument(bookID: bookID,
                                            url: destination,
                                            fallbackTitle: baseTitle,
                                            fallbackAuthor: "")
            var coverName: String?
            if let coverData = document.coverImageData {
                coverName = BookFileStore.saveCoverData(coverData, bookID: bookID)
            }
            if coverName == nil {
                coverName = CoverFactory.saveGeneratedCover(title: document.displayTitle,
                                                            author: document.metadata.author,
                                                            bookID: bookID)
            }
            let book = Book(id: bookID,
                            title: document.displayTitle,
                            author: document.metadata.author,
                            publisher: document.metadata.publisher,
                            fileName: originalName,
                            storedFileName: destination.lastPathComponent,
                            format: .epub,
                            coverFileName: coverName,
                            identifier: document.metadata.identifier,
                            language: document.metadata.language,
                            totalCharacterCount: document.totalCharacters,
                            contentHash: hash)
            AppStore.shared.insert(book)
            return (book, true)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// 按文件内容哈希查找是否已导入过同一本书。
    private static func existingBook(withHash hash: String) -> Book? {
        AppStore.shared.books(where: { $0.contentHash == hash }).first
    }

    // MARK: - 后台工具

    /// 后缀不可靠时（无扩展名、扩展名大写、分享临时文件）按文件头判断格式。
    private nonisolated static func sniffFormat(at url: URL, fallback: BookFormat?) throws -> BookFormat {
        if let fallback { return fallback }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 4096)) ?? Data()
        if head.count >= 4 {
            let signature = [UInt8](head.prefix(4))
            // EPUB 本质是 zip：PK\x03\x04
            if signature == [0x50, 0x4B, 0x03, 0x04] { return .epub }
        }
        if !head.isEmpty { return .txt }
        throw BookDocumentError.corruptedFile("无法识别的文件格式，仅支持 TXT 与 EPUB")
    }

    /// 分块计算 SHA-256，避免大文件一次性载入内存。
    private nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func copyFile(from source: URL, to destination: URL) throws -> Bool {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            try? manager.removeItem(at: destination)
        }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var copyError: Error?
        var success = false

        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            do {
                try manager.copyItem(at: readable, to: destination)
                success = true
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError, !success {
            // 某些文件（例如 App 沙盒内的临时文件）无法通过 coordinator 读取，直接复制兜底
            do {
                try manager.copyItem(at: source, to: destination)
                success = true
            } catch {
                throw copyError
            }
        }
        return success
    }
}
