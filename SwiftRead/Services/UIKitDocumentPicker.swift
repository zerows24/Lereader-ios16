import SwiftUI
import UniformTypeIdentifiers
import os.log

/// UIKit 原生文件选择器封装（`UIDocumentPickerViewController`）。
///
/// 为什么不用 SwiftUI `.fileImporter`：证书签名 IPA 下选择文件后回调不触发
/// （个人 Apple ID 签名正常），迁移到 UIKit 选择器排除 SwiftUI 状态管理差异。
///
/// 接入方式：
/// ```swift
/// .sheet(isPresented: $showPicker) {
///     UIKitDocumentPicker(types: [.json], allowMultiple: false) { files in
///         Task { await consume(files) }
///     } onCancel: { showPicker = false }
/// }
/// ```
///
/// 暂存文件生命周期由本封装管理：回调收到的是复制进沙盒的副本，
/// 导入完成前**不会被删除**（调用方不再手动 cleanup——此前 cleanup 与
/// 导入 Task 竞争，文件在解析前就被删掉，产生 `No such file`）。
private let pickerLog = Logger(subsystem: "com.swiftread.app", category: "UIKitPicker")
private let importLog = Logger(subsystem: "com.swiftread.app", category: "Import")

/// 复制进沙盒的导入文件。生命周期由 `UIKitDocumentPicker` 的暂存队列管理，
/// 调用方只读 `url` / `originalName`，不要自行删除文件。
struct StagedImportFile: Identifiable {
    let id = UUID()
    let originalName: String
    let url: URL
}

/// 统一文件选择器：UIKit 实现 + 沙盒复制 + 诊断日志。
struct UIKitDocumentPicker: UIViewControllerRepresentable {
    /// 支持的 UTType。EPUB 在部分系统上没有内置常量，构造时按扩展名兜底。
    static func supportedTypes() -> [UTType] {
        var types: [UTType] = []
        if let txt = UTType(filenameExtension: "txt") { types.append(txt) }
        // 内置 epub 类型（org.idpf.epub-container）缺失时按扩展名创建，
        // 两者都失败才放弃；不得仅凭 UTType 拒绝合法文件（回调里还会做内容嗅探）。
        let epub = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub")
        if let epub { types.append(epub) }
        types.append(.json)
        return types
    }

    /// 暂存目录：Application Support 下独立目录，进程内常驻，
    /// 由 `cleanupStagedFiles` 显式清理；不用 tmp/（系统可能提前回收）。
    private static let stagingRootName = "ImportStaging"

    let types: [UTType]
    let allowMultiple: Bool
    /// 收到暂存文件后的业务回调。回调期间暂存文件保证存在；
    /// 业务结束后由本封装在下一轮 runloop 删除。
    let onPick: ([StagedImportFile]) -> Void
    var onCancel: (() -> Void)?

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types,
                                                    asCopy: true)
        picker.allowsMultipleSelection = allowMultiple
        picker.delegate = context.coordinator
        pickerLog.info("picker presented")
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {
        picker.allowsMultipleSelection = allowMultiple
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: UIKitDocumentPicker
        init(_ parent: UIKitDocumentPicker) { self.parent = parent }

        // MARK: - UIDocumentPickerDelegate

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            pickerLog.info("selection callback entered")
            pickerLog.info("selected URL count: \(urls.count, privacy: .public)")
            var staged: [StagedImportFile] = []
            for url in urls {
                importLog.info("original URL received: \(url.lastPathComponent, privacy: .public)")
                importLog.info("original URL path: \(url.path, privacy: .public)")
                let exists = FileManager.default.fileExists(atPath: url.path)
                importLog.info("original file exists: \(exists, privacy: .public)")
                guard exists else { continue }
                pickerLog.info("selected file extension: \(url.pathExtension, privacy: .public)")
                if let file = Self.stageFile(at: url) {
                    staged.append(file)
                }
            }
            guard !staged.isEmpty else { return }
            parent.onPick(staged)
            // 暂存文件在业务回调返回后进入清理队列：等待足够长的时间让
            // 调用方启动的导入 Task 完成（导入服务内部还会把文件复制进
            // 书籍沙盒），而不是像旧实现那样同步删除、与导入任务竞争。
            Self.scheduleCleanup(for: staged)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            pickerLog.info("picker cancelled")
            parent.onCancel?()
        }

        // MARK: - 沙盒复制

        /// 把选择的文件复制进 Application Support 暂存目录。
        ///
        /// `asCopy: true` 返回的是系统生成的临时副本，生命周期不受我们控制；
        /// 在回调的同步流程里立刻复制到自己的目录，之后业务只接触沙盒 URL。
        /// 对外部文档读取套一层 NSFileCoordinator；复制失败返回 nil 并记录日志，
        /// 绝不把失败 URL 继续交给解析器。
        private static func stageFile(at url: URL) -> StagedImportFile? {
            let manager = FileManager.default
            importLog.info("security scope started")
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            guard manager.fileExists(atPath: url.path), manager.isReadableFile(atPath: url.path) else {
                importLog.error("source file missing or unreadable")
                return nil
            }
            if let attributes = try? manager.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? Int {
                importLog.info("source file size: \(size, privacy: .public)")
            }

            do {
                let directory = try stagingDirectory()
                let destination = uniqueDestination(in: directory,
                                                    preferredName: url.lastPathComponent)
                importLog.info("staging destination: \(destination.lastPathComponent, privacy: .public)")
                importLog.info("copy started")
                try copyWithCoordinator(from: url, to: destination)
                // 复制完成必须验证：存在、非空、可读，否则当作失败。
                guard manager.fileExists(atPath: destination.path),
                      manager.isReadableFile(atPath: destination.path),
                      let size = try? manager.attributesOfItem(atPath: destination.path)[.size] as? Int,
                      size > 0 else {
                    importLog.error("destination verification failed")
                    try? manager.removeItem(at: destination)
                    return nil
                }
                importLog.info("copy completed, destination file size: \(size, privacy: .public)")
                return StagedImportFile(originalName: url.lastPathComponent,
                                        url: destination)
            } catch {
                importLog.error("sandbox copy failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        private static func stagingDirectory() throws -> URL {
            let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                   in: .userDomainMask)[0]
            let directory = support.appendingPathComponent(stagingRootName, isDirectory: true)
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            return directory
        }

        /// 目标名冲突时追加序号，绝不覆盖已有文件。
        private static func uniqueDestination(in directory: URL, preferredName: String) -> URL {
            let safeName = preferredName.isEmpty ? "import" : preferredName
            let base = (safeName as NSString).deletingPathExtension
            let ext = (safeName as NSString).pathExtension
            var candidate = directory.appendingPathComponent(safeName)
            var index = 1
            while FileManager.default.fileExists(atPath: candidate.path) {
                let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
                candidate = directory.appendingPathComponent(name)
                index += 1
            }
            return candidate
        }

        /// 外部文档读取走 NSFileCoordinator；coordinator 之外再兜底一次直接复制
        /// （部分沙盒内临时文件不参与 coordination）。
        private static func copyWithCoordinator(from source: URL, to destination: URL) throws {
            let coordinator = NSFileCoordinator()
            var coordinationError: NSError?
            var copyError: Error?
            var success = false
            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
                do {
                    try FileManager.default.copyItem(at: readable, to: destination)
                    success = true
                } catch {
                    copyError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if !success {
                if let copyError { throw copyError }
                try FileManager.default.copyItem(at: source, to: destination)
            }
        }

        // MARK: - 延迟清理

        /// 业务回调返回后延迟清理暂存文件。
        ///
        /// 调用方的导入 Task 内部会把暂存文件再复制进书籍沙盒（BookImporter /
        /// FontRegistry 各自负责），所以清理必须等导入读完——这里给 60 秒窗口，
        /// 远大于正常导入耗时；同名续传等极端情况由「目标名不覆盖」兜底。
        private static func scheduleCleanup(for files: [StagedImportFile]) {
            importLog.info("cleanup scheduled for \(files.count, privacy: .public) staged file(s)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                for file in files {
                    do {
                        if FileManager.default.fileExists(atPath: file.url.path) {
                            try FileManager.default.removeItem(at: file.url)
                            importLog.info("staged file cleaned: \(file.originalName, privacy: .public)")
                        }
                    } catch {
                        importLog.error("staged cleanup failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }
}
