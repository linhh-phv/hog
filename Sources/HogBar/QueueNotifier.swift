import AppKit
import HogCore
import UserNotifications

/// Tells a person what hog did to a command on its own. What is told, and how often, is up to `QueueDigest`.
@MainActor
final class QueueNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Outside an app bundle (`swift run HogBar`) there is no notification centre: asking for it ends the program.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleIdentifier == nil ? nil : .current()
    private var digest = QueueDigest()
    /// `nil` = not asked, or no answer yet.
    private var allowed: Bool?
    /// One question at a time: while macOS waits for the person's answer, the news waits too.
    private var asking = false
    private var askedAt = Date.distantPast
    /// After a "no" macOS is asked again this often, and only when there is news: the person may have allowed it in System Settings.
    private static let askAgainS = 60.0
    /// Opens the menu.
    var open: () -> Void = {}

    override init() {
        super.init()
        center?.delegate = self
    }

    /// macOS shows its question once and afterwards only says what was answered. Called when commands really go through the queue
    /// or there is something to tell: before that the question makes no sense.
    func prepare(now: Date = Date()) {
        guard allowed != true, !asking, now.timeIntervalSince(askedAt) >= Self.askAgainS || now < askedAt, let center else { return }
        (asking, askedAt) = (true, now)
        center.requestAuthorization(options: [.alert]) { @Sendable [weak self] granted, _ in
            Task { @MainActor in
                self?.allowed = granted
                self?.asking = false
            }
        }
    }

    /// Called at every look at the queue, also without news: what could not be told yet is told later.
    func add(_ news: [QueueNews.Item], _ lang: Lang, now: Date = Date()) {
        digest.add(news, at: now)
        guard let center, let m = digest.due(lang, at: now) else { return }
        guard allowed == true else { return prepare(now: now) }
        digest.posted(at: now)
        let content = UNMutableNotificationContent()
        content.title = m.title
        content.body = m.body
        content.threadIdentifier = "queue"
        // The same identifier takes the place of the older notification.
        center.add(UNNotificationRequest(identifier: m.id, content: content, trigger: nil)) { @Sendable [weak self] error in
            // Switched off in System Settings since: ask macOS again before the next one.
            if error != nil { Task { @MainActor in self?.allowed = nil } }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { open() }
    }
}
