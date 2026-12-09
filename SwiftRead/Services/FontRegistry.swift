import Foundation
import UIKit
import CoreText
import UniformTypeIdentifiers

/// 自定义字体注册与持久化管理（受 iOS 字体使用限制，仅支持 App 内注册）。
@MainActor
final class FontRegistry: ObservableObject {
    struct FontEntry: Identifiable, Hashable, Codable {
        let name: String
        let postScriptName: String
        var id: String { postScriptName }
    }

    static let shared = FontRegistry()

    /// 字体文件选择器支持的类型，显式包含系统字体 UTI，避免 TTF/OTF 在 Files 中不可选。
    static var importContentTypes: [UTType] {
        var types: [UTType] = [.font]
        let identifiers = ["public.truetype-ttf-font",
                           "public.opentype-font",
                           "public.truetype-collection-font",
                           "public.opentype-collection-font"]
        for identifier in identifiers {
            if let type = UTType(identifier), !types.contains(type) {
                types.append(type)
            }
        }
        for ext in ["ttf", "otf", "ttc", "otc"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        // 部分来源的字体文件被标记为通用 data，允许选择后在导入时再校验。
        types.append(.data)
        return types
    }

    @Published private(set) var fonts: [FontEntry] = []

    private let storageKey = "swiftread.customFonts"
    /// 最近一次导入失败的具体原因，供字体管理页展示（而不是统一一句「导入失败」）。
    private(set) var lastImportError: String?
    private var loaded = false

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        registerAll()
        FontFaceCatalog.shared.reload()
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let list = try? JSONDecoder().decode([FontEntry].self, from: data) {
            fonts = list
        }
    }

    @discardableResult
    func importFont(from url: URL) -> Bool {
        loadIfNeeded()
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let destination = AppPaths.fonts.appendingPathComponent(url.lastPathComponent)
        let isSameFile = url.standardizedFileURL == destination.standardizedFileURL
        if !isSameFile {
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                // 部分文件提供方不支持 copyItem，改为读取数据后写入。
                guard let data = try? Data(contentsOf: url) else { return false }
                do {
                    try data.write(to: destination, options: .atomic)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    return false
                }
            }
        }
        guard register(url: destination) else {
            if !isSameFile { try? FileManager.default.removeItem(at: destination) }
            return false
        }
        let name = displayName(for: destination) ?? url.deletingPathExtension().lastPathComponent
        guard let postScript = postScriptName(for: destination) else {
            lastImportError = "读不到字体的 PostScript 名称，文件可能已损坏"
            if !isSameFile { try? FileManager.default.removeItem(at: destination) }
            return false
        }
        FontFaceCatalog.shared.reload()
        guard UIFont(name: postScript, size: 12) != nil else {
            lastImportError = "字体已注册但系统取不到字面（\(postScript)），可能是不受支持的格式"
            if !isSameFile { try? FileManager.default.removeItem(at: destination) }
            return false
        }
        if !fonts.contains(where: { $0.postScriptName == postScript }) {
            fonts.append(FontEntry(name: name, postScriptName: postScript))
            persist()
        }
        FontFaceCatalog.shared.reload()
        objectWillChange.send()
        return true
    }

    func removeFont(_ entry: FontEntry) {
        fonts.removeAll { $0.id == entry.id }
        persist()
        if let file = try? FileManager.default.contentsOfDirectory(at: AppPaths.fonts, includingPropertiesForKeys: nil)
            .first(where: { postScriptName(for: $0) == entry.postScriptName }) {
            try? FileManager.default.removeItem(at: file)
        }
        FontFaceCatalog.shared.reload()
        objectWillChange.send()
    }

    // MARK: - 字面信息

    /// 已导入字体按字族归并后的真实能力（字面、字重、可变轴）。
    var families: [FontFamilyInfo] {
        FontFaceCatalog.shared.ensureLoaded()
        return FontFaceCatalog.shared.families()
    }

    /// 某个已导入文件所属的字族。
    func family(for entry: FontEntry) -> FontFamilyInfo? {
        FontFaceCatalog.shared.family(forPostScript: entry.postScriptName)
    }

    /// 字族中作为「选中代表」的字面：优先 Regular，其次最接近 400 的。
    func representativeFace(for family: FontFamilyInfo) -> FontFaceInfo? {
        let upright = family.faces.filter { !$0.isItalic }
        let pool = upright.isEmpty ? family.faces : upright
        return pool.first { $0.weightClass == 400 }
            ?? pool.min { abs($0.weightClass - 400) < abs($1.weightClass - 400) }
    }

    func font(for entry: FontEntry, size: CGFloat) -> UIFont {
        UIFont(name: entry.postScriptName, size: size) ?? .systemFont(ofSize: size)
    }

    private func registerAll() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: AppPaths.fonts, includingPropertiesForKeys: nil) else { return }
        for file in files where ["ttf", "otf", "ttc", "otc"].contains(file.pathExtension.lowercased()) {
            _ = register(url: file)
        }
    }

    private func register(url: URL) -> Bool {
        var error: Unmanaged<CFError>?
        let success = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if success { return true }

        let failure = error?.takeRetainedValue()
        let code = failure.map { CFErrorGetCode($0) }
        // 「重复注册」只有在系统能取到同名字面时才算可用；
        // 取不到、或取到的不是同一份字体，都必须按失败处理，不能误报导入成功。
        let filePostScript = postScriptName(for: url)
        let resolved = filePostScript.flatMap { UIFont(name: $0, size: 12)?.fontName }
        let outcome = FontRegistrationPolicy.outcome(errorCode: code,
                                                     filePostScript: filePostScript,
                                                     resolvedPostScript: resolved)
        if outcome.isAccepted { return true }

        let detail = failure.map { CFErrorCopyDescription($0) as String? ?? "" } ?? ""
        lastImportError = "系统拒绝注册该字体（错误码 \(code.map(String.init) ?? "-")）\(detail.isEmpty ? "" : "：\(detail)")"
        return false
    }

    private func postScriptName(for url: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else {
            return nil
        }
        return name
    }

    private func displayName(for url: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String else {
            return nil
        }
        return family
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(fonts) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
