import Foundation

/// 目录链路探针（仅排查用，不参与 App 构建）。
///
/// 用法：probe <BookSources.json> <书源名关键字> [输出目录]
/// 逐书源打印：书籍地址 → 详情原始响应 → tocUrl 求值 → 目录页响应 → chapterList 命中数。
@main
struct Probe {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: probe <BookSources.json> <keyword> [outdir]")
            exit(1)
        }
        let outDir = args.count >= 4 ? args[3] : "/tmp/toc-probe"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[1])) else { exit(1) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sources = try? decoder.decode([BookSource].self, from: data) else { exit(1) }
        let keyword = args[2]

        for source in sources where source.name.contains(keyword) || source.sourceURL.contains(keyword) {
            print(String(repeating: "=", count: 80))
            print("SOURCE \(source.name) | \(source.sourceURL)")
            await probe(source, outDir: outDir)
        }
    }

    /// 输出 JS 执行日志（异常与 console），每次调用后清空。
    static func printLogs() async {
        await MainActor.run {
            let entries = LegadoExecutionLog.shared.entries
            if !entries.isEmpty {
                print("  --- JS 日志 ---")
                for e in entries.suffix(12) { print("  \(e)") }
                LegadoExecutionLog.shared.clear()
            }
        }
    }

    static func probe(_ source: BookSource, outDir: String) async {
        let service = BookSourceService.shared
        var books: [RemoteBook] = []
        let categories = await service.categoriesAsync(for: source)
        print("  categories: \(categories.count)，首个 url: \(categories.first?.url ?? "")")
        for category in categories.filter({ !$0.url.isEmpty }).prefix(3) {
            do {
                let list = try await service.books(in: category, source: source, page: 1, forceRefresh: true)
                print("  books[\(category.name)] → \(list.count) 本")
                if !list.isEmpty { books = list; break }
            } catch {
                print("  books[\(category.name)] 失败: \(error.localizedDescription)")
            }
        }
        if books.isEmpty, !source.searchURL.isEmpty {
            books = (try? await service.search(keyword: "斗破", source: source)) ?? []
        }
        guard let book = books.first else {
            print("  ✗ 没有书籍可测")
            return
        }
        print("  book: \(book.name) → \(book.bookURL)")
        print("  requestSpec: \(String(describing: book.requestSpec))")

        // 1) 详情原始响应
        var headers = service.resolvedHeaders(for: source)
        guard let detailSpec = requestSpec(book.bookURL, source: source, base: book.requestSpec) else {
            print("  ✗ 详情地址为空"); return
        }
        guard let detailResponse = try? await BookSourceNetwork.shared.fetch(
            urlString: detailSpec.url, method: detailSpec.method, body: detailSpec.body,
            headers: headers, charset: detailSpec.charset ?? source.string("charset"),
            referer: source.sourceURL) else {
            print("  ✗ 详情请求失败"); return
        }
        print("  detail[\(detailResponse.statusCode)] \(detailResponse.finalURL.absoluteString) \(detailResponse.data.count)B")
        let isJSON = detailResponse.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
        print("  detail response kind: \(isJSON ? "JSON" : "HTML")")
        save("\(outDir)/detail-\(slug(source.name)).txt", detailResponse.text)
        if isJSON {
            print("  detail head: \(detailResponse.text.prefix(300))")
        }

        // 2) ruleBookInfo.init
        let info = source.ruleDictionary("ruleBookInfo")
        let document = HTMLDocument.parse(detailResponse.text)
        var context = LegadoRuleContext(source: source, baseURL: detailResponse.finalURL,
                                        book: ["name": book.name, "author": book.author,
                                               "bookUrl": book.bookURL, "origin": book.bookURL])
        var jsonRoot: Any?
        if let initRule = info["init"], !initRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            print("  init 规则: \(initRule.prefix(80))")
            if let js = LegadoRuleEngine.jsBody(initRule) {
                let out = LegadoJavaScriptEngine.shared.evaluate(js, result: detailResponse.text, context: context)
                print("  init → \(out.count) 段，首段 \(out.first?.prefix(160) ?? "空")")
                if let first = out.first, let d = first.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) {
                    jsonRoot = obj
                }
            } else if let d = detailResponse.text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) {
                let values = LegadoJSONPath.values(initRule, in: obj)
                print("  init(JSONPath) → \(values.count) 个值")
                if let first = values.first, JSONSerialization.isValidJSONObject(first) {
                    jsonRoot = first
                }
                jsonRoot = jsonRoot ?? obj
            }
        }
        print("  jsonRoot: \(jsonRoot == nil ? "nil" : "有")")

        // 3) tocUrl
        let tocRule = source.ruleDictionary("ruleToc")
        print("  ruleToc: \(tocRule)")
        var tocTarget = ""
        if let raw = info["tocUrl"], !raw.isEmpty {
            print("  tocUrl 规则: \(raw)")
            if let jsonRoot, raw.trimmingCharacters(in: .whitespaces).hasPrefix("$") {
                tocTarget = LegadoJSONPath.stringValues(raw, in: jsonRoot).first ?? ""
            } else if let jsonRoot, raw.contains("{{") {
                tocTarget = expandAgainstItem(raw, item: jsonRoot, source: source, base: detailResponse.finalURL)
            }
            if tocTarget.isEmpty {
                tocTarget = LegadoRuleEngine.value(raw, in: document, context: context)
            }
            if tocTarget.isEmpty, let jsonRoot {
                tocTarget = LegadoJSONPath.stringValues(raw, in: jsonRoot).first ?? ""
            }
            print("  tocUrl → \(tocTarget.isEmpty ? "空" : String(tocTarget.prefix(220)))")
        } else {
            print("  tocUrl: 未配置（用详情页解析）")
        }

        // 4) 目录页
        var tocDocument = document
        var tocText = detailResponse.text
        var tocBase = detailResponse.finalURL
        if !tocTarget.isEmpty, let spec = requestSpec(tocTarget, source: source, base: nil) {
            guard let response = try? await BookSourceNetwork.shared.fetch(
                urlString: spec.url, method: spec.method, body: spec.body,
                headers: headers.merging(spec.headers) { $1 },
                charset: spec.charset ?? source.string("charset"),
                referer: detailSpec.url) else {
                print("  ✗ 目录请求失败"); return
            }
            print("  toc[\(response.statusCode)] \(response.finalURL.absoluteString) \(response.data.count)B")
            save("\(outDir)/toc-\(slug(source.name)).txt", response.text)
            print("  toc head: \(response.text.prefix(300))")
            tocText = response.text
            tocDocument = HTMLDocument.parse(response.text)
            tocBase = response.finalURL
        }

        // 5) chapterList 命中
        let listRule = tocRule["chapterList"] ?? ""
        print("  chapterList 规则: \(listRule)")
        if listRule.hasPrefix("$") {
            if let d = tocText.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) {
                let values = LegadoJSONPath.stringValues(listRule, in: obj)
                print("  JSONPath 命中 \(values.count) 条，首条: \(values.first.map { String($0.prefix(200)) } ?? "空")")
            } else {
                print("  ✗ 响应不是 JSON")
            }
        } else if let js = LegadoRuleEngine.jsBody(listRule) {
            let ctx = LegadoRuleContext(source: source, baseURL: tocBase,
                                        book: ["name": book.name, "bookUrl": book.bookURL])
            let out = LegadoJavaScriptEngine.shared.evaluate(js, result: tocText, context: ctx)
            print("  JS 返回 \(out.count) 段，首段: \(out.first?.prefix(200) ?? "空")")
        } else if !listRule.isEmpty {
            let nodes = tocDocument.selectMerged(listRule)
            print("  selector 命中 \(nodes.count) 个节点")
            if let first = nodes.first {
                print("  首节点: \(first.outerHTML.prefix(240))")
                print("  name→\(LegadoRuleEngine.values(tocRule["chapterName"] ?? "text", in: [first], context: LegadoRuleContext(source: source, baseURL: tocBase)).first ?? "")")
                print("  url →\(LegadoRuleEngine.values(tocRule["chapterUrl"] ?? "href", in: [first], context: LegadoRuleContext(source: source, baseURL: tocBase)).first ?? "")")
            } else {
                for selector in ["ul.chapter_list a", "li[class~=volume_chapter] a", ".list", ".box_con dd a"] {
                    print("    旁证 \(selector) → \(tocDocument.select(selector).count)")
                }
            }
        } else {
            print("  ✗ chapterList 为空")
        }

        // 6) 走一次真实 detail
        await printLogs()
        if let detail = try? await service.detail(for: book, source: source) {
            await printLogs()
            print("  service.detail → \(detail.chapters.count) 章")
        } else {
            print("  service.detail → 抛错")
        }
    }

    /// 复刻 BookSourceService.prepareRequest（探针独立实现，避免依赖 private 方法）。
    static func requestSpec(_ raw: String, source: BookSource, base: LegadoRequestSpec?) -> LegadoRequestSpec? {
        let context = LegadoRuleContext(source: source, baseURL: URL(string: source.sourceURL))
        var expanded = LegadoRuleEngine.expandTemplates(raw, item: nil, document: nil, context: context) ?? raw
        if let start = expanded.firstIndex(of: "<"), let end = expanded.lastIndex(of: ">"), start < end {
            let inside = String(expanded[expanded.index(after: start)..<end])
            let prefix = String(expanded[..<start])
            let suffix = String(expanded[expanded.index(after: end)...])
            expanded = prefix + (inside.components(separatedBy: ",").first ?? "") + suffix
        }
        var spec = base ?? LegadoRequestSpec.parse(expanded)
        if base != nil { spec.url = expanded }
        if let base = URL(string: source.sourceURL),
           !spec.url.hasPrefix("http") {
            spec.url = URL(string: spec.url, relativeTo: base)?.absoluteString ?? spec.url
        }
        return spec
    }

    /// 用 JSON 对象展开 `{{...}}`（写 URL / body 里的动态参数）。
    static func expandAgainstItem(_ rule: String, item: Any, source: BookSource, base: URL) -> String {
        var result = rule
        guard let regex = try? NSRegularExpression(pattern: "\\{\\{(.+?)\\}\\}",
                                                   options: [.dotMatchesLineSeparators]) else { return rule }
        let matches = regex.matches(in: rule, range: NSRange(location: 0, length: (rule as NSString).length))
        let context = LegadoRuleContext(source: source, baseURL: base)
        for match in matches.reversed() {
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: rule) else { continue }
            let inner = String(rule[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            var value = ""
            if inner.hasPrefix("$") {
                value = LegadoJSONPath.stringValues(inner, in: item).first ?? ""
            } else if inner.hasPrefix("source.") {
                value = inner.contains("getKey") ? source.sourceURL : source.name
            } else {
                value = LegadoJavaScriptEngine.shared.evaluate(inner, result: "", context: context).first ?? ""
            }
            if let full = Range(match.range(at: 0), in: result) {
                result.replaceSubrange(full, with: value)
            }
        }
        return result
    }

    static func save(_ path: String, _ text: String) {
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func slug(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "_")
    }
}
