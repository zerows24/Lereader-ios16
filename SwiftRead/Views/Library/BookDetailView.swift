import SwiftUI

/// 本地 TXT / EPUB 书籍详情页。
///
/// 数据全部来自现有模型与文件：`Book` 的元信息、落盘文件大小、文档目录。
/// 不写库、不更新阅读进度、不触发导入。
struct BookDetailView: View {
    let book: Book

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings
    @StateObject private var vm = BookDetailViewModel()
    /// 简介默认折叠；只有内容确实较长时才提供展开按钮。
    @State private var summaryExpanded = false

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    coverHeader
                    titleBlock
                    summarySection
                    infoSection
                    catalogSection
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("书籍详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .task { await vm.load(book: book) }
        }
        .tint(accent)
    }

    // MARK: - 封面

    private var coverHeader: some View {
        ZStack {
            if let image = CoverImageCache.image(for: book) {
                // 背景用同一张封面模糊铺底。
                // 用 Color 撑满卡片、图片放在 background 里，图片才会被提议整块尺寸；
                // 直接把 scaledToFill 的 Image 放进 ZStack 会按自身比例缩成一条，两侧露出页面底色。
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 238)
                    .background {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .blur(radius: 26, opaque: true)
                    .overlay(Color.black.opacity(0.22))

                // 前景保持原始比例完整显示，不拉伸、不裁切。
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.32), radius: 16, y: 8)
                    .padding(.vertical, 14)
            } else {
                // 没有封面时沿用书架已有的默认封面样式，不另造一套。
                BookCoverView(book: book)
                    .frame(width: 140, height: 210)
                    .padding(.vertical, 14)
                    .background(Color.black.opacity(0.06))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 238)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - 书名 / 作者

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(book.title)
                .font(.system(size: 21, weight: .semibold))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(book.displayAuthor)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let info = vm.info {
                    Text(info.formatText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.14), in: Capsule())
                }
            }
        }
    }

    // MARK: - 简介

    private var summarySection: some View {
        card {
            Text("简介")
                .font(.system(size: 13, weight: .semibold))

            if let summary = vm.summary {
                Text(summary)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .lineLimit(summaryExpanded ? nil : 4)
                    .animation(.easeInOut(duration: 0.2), value: summaryExpanded)

                if summary.count > 120 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            summaryExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(summaryExpanded ? "收起" : "展开")
                            Image(systemName: summaryExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }
            } else if vm.isLoadingCatalog {
                Text("正在读取…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
            } else {
                Text(BookDetailInfo.noSummary)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 详细信息

    private var infoSection: some View {
        card {
            Text("书籍信息")
                .font(.system(size: 13, weight: .semibold))

            if let info = vm.info {
                progressRow(info)
                Divider().opacity(0.5)
                infoRow("文件大小", info.fileSizeText)
                infoRow("章节数量", vm.isLoadingCatalog ? "读取中…" : info.chapterCountText)
                infoRow("加入书架", info.addedDateText)
                infoRow("最近阅读", info.lastReadText)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取书籍信息…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func progressRow(_ info: BookDetailInfo) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("阅读进度")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(info.progressText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(info.progressFraction > 0 ? accent : Color.secondary)
                    .monospacedDigit()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(0, proxy.size.width * info.progressFraction))
                }
            }
            .frame(height: 4)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - 目录（只展示首末章）

    private var catalogSection: some View {
        card {
            Text("目录")
                .font(.system(size: 13, weight: .semibold))

            if let info = vm.info {
                if vm.isLoadingCatalog {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取目录…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                } else if info.chapterCountText == BookDetailInfo.noChapters {
                    Text(BookDetailInfo.noCatalog)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                } else {
                    chapterRow("首章", info.firstChapterText)
                    chapterRow("最新章", info.lastChapterText)
                    Text("完整目录请在阅读器中查看")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func chapterRow(_ label: String, _ title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 卡片容器

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 18)
    }
}

/// 详情页数据加载。
///
/// 只读：不写 `Book`、不改阅读进度、不更新最近阅读时间。
@MainActor
final class BookDetailViewModel: ObservableObject {
    @Published private(set) var info: BookDetailInfo?
    @Published private(set) var summary: String?
    @Published private(set) var isLoadingCatalog = true

    private var loadedBookID: UUID?

    func load(book: Book) async {
        guard loadedBookID != book.id else { return }
        loadedBookID = book.id

        // 先出不需要解析文档的字段，页面不空白。
        let fileSize = Self.fileSize(of: book)
        info = Self.makeInfo(book: book, fileSize: fileSize, chapterCount: 0, span: ChapterSpan.Span(first: nil, last: nil))
        isLoadingCatalog = true

        defer { isLoadingCatalog = false }

        do {
            let document = try await BookDocumentFactory.makeDocument(for: book)
            guard loadedBookID == book.id else { return }
            let span = ChapterSpan.resolve(from: document.catalogTitles)
            summary = document.summary
            info = Self.makeInfo(book: book,
                                 fileSize: fileSize,
                                 chapterCount: document.chapters.count,
                                 span: span)
        } catch {
            // 目录读不到不影响其它字段：保持「暂无章节」，由界面给出空状态。
            guard loadedBookID == book.id else { return }
            info = Self.makeInfo(book: book, fileSize: fileSize, chapterCount: 0,
                                 span: ChapterSpan.Span(first: nil, last: nil))
        }
    }

    private static func makeInfo(book: Book,
                                 fileSize: Int64?,
                                 chapterCount: Int,
                                 span: ChapterSpan.Span) -> BookDetailInfo {
        BookDetailInfo.build(from: BookDetailInput(
            formatName: book.format.displayName,
            fileSizeBytes: fileSize,
            chapterCount: chapterCount,
            firstChapterTitle: span.first,
            lastChapterTitle: span.last,
            addedDate: book.addedDate,
            lastReadDate: book.lastReadDate,
            progress: book.totalProgress,
            hasStarted: book.hasStarted))
    }

    private static func fileSize(of book: Book) -> Int64? {
        let url = BookFileStore.storedURL(for: book)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }
}
