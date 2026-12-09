import Foundation

/// 目录规则在后台线程使用时的不可变快照。
/// `DirectoryRuleStore` 是可变引用，索引大文件时不能被多线程同时读取，
/// 因此在主线程生成快照后带到后台使用（正则对象本身是不可变的，可安全复用）。
struct HeadingMatcher {
    struct HeadingRule {
        let regex: NSRegularExpression
        let level: Int
        let scope: DirectoryRuleScope
    }

    struct CorrectionRule {
        let regex: NSRegularExpression
        let template: String
        let scope: DirectoryRuleScope
    }

    let headings: [HeadingRule]
    let corrections: [CorrectionRule]

    static func current(scope: DirectoryRuleScope = .txt) -> HeadingMatcher {
        let store = DirectoryRuleStore.shared
        store.loadIfNeeded()
        var headings: [HeadingRule] = []
        var corrections: [CorrectionRule] = []
        for rule in store.sortedRules where rule.isEnabled {
            guard rule.scope == .all || rule.scope == scope else { continue }
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            switch rule.kind {
            case .headingRecognition:
                headings.append(HeadingRule(regex: regex, level: max(0, rule.level), scope: rule.scope))
            case .titleCorrection:
                corrections.append(CorrectionRule(regex: regex, template: rule.replacement, scope: rule.scope))
            }
        }
        return HeadingMatcher(headings: headings, corrections: corrections)
    }

    /// 与 `ChapterDetector.match` 完全一致的判定顺序：先排除正文句子，再按规则顺序匹配。
    func match(_ line: String) -> (title: String, level: Int)? {
        let trimmed = line.trimmed
        guard trimmed.count >= 2, trimmed.count <= 40 else { return nil }
        if trimmed.hasSuffix("。") || trimmed.hasSuffix("！") || trimmed.hasSuffix("？") {
            if !trimmed.hasPrefix("第") { return nil }
        }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        for rule in headings where rule.regex.firstMatch(in: trimmed, options: [], range: range) != nil {
            let title = corrected(trimmed)
            guard !title.isEmpty else { return nil }
            return (title, rule.level)
        }
        return nil
    }

    private func corrected(_ title: String) -> String {
        var result = title
        for rule in corrections {
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = rule.regex.stringByReplacingMatches(in: result,
                                                         options: [],
                                                         range: range,
                                                         withTemplate: rule.template)
        }
        return result
    }
}

/// 章节标题识别：规则来自 `DirectoryRuleStore`，支持启用/停用与自定义。
enum ChapterDetector {
    static func match(_ line: String, scope: DirectoryRuleScope = .txt) -> (title: String, level: Int)? {
        HeadingMatcher.current(scope: scope).match(line)
    }
}
