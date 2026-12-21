import SwiftUI

/// 设置 › 缓存与记录 › 速度记录 (2.2): how long recent translations took, step
/// by step, so a slow run can be told apart from a slow step.
struct SpeedLogView: View {
    @State private var records: [SpeedRecord] = []
    @State private var confirmClear = false

    var body: some View {
        List {
            if records.isEmpty {
                ContentUnavailableView("还没有记录", systemImage: "gauge.with.dots.needle.33percent",
                    description: Text("用快速、AI、识图或操作按钮翻译一次，这里就会记下每一步用了多久。"))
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
        }
        .listStyle(.insetGrouped)
        .settingsList().navigationTitle("速度记录").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !records.isEmpty {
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
        .onAppear { records = SpeedLog.all() }
        .onReceive(NotificationCenter.default.publisher(for: SpeedLog.changed).receive(on: RunLoop.main)) { _ in
            records = SpeedLog.all()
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
