import Foundation

/// 替换净化规则的作用域。
enum ReplacementScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case currentBook
    case global

    var id: String { rawValue }

    var title: String {
        switch self {
        case .currentBook: return "当前书籍"
        case .global: return "全局"
        }
    }

    var detail: String {
        switch self {
        case .currentBook: return "仅对关联的这本书生效"
        case .global: return "应用于阅读器内所有书籍"
        }
    }

    var symbolName: String {
        switch self {
        case .currentBook: return "book.closed"
        case .global: return "globe"
        }
    }
}

/// 匹配方式。
enum ReplacementMatchType: String, Codable, CaseIterable, Identifiable, Sendable {
    case plainText
    case regularExpression

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plainText: return "普通文本"
        case .regularExpression: return "正则表达式"
        }
    }
}

/// 一条替换净化规则。由 `AppStore` 持久化，重启后自动恢复。
final class ReplacementRule: Identifiable, Codable {
    var id: UUID
    var name: String
    var findText: String
    var replacementText: String
    var matchTypeRaw: String
    var scopeRaw: String
    /// 当前书籍规则关联的书籍 ID（字符串形式）；全局规则为 nil。
    var bookID: String?
    var isEnabled: Bool
    /// 同一作用域内的执行顺序，越小越先执行。
    var orderIndex: Int
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(),
         name: String,
         findText: String,
         replacementText: String,
         matchType: ReplacementMatchType = .plainText,
         scope: ReplacementScope = .global,
         bookID: String? = nil,
         isEnabled: Bool = true,
         orderIndex: Int = 0) {
        self.id = id
        self.name = name
        self.findText = findText
        self.replacementText = replacementText
        self.matchTypeRaw = matchType.rawValue
        self.scopeRaw = scope.rawValue
        self.bookID = bookID
        self.isEnabled = isEnabled
        self.orderIndex = orderIndex
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    var matchType: ReplacementMatchType {
        get { ReplacementMatchType(rawValue: matchTypeRaw) ?? .plainText }
        set { matchTypeRaw = newValue.rawValue }
    }

    var scope: ReplacementScope {
        get { ReplacementScope(rawValue: scopeRaw) ?? .global }
        set { scopeRaw = newValue.rawValue }
    }

    var bookUUID: UUID? {
        bookID.flatMap(UUID.init(uuidString:))
    }

    var payload: ReplacementRulePayload {
        ReplacementRulePayload(id: id,
                               name: name,
                               findText: findText,
                               replacementText: replacementText,
                               matchType: matchType,
                               scope: scope,
                               bookID: bookID,
                               orderIndex: orderIndex,
                               updatedAt: updatedAt)
    }
}

/// 脱离持久化层的规则快照，供净化引擎与后台处理使用。
struct ReplacementRulePayload: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let findText: String
    let replacementText: String
    let matchType: ReplacementMatchType
    let scope: ReplacementScope
    let bookID: String?
    let orderIndex: Int
    let updatedAt: Date
}

@MainActor
enum ReplacementRuleStore {
    /// 读取规则：全局启用规则在前，当前书籍启用规则在后，各自按 orderIndex 升序。
    static func enabledPayloads(bookID: UUID, store: AppStore) -> [ReplacementRulePayload] {
        let all = store.rules
        let bookKey = bookID.uuidString
        let global = all
            .filter { $0.scope == .global && $0.isEnabled }
            .sorted { $0.orderIndex == $1.orderIndex ? $0.createdAt < $1.createdAt : $0.orderIndex < $1.orderIndex }
        let book = all
            .filter { $0.scope == .currentBook && $0.bookID == bookKey && $0.isEnabled }
            .sorted { $0.orderIndex == $1.orderIndex ? $0.createdAt < $1.createdAt : $0.orderIndex < $1.orderIndex }
        return (global + book).map(\.payload)
    }

    /// 规则版本指纹，用于缓存失效判断。
    static func versionToken(_ payloads: [ReplacementRulePayload]) -> String {
        guard !payloads.isEmpty else { return "none" }
        return payloads.map { payload in
            "\(payload.id.uuidString)-\(payload.updatedAt.timeIntervalSince1970)-\(payload.orderIndex)"
        }.joined(separator: ",")
    }

    static func nextOrderIndex(scope: ReplacementScope,
                               bookID: String?,
                               store: AppStore) -> Int {
        let all = store.rules
        let group = all.filter { rule in
            guard rule.scope == scope else { return false }
            if scope == .currentBook { return rule.bookID == bookID }
            return true
        }
        return (group.map(\.orderIndex).max() ?? -1) + 1
    }
}
