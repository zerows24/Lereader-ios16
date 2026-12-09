import Foundation

struct EPUBMetadata {
    var title: String = ""
    var author: String = ""
    var publisher: String = ""
    var language: String = ""
    var identifier: String = ""
    /// `dc:description` 清洗后的纯文本。没有简介时为空字符串。
    var summary: String = ""
}

struct TOCItem: Identifiable, Hashable {
    var title: String
    var href: String
    var level: Int
    var chapterIndex: Int?

    var id: String { "\(chapterIndex ?? -1)|\(href)|\(title)|\(level)" }
}

final class OPFParser: NSObject, XMLParserDelegate {
    struct ManifestItem {
        var id: String
        var href: String
        var mediaType: String
        var properties: String
    }

    private(set) var metadata = EPUBMetadata()
    private(set) var manifest: [String: ManifestItem] = [:]
    private(set) var spine: [String] = []
    private(set) var tocID: String?
    private(set) var coverID: String?
    private(set) var guideCoverHref: String?

    func parse(xml: String) -> Bool {
        parser = XMLParser(data: Data(xml.utf8))
        parser?.delegate = self
        parser?.shouldResolveExternalEntities = false
        let success = parser?.parse() ?? false
        if !success {
            fallbackParse(xml)
        }
        return !spine.isEmpty
    }

    private var parser: XMLParser?
    private var currentElement = ""
    private var buffer = ""
    private var inMetadata = false
    /// `dc:description` 的原始片段。里面可能嵌套 HTML 元素，
    /// 所以单独收集，不能复用每次元素结束就清空的 `buffer`。
    private var summaryBuffer: String?

    /// 简介里的块级元素，结束时补一个换行，保住段落结构。
    private static let summaryBlocks: Set<String> = [
        "p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "tr"
    ]

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        currentElement = name
        buffer = ""

        if name == "description", inMetadata {
            summaryBuffer = ""
        } else if summaryBuffer != nil, name == "br" {
            summaryBuffer? += "\n"
        }

        switch name {
        case "metadata":
            inMetadata = true
        case "item":
            if let id = attributeDict["id"] {
                manifest[id] = ManifestItem(id: id,
                                            href: attributeDict["href"] ?? "",
                                            mediaType: attributeDict["media-type"] ?? "",
                                            properties: attributeDict["properties"] ?? "")
            }
        case "itemref":
            if let idref = attributeDict["idref"] { spine.append(idref) }
        case "spine":
            if let toc = attributeDict["toc"], !toc.isEmpty { tocID = toc }
        case "meta":
            if attributeDict["name"]?.lowercased() == "cover", let content = attributeDict["content"] {
                coverID = content
            }
        case "reference":
            if attributeDict["type"]?.lowercased() == "cover", let href = attributeDict["href"], !href.isEmpty {
                guideCoverHref = href
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
        if summaryBuffer != nil {
            summaryBuffer? += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8) else { return }
        buffer += text
        if summaryBuffer != nil {
            summaryBuffer? += text
        }
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName

        // 简介结束：整段交给清洗器，标签与实体在这里一次性处理干净。
        if name == "description", let raw = summaryBuffer {
            metadata.summary = HTMLTextExtractor.plainText(from: raw)
            summaryBuffer = nil
            buffer = ""
            return
        }
        if summaryBuffer != nil, Self.summaryBlocks.contains(name) {
            // 段落之间留空行，`<br>` 只换行，和 HTML 的视觉节奏一致。
            summaryBuffer? += (name == "br" ? "\n" : "\n\n")
        }

        let value = buffer.trimmed
        switch name {
        case "metadata":
            inMetadata = false
        case "title":
            if inMetadata, metadata.title.isEmpty { metadata.title = value }
        case "creator":
            if inMetadata, metadata.author.isEmpty { metadata.author = value }
        case "publisher":
            if inMetadata, metadata.publisher.isEmpty { metadata.publisher = value }
        case "language":
            if inMetadata, metadata.language.isEmpty { metadata.language = value }
        case "identifier":
            if inMetadata, metadata.identifier.isEmpty { metadata.identifier = value }
        default:
            break
        }
        buffer = ""
    }

    private func fallbackParse(_ xml: String) {
        guard let itemRegex = try? NSRegularExpression(pattern: "(?is)<item\\s+([^>]*)/?>") else { return }
        let ns = xml as NSString
        for match in itemRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let attrs = attributeMap(ns.substring(with: match.range(at: 1)))
            if let id = attrs["id"] {
                manifest[id] = ManifestItem(id: id,
                                            href: attrs["href"] ?? "",
                                            mediaType: attrs["media-type"] ?? "",
                                            properties: attrs["properties"] ?? "")
            }
        }
        guard let spineRegex = try? NSRegularExpression(pattern: "(?is)<itemref\\s+([^>]*)/?>") else { return }
        for match in spineRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let attrs = attributeMap(ns.substring(with: match.range(at: 1)))
            if let idref = attrs["idref"] { spine.append(idref) }
        }
        if let titleRange = xml.range(of: "(?is)<dc:title[^>]*>(.*?)</dc:title>", options: .regularExpression) {
            let raw = String(xml[titleRange])
            metadata.title = raw.replacingOccurrences(of: "(?is)</?dc:title[^>]*>", with: "", options: .regularExpression).trimmed
        }
        // 仅在 XMLParser 解析失败时兜底：只截取 description 这一小段，不对整份文档做标签替换。
        if metadata.summary.isEmpty,
           let summaryRange = xml.range(of: "(?is)<description[^>]*>(.*?)</description>", options: .regularExpression) {
            let raw = String(xml[summaryRange])
                .replacingOccurrences(of: "(?is)</?description[^>]*>", with: "", options: .regularExpression)
            metadata.summary = HTMLTextExtractor.plainText(from: raw)
        }
        if let guideRegex = try? NSRegularExpression(pattern: "(?is)<reference\\s+([^>]*)/?>") {
            for match in guideRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
                let attrs = attributeMap(ns.substring(with: match.range(at: 1)))
                if attrs["type"]?.lowercased() == "cover", let href = attrs["href"], !href.isEmpty {
                    guideCoverHref = href
                    break
                }
            }
        }
    }

    private func attributeMap(_ source: String) -> [String: String] {
        var result: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: "([\\w:-]+)\\s*=\\s*[\"']([^\"']*)[\"']") else { return result }
        let ns = source as NSString
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            result[ns.substring(with: match.range(at: 1)).lowercased()] = ns.substring(with: match.range(at: 2))
        }
        return result
    }
}

enum EPUBNavParser {
    static func parse(_ html: String) -> [TOCItem] {
        let tokens = HTMLTokenizer.tokenize(html)
        var navs: [(type: String, items: [TOCItem])] = []
        var insideNav = false
        var currentType = ""
        var currentItems: [TOCItem] = []
        var orderedListDepth = 0
        var collecting = false
        var currentHref: String?
        var buffer = ""

        for token in tokens {
            switch token {
            case .startTag(let name, let attributes, _):
                switch name {
                case "nav":
                    if !insideNav {
                        insideNav = true
                        currentType = (attributes["epub:type"] ?? attributes["type"] ?? "").lowercased()
                        currentItems = []
                        orderedListDepth = 0
                    }
                case "ol":
                    if insideNav { orderedListDepth += 1 }
                case "a":
                    if insideNav, let href = attributes["href"] {
                        currentHref = href
                        buffer = ""
                        collecting = true
                    }
                default:
                    break
                }
            case .endTag(let name):
                switch name {
                case "nav":
                    if insideNav {
                        navs.append((currentType, currentItems))
                        insideNav = false
                    }
                case "ol":
                    if insideNav { orderedListDepth = max(0, orderedListDepth - 1) }
                case "a":
                    if insideNav, collecting, let href = currentHref {
                        let title = buffer.whiteSpaceCollapsed()
                        if !title.isEmpty {
                            currentItems.append(TOCItem(title: title,
                                                        href: href,
                                                        level: max(0, orderedListDepth - 1),
                                                        chapterIndex: nil))
                        }
                    }
                    collecting = false
                    currentHref = nil
                default:
                    break
                }
            case .text(let text):
                if collecting { buffer += text }
            }
        }

        let chosen = navs.first(where: { $0.type.contains("toc") }) ?? navs.first
        return chosen?.items ?? []
    }
}

final class NCXParser: NSObject, XMLParserDelegate {
    private final class Node {
        var title = ""
        var src = ""
        var children: [Node] = []
    }

    private var roots: [Node] = []
    private var stack: [Node] = []
    private var collectingText = false

    func parse(_ data: Data) -> [TOCItem] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        return flatten(level: 0)
    }

    private func flatten(level: Int) -> [TOCItem] {
        var result: [TOCItem] = []
        func walk(_ nodes: [Node], level: Int) {
            for node in nodes {
                let title = node.title.whiteSpaceCollapsed()
                if !title.isEmpty || !node.src.isEmpty {
                    result.append(TOCItem(title: title, href: node.src, level: level, chapterIndex: nil))
                }
                walk(node.children, level: level + 1)
            }
        }
        walk(roots, level: level)
        return result
    }

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch name {
        case "navPoint":
            let node = Node()
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            stack.append(node)
        case "text":
            collectingText = true
        case "content":
            if let src = attributeDict["src"], let node = stack.last {
                node.src = src
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collectingText, let node = stack.last {
            node.title += string
        }
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if name == "text" { collectingText = false }
        if name == "navPoint", !stack.isEmpty { stack.removeLast() }
    }
}
