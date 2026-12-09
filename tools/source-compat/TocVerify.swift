import Foundation

/// 目录专项校验（排查/验收用，不参与 App 构建）。
///
/// 用法：tocverify <BookSources.json> [书源名关键字]
/// 输出：章数、首章、末章、重复章节、URL 有效性抽样、正文可达性。
@main
struct TocVerify {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("usage: tocverify <BookSources.json> [keyword]")
            exit(1)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[1])) else { exit(1) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sources = try? decoder.decode([BookSource].self, from: data) else { exit(1) }
        let keyword = args.count >= 3 ? args[2] : ""

        for source in sources where keyword.isEmpty || source.name.contains(keyword) {
            print(String(repeating: "=", count: 78))
            print("\(source.name) | \(source.sourceURL)")
            await verify(source)
        }
    }

    static func verify(_ source: BookSource) async {
        let service = BookSourceService.shared
        var books: [RemoteBook] = []
        for category in (await service.categoriesAsync(for: source)).filter({ !$0.url.isEmpty }).prefix(3) {
            if let list = try? await service.books(in: category, source: source, page: 1, forceRefresh: true),
               !list.isEmpty { books = list; break }
        }
        guard let book = books.first else { print("  ✗ 列表为空，无法验证目录"); return }
        let started = Date()
        do {
            let detail = try await service.detail(for: book, source: source)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let chapters = detail.chapters
            print("  书: \(book.name)  →  \(chapters.count) 章 / \(elapsed)ms")
            guard let first = chapters.first, let last = chapters.last else {
                print("  ✗ 目录 0 章（\(detail.tocIssue?.label ?? "原因未知")）")
                return
            }
            print("  首章: \(first.name)\n        \(first.url)")
            print("  末章: \(last.name)\n        \(last.url)")

            // 重复章节：同名同址才算重复（分卷书可能重名，但地址不同）。
            var seen = Set<String>()
            let duplicates = chapters.filter { !seen.insert($0.id).inserted }.count
            // 空地址章节会让阅读器点不开。
            let emptyURL = chapters.filter { $0.url.isEmpty }.count
            // 相邻两章完全同一条（标识相同）说明分页规则串页；
            // 接口型书源各章共用一个地址是正常的，比较标识而不是 URL。
            var loops = 0
            for index in 1..<max(chapters.count, 1) where chapters[index].id == chapters[index - 1].id {
                loops += 1
            }
            print("  重复: \(duplicates) · 空地址: \(emptyURL) · 相邻重复: \(loops)")

            // 首章正文可达性（只测一章，避免对站点压力过大）。
            let start = Date()
            do {
                let content = try await service.content(for: first, book: book, source: source)
                let quality = ContentQuality.evaluate(content.text, chapterTitle: first.name, bookTitle: book.name)
                print("  首章正文: \(content.text.count) 字 / 质量 \(quality.score) 分（\(Int(Date().timeIntervalSince(start) * 1000))ms）")
            } catch {
                print("  首章正文: ✗ \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
        } catch {
            print("  ✗ 详情失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
    }
}
