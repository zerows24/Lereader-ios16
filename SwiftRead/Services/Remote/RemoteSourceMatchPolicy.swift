import Foundation

/// 多源换源时的「哪些书源能当候选」「搜索结果是不是同一本书」判断。
///
/// 全部是纯计算，便于离线覆盖「同名不同书」「当前来源又出现在结果里」
/// 这些最容易误换源的情况。真正的换源事务仍走 M16 的 prepare / commit。
///
/// 注意：这里不负责自动挑源。用户从结果列表里自己选，本类型只做过滤与同书判断。
enum RemoteSourceMatchPolicy {
    // MARK: - 候选书源

    /// 候选来源的硬性条件：不是当前来源、已启用、可搜索。
    static func isSelectableSource(url: String, currentURL: String,
                                   enabled: Bool, searchable: Bool) -> Bool {
        let target = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let current = currentURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty, target != current else { return false }
        return enabled && searchable
    }

    /// 当前来源：用来在结果列表里打「当前」标记，不参与搜索。
    static func isCurrentSource(url: String, currentURL: String) -> Bool {
        let target = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let current = currentURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !current.isEmpty else { return false }
        return target == current
    }

    // MARK: - 书名 / 作者

    /// 书名标准化：去空白、标点、括号与常见分隔符，全角转半角，小写化。
    static func normalizeTitle(_ raw: String) -> String {
        let folded = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        let stripped = folded.replacingOccurrences(
            of: "[\\s\\u{3000}·・:：\\-—_()（）\\[\\]【】《》<>!,，。.、?？!！\"'“”‘’/／|｜]",
            with: "",
            options: .regularExpression)
        return stripped.lowercased()
    }

    /// 作者标准化：去掉「著 / 作者 / 编著」这类后缀与所有空白。
    ///
    /// 「未知作者 / 佚名」这类占位文案统一视为空，否则书架上的兜底文案会
    /// 和真实作者名比对失败，把本该匹配的结果全部过滤掉。
    static func normalizeAuthor(_ raw: String) -> String {
        var text = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        text = text.replacingOccurrences(of: "[\\s\\u{3000}]", with: "", options: .regularExpression)
        for suffix in ["著", "作者", "编著", "编", "译"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        let lowered = text.lowercased()
        let placeholders: Set<String> = ["未知作者", "未知", "佚名", "不详", "anonymous", "unknown"]
        return placeholders.contains(lowered) ? "" : lowered
    }

    /// 书名与作者是否指向同一本书。作者缺失时只靠书名，后续章节校验兜底。
    static func sameBook(title: String, author: String,
                         otherTitle: String, otherAuthor: String) -> Bool {
        let lhs = normalizeTitle(title)
        let rhs = normalizeTitle(otherTitle)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        guard lhs == rhs || lhs.contains(rhs) || rhs.contains(lhs) else { return false }

        let lhsAuthor = normalizeAuthor(author)
        let rhsAuthor = normalizeAuthor(otherAuthor)
        guard !lhsAuthor.isEmpty, !rhsAuthor.isEmpty else { return true }
        return lhsAuthor == rhsAuthor || lhsAuthor.contains(rhsAuthor) || rhsAuthor.contains(lhsAuthor)
    }

    // MARK: - 章节匹配质量

    /// 目标目录至少要覆盖当前目录的这一比例。
    ///
    /// 有的站点目录只给前 999 章（分页没取全），切过去会直接丢掉后 40% 的章节，
    /// 阅读进度也会按更短的总章数重算。这种「章节标题都对得上、目录却不完整」的来源
    /// 必须挡在提交之前。目标章数比当前多则不受限制（站点拆章更细是正常的）。
    static let minimumCatalogCoverage = 0.8

    static func isCatalogComplete(target: Int, origin: Int) -> Bool {
        guard target > 0 else { return false }
        guard origin > 0 else { return true }
        return Double(target) >= Double(origin) * minimumCatalogCoverage
    }

    /// 章节标题完全一致或规范化后一致才允许迁移进度。
    ///
    /// 模糊匹配与歧义匹配会落到不确定的章节，M16 原界面会弹二次确认；
    /// 半屏 Sheet 不弹二级窗口，这类结果直接拒绝，原来源与进度保持不变。
    static func isConfidentMatch(_ kind: ChapterMatchKind) -> Bool {
        kind == .exact || kind == .normalized
    }
}
