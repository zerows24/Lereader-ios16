import SwiftUI

/// 高级设置：请求性能（搜索 / 目录 / 正文并发与超时）、章节预缓存、恢复默认。
struct AdvancedSettingsView: View {
    @State private var settings: ReaderPerformanceSettings = ReaderPerformanceStore.shared.settings
    @State private var showResetConfirm = false

    var body: some View {
        List {
            performanceSection
            preloadSection
            resetSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("恢复默认高级设置？", isPresented: $showResetConfirm,
                            titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                ReaderPerformanceStore.shared.resetToDefault()
                settings = ReaderPerformanceStore.shared.settings
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 请求性能

    private var performanceSection: some View {
        Section {
            stepperRow("搜索并发数",
                       value: $settings.searchConcurrency,
                       range: ReaderPerformanceSettings.searchConcurrencyRange,
                       unit: "个")
            timeoutRow("搜索超时",
                       value: $settings.searchTimeout,
                       range: ReaderPerformanceSettings.searchTimeoutRange)

            stepperRow("目录并发数",
                       value: $settings.catalogConcurrency,
                       range: ReaderPerformanceSettings.catalogConcurrencyRange,
                       unit: "个")
            timeoutRow("目录超时",
                       value: $settings.catalogTimeout,
                       range: ReaderPerformanceSettings.catalogTimeoutRange)

            stepperRow("正文并发数",
                       value: $settings.contentConcurrency,
                       range: ReaderPerformanceSettings.contentConcurrencyRange,
                       unit: "个")
            timeoutRow("正文超时",
                       value: $settings.contentTimeout,
                       range: ReaderPerformanceSettings.contentTimeoutRange)
        } header: {
            Text("请求性能")
        }
    }

    // MARK: - 章节预缓存

    private var preloadSection: some View {
        Section {
            Toggle("章节预缓存", isOn: $settings.preloadEnabled)
            if settings.preloadEnabled {
                Picker("预缓存数量", selection: $settings.preloadCount) {
                    ForEach(ReaderPerformanceSettings.preloadCountOptions, id: \.self) { count in
                        Text(count == 0 ? "关闭" : "\(count) 章").tag(count)
                    }
                }
                stepperRow("预缓存并发",
                           value: $settings.preloadConcurrency,
                           range: ReaderPerformanceSettings.preloadConcurrencyRange,
                           unit: "个")
            }
        } header: {
            Text("章节预缓存")
        }
    }

    // MARK: - 恢复默认

    private var resetSection: some View {
        Section {
            Button {
                showResetConfirm = true
            } label: {
                Text("恢复默认设置")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    // MARK: - 行组件

    private func stepperRow(_ title: String,
                            value: Binding<Int>,
                            range: ClosedRange<Int>,
                            unit: String) -> some View {
        Stepper(value: value, in: range) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue) \(unit)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .onChange(of: value.wrappedValue) { _ in save() }
    }

    private func timeoutRow(_ title: String,
                            value: Binding<Int>,
                            range: ClosedRange<Int>) -> some View {
        Stepper(value: value, in: range, step: 5) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue) 秒")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .onChange(of: value.wrappedValue) { _ in save() }
    }

    /// 修改即落盘；并发闸门每次进入都读当前值、网络层每次建请求都读当前超时，改完即生效。
    private func save() {
        ReaderPerformanceStore.shared.settings = settings
    }
}
