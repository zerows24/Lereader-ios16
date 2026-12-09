import Foundation

/// 把 EPUB 的 `dc:description` 转成可以安全显示的纯文本。
///
/// 这类字段常见两种形态：
/// 1. 转义后的 HTML 片段（`&lt;p&gt;…&lt;/p&gt;`），XML 解析后得到 `<p>…</p>`；
/// 2. CDATA 或直接嵌套的原始 HTML。
///
/// 这里只处理「一段简介」，不接触整份 OPF 文档，也不做整篇 XML 的正则替换。
/// 所有模式都是线性匹配，不会产生回溯爆炸。
enum HTMLTextExtractor {
    static func plainText(from html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html

        text = replace(#"(?is)<!--.*?-->"#, in: text, with: "")
        text = replace(#"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#, in: text, with: "")

        // 先还原实体：EPUB 的简介常是「转义后的 HTML」，
        // 不先解码就取不到标签，最后会把 `<p>` 直接显示给用户。
        text = decodeEntities(in: text)

        text = replace(#"(?i)<br\s*/?>"#, in: text, with: "\n")
        // 块级标签收尾换行，段落之间保留一行空行。
        text = replace(#"(?i)</(p|div|section|article|h[1-6]|li|blockquote|tr|dd|dt)\s*>"#,
                       in: text, with: "\n\n")
        text = replace(#"(?i)<(p|div|section|article|h[1-6]|li|blockquote|tr|dd|dt)\b[^>]*>"#,
                       in: text, with: "")
        // 剩余标签（含自闭合）一律去掉。
        text = replace(#"(?s)<[^>]+>"#, in: text, with: "")

        // 二次转义（`&amp;lt;p&amp;gt;`）再解一次，避免残留实体。
        text = decodeEntities(in: text)
        return normalize(text)
    }

    /// 判断清洗后是否还有可读内容（全空白视为没有简介）。
    static func isEmpty(_ html: String) -> Bool {
        plainText(from: html).isEmpty
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// 解码 HTML 实体：委托给统一的单遍解码器（补全 &emsp; 等命名实体，
    /// 并消除循环替换带来的二次解码风险）。
    static func decodeEntities(in text: String) -> String {
        HTMLEntity.decode(text)
    }

    /// 折叠空白：行内多空格并一个，连续空行最多保留一行。
    /// 简介场景下 NBSP 一并折叠为普通空格（正文阅读路径保留 NBSP，不受影响）。
    private static func normalize(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        var lines: [String] = []
        for line in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            let collapsed = line.replacingOccurrences(of: "[\\t ]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if collapsed.isEmpty {
                if lines.last?.isEmpty == false { lines.append("") }
            } else {
                lines.append(collapsed)
            }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
