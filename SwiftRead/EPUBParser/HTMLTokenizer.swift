import Foundation


enum HTMLToken {
    case startTag(name: String, attributes: [String: String], selfClosing: Bool)
    case endTag(name: String)
    case text(String)
}

/// 容错的 HTML/XHTML 分词器：不依赖严格 XML，能处理常见的不规范 EPUB。
enum HTMLTokenizer {
    static func tokenize(_ html: String) -> [HTMLToken] {
        var tokens: [HTMLToken] = []
        let end = html.endIndex
        var cursor = html.startIndex
        var textStart = cursor

        func flushText(until index: String.Index) {
            guard textStart < index else { return }
            let raw = String(html[textStart..<index])
            if !raw.isEmpty {
                tokens.append(.text(decodeEntities(raw)))
            }
        }

        while cursor < end {
            guard let lt = html[cursor...].firstIndex(of: "<") else { break }
            flushText(until: lt)

            let afterLt = html.index(after: lt)
            guard afterLt < end else { break }

            if html[lt...].hasPrefix("<!--") {
                if let close = html.range(of: "-->", range: html.index(lt, offsetBy: 4)..<end) {
                    cursor = close.upperBound
                } else {
                    cursor = end
                }
                textStart = cursor
                continue
            }

            if html[lt...].hasPrefix("<![CDATA[") {
                let contentStart = html.index(lt, offsetBy: 9)
                if let close = html.range(of: "]]>", range: contentStart..<end) {
                    tokens.append(.text(String(html[contentStart..<close.lowerBound])))
                    cursor = close.upperBound
                } else {
                    cursor = end
                }
                textStart = cursor
                continue
            }

            guard let gt = html[lt...].firstIndex(of: ">") else { break }
            let content = String(html[afterLt..<gt])
            cursor = html.index(after: gt)
            textStart = cursor
            if let token = parseTag(content) {
                tokens.append(token)
            }
        }

        flushText(until: end)
        return tokens
    }

    private static func parseTag(_ content: String) -> HTMLToken? {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("!") || text.hasPrefix("?") { return nil }

        if text.hasPrefix("/") {
            let name = text.dropFirst()
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let clean = name.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? name
            return .endTag(name: clean)
        }

        var selfClosing = false
        if text.hasSuffix("/") {
            selfClosing = true
            text.removeLast()
        }

        let characters = Array(text)
        var index = 0
        var name = ""
        while index < characters.count, !characters[index].isWhitespace {
            name.append(characters[index])
            index += 1
        }
        guard !name.isEmpty else { return nil }

        var attributes: [String: String] = [:]
        while index < characters.count {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
            guard index < characters.count else { break }

            var key = ""
            while index < characters.count,
                  !characters[index].isWhitespace,
                  characters[index] != "=" {
                key.append(characters[index])
                index += 1
            }
            while index < characters.count, characters[index].isWhitespace { index += 1 }

            var value = ""
            if index < characters.count, characters[index] == "=" {
                index += 1
                while index < characters.count, characters[index].isWhitespace { index += 1 }
                if index < characters.count, characters[index] == "\"" || characters[index] == "'" {
                    let quote = characters[index]
                    index += 1
                    while index < characters.count, characters[index] != quote {
                        value.append(characters[index])
                        index += 1
                    }
                    if index < characters.count { index += 1 }
                } else {
                    while index < characters.count, !characters[index].isWhitespace {
                        value.append(characters[index])
                        index += 1
                    }
                }
            }

            if key.isEmpty {
                index += 1
            } else {
                attributes[key.lowercased()] = decodeEntities(value)
            }
        }

        return .startTag(name: name.lowercased(), attributes: attributes, selfClosing: selfClosing)
    }

    static func decodeEntities(_ input: String) -> String {
        // 委托给统一的单遍解码器（补全 &emsp;/&ensp; 等命名实体，且无二次解码风险）。
        HTMLEntity.decode(input)
    }
}
