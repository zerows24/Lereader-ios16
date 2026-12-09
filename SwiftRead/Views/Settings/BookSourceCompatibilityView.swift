import SwiftUI

/// 书源兼容性检测页：逐条书源跑完八项真实链路，并给出可导出的报告。
struct BookSourceCompatibilityView: View {
    @EnvironmentObject private var appSettings: AppSettings
    @StateObject private var diagnostics = BookSourceDiagnostics.shared
    @StateObject private var store = BookSourceStore.shared

    @State private var expanded: Set<String> = []
    @State private var showRawList = false

    private var accent: Color { Color(hex: appSettings.appAccentHex) }

    var body: some View {
        List {
            Section {
                summaryCell
            } footer: {
                Text("检测会对每条书源发起真实网络请求，单步超时 12 秒。")
            }

            if diagnostics.reports.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(accent)
                        Text(diagnostics.isRunning ? "正在检测…" : "尚未开始检测")
                            .font(.system(size: 14, weight: .medium))
                        Text(diagnostics.isRunning
                             ? "\(diagnostics.finished)/\(diagnostics.total) · \(diagnostics.currentName)"
                             : "点击右上角「开始」逐条检查已导入的书源。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
            } else {
                Section {
                    ForEach(diagnostics.reports) { report in
                        reportRow(report)
                    }
                } header: {
                    Text("检测结果（\(diagnostics.reports.count) 个书源）")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("兼容性检测")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await diagnostics.run(sources: store.sources) }
                } label: {
                    Text(diagnostics.isRunning ? "检测中" : "开始")
                        .font(.system(size: 14, weight: .semibold))
                }
                .disabled(diagnostics.isRunning || store.sources.isEmpty)
            }
        }
    }

    private var summaryCell: some View {
        VStack(alignment: .leading, spacing: 8) {
            if diagnostics.isRunning {
                ProgressView(value: Double(diagnostics.finished),
                             total: Double(max(diagnostics.total, 1)))
                    .tint(accent)
                Text("\(diagnostics.finished)/\(diagnostics.total) · \(diagnostics.currentName)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !diagnostics.reports.isEmpty {
                let total = diagnostics.reports.count
                let full = diagnostics.reports.filter { $0.failCount == 0 && $0.scored >= 6 }.count
                let readable = diagnostics.reports.filter { ($0.stage("content")?.status ?? .fail) == .pass }.count
                HStack(spacing: 16) {
                    metric("\(total)", "书源")
                    metric("\(full)", "全项通过")
                    metric("\(readable)", "可读正文")
                }
            } else {
                Text("书源总数 \(store.sources.count)，已启用 \(store.enabledCount)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func metric(_ value: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func reportRow(_ report: SourceDiagnosticReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if expanded.contains(report.id) { expanded.remove(report.id) }
                else { expanded.insert(report.id) }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(report.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("\(report.passCount)/\(report.scored)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(report.failCount == 0 ? .green : .secondary)
                            .monospacedDigit()
                    }
                    HStack(spacing: 5) {
                        ForEach(BookSourceDiagnostics.StageKey.allCases, id: \.rawValue) { key in
                            let stage = report.stage(key.rawValue)
                            Circle()
                                .fill(color(for: stage?.status))
                                .frame(width: 7, height: 7)
                        }
                        Text(report.exploreKind)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded.contains(report.id) {
                VStack(spacing: 6) {
                    ForEach(report.stages) { stage in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: stage.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(color(for: stage.status))
                                .padding(.top, 1)
                            Text(stage.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(width: 62, alignment: .leading)
                            Text(stage.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                            Spacer(minLength: 0)
                            if stage.milliseconds > 0 {
                                Text("\(stage.milliseconds)ms")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    Text(report.sourceURL)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 3)
    }

    private func color(for status: DiagnosticStage.Status?) -> Color {
        switch status {
        case .pass: return .green
        case .fail: return .red
        case .skip: return Color.secondary.opacity(0.45)
        case .none: return Color.secondary.opacity(0.25)
        }
    }
}
