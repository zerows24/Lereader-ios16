import Foundation

/// 目录刷新链路校验（真实网络，排查/验收用，不参与 App 构建）。
///
/// 用法：catalogverify <BookSources.json> [书源名关键字] [书名关键字]
///
/// 真实书源的目录很少恰好在你测试时发生变化，所以这里用「真实目录 + 构造变化」的方式验证：
/// 1. 真实拉一次目录，作为新目录；
/// 2. 由它派生一份「旧目录」：去掉最后两章、改名第三章、交换第六/第七章；
/// 3. 用同一套 `RemoteCatalogRefreshService` 跑差异与进度迁移，检查识别结果；
/// 4. 再构造「当前章节被删除」，检查邻章兜底；
/// 5. 真实打开新增章节，确认刷新后仍能正常取正文。
@main
struct CatalogVerify {
    static var passed = 0
    static var failed = 0

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok {
            passed += 1
            print("  ✓ \(name)\(detail.isEmpty ? "" : " · \(detail)")")
        } else {
            failed += 1
            print("  ✗ \(name)\(detail.isEmpty ? "" : " · \(detail)")")
        }
    }

    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("usage: catalogverify <BookSources.json> [sourceKeyword] [bookKeyword]")
            exit(1)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[1])) else { exit(1) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sources = try? decoder.decode([BookSource].self, from: data) else { exit(1) }
        let keyword = args.count >= 3 ? args[2] : ""
        let bookKeyword = args.count >= 4 ? args[3] : ""

        for source in sources where keyword.isEmpty || source.name.contains(keyword) {
            print(String(repeating: "=", count: 78))
            print("\(source.name) | \(source.sourceURL)")
            await verify(source, bookKeyword: bookKeyword)
        }

        print("\n目录刷新校验：\(passed) 通过，\(failed) 失败")
        exit(failed == 0 ? 0 : 1)
    }

    static func verify(_ source: BookSource, bookKeyword: String) async {
        let service = BookSourceService.shared
        var books: [RemoteBook] = []
        if bookKeyword.hasPrefix("http") {
            books = [RemoteBook(sourceID: source.id, name: bookKeyword, author: "", kind: "",
                                intro: "", coverURL: "", bookURL: bookKeyword, lastChapter: "")]
        } else if !bookKeyword.isEmpty, !source.searchURL.isEmpty,
                  let hits = try? await service.search(keyword: bookKeyword, source: source),
                  let hit = hits.first(where: { $0.name.contains(bookKeyword) }) ?? hits.first {
            books = [hit]
        }
        if books.isEmpty {
            for category in (await service.categoriesAsync(for: source)).filter({ !$0.url.isEmpty }).prefix(3) {
                if let list = try? await service.books(in: category, source: source, page: 1, forceRefresh: true),
                   !list.isEmpty { books = list; break }
            }
        }
        guard let book = books.first else {
            print("  ✗ 列表为空（站点不可达或无书籍）")
            return
        }

        let link = RemoteBookLink(book: book, source: source)
        let provider = DirectProvider(source: source)
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("catalogverify-\(UUID().uuidString)", isDirectory: true)
        let cache = RemoteChapterCache(provider: provider, directory: cacheDir)
        let baselineRoot = cacheDir.appendingPathComponent("baselines", isDirectory: true)
        let bookID = UUID()

        let started = Date()
        let detail: RemoteBookDetail
        do {
            detail = try await cache.tableOfContents(link: link)
        } catch {
            print("  ✗ 目录失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            return
        }
        let chapters = detail.chapters
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        print("  书: \(book.name) → \(chapters.count) 章 / 目录 \(ms)ms")
        guard chapters.count >= 10 else {
            print("  ✗ 章节太少，无法构造变化")
            return
        }
        print("  首章: \(chapters[0].name) · 末章: \(chapters[chapters.count - 1].name)")

        // MARK: 构造旧目录
        let progressIndex = 3
        var oldEntries = chapters.map(RemoteCatalogEntry.init)
        oldEntries.removeLast(2)                                  // 新增 2 章（新目录末尾）
        if oldEntries.indices.contains(2) {
            let renamed = RemoteCatalogEntry(name: oldEntries[2].name + "·旧",
                                             url: oldEntries[2].url,
                                             requestBody: oldEntries[2].requestBody)
            oldEntries[2] = renamed                               // 标题变化
        }
        if oldEntries.count > 6 {
            oldEntries.swapAt(5, 6)                               // 顺序调整
        }
        let baseline = RemoteCatalogSnapshot(sourceURL: link.sourceURL,
                                             bookURL: link.bookURL,
                                             savedAt: Date(),
                                             entries: oldEntries)
        let baselineWritten = RemoteCatalogStore.save(baseline, bookID: bookID, root: baselineRoot)
        check("旧目录基线写入", baselineWritten, "\(oldEntries.count) 章")

        let progressChapter = chapters[progressIndex]
        let tocFetcher: RemoteCatalogRefreshService.TocFetcher = { link in
            try await cache.tableOfContents(link: link)
        }
        let lengthFetcher: RemoteCatalogRefreshService.ChapterLengthFetcher = { chapter, link in
            let text = try await cache.text(for: chapter, link: link)
            return text.utf16.count
        }

        // MARK: 场景一：正常刷新
        do {
            let plan = try await RemoteCatalogRefreshService.prepare(
                bookID: bookID, link: link,
                chapterKey: progressChapter.id,
                storedIndex: progressIndex,
                offset: 100,
                baselineRoot: baselineRoot,
                tocFetcher: tocFetcher,
                chapterLengthFetcher: lengthFetcher)

            print("  差异：\(plan.diff?.summary ?? "无基线")")
            check("新目录章数与真实一致", plan.newCount == chapters.count,
                  "\(plan.newCount)/\(chapters.count)")
            check("识别出 2 个新增章节", plan.diff?.added.count == 2,
                  "新增 \(plan.diff?.added.count ?? -1)")
            check("没有误报删除", plan.diff?.removed.count == 0,
                  "删除 \(plan.diff?.removed.count ?? -1)")
            let titleChanges = (plan.diff?.renamed.count ?? 0) + (plan.diff?.relocated.count ?? 0)
            check("识别出标题/地址变化", titleChanges >= 1,
                  "标题 \(plan.diff?.renamed.count ?? 0) 地址 \(plan.diff?.relocated.count ?? 0)")
            check("识别出顺序调整", (plan.diff?.reordered.count ?? 0) >= 1,
                  "顺序 \(plan.diff?.reordered.count ?? 0)")
            check("进度定位到原章节", plan.progress.newIndex == progressIndex,
                  "索引 \(plan.progress.newIndex ?? -1)")
            check("进度匹配为可信类型", plan.progress.match.kind.isReliable,
                  plan.progress.match.kind.label)
            check("章内偏移保留", plan.progress.newOffset == 100, "\(plan.progress.newOffset)")
            check("可以提交", plan.canCommit)

            // MARK: 场景二：当前章节被删除
            // 真实站点很少刚好删章，这里在「旧目录」里插一章站点上并不存在的章节，
            // 让它的稳定 ID 在新目录里必然找不到——等价于「站点删掉了用户正在读的这一章」。
            let deletedIndex = progressIndex + 2
            var droppedEntries = chapters.map(RemoteCatalogEntry.init)
            let ghost = RemoteCatalogEntry(name: "第\(deletedIndex + 1)章 已下架的旧章节",
                                           url: "https://deleted.invalid/\(deletedIndex)")
            droppedEntries.insert(ghost, at: deletedIndex)
            _ = RemoteCatalogStore.save(RemoteCatalogSnapshot(sourceURL: link.sourceURL,
                                                              bookURL: link.bookURL,
                                                              savedAt: Date(),
                                                              entries: droppedEntries),
                                        bookID: bookID, root: baselineRoot)
            let deletedPlan = try await RemoteCatalogRefreshService.prepare(
                bookID: bookID, link: link,
                chapterKey: ghost.id,
                storedIndex: deletedIndex,
                offset: 200,
                baselineRoot: baselineRoot,
                tocFetcher: tocFetcher,
                chapterLengthFetcher: lengthFetcher)
            check("删除当前章：识别已删除", deletedPlan.progress.originRemoved)
            check("删除当前章：落到原上一章", deletedPlan.progress.policy == .locatedAtPrevious,
                  deletedPlan.progress.policy.label)
            check("删除当前章：从章首开始", deletedPlan.progress.newOffset == 0,
                  "\(deletedPlan.progress.newOffset)")
            if let index = deletedPlan.progress.newIndex {
                check("删除当前章：索引正确", index == deletedIndex - 1,
                      "\(index)（期望 \(deletedIndex - 1)）")
                print("    定位到：第 \(index + 1) 章 \(chapters[index].name)")
            } else {
                check("删除当前章：应给出索引", false)
            }

            // MARK: 场景三：新增章节能被识别，并且真的能打开
            // 末尾两章常常是站点的新章/VIP 章，正文规则未必通；这里改在书中部「挖掉一章」，
            // 让它在刷新时表现为新增，再真实取一次正文，验证刷新后仍能正常阅读。
            var withGap = chapters.map(RemoteCatalogEntry.init)
            let gapIndex = min(chapters.count - 1, progressIndex)
            let gapChapter = chapters[gapIndex]
            withGap.remove(at: gapIndex)
            _ = RemoteCatalogStore.save(RemoteCatalogSnapshot(sourceURL: link.sourceURL,
                                                              bookURL: link.bookURL,
                                                              savedAt: Date(),
                                                              entries: withGap),
                                        bookID: bookID, root: baselineRoot)
            let gapPlan = try await RemoteCatalogRefreshService.prepare(
                bookID: bookID, link: link,
                chapterKey: gapChapter.id,
                storedIndex: gapIndex,
                offset: 0,
                baselineRoot: baselineRoot,
                tocFetcher: tocFetcher,
                chapterLengthFetcher: lengthFetcher)
            check("中部新增章节被识别", gapPlan.diff?.added.contains { $0.newTitle == gapChapter.name } ?? false,
                  "新增 \(gapPlan.diff?.added.count ?? -1)")
            let t0 = Date()
            do {
                let text = try await cache.text(for: gapChapter, link: link)
                let cost = Int(Date().timeIntervalSince(t0) * 1000)
                let quality = ContentQuality.evaluate(text, chapterTitle: gapChapter.name, bookTitle: book.name)
                check("新增章节可打开", !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      "第 \(gapIndex + 1) 章 · \(text.count) 字 · \(cost)ms")
                print("    质量：\(quality.summary)")
            } catch {
                check("新增章节可打开", false,
                      (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        } catch {
            check("刷新流程不应报错", false,
                  (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }

        try? FileManager.default.removeItem(at: cacheDir)
    }

    struct DirectProvider: RemoteChapterProviding {
        let source: BookSource

        func tableOfContents(link: RemoteBookLink) async throws -> RemoteBookDetail {
            try await BookSourceService.shared.detail(for: link.remoteBook, source: source)
        }

        func chapterText(_ chapter: RemoteChapter, link: RemoteBookLink) async throws -> String {
            let content = try await BookSourceService.shared.content(for: chapter,
                                                                     book: link.remoteBook,
                                                                     source: source)
            return content.text
        }
    }
}
