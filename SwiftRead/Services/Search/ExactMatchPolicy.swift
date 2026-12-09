import Foundation

/// 精确匹配用的文本规范化。
///
/// 只用于「比对」，绝不写回结果模型：列表里永远显示书源返回的原始书名和作者。
/// 规范化是保守的：不删数字、不删标点、不做相似度，只做「明显等价」的合并。
enum SearchTextNormalizer {

    /// 逐字符等价表（NFKC 不处理的 CJK 标点）。
    ///
    /// 只收「同一个符号的两种写法」，不改语义：句号、顿号、间隔号、波浪线、连接号。
    private static let equivalences: [(String, String)] = [
        ("。", "."), ("｡", "."),
        ("、", ","),
        ("・", "·"),
        ("〜", "~"), ("～", "~"),
        ("－", "-"), ("−", "-")
    ]

    /// 规范化：
    /// 1. NFKC（全角字母/数字、全角 ASCII 标点 → 半角；兼容字符 → 标准形式）；
    /// 2. CJK 标点等价写法统一；
    /// 3. 去掉所有空白（含全角空格、换行）—— 空白不参与书名/作者比对；
    /// 4. 转小写（只影响拉丁字母）。
    static func normalize(_ text: String) -> String {
        var value = text.precomposedStringWithCompatibilityMapping
        for (from, to) in equivalences {
            value = value.replacingOccurrences(of: from, with: to)
        }
        value = value.filter { !$0.isWhitespace }
        return value.lowercased()
    }

    /// 是否为空（规范化后没有任何有效字符）。
    static func isEmpty(_ text: String) -> Bool {
        normalize(text).isEmpty
    }
}

/// 精确搜索的判定规则：书名**完整等于**搜索词，或作者名**完整等于**搜索词。
///
/// 明确不做包含匹配、相似度匹配、前缀匹配：
/// 搜索「三体」时「三体全集」「我的三体」都不算命中，「刘慈欣三体」也不算。
enum ExactMatchPolicy {

    static func matches(keyword: String, title: String, author: String) -> Bool {
        let key = SearchTextNormalizer.normalize(keyword)
        guard !key.isEmpty else { return false }
        if !SearchTextNormalizer.isEmpty(title),
           SearchTextNormalizer.normalize(title) == key {
            return true
        }
        if !SearchTextNormalizer.isEmpty(author),
           SearchTextNormalizer.normalize(author) == key {
            return true
        }
        return false
    }

    /// 在已返回的结果上做二次过滤：不重新请求网络，也不改动结果的来源归属。
    static func filter(_ hits: [RemoteSearchHit], keyword: String) -> [RemoteSearchHit] {
        let key = SearchTextNormalizer.normalize(keyword)
        guard !key.isEmpty else { return [] }
        return hits.filter { matches(keyword: keyword, title: $0.book.name, author: $0.book.author) }
    }
}
