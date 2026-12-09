import Foundation

/// 生产实现：全部请求走 M9–M13 已验收的 `BookSourceService`。
struct BookSourceChapterProvider: RemoteChapterProviding {
    func tableOfContents(link: RemoteBookLink) async throws -> RemoteBookDetail {
        guard let source = await RemoteSourceResolver.source(for: link) else {
            throw RemoteReadError.sourceMissing(link.sourceName)
        }
        return try await BookSourceService.shared.detail(for: link.remoteBook, source: source)
    }

    func chapterText(_ chapter: RemoteChapter, link: RemoteBookLink) async throws -> String {
        guard let source = await RemoteSourceResolver.source(for: link) else {
            throw RemoteReadError.sourceMissing(link.sourceName)
        }
        let content = try await BookSourceService.shared.content(for: chapter,
                                                                 book: link.remoteBook,
                                                                 source: source)
        return content.text
    }
}

/// 书源查询必须在主线程（BookSourceStore 是 @MainActor），这里统一收口。
enum RemoteSourceResolver {
    static func source(for link: RemoteBookLink) async -> BookSource? {
        await MainActor.run {
            link.source(in: BookSourceStore.shared.sources)
        }
    }
}


extension RemoteChapterCache {
    /// App 内共用实例：取数走真实书源。
    static let shared = RemoteChapterCache(provider: BookSourceChapterProvider())
}
