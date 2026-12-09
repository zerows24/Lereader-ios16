import Foundation

enum BookSourceImportError: LocalizedError {
    case emptyData
    case invalidJSON(String)
    case unsupportedFormat
    case noValidSource

    var errorDescription: String? {
        switch self {
        case .emptyData:
            return "文件内容为空，无法导入。"
        case .invalidJSON(let detail):
            return "不是有效的 JSON：\(detail)"
        case .unsupportedFormat:
            return "无法识别的内容格式。书源应为阅读 3.0 的单条书源对象或书源数组。"
        case .noValidSource:
            return "没有找到可导入的书源（缺少 bookSourceName 或格式不正确）。"
        }
    }
}

/// 阅读 3.0 书源 JSON 解析器。
///
/// 实测两个官方示例：
/// - 单条书源：根节点是数组，仅 1 个元素；
/// - 集合书源：根节点是数组，包含多个书源对象。
/// 因此识别依据是「根节点结构 + 元素数量」，而不是 URL 路径。
enum BookSourceParser {

    static func parse(data: Data, origin: String) throws -> BookSourceImportPreview {
        guard !data.isEmpty else { throw BookSourceImportError.emptyData }
        // 部分站点会带 BOM 或前后空白。
        let cleaned = stripBOM(data)
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: cleaned, options: [.fragmentsAllowed])
        } catch {
            throw BookSourceImportError.invalidJSON(error.localizedDescription)
        }

        if let array = root as? [Any] {
            return try parseArray(array, origin: origin)
        }
        if let object = root as? [String: Any] {
            // 兼容 { name: "...", sources: [...] } 形式的集合包装。
            if let wrapped = collectionArray(in: object) {
                return try parseArray(wrapped, origin: origin,
                                      collectionName: object["name"] as? String ?? object["title"] as? String)
            }
            let parsed = parseSingle(object, origin: origin)
            return BookSourceImportPreview(kind: .single,
                                           collectionName: nil,
                                           origin: origin,
                                           sources: [parsed],
                                           duplicateNames: [],
                                           fatalError: parsed.error)
        }
        throw BookSourceImportError.unsupportedFormat
    }

    // MARK: - 内部

    private static func parseArray(_ array: [Any],
                                   origin: String,
                                   collectionName: String? = nil) throws -> BookSourceImportPreview {
        guard !array.isEmpty else { throw BookSourceImportError.noValidSource }
        let isCollection = array.count > 1 || collectionName != nil
        var parsed: [ParsedBookSource] = []
        var seenKeys = Set<String>()

        for item in array {
            guard let dict = item as? [String: Any] else {
                parsed.append(ParsedBookSource(name: "", group: "", sourceURL: "", type: 0,
                                               enabled: false, rawJSON: Data(),
                                               error: "该条目不是 JSON 对象"))
                continue
            }
            var source = parseSingle(dict, origin: origin)
            // 同一次导入内部去重（集合里常见同名同址重复）。
            let key = sourceKey(name: source.name, url: source.sourceURL)
            if source.isUsable, seenKeys.contains(key) {
                source = ParsedBookSource(name: source.name, group: source.group,
                                          sourceURL: source.sourceURL, type: source.type,
                                          enabled: source.enabled, rawJSON: source.rawJSON,
                                          error: "本次导入中重复")
            } else if source.isUsable {
                seenKeys.insert(key)
            }
            parsed.append(source)
        }

        if parsed.allSatisfy({ !$0.isUsable }) {
            throw BookSourceImportError.noValidSource
        }

        return BookSourceImportPreview(kind: isCollection ? .collection : .single,
                                       collectionName: isCollection ? resolvedCollectionName(collectionName, origin: origin) : nil,
                                       origin: origin,
                                       sources: parsed,
                                       duplicateNames: [],
                                       fatalError: nil)
    }

    private static func parseSingle(_ dict: [String: Any], origin: String) -> ParsedBookSource {
        let name = (dict["bookSourceName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = (dict["bookSourceUrl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return ParsedBookSource(name: "", group: "", sourceURL: url, type: 0,
                                    enabled: false, rawJSON: Data(),
                                    error: "缺少 bookSourceName 字段")
        }
        let group = dict["bookSourceGroup"] as? String ?? ""
        let type = (dict["bookSourceType"] as? NSNumber)?.intValue ?? 0
        let enabled = (dict["enabled"] as? Bool) ?? true
        let rawJSON = (try? JSONSerialization.data(withJSONObject: dict, options: [])) ?? Data()
        return ParsedBookSource(name: name, group: group, sourceURL: url, type: type,
                                enabled: enabled, rawJSON: rawJSON, error: nil)
    }

    private static func collectionArray(in object: [String: Any]) -> [Any]? {
        for key in ["sources", "bookSources", "data", "items"] {
            if let array = object[key] as? [Any], !array.isEmpty { return array }
        }
        return nil
    }

    private static func resolvedCollectionName(_ name: String?, origin: String) -> String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        if let url = URL(string: origin) {
            let base = url.deletingPathExtension().lastPathComponent
            if !base.isEmpty { return "书源集合 \(base)" }
        }
        let base = (origin as NSString).deletingPathExtension
        guard !base.isEmpty else { return "书源集合" }
        // 文件名本身已经说明是书源合集时不再重复加前缀。
        if base.contains("书源") || base.contains("合集") { return base }
        return "书源集合 \(base)"
    }

    private static func sourceKey(name: String, url: String) -> String {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !u.isEmpty { return "url:" + u }
        return "name:" + name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func stripBOM(_ data: Data) -> Data {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return data.dropFirst(3) }
        return data
    }
}
