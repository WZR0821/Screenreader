import SwiftUI

/// 设置 › 缓存与记录 › 速度记录: SplitCollapsiblePage + LineCard + LineConfirmSheet.
struct SpeedLogView: View {
    @Environment(\.appTheme) private var theme
    @State private var records: [SpeedRecord] = []
    @State private var confirmClear = false
    @State private var diagnostics: [TranslationDiagnostic] = []
    @State private var clearDiagnostics = false

    var body: some View {
        let damaged = SpeedLog.unreadableRecords()
        SplitCollapsiblePage(
            title: "速度记录",
            subtitle: records.isEmpty ? "暂无记录" : "最近 \(records.count) 次",
            preset: .standard,
            backIdentifier: "speedLogBack"
        ) {
            if !records.isEmpty || damaged.speed {
                Button("清除") { confirmClear = true }
                    .buttonStyle(LinePillButtonStyle(onDarkSurface: true, height: 46))
                    .accessibilityIdentifier("clearSpeedLog")
            }
        } content: { bottomInset, _ in
            VStack(alignment: .leading, spacing: 18) {
                if damaged.speed || damaged.diagnostics {
                    ErrorBanner(message: "部分记录无法读取，已保留原数据。恢复副本或清除对应记录后可继续写入。")
                }

                if records.isEmpty && !damaged.speed {
                    ReaderEmptyState(
                        title: "还没有记录",
                        symbol: "gauge.with.dots.needle.33percent",
                        detail: "用快速、AI、识图或操作按钮翻译一次，这里就会记下每一步用了多久。"
                    )
                    .padding(.top, 36)
                    .accessibilityIdentifier("speedLogEmpty")
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "平均用时")
                        LineCard {
                            ForEach(Array(averages.enumerated()), id: \.element.route) { idx, average in
                                LineRowLabel(
                                    title: average.route,
                                    value: "平均 \(SpeedRecord.format(average.seconds)) · \(average.count) 次"
                                )
                                if idx < averages.count - 1 { LineDivider() }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "最近 \(records.count) 次")
                        LineCard {
                            ForEach(Array(records.enumerated()), id: \.element.id) { idx, record in
                                row(record)
                                if idx < records.count - 1 { LineDivider() }
                            }
                        }
                        LineSectionFooter(text: "从开始识字算到译文可以看。操作按钮那一路不含系统弹出窗口本身的时间。记录只存在本机，最多 40 条。")
                    }
                }

                if !diagnostics.isEmpty || damaged.diagnostics {
                    VStack(alignment: .leading, spacing: 8) {
                        LineSectionHeader(title: "翻译诊断")
                        LineCard {
                            ForEach(diagnostics.indices, id: \.self) { index in
                                Text(diagnostics[index].detail)
                                    .scaledFont(size: 14, relativeTo: .footnote, maxSize: 18)
                                    .monospacedDigit()
                                    .foregroundStyle(theme.lowerText)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 12)
                                LineDivider()
                            }
                            Button { clearDiagnostics = true } label: {
                                LineRowLabel(title: "清除诊断", systemImage: "trash", isDestructive: true)
                            }
                            .buttonStyle(LineListRowButtonStyle())
                            .accessibilityIdentifier("clearDiagnostics")
                        }
                        LineSectionFooter(text: "仅在本机保留最近 40 条，不含原文、截图或密钥。清除诊断保留速度记录和历史译文。")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, max(bottomInset, 24) + 24)
            .accessibilityIdentifier("speedLogList")
        }
        .lineConfirmSheet(
            isPresented: $clearDiagnostics,
            title: "仅清除翻译诊断？",
            message: "诊断记录会被删除，速度记录和翻译历史都会保留。",
            cancelTitle: "先不清",
            confirmTitle: "清除诊断",
            isDestructive: true
        ) {
            SpeedLog.clearDiagnostics()
            LineToastCenter.shared.show("已清除翻译诊断", systemImage: "checkmark")
        }
        .lineConfirmSheet(
            isPresented: $confirmClear,
            title: "清除全部速度记录？",
            message: "最近 \(records.count) 条耗时记录会被删除，无法恢复。",
            cancelTitle: "先不清",
            confirmTitle: "清除记录",
            isDestructive: true
        ) {
            SpeedLog.clear()
            withAnimation(Motion.animation()) { records = [] }
            LineToastCenter.shared.show("已清除速度记录", systemImage: "checkmark")
        }
        .onAppear { records = SpeedLog.all(); diagnostics = SpeedLog.diagnostics() }
        .onReceive(NotificationCenter.default.publisher(for: SpeedLog.changed).receive(on: RunLoop.main)) { _ in
            records = SpeedLog.all(); diagnostics = SpeedLog.diagnostics()
        }
    }

    private func row(_ record: SpeedRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.route)
                    .scaledFont(size: 18, relativeTo: .body, maxSize: 23)
                    .foregroundStyle(theme.lowerText)
                Spacer(minLength: 8)
                Text(SpeedRecord.format(record.total))
                    .scaledFont(size: 18, weight: .semibold, relativeTo: .body, maxSize: 23)
                    .monospacedDigit()
                    .foregroundStyle(record.total <= 2 ? theme.lowerAccent : (record.total <= 5 ? theme.lowerText : theme.scanLine))
            }
            if !record.stages.isEmpty {
                Text(record.stages.map { "\($0.name) \(SpeedRecord.format($0.seconds))" }.joined(separator: " · "))
                    .scaledFont(size: 14.5, relativeTo: .footnote, maxSize: 19)
                    .foregroundStyle(theme.lowerSecondary)
                    .monospacedDigit()
            }
            Text(record.date, format: .relative(presentation: .named))
                .scaledFont(size: 13, relativeTo: .caption, maxSize: 17)
                .foregroundStyle(theme.lowerSecondary.opacity(0.75))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: 58, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var averages: [(route: String, seconds: Double, count: Int)] {
        var order: [String] = []
        var totals: [String: (Double, Int)] = [:]
        for record in records {
            if totals[record.route] == nil { order.append(record.route) }
            let current = totals[record.route] ?? (0, 0)
            totals[record.route] = (current.0 + record.total, current.1 + 1)
        }
        return order.map { route in
            let value = totals[route]!
            return (route, value.0 / Double(value.1), value.1)
        }
    }
}
