import SwiftUI

/// 设置 › 缓存与记录 › 速度记录 (2.2): how long recent translations took, step
/// by step, so a slow run can be told apart from a slow step.
struct SpeedLogView: View {
    @State private var records: [SpeedRecord] = []
    @State private var confirmClear = false
    @State private var diagnostics: [TranslationDiagnostic] = []
    @State private var clearDiagnostics = false

    var body: some View {
        List {
            let damaged = SpeedLog.unreadableRecords()
            if damaged.speed || damaged.diagnostics {
                ErrorBanner(message: "部分记录无法读取，已保留原数据。恢复副本或清除对应记录后可继续写入。")
            }
            if records.isEmpty && !damaged.speed {
                ReaderEmptyState(title: "还没有记录", symbol: "gauge.with.dots.needle.33percent", detail: "用快速、AI、识图或操作按钮翻译一次，这里就会记下每一步用了多久。")
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("speedLogEmpty")
            } else {
                Section {
                    ForEach(averages, id: \.route) { average in
                        LabeledContent(average.route) {
                            Text("平均 \(SpeedRecord.format(average.seconds)) · \(average.count) 次")
                                .monospacedDigit()
                        }
                    }
                } header: { Text("平均用时").sectionTitle() }
                Section {
                    ForEach(records) { record in row(record) }
                } header: { Text("最近 \(records.count) 次").sectionTitle() } footer: {
                    Text("从开始识字算到译文可以看。操作按钮那一路不含系统弹出窗口本身的时间。记录只存在本机，最多 40 条。")
                }
            }
            if !diagnostics.isEmpty || damaged.diagnostics {
                Section {
                    ForEach(diagnostics.indices, id: \.self) { index in
                        Text(diagnostics[index].detail).font(.footnote).monospacedDigit()
                    }
                    Button("清除诊断", role: .destructive) { clearDiagnostics = true }
                        .accessibilityIdentifier("clearDiagnostics")
                } header: { Text("翻译诊断").sectionTitle() } footer: {
                    Text("仅在本机保留最近 40 条，不含原文、截图或密钥。补跑按去重后的请求计数。清除诊断保留速度记录和历史译文。")
                }
            }
        }
        .confirmationDialog("仅清除翻译诊断？", isPresented: $clearDiagnostics, titleVisibility: .visible) {
            Button("清除诊断", role: .destructive) { SpeedLog.clearDiagnostics() }
        }
        .listStyle(.insetGrouped)
        .settingsList().navigationTitle("速度记录").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !records.isEmpty || SpeedLog.unreadableRecords().speed {
                Button("清除", role: .destructive) { confirmClear = true }
                    .accessibilityIdentifier("clearSpeedLog")
            }
        }
        .confirmationDialog("清除全部速度记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除记录", role: .destructive) {
                SpeedLog.clear()
                withAnimation(Motion.animation()) { records = [] }
            }
        }
        .onAppear { records = SpeedLog.all(); diagnostics = SpeedLog.diagnostics() }
        .onReceive(NotificationCenter.default.publisher(for: SpeedLog.changed).receive(on: RunLoop.main)) { _ in
            records = SpeedLog.all(); diagnostics = SpeedLog.diagnostics()
        }
        .accessibilityIdentifier("speedLogList")
    }

    private func row(_ record: SpeedRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.route).font(.body)
                Spacer(minLength: 8)
                Text(SpeedRecord.format(record.total)).font(.body.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(record.total <= 2 ? Color.green : (record.total <= 5 ? Color.primary : Color.orange))
            }
            if !record.stages.isEmpty {
                Text(record.stages.map { "\($0.name) \(SpeedRecord.format($0.seconds))" }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(record.date, format: .relative(presentation: .named))
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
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
