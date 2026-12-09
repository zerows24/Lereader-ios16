import SwiftUI
import UIKit

/// 记录当前正在响应长按菜单的文本视图，供「全选」等菜单操作使用。
@MainActor
enum ReaderActiveSelection {
    static weak var textView: UITextView?
    /// 分页阅读使用自绘选区，需要由文本视图自己实现全选。
    static var selectAll: (() -> Void)?
}

/// 长按选中文字后的操作菜单。
/// 两页横向切换：点击「更多」时容器位置与高度保持不变，内容整体向左平移，
/// 第二页从右侧进入；「返回」向右平移回第一页。不使用 Popover / Sheet / Alert。
struct ReaderSelectionMenuBar: View {
    let theme: ReadingTheme
    let dictionaryEnabled: Bool
    let canAddNote: Bool
    let onAction: (ReaderSelectionMenuAction) -> Void

    @State private var page = 0

    private let duration: Double = 0.26

    /// 与顶部 / 底部工具栏共用同一套「跟随阅读主题」的玻璃外观。
    private var glass: ReaderGlassAppearance { theme.glassAppearance }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 0) {
                firstPage
                    .frame(width: width, height: proxy.size.height)
                    .allowsHitTesting(page == 0)
                secondPage
                    .frame(width: width, height: proxy.size.height)
                    .allowsHitTesting(page == 1)
            }
            .offset(x: -CGFloat(page) * width)
        }
        .frame(height: 64)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .readerGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), appearance: glass)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeInOut(duration: duration), value: page)
        .animation(.easeInOut(duration: 0.24), value: glass)
    }

    // MARK: - 第一页

    private var firstPage: some View {
        HStack(spacing: 0) {
            item(icon: "doc.on.doc", title: "复制") { onAction(.copy) }
            if dictionaryEnabled {
                item(icon: "character.book.closed", title: "查字典") { onAction(.dictionary) }
            }
            item(icon: "character.bubble", title: "翻译") { onAction(.translate) }
            item(icon: "magnifyingglass", title: "搜索") { onAction(.search) }
            item(icon: "wand.and.stars", title: "替换净化") { onAction(.purify) }
            item(icon: "ellipsis", title: "更多") {
                withAnimation(.easeInOut(duration: duration)) { page = 1 }
            }
        }
    }

    // MARK: - 第二页

    private var secondPage: some View {
        HStack(spacing: 0) {
            item(icon: "square.and.arrow.up", title: "分享") { onAction(.share) }
            if canAddNote {
                item(icon: "note.text", title: "笔记") { onAction(.note) }
            }
            item(icon: "checkmark.circle", title: "全选") { onAction(.selectAll) }
            item(icon: "magnifyingglass.circle", title: "查找") { onAction(.find) }
            Spacer(minLength: 0)
            item(icon: "chevron.left", title: "返回") {
                withAnimation(.easeInOut(duration: duration)) { page = 0 }
            }
        }
    }

    private func item(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .regular))
                    .frame(height: 18)
                Text(title)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(minWidth: 44, maxWidth: .infinity)
            .frame(height: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(glass.foreground.opacity(0.92))
        .accessibilityLabel(title)
    }
}

/// 长按菜单可执行的操作。
enum ReaderSelectionMenuAction {
    case copy
    case dictionary
    case translate
    case search
    case purify
    case share
    case note
    case selectAll
    case find
}
