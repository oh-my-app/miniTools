import SwiftUI

struct UsageStatisticsSettingsView: View {
    @ObservedObject var usageStatistics: UsageStatisticsStore
    @State private var confirmsStatisticsClear = false

    var body: some View {
        Section("概览") {
            LabeledContent("最近 7 天") {
                Text("\(usageStatistics.totalCount(recentDays: 7)) 次")
                    .monospacedDigit()
            }
            LabeledContent("最近 30 天") {
                Text("\(usageStatistics.totalCount(recentDays: 30)) 次")
                    .monospacedDigit()
            }
            LabeledContent("累计") {
                Text("\(usageStatistics.totalCount()) 次")
                    .monospacedDigit()
            }
            LabeledContent("开始统计") {
                Text(usageStatistics.startedAt.formatted(
                    Date.FormatStyle(date: .abbreviated, time: .shortened)
                ))
                .foregroundStyle(.secondary)
            }
        }

        ForEach(UsageStatisticsCategory.allCases) { category in
            Section(category.title) {
                let records = usageStatistics.records(in: category)
                if records.isEmpty {
                    Text("暂无使用记录")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(records) { record in
                        LabeledContent {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("近 30 天 \(usageStatistics.count(for: record, recentDays: 30)) 次")
                                    .monospacedDigit()
                                Text("累计 \(record.totalCount) 次")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } label: {
                            SettingsLabel(
                                title: record.title,
                                subtitle: "最近使用：\(record.lastUsedAt.formatted(date: .abbreviated, time: .shortened))"
                            )
                        }
                    }
                }
            }
        }

        Section {
            Button("清除使用统计…", role: .destructive) {
                confirmsStatisticsClear = true
            }
            .disabled(usageStatistics.records.isEmpty)
        } footer: {
            Text("仅保存在这台 Mac 上。只统计成功完成的编码与转换、窗口管理和鼠标跨屏操作，不记录处理内容、窗口标题或文件信息。")
        }
        .alert("清除使用统计？", isPresented: $confirmsStatisticsClear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                usageStatistics.clear()
            }
        } message: {
            Text("此操作只清除本机统计，无法撤销。")
        }
    }
}
