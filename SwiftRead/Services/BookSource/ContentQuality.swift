import Foundation

/// 正文质量评估。
///
/// 只判「字数 > 80」会被导航条、广告和防盗页骗过去：某些书源的正文规则命中了
/// 「上一章 / 目录 / 下一页」那一段，字数够、但不是正文。这里用几项可解释的指标
/// 打分，并给出具体问题，检测报告和阅读页都能用。
struct ContentQuality {
    struct Issue: Codable, Hashable {
        let code: String
        let message: String
        let weight: Int
    }

    enum Verdict: String, Codable {
        case pass
        case warning
        case fail
    }

    var characters: Int
    var paragraphs: Int
    var score: Int
    var verdict: Verdict
    var issues: [Issue]
    /// 判定为正文质量不合格时的首要原因，供日志直接展示。
    var summary: String {
        issues.sorted { $0.weight > $1.weight }.first?.message ?? "正常"
    }

    static func evaluate(_ text: String, chapterTitle: String = "", bookTitle: String = "") -> ContentQuality {
        var issues: [Issue] = []
        var score = 100

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let characters = trimmed.filter { !$0.isWhitespace && !$0.isNewline }.count
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 1) 长度：长篇小说单章很少低于 500 字
        if characters < 100 {
            issues.append(.init(code: "too_short", message: "正文过短（\(characters) 字）", weight: 60))
            score -= 60
        } else if characters < 500 {
            issues.append(.init(code: "short", message: "正文偏短（\(characters) 字）", weight: 25))
            score -= 25
        }

        // 2) 导航/广告行占比：命中「上一章」这类词的行如果占多数，说明抓错了节点
        let navMarkers = ["上一章", "下一章", "上一页", "下一页", "章节目录", "返回目录",
                          "加入书签", "投推荐票", "手机阅读", "本章未完", "点击载入",
                          "请记住本站", "一秒记住", "最新网址", "无弹窗", "广告"]
        let navLines = lines.filter { line in navMarkers.contains { line.contains($0) } }
        if !lines.isEmpty {
            let ratio = Double(navLines.count) / Double(lines.count)
            if characters < 800 && ratio > 0.5 {
                issues.append(.init(code: "nav_dominant", message: "抓到的是导航/广告块（\(navLines.count)/\(lines.count) 行）", weight: 70))
                score -= 70
            } else if ratio > 0.25 {
                issues.append(.init(code: "nav_noise", message: "导航行偏多（\(navLines.count)/\(lines.count) 行）", weight: 15))
                score -= 15
            }
        }

        // 3) 重复段落：站点分页拼接错误时最常见
        if lines.count >= 4 {
            var seen = Set<String>()
            var duplicates = 0
            for line in lines where line.count >= 8 {
                if !seen.insert(line).inserted { duplicates += 1 }
            }
            if duplicates > 0 {
                let ratio = Double(duplicates) / Double(lines.count)
                if ratio > 0.2 {
                    issues.append(.init(code: "duplicate", message: "重复段落 \(duplicates) 处（\(Int(ratio * 100))%）", weight: 30))
                    score -= 30
                } else {
                    issues.append(.init(code: "duplicate_minor", message: "少量重复段落 \(duplicates) 处", weight: 8))
                    score -= 8
                }
            }
        }

        // 4) 乱码：UTF-8/GBK 解错时的典型字符
        let mojibake = ["锟斤拷", "ï¿½", "�", "Ã¤", "Ã©", "â€", "å¤", "æ–"]
        if mojibake.contains(where: { trimmed.contains($0) }) {
            issues.append(.init(code: "mojibake", message: "疑似编码错误（出现乱码字符）", weight: 50))
            score -= 50
        }

        // 5) 残留标签 / 实体
        if trimmed.contains("<div") || trimmed.contains("<br") || trimmed.contains("&nbsp;")
            || trimmed.contains("</p>") {
            issues.append(.init(code: "html_left", message: "正文里残留 HTML 标签或实体", weight: 20))
            score -= 20
        }

        // 6) 章节标题缺失：正文通常不重复标题，但整段没有中文标点时可疑
        if characters > 300 {
            let punctuation = trimmed.filter { "，。！？；：、“”".contains($0) }.count
            let ratio = Double(punctuation) / Double(characters)
            if ratio < 0.01 {
                issues.append(.init(code: "no_punctuation", message: "几乎没有标点，可能不是正文", weight: 25))
                score -= 25
            }
        }

        // 7) 标题重复（正文里混进了标题与作者等元信息）
        if !chapterTitle.isEmpty, lines.count > 3,
           lines.prefix(2).contains(where: { $0.contains(chapterTitle) }) {
            issues.append(.init(code: "title_dup", message: "正文开头重复章节标题", weight: 5))
            score -= 5
        }

        score = max(0, min(100, score))
        let verdict: Verdict
        if score >= 80 {
            verdict = .pass
        } else if score >= 50 {
            verdict = .warning
        } else {
            verdict = .fail
        }
        return ContentQuality(characters: characters,
                              paragraphs: lines.count,
                              score: score,
                              verdict: verdict,
                              issues: issues)
    }
}
