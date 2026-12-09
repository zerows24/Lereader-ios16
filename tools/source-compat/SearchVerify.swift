import Foundation

/// 真实网络多书源搜索校验。
///
/// 用法：searchverify <BookSources.json> [关键词] [书名关键字（可选，只用于详情抽检）]
@main
struct SearchVerify {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("用法：searchverify <BookSources.json> [关键词]")
            exit(1)
        }
        let keyword = args.count >= 3 ? args[2] : "斗破"
        // 书源文件由 App 的 BookSourceStore 写出，日期是 ISO8601 字符串。
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[1])),
              let sources = try? decoder.decode([BookSource].self, from: data) else {
            print("无法读取书源文件：\(args[1])")
            exit(1)
        }

        let candidates = MultiSourceSearchEngine.candidates(from: sources)
        print("关键词：\(keyword)")
        print("书源：共 \(sources.count)，已启用且可搜索 \(candidates.count)")
        for source in candidates {
            print("  · \(source.name)  \(source.sourceURL)")
        }
        print(String(repeating: "=", count: 72))

        let started = Date()
        let summary = await MultiSourceSearchEngine.run(
            keyword: keyword,
            sources: sources,
            limitPerSource: 30,
            maxConcurrent: 4,
            searcher: { source, text in
                try await BookSourceService.shared.search(keyword: text, source: source)
            })
        let totalCost = Date().timeIntervalSince(started)

        for result in summary.results {
            let status = result.isSuccess ? "成功" : ("失败：" + (result.failure?.label ?? "未知"))
            print("\(result.sourceName)")
            print("  状态：\(status) · 耗时 \(String(format: "%.0f", result.duration * 1000))ms · 结果 \(result.hits.count) 条")
            if let first = result.hits.first {
                print("  首条：\(first.name) / \(first.displayAuthor)")
                print("  地址：\(first.bookURL)")
                await verifyDetail(book: first, sourceURL: result.sourceURL, sources: sources)
            } else if let text = result.errorText {
                print("  错误：\(text)")
            }
        }

        print(String(repeating: "=", count: 72))
        print("汇总：成功 \(summary.succeeded) · 失败 \(summary.failed) · 取消 \(summary.cancelled) · 总耗时 \(String(format: "%.1f", totalCost))s")

        let hits = MultiSourceSearchEngine.hits(from: summary.results)
        print("展示条目：\(hits.count)")
        // 同名书跨来源必须各自保留，来源信息必须完整。
        var byName: [String: Set<String>] = [:]
        for hit in hits { byName[hit.book.name, default: []].insert(hit.sourceURL) }
        let shared = byName.filter { $0.value.count > 1 }
        print("跨来源同名书名：\(shared.count) 个")
        for (name, urls) in shared.prefix(5) {
            print("  · \(name) → \(urls.count) 个来源")
        }
        let missingSource = hits.filter { $0.sourceName.isEmpty || $0.sourceURL.isEmpty }
        print("来源信息缺失：\(missingSource.count)")
        let emptyBookURL = hits.filter { $0.book.bookURL.isEmpty }
        print("书籍地址为空：\(emptyBookURL.count) 条")
        let duplicateHits = hits.count - Set(hits.map(\.id)).count
        print("展示条目重复：\(duplicateHits)")

        // 书架去重键：同源同书相同，跨来源不同。
        if let first = hits.first {
            let link = RemoteBookLink(book: first.book,
                                      source: sources.first { $0.sourceURL == first.sourceURL }!)
            print("首条入架键：\(link.shelfKey)")
        }
    }

    /// 用搜索结果自带的来源与 requestSpec 打开详情，确认不会串源。
    static func verifyDetail(book: RemoteBook, sourceURL: String, sources: [BookSource]) async {
        guard let source = sources.first(where: { $0.sourceURL == sourceURL }) else {
            print("  详情：找不到来源书源")
            return
        }
        do {
            let detail = try await BookSourceService.shared.detail(for: book, source: source)
            print("  详情：成功 · 书名 \(detail.name) · 目录 \(detail.chapters.count) 章")
        } catch {
            print("  详情：失败 · \(error.localizedDescription)")
        }
    }
}
