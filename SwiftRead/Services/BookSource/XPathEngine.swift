import Foundation

/// 阅读 3.0 里的 XPath 规则引擎。
///
/// 书源中常见的 XPath 子集：
/// - `//div[@class="x"]/text()`
/// - `//a/@href`
/// - `/html/body/div[2]/p`
/// - `//*[@id="content"]`
/// - `//div[contains(@class,'item')]`
///
/// 只做「选节点 + 取文本/属性」，结果统一转成 `HTMLNode`（文本用合成节点承载），
/// 这样后续链路（正则、JS、列表/详情解析）不需要区分规则来源。
enum XPathEngine {

    /// 规则是否是 XPath。注意 `.book` 这类 CSS 类选择器不能误判。
    static func isXPath(_ rule: String) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") || trimmed.hasPrefix(".//") { return true }
        if trimmed.hasPrefix("/") { return true }
        return false
    }

    static func evaluate(_ path: String, in root: HTMLNode) -> [HTMLNode] {
        let steps = parse(path)
        guard !steps.isEmpty else { return [] }
        var current: [HTMLNode] = [root]

        for step in steps {
            var next: [HTMLNode] = []
            for node in current {
                if step.test == "text()" {
                    next.append(contentsOf: textNodes(of: node))
                    continue
                }
                if step.test.hasPrefix("@") {
                    let name = String(step.test.dropFirst())
                    if let value = node.attribute(name) {
                        next.append(HTMLNode.textNode(value))
                    }
                    continue
                }
                let pool: [HTMLNode]
                if step.descendant {
                    pool = node.descendants()
                } else {
                    pool = node.children.filter { !$0.isText }
                }
                var matched = pool.filter { matches($0, test: step.test) }
                matched = apply(matched, predicates: step.predicates)
                next.append(contentsOf: matched)
            }
            current = dedupe(next)
            if current.isEmpty { return [] }
        }
        return current
    }

    // MARK: - 解析

    private struct Step {
        var descendant: Bool
        var test: String
        var predicates: [String]
    }

    private static func parse(_ path: String) -> [Step] {
        var steps: [Step] = []
        let chars = Array(path)
        var index = 0
        var descendant = false

        // 起始的 `//` 或 `/`
        if index < chars.count, chars[index] == "/" {
            if index + 1 < chars.count, chars[index + 1] == "/" {
                descendant = true
                index += 2
            } else {
                descendant = false
                index += 1
            }
        } else if index + 1 < chars.count, chars[index] == ".", chars[index + 1] == "/" {
            descendant = false
            index += 2
            if index < chars.count, chars[index] == "/" {
                descendant = true
                index += 1
            }
        }

        while index < chars.count {
            var name = ""
            var predicates: [String] = []
            var sawPredicate = false

            while index < chars.count {
                let ch = chars[index]
                if ch == "/" { break }
                if ch == "[" {
                    // 读取平衡的谓词
                    var depth = 0
                    var body = ""
                    var quote: Character?
                    while index < chars.count {
                        let c = chars[index]
                        if let q = quote {
                            if c == q { quote = nil }
                            body.append(c)
                        } else if c == "'" || c == "\"" {
                            quote = c
                            body.append(c)
                        } else if c == "[" {
                            depth += 1
                            if depth > 1 { body.append(c) }
                        } else if c == "]" {
                            depth -= 1
                            if depth == 0 { index += 1; break }
                            body.append(c)
                        } else {
                            body.append(c)
                        }
                        index += 1
                    }
                    if !body.isEmpty { predicates.append(body) }
                    sawPredicate = true
                    continue
                }
                name.append(ch)
                index += 1
            }

            let test = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !test.isEmpty || sawPredicate {
                steps.append(Step(descendant: descendant, test: test.isEmpty ? "*" : test,
                                  predicates: predicates))
            }

            // 跳过 `/` 或 `//`，决定下一步的轴
            if index < chars.count, chars[index] == "/" {
                if index + 1 < chars.count, chars[index + 1] == "/" {
                    descendant = true
                    index += 2
                } else {
                    descendant = false
                    index += 1
                }
            } else {
                break
            }
        }
        return steps
    }

    // MARK: - 匹配

    private static func matches(_ node: HTMLNode, test: String) -> Bool {
        if test == "*" || test == "node()" { return true }
        if test == "." { return true }
        // 去命名空间前缀（很少见，但出现过 `xhtml:div`）
        let name = test.split(separator: ":").last.map(String.init) ?? test
        return node.tag.lowercased() == name.lowercased()
    }

    private static func apply(_ nodes: [HTMLNode], predicates: [String]) -> [HTMLNode] {
        var result = nodes
        for predicate in predicates {
            let trimmed = predicate.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = Int(trimmed) {
                if index >= 1, index <= result.count {
                    result = [result[index - 1]]
                } else if index < 0, result.count + index >= 0 {
                    result = [result[result.count + index]]
                } else {
                    result = []
                }
                continue
            }
            if trimmed == "last()" {
                result = result.last.map { [$0] } ?? []
                continue
            }
            if trimmed.hasPrefix("contains(") {
                let inner = String(trimmed.dropFirst("contains(".count).dropLast())
                let parts = inner.components(separatedBy: ",")
                guard parts.count == 2 else { continue }
                let attribute = parts[0].trimmingCharacters(in: .whitespaces)
                var value = parts[1].trimmingCharacters(in: .whitespaces)
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if attribute.hasPrefix("@") {
                    let attr = String(attribute.dropFirst())
                    result = result.filter { ($0.attribute(attr) ?? "").contains(value) }
                } else if attribute == "text()" {
                    result = result.filter { $0.textContent.contains(value) }
                } else {
                    result = result.filter { $0.textContent.contains(value) }
                }
                continue
            }
            if let equals = trimmed.firstIndex(of: "=") {
                let left = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
                var right = String(trimmed[trimmed.index(after: equals)...])
                    .trimmingCharacters(in: .whitespaces)
                right = right.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if left.hasPrefix("@") {
                    let attr = String(left.dropFirst())
                    result = result.filter { ($0.attribute(attr) ?? "") == right }
                } else if left == "text()" {
                    result = result.filter { $0.textContent.trimmingCharacters(in: .whitespacesAndNewlines) == right }
                } else if left.hasPrefix("position()") {
                    // position()=n 等价于 [n]
                    if let n = Int(right), n >= 1, n <= result.count { result = [result[n - 1]] }
                }
                continue
            }
            if trimmed.hasPrefix("@") {
                let attr = String(trimmed.dropFirst())
                result = result.filter { $0.attribute(attr) != nil }
                continue
            }
            if trimmed.hasPrefix("not(") && trimmed.hasSuffix(")") {
                let inner = String(trimmed.dropFirst(4).dropLast())
                if inner.hasPrefix("@") {
                    let attr = String(inner.dropFirst())
                    result = result.filter { $0.attribute(attr) == nil }
                }
                continue
            }
        }
        return result
    }

    private static func textNodes(of node: HTMLNode) -> [HTMLNode] {
        node.children.filter(\.isText)
            .map { HTMLNode.textNode($0.text) }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func dedupe(_ nodes: [HTMLNode]) -> [HTMLNode] {
        var seen = Set<ObjectIdentifier>()
        var unique: [HTMLNode] = []
        for node in nodes where !seen.contains(ObjectIdentifier(node)) {
            seen.insert(ObjectIdentifier(node))
            unique.append(node)
        }
        return unique
    }
}
