import Foundation

/// EPUB 内部路径解析：把 XHTML/OPF 里的相对引用解析成压缩包内的绝对路径。
///
/// 纯 Foundation，便于离线测试——图片「消失」最常见的原因就是这里的路径算错了。
enum EPUBPath {
    static func split(_ href: String) -> (path: String, fragment: String) {
        if let hash = href.firstIndex(of: "#") {
            return (String(href[href.startIndex..<hash]), String(href[href.index(after: hash)...]))
        }
        return (href, "")
    }

    static func resolve(_ href: String, relativeTo baseFile: String) -> String {
        resolveHref(href, relativeTo: baseFile).components(separatedBy: "#").first ?? href
    }

    static func resolveHref(_ href: String, relativeTo baseFile: String) -> String {
        let (path, fragment) = split(href)
        let decoded = path.removingPercentEncoding ?? path
        let baseDirectory = (baseFile as NSString).deletingLastPathComponent
        var combined: [String] = []
        if decoded.hasPrefix("/") {
            combined = decoded.split(separator: "/").map(String.init)
        } else {
            if !baseDirectory.isEmpty {
                combined = baseDirectory.split(separator: "/").map(String.init)
            }
            combined.append(contentsOf: decoded.split(separator: "/").map(String.init))
        }
        var stack: [String] = []
        for component in combined {
            switch component {
            case "", ".": continue
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(component)
            }
        }
        let resolved = stack.joined(separator: "/")
        return fragment.isEmpty ? resolved : resolved + "#" + fragment
    }
}
