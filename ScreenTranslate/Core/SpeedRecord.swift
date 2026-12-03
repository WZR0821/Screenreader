import Foundation

/// 速度记录 (2.2): how long each step of one translation took, so the speed
/// on the phone is measured rather than guessed. Kept on the phone only.
struct SpeedRecord: Codable, Equatable, Identifiable, Sendable {
    struct Stage: Codable, Equatable, Sendable {
        var name: String
        var seconds: Double
    }

    var id = UUID()
    var date = Date()
    /// Where it ran: "操作按钮 · 快速", "App · AI", "App · 识图"….
    var route: String
    var stages: [Stage]
    /// From the first step to the result being ready (the system window's own
    /// opening time is not included: the app cannot see it).
    var total: Double

    init(route: String, stages: [(String, Double?)], total: Double, date: Date = Date()) {
        self.route = route
        self.stages = stages.compactMap { name, seconds in
            guard let seconds, seconds.isFinite, seconds >= 0.005 else { return nil }
            return Stage(name: name, seconds: seconds)
        }
        self.total = max(total, 0)
        self.date = date
    }

    /// "识字 0.6 秒 · 系统翻译 0.9 秒 · 共 1.6 秒".
    var summary: String {
        (stages.map { "\($0.name) \(Self.format($0.seconds))" } + ["共 \(Self.format(total))"]).joined(separator: " · ")
    }

    static func format(_ seconds: Double) -> String {
        seconds < 10 ? String(format: "%.1f 秒", seconds) : String(format: "%.0f 秒", seconds)
    }

    /// Newest first, at most `limit`.
    static func adding(_ record: SpeedRecord, to list: [SpeedRecord], limit: Int = 40) -> [SpeedRecord] {
        Array(([record] + list.filter { $0.id != record.id }).prefix(limit))
    }
}
