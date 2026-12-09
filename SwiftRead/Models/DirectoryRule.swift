import Foundation

/// 目录规则类型：章节标题识别 / 标题异常修正。
enum DirectoryRuleKind: String, Codable, CaseIterable, Identifiable {
    case headingRecognition
    case titleCorrection

    var id: String { rawValue }

    var title: String {
        switch self {
        case .headingRecognition: return "章节识别"
        case .titleCorrection: return "标题修正"
        }
    }

    var symbolName: String {
        switch self {
        case .headingRecognition: return "text.magnifyingglass"
        case .titleCorrection: return "wand.and.rays"
        }
    }
}

enum DirectoryRuleScope: String, Codable, CaseIterable, Identifiable {
    case all
    case txt
    case epub

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .txt: return "TXT"
        case .epub: return "EPUB"
        }
    }
}

/// 目录规则：与替换净化完全独立，单独持久化。
struct DirectoryRule: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var pattern: String
    /// 标题修正规则使用；支持 $1 捕获组，留空表示删除匹配部分。
    var replacement: String
    var level: Int
    var kind: DirectoryRuleKind
    var scope: DirectoryRuleScope
    var isEnabled: Bool
    var order: Int
    var isBuiltIn: Bool

    init(id: UUID = UUID(),
         name: String,
         pattern: String,
         replacement: String = "",
         level: Int = 1,
         kind: DirectoryRuleKind = .headingRecognition,
         scope: DirectoryRuleScope = .all,
         isEnabled: Bool = true,
         order: Int = 0,
         isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.level = level
        self.kind = kind
        self.scope = scope
        self.isEnabled = isEnabled
        self.order = order
        self.isBuiltIn = isBuiltIn
    }
}

/// 目录规则的唯一存储与执行入口。
final class DirectoryRuleStore: ObservableObject {
    static let shared = DirectoryRuleStore()

    @Published private(set) var rules: [DirectoryRule] = []

    private let storageKey = "swiftread.directory.rules.v1"
    private let legacyRegexKey = "swiftread.chapter.customRegex"
    private var loaded = false
    private var regexCache: [String: NSRegularExpression] = [:]

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([DirectoryRule].self, from: data),
           !decoded.isEmpty {
            rules = decoded
        } else {
            rules = Self.defaultRules()
        }
        migrateLegacyCustomRuleIfNeeded()
        normalizeOrder()
    }

    /// 规则指纹，用于 TXT 索引缓存失效判断。
    var versionToken: String {
        loadIfNeeded()
        return rules.map { rule in
            "\(rule.id.uuidString)|\(rule.pattern)|\(rule.replacement)|\(rule.level)|\(rule.kind.rawValue)|\(rule.scope.rawValue)|\(rule.isEnabled)|\(rule.order)"
        }.joined(separator: "||")
    }

    var sortedRules: [DirectoryRule] {
        loadIfNeeded()
        return rules.sorted { $0.order == $1.order ? $0.name < $1.name : $0.order < $1.order }
    }

    func add(_ rule: DirectoryRule) {
        loadIfNeeded()
        var newRule = rule
        newRule.order = (rules.map(\.order).max() ?? -1) + 1
        rules.append(newRule)
        persist()
    }

    func update(_ rule: DirectoryRule) {
        loadIfNeeded()
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index] = rule
        persist()
    }

    func delete(_ rule: DirectoryRule) {
        loadIfNeeded()
        rules.removeAll { $0.id == rule.id }
        normalizeOrder()
        persist()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        loadIfNeeded()
        var ordered = sortedRules
        ordered.move(fromOffsets: offsets, toOffset: destination)
        for (index, rule) in ordered.enumerated() {
            if let i = rules.firstIndex(where: { $0.id == rule.id }) {
                rules[i].order = index
            }
        }
        persist()
    }

    func setEnabled(_ enabled: Bool, for rule: DirectoryRule) {
        loadIfNeeded()
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index].isEnabled = enabled
        persist()
    }

    func restoreDefaults() {
        rules = Self.defaultRules()
        migrateLegacyCustomRuleIfNeeded()
        normalizeOrder()
        persist()
    }

    func regex(for rule: DirectoryRule) -> NSRegularExpression? {
        if let cached = regexCache[rule.pattern] { return cached }
        guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
        regexCache[rule.pattern] = regex
        return regex
    }

    /// TXT 章节标题识别：按顺序匹配已启用规则，命中后应用标题修正规则。
    func matchHeading(_ line: String, scope: DirectoryRuleScope) -> (title: String, level: Int)? {
        loadIfNeeded()
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        for rule in sortedRules where rule.isEnabled && rule.kind == .headingRecognition {
            guard applies(rule.scope, to: scope), let regex = regex(for: rule) else { continue }
            if regex.firstMatch(in: line, options: [], range: range) != nil {
                let title = applyTitleCorrections(line, scope: scope)
                guard !title.isEmpty else { return nil }
                return (title, max(0, rule.level))
            }
        }
        return nil
    }

    /// 对目录标题应用异常修正规则。
    func applyTitleCorrections(_ title: String, scope: DirectoryRuleScope) -> String {
        loadIfNeeded()
        var result = title
        for rule in sortedRules where rule.isEnabled && rule.kind == .titleCorrection {
            guard applies(rule.scope, to: scope), let regex = regex(for: rule) else { continue }
            let range = NSRange(location: 0, length: (result as NSString).length)
            result = regex.stringByReplacingMatches(in: result,
                                                    options: [],
                                                    range: range,
                                                    withTemplate: rule.replacement)
        }
        return result
    }

    /// 编辑器实时预览：返回匹配结果或修正后的标题。
    func preview(rule: DirectoryRule, sample: String) -> (output: String, matched: Bool, error: String?) {
        guard let regex = regex(for: rule) else {
            return (sample, false, "正则表达式语法错误")
        }
        let range = NSRange(location: 0, length: (sample as NSString).length)
        let match = regex.firstMatch(in: sample, options: [], range: range)
        switch rule.kind {
        case .headingRecognition:
            return (sample, match != nil, nil)
        case .titleCorrection:
            let output = regex.stringByReplacingMatches(in: sample,
                                                        options: [],
                                                        range: range,
                                                        withTemplate: rule.replacement)
            return (output, match != nil, nil)
        }
    }

    private func applies(_ ruleScope: DirectoryRuleScope, to scope: DirectoryRuleScope) -> Bool {
        ruleScope == .all || ruleScope == scope
    }

    private func normalizeOrder() {
        let ordered = rules.sorted { $0.order == $1.order ? $0.name < $1.name : $0.order < $1.order }
        for (index, rule) in ordered.enumerated() {
            if let i = rules.firstIndex(where: { $0.id == rule.id }) {
                rules[i].order = index
            }
        }
    }

    private func persist() {
        regexCache.removeAll()
        normalizeOrder()
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func migrateLegacyCustomRuleIfNeeded() {
        guard let pattern = UserDefaults.standard.string(forKey: legacyRegexKey),
              !pattern.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: legacyRegexKey)
        guard !rules.contains(where: { $0.pattern == pattern }) else { return }
        rules.insert(DirectoryRule(name: "自定义章节规则",
                                   pattern: pattern,
                                   level: 1,
                                   kind: .headingRecognition,
                                   scope: .all,
                                   isEnabled: true,
                                   order: 0), at: 0)
        normalizeOrder()
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func defaultRules() -> [DirectoryRule] {
        [
            DirectoryRule(name: "中文章节", pattern: "^第\\s*[0-9零一二三四五六七八九十百千万两]+\\s*[章回节篇话幕]", level: 1, order: 0, isBuiltIn: true),
            DirectoryRule(name: "卷 / 集 / 部", pattern: "^第\\s*[0-9零一二三四五六七八九十百千万两]+\\s*[卷集部]", level: 0, order: 1, isBuiltIn: true),
            DirectoryRule(name: "序章 / 番外", pattern: "^(序章|序言|自序|前言|楔子|引子|后记|尾声|终章|番外|外传|附录|作者的话|内容简介|简介)(\\s|$|[:：、.．·—-])", level: 1, order: 2, isBuiltIn: true),
            DirectoryRule(name: "英文章节", pattern: "^(Chapter|CHAPTER|Part|PART)\\s+[0-9IVXLCDMivxlcdm]+", level: 1, order: 3, isBuiltIn: true),
            DirectoryRule(name: "数字小节", pattern: "^[0-9]{1,4}[、.．]\\s*\\S", level: 2, order: 4, isBuiltIn: true),
            DirectoryRule(name: "中文数字小节", pattern: "^[一二三四五六七八九十]{1,3}[、.．]\\s*\\S", level: 2, order: 5, isBuiltIn: true)
        ]
    }
}
