import Foundation

/// 章节匹配结果的可信度类型。
///
/// 不用 Bool 描述「匹配上了」：换源最怕的是把不同章节当成同一章，
/// 所以每一种匹配都要能解释自己是怎么来的。
enum ChapterMatchKind: String, Sendable, CaseIterable {
    /// 原始标题完全一致。
    case exact
    /// 去掉卷名、编号写法、标点空格后一致（如「第1章 X」与「第一章 X」）。
    case normalized
    /// 标题相似度达到阈值。
    case fuzzy
    /// 同名章节过多或疑似合并/拆分，无法可靠判断。
    case ambiguous
    /// 没有达到任何阈值。
    case unmatched
    /// 用户手动指定的章节（含「从第一章开始」）。
    case manual

    var label: String {
        switch self {
        case .exact: return "完全匹配"
        case .normalized: return "规范化匹配"
        case .fuzzy: return "模糊匹配"
        case .ambiguous: return "存在歧义"
        case .unmatched: return "未匹配"
        case .manual: return "手动选择"
        }
    }

    /// 模糊匹配与手动选择都需要用户明确确认，不能被当成确定结果。
    var needsConfirmation: Bool {
        switch self {
        case .fuzzy, .ambiguous, .unmatched, .manual: return true
        case .exact, .normalized: return false
        }
    }

    var isReliable: Bool {
        self == .exact || self == .normalized
    }
}

/// 一次章节匹配的完整结果。
struct ChapterMatchResult: Equatable, Sendable {
    var kind: ChapterMatchKind
    /// 目标目录中的章节索引；未匹配 / 歧义时为 nil。
    var targetIndex: Int?
    var targetTitle: String
    /// 0～1 的可信度，仅用于展示与阈值判断，不替代 kind。
    var confidence: Double
    /// 可解释的原因，例如「标题相同但有 3 个同名章节」。
    var reason: String
    /// 歧义时的候选索引，供 UI 让用户挑选。
    var candidates: [Int]

    static func unmatched(_ reason: String) -> ChapterMatchResult {
        ChapterMatchResult(kind: .unmatched, targetIndex: nil, targetTitle: "",
                           confidence: 0, reason: reason, candidates: [])
    }
}

/// 章节标题规范化与匹配。
///
/// 只做纯计算，不联网、不依赖 UI，便于离线覆盖各种站点的标题差异。
enum ChapterMatcher {

    // MARK: - 规范化

    /// 去掉卷名、章节编号写法差异、标点与空白，只留下正文标题。
    ///
    /// 例：
    /// - `【第一卷】第1章 陨落的天才` → `陨落的天才`
    /// - `第一章 陨落的天才` → `陨落的天才`
    /// - `Chapter 12: The End` → `theend`
    static func coreTitle(_ raw: String) -> String {
        var text = normalizeWidth(raw)
        text = stripLeadingDecorations(text)
        text = stripChapterPrefix(text)
        text = text.lowercased()
        let allowed = text.unicodeScalars.filter { scalar in
            let value = scalar.value
            if value >= 0x4E00 && value <= 0x9FFF { return true }   // 汉字
            if value >= 0x3040 && value <= 0x30FF { return true }   // 假名
            if (value >= 0x30 && value <= 0x39) || (value >= 0x61 && value <= 0x7A) { return true }
            return false
        }
        return String(String.UnicodeScalarView(allowed))
    }

    /// 提取章节数字（支持阿拉伯数字与中文数字）。第一章 → 1，第 012 章 → 12。
    static func chapterNumber(_ raw: String) -> Int? {
        let text = normalizeWidth(raw)
        let patterns = [
            #"第\s*([0-9]{1,6}|[零一二两三四五六七八九十百千]{1,8})\s*[章节回集话]"#,
            #"(?:^|[\s\[\(（])([0-9]{1,6})\s*[\.、:：]"#,
            #"(?i)chapter\s*([0-9]{1,6})"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges >= 2,
                  let tokenRange = Range(match.range(at: 1), in: text) else { continue }
            let token = String(text[tokenRange])
            if let value = Int(token) { return value }
            if let value = chineseNumber(token) { return value }
        }
        return nil
    }

    private static func chineseNumber(_ token: String) -> Int? {
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        var total = 0
        var current = 0
        var matched = false
        for char in token {
            if let digit = digits[char] {
                current = digit
                matched = true
            } else if let unit = units[char] {
                matched = true
                if current == 0 { current = 1 }
                total += current * unit
                current = 0
            }
        }
        guard matched else { return nil }
        if current > 0 { total += current }
        return total > 0 ? total : nil
    }

    private static func normalizeWidth(_ raw: String) -> String {
        let mutable = NSMutableString(string: raw)
        CFStringTransform(mutable, nil, kCFStringTransformFullwidthHalfwidth, false)
        return mutable as String
    }

    /// 去掉开头的书名号、卷名、站点前缀，例如「【第一卷】」「正文 」「VIP」「最新章节」。
    private static func stripLeadingDecorations(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bracketPatterns = [
            #"^[【\[（(][^】\]）)]{0,20}[】\]）)]\s*"#,
            #"^(?i)(正文|vip|免费|收费|订阅|最新章节|章节目录)\s*"#
        ]
        for pattern in bracketPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            }
        }
        // 「第X卷 …」整段去掉。
        if let regex = try? NSRegularExpression(pattern: #"^第\s*[0-9零一二两三四五六七八九十百千]{1,8}\s*卷[^\s]{0,20}\s+"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripChapterPrefix(_ raw: String) -> String {
        let patterns = [
            #"^\s*第\s*[0-9零一二两三四五六七八九十百千]{1,8}\s*[章节回集话][\s、\.:：_\-—]*"#,
            #"^\s*[0-9]{1,6}\s*[\.、:：_\-—]\s*"#,
            #"(?i)^\s*chapter\s*[0-9]{1,6}[\s\.:：_\-—]*"#
        ]
        var text = raw
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text,
                                            range: NSRange(text.startIndex..<text.endIndex, in: text)),
               let range = Range(match.range, in: text) {
                text = String(text[range.upperBound...])
                break
            }
        }
        return text
    }

    // MARK: - 相似度

    /// 字符二元组 Dice 系数。中文标题用这个比编辑距离更稳。
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        if lhs == rhs { return 1 }
        if lhs.count == 1 || rhs.count == 1 {
            if lhs.contains(rhs) || rhs.contains(lhs) { return 0.9 }
            return 0
        }
        func bigrams(_ text: String) -> Set<String> {
            let chars = Array(text)
            var set = Set<String>()
            for index in 0..<(chars.count - 1) {
                set.insert(String(chars[index...index + 1]))
            }
            return set
        }
        let a = bigrams(lhs)
        let b = bigrams(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let overlap = a.intersection(b).count
        return 2.0 * Double(overlap) / Double(a.count + b.count)
    }

    // MARK: - 匹配

    /// 主匹配入口。
    ///
    /// - `originTitle`：原书当前章节标题；
    /// - `originIndex/originTotal`：原章节位置，用于在多个同名候选里做位置先验；
    /// - `previousTitle/nextTitle`：原章节前后标题，可用于辅助确认；
    /// - `targetTitles`：目标书完整目录标题。
    static func match(originTitle: String,
                      originIndex: Int,
                      originTotal: Int,
                      previousTitle: String? = nil,
                      nextTitle: String? = nil,
                      targetTitles: [String]) -> ChapterMatchResult {
        guard !targetTitles.isEmpty else { return .unmatched("目标目录为空") }
        let trimmedOrigin = originTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOrigin.isEmpty else {
            return .unmatched("原章节标题为空，无法匹配")
        }

        let originCore = coreTitle(trimmedOrigin)
        let originNumber = chapterNumber(trimmedOrigin)
        let previousCore = previousTitle.map { coreTitle($0) } ?? ""
        let nextCore = nextTitle.map { coreTitle($0) } ?? ""

        // 1) 原始标题完全一致
        let exactIndices = targetTitles.indices.filter {
            targetTitles[$0].trimmingCharacters(in: .whitespacesAndNewlines) == trimmedOrigin
        }
        if exactIndices.count == 1 {
            return result(.exact, index: exactIndices[0], titles: targetTitles,
                          confidence: 1.0, reason: "标题完全一致")
        }
        if exactIndices.count > 1 {
            if let picked = disambiguate(exactIndices,
                                         targetTitles: targetTitles,
                                         originIndex: originIndex,
                                         originTotal: originTotal,
                                         previousCore: previousCore,
                                         nextCore: nextCore) {
                return result(.exact, index: picked, titles: targetTitles,
                              confidence: 0.9, reason: "同名章节 \(exactIndices.count) 个，按上下文与位置选定")
            }
            return ambiguous(exactIndices, titles: targetTitles,
                             reason: "有 \(exactIndices.count) 个同名章节，无法区分")
        }

        // 2) 规范化标题一致
        let coreIndices = targetTitles.indices.filter { coreTitle(targetTitles[$0]) == originCore }
        if coreIndices.count == 1 {
            let confidence = originNumber != nil ? 0.95 : 0.9
            return result(.normalized, index: coreIndices[0], titles: targetTitles,
                          confidence: confidence, reason: "去掉卷名与编号写法后一致")
        }
        if coreIndices.count > 1 {
            if let picked = disambiguate(coreIndices,
                                         targetTitles: targetTitles,
                                         originIndex: originIndex,
                                         originTotal: originTotal,
                                         previousCore: previousCore,
                                         nextCore: nextCore) {
                return result(.normalized, index: picked, titles: targetTitles,
                              confidence: 0.85, reason: "规范化后同名 \(coreIndices.count) 个，按上下文与位置选定")
            }
            return ambiguous(coreIndices, titles: targetTitles,
                             reason: "规范化后有 \(coreIndices.count) 个同名章节，无法区分")
        }

        // 3) 章节号相同 + 标题相似：先缩到同号候选，再做相似度。
        if let originNumber {
            let sameNumber = targetTitles.indices.filter { chapterNumber(targetTitles[$0]) == originNumber }
            if sameNumber.count == 1 {
                let score = similarity(originCore, coreTitle(targetTitles[sameNumber[0]]))
                if score >= 0.6 {
                    return result(.normalized, index: sameNumber[0], titles: targetTitles,
                                  confidence: 0.85, reason: "章节号相同且标题相近（\(percent(score))）")
                }
            } else if sameNumber.count > 1 {
                let scored = sameNumber.map { (index: $0, score: similarity(originCore, coreTitle(targetTitles[$0]))) }
                    .sorted { $0.score > $1.score }
                if let best = scored.first, best.score >= 0.8 {
                    let margin = best.score - (scored.dropFirst().first?.score ?? 0)
                    if margin >= 0.05 || scored.count == 1 {
                        return result(.normalized, index: best.index, titles: targetTitles,
                                      confidence: 0.8, reason: "同章节号候选中标题最接近（\(percent(best.score))）")
                    }
                }
                return ambiguous(sameNumber, titles: targetTitles,
                                 reason: "有 \(sameNumber.count) 个同章节号章节，标题接近，无法区分")
            }
        }

        // 4) 全局模糊匹配：必须有明确阈值与领先幅度
        let scored = targetTitles.indices.map { (index: $0, score: similarity(originCore, coreTitle(targetTitles[$0]))) }
            .sorted { $0.score > $1.score }
        if let best = scored.first, best.score >= 0.86 {
            let runnerUp = scored.dropFirst().first?.score ?? 0
            if best.score - runnerUp >= 0.04 {
                return result(.fuzzy, index: best.index, titles: targetTitles,
                              confidence: best.score,
                              reason: "标题高度相似（\(percent(best.score))），请确认")
            }
            let near = scored.filter { best.score - $0.score < 0.04 }.map(\.index)
            return ambiguous(Array(near.prefix(5)), titles: targetTitles,
                             reason: "有多条标题相似度接近，无法确定")
        }

        // 5) 疑似合并 / 拆分：标题互相包含且带「上/中/下」等分卷后缀
        if let suspicious = mergeSplitCandidate(originCore: originCore,
                                                originNumber: originNumber,
                                                targetTitles: targetTitles) {
            return ChapterMatchResult(kind: .ambiguous, targetIndex: nil,
                                      targetTitle: targetTitles[suspicious],
                                      confidence: 0.4,
                                      reason: "疑似章节合并或拆分，无法可靠迁移",
                                      candidates: [suspicious])
        }

        return .unmatched("目标目录里找不到相近章节")
    }

    /// 供「从第一章开始」或用户手动选章使用。
    static func manual(index: Int, targetTitles: [String], reason: String) -> ChapterMatchResult {
        guard targetTitles.indices.contains(index) else { return .unmatched("章节索引越界") }
        return result(.manual, index: index, titles: targetTitles, confidence: 1.0, reason: reason)
    }

    // MARK: - 内部

    private static func mergeSplitCandidate(originCore: String,
                                            originNumber: Int?,
                                            targetTitles: [String]) -> Int? {
        guard originCore.count >= 2 else { return nil }
        let suffixes = ["上", "中", "下", "上部", "中部", "下部", "续", "完"]
        for index in targetTitles.indices {
            let core = coreTitle(targetTitles[index])
            guard core.count >= 3 else { continue }
            let contains = core.contains(originCore) || originCore.contains(core)
            guard contains else { continue }
            let hasSuffix = suffixes.contains { core.hasSuffix($0) || originCore.hasSuffix($0) }
            let numberMismatch = originNumber != nil && chapterNumber(targetTitles[index]) != originNumber
            // 带「上/中/下」这类分卷后缀，或章节号对不上但标题互相包含，都算疑似合并/拆分。
            if hasSuffix || (originCore.count >= 4 && numberMismatch) {
                return index
            }
        }
        return nil
    }

    private static func disambiguate(_ indices: [Int],
                                     targetTitles: [String],
                                     originIndex: Int,
                                     originTotal: Int,
                                     previousCore: String,
                                     nextCore: String) -> Int? {
        guard !indices.isEmpty else { return nil }
        if indices.count == 1 { return indices[0] }

        let originRatio = originTotal > 1 ? Double(originIndex) / Double(originTotal - 1) : 0
        var scored: [(index: Int, score: Double, contextHits: Int)] = []
        for index in indices {
            var score = 0.0
            var contextHits = 0
            if !previousCore.isEmpty, index > 0,
               coreTitle(targetTitles[index - 1]) == previousCore {
                score += 0.6
                contextHits += 1
            }
            if !nextCore.isEmpty, index + 1 < targetTitles.count,
               coreTitle(targetTitles[index + 1]) == nextCore {
                score += 0.6
                contextHits += 1
            }
            let ratio = targetTitles.count > 1 ? Double(index) / Double(targetTitles.count - 1) : 0
            score += max(0, 0.4 - abs(ratio - originRatio))
            scored.append((index, score, contextHits))
        }
        scored.sort { $0.score > $1.score }
        guard let best = scored.first else { return nil }
        // 只有邻章标题真的对上，才敢在多个同名章节里挑一个；
        // 单靠「位置更像」不足以判断——目录可能换卷重排，宁可交给用户。
        guard best.contextHits > 0 else { return nil }
        let runnerUp = scored.dropFirst().first?.score ?? 0
        return best.score - runnerUp >= 0.15 ? best.index : nil
    }

    private static func result(_ kind: ChapterMatchKind,
                               index: Int,
                               titles: [String],
                               confidence: Double,
                               reason: String) -> ChapterMatchResult {
        ChapterMatchResult(kind: kind, targetIndex: index, targetTitle: titles[index],
                           confidence: confidence, reason: reason, candidates: [])
    }

    private static func ambiguous(_ indices: [Int],
                                  titles: [String],
                                  reason: String) -> ChapterMatchResult {
        ChapterMatchResult(kind: .ambiguous,
                           targetIndex: nil,
                           targetTitle: indices.first.map { titles[$0] } ?? "",
                           confidence: 0.3,
                           reason: reason,
                           candidates: indices)
    }

    private static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}
