import SwiftUI
import UIKit

/// 关于页：版本信息、作者与仓库链接。所有链接都用系统 `Link` 打开浏览器。
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appSettings: AppSettings

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    /// 版本号来自构建参数 MARKETING_VERSION / CURRENT_PROJECT_VERSION，
    /// 由 xcodeproj 与 GitHub Actions 的 tag 共同维护，不在代码里写死。
    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.2"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(short)（Build \(build)）"
    }

    private let authorName = "desire668"
    private let authorLink = "https://github.com/desire668"
    private let repoLink = "https://github.com/desire668/Lereader"
    private let telegramLink = "https://t.me/+l0EpSTC-cEdhNjk9"

    var body: some View {
        VStack(spacing: 0) {
            iconBadge
                .padding(.top, 26)

            Text("闲阅")
                .font(.system(size: 21, weight: .semibold))
                .padding(.top, 14)

            Text(versionText)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.top, 5)

            Text("本地优先的 TXT / EPUB 阅读器")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 3)

            linksCard
                .padding(.top, 20)

            Text("使用 SwiftUI、TextKit 2 与 CoreText 构建。\n所有书籍与阅读记录仅保存在本机，不会上传到任何服务器。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 16)

            Spacer(minLength: 12)

            Button {
                dismiss()
            } label: {
                Text("好")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
    }

    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(accent.opacity(0.10))
                .frame(width: 78, height: 78)
            Image(systemName: "book.pages")
                .font(.system(size: 33, weight: .light))
                .foregroundStyle(accent)
        }
    }

    private var linksCard: some View {
        VStack(spacing: 0) {
            linkRow(icon: "person.crop.circle",
                    title: "作者",
                    value: authorName,
                    url: authorLink)
            Divider().padding(.leading, 52)
            linkRow(icon: "chevron.left.forwardslash.chevron.right",
                    title: "GitHub 仓库",
                    value: "github.com/desire668/Lereader",
                    url: repoLink)
            Divider().padding(.leading, 52)
            linkRow(icon: "paperplane.fill",
                    title: "Telegram",
                    value: "加入交流群",
                    url: telegramLink)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func linkRow(icon: String, title: String, value: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
