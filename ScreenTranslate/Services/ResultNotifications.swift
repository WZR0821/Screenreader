import Foundation
import UIKit
import UserNotifications

/// 2.3: the 读屏 shortcut (操作按钮) can show its result as a notification
/// banner instead of a window. A window keeps the shortcut running until it
/// is closed, and with it the “读屏” element in the Dynamic Island; a banner
/// lets the shortcut finish at once, so the island closes and the banner
/// slides away by itself. Pull the banner down (or press it) for the whole
/// translation; tap it to open the result in 读屏.
enum ResultNotifications {
    /// One notification at a time: each new result replaces the last one in
    /// Notification Center instead of piling up.
    static let identifier = "screenreader.action.result"
    static let thread = "screenreader.action"
    static let resultKey = "resultID"
    static let recoveryKey = "recoverySession"
    /// The banner shows a few lines; pressing it shows much more, but a very
    /// long page reads better in the app.
    static let bodyLimit = 1_200

    /// Asks the first time; true when 读屏 may show banners.
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return await canShow()
        case .denied: return false
        case .notDetermined:
            return ((try? await center.requestAuthorization(options: [.alert, .sound])) ?? false) ? await canShow() : false
        @unknown default: return false
        }
    }

    /// A banner would show right now: allowed, banners on, and not held
    /// back for a scheduled summary. Anything less and the result would only
    /// land in Notification Centre, unseen, so the window shows it instead.
    static func canShow() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return false }
        return settings.alertSetting == .enabled && settings.alertStyle != .none
            && settings.scheduledDeliverySetting != .enabled
    }

    /// What the notification says for one result.
    static func content(for result: TranslationResult, saved: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let source = result.sourceLanguages.trimmingCharacters(in: .whitespacesAndNewlines)
        content.title = source.isEmpty || source == result.target ? "译文" : "\(source) → \(result.target)"
        content.body = body(result.translated, more: saved)
        content.threadIdentifier = thread
        content.interruptionLevel = .active
        content.relevanceScore = 1
        if saved { content.userInfo = [resultKey: result.id.uuidString] }
        return content
    }

    /// The translation as notification text: tabs as spaces, no runs of
    /// blank lines, and cut at a line or sentence near the limit.
    static func body(_ text: String, more: Bool) -> String {
        var value = text.replacingOccurrences(of: "\t", with: "  ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while value.contains("\n\n\n") { value = value.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        guard value.count > bodyLimit else { return value.isEmpty ? "（没有译文）" : value }
        var cut = String(value.prefix(bodyLimit))
        if let end = cut.lastIndex(where: { "\n。！？.!?".contains($0) }), cut.distance(from: cut.startIndex, to: end) > bodyLimit * 2 / 3 {
            cut = String(cut[...end])
        }
        return cut.trimmingCharacters(in: .whitespacesAndNewlines) + "…" + (more ? "\n（点开读屏看全文）" : "")
    }

    static func post(_ result: TranslationResult, saved: Bool, image: Data? = nil, ticket: UUID? = nil) async throws {
        let message = content(for: result, saved: saved)
        if result.incomplete {
            let token = try await ReaderSession.presentScreenshot(ticket, result: result, image: image, store: .shared, resultCard: false).id
            message.title = "读屏 · 翻译未完成"
            message.body = "已保留原文。轻点打开读屏，继续翻译。"
            message.userInfo = [recoveryKey: token.uuidString]
        }
        try await post(message, ticket: ticket)
    }

    /// A notice instead of a translation (a language that is not turned on).
    static func post(notice: String, ticket: UUID? = nil) async throws {
        let content = UNMutableNotificationContent()
        content.title = "读屏"
        content.body = notice
        content.threadIdentifier = thread
        try await post(content, ticket: ticket)
    }

    private static func post(_ content: UNMutableNotificationContent, ticket: UUID? = nil) async throws {
        let center = UNUserNotificationCenter.current()
        guard await canShow() else { throw TranslationError.notificationsOff }
        try await ReaderSession.requireScreenshot(ticket)
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }
}

/// Shows 读屏's banners while the app itself is open too, and opens the
/// result when one is tapped.
final class NotificationRouting: NSObject, UNUserNotificationCenterDelegate, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let recovery = response.notification.request.content.userInfo[ResultNotifications.recoveryKey] as? String
        let value = response.notification.request.content.userInfo[ResultNotifications.resultKey] as? String
        let id = value.flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if let recovery {
                if let session = ReaderSession.find(recovery) { AppRouter.shared.openReader(session) }
                else { AppRouter.shared.invalidReaderLink = true }
            } else { AppRouter.shared.openResult(id) }
            completionHandler()
        }
    }
}
