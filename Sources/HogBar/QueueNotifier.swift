import AppKit
import HogCore
import UserNotifications

/// Tells a person what hog did to a command on its own. At most one banner every ten seconds, for everything since the last one.
@MainActor
final class QueueNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Outside an app bundle (`swift run HogBar`) there is no notification centre: asking for it ends the program.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleIdentifier == nil ? nil : .current()
    private var pending: [QueueNews.Item] = []
    private var lastPost = Date.distantPast
    private var asked = false
    static let quietS = 10.0
    /// Opens the menu.
    var open: () -> Void = {}

    override init() {
        super.init()
        center?.delegate = self
    }

    /// macOS asks the person once. Only when commands really go through the queue: before that the question makes no sense.
    func prepare() {
        guard !asked, let center else { return }
        asked = true
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    func add(_ news: [QueueNews.Item], _ lang: Lang, now: Date = Date()) {
        pending += news
        guard !pending.isEmpty, now.timeIntervalSince(lastPost) >= Self.quietS || now < lastPost, let m = QueueNews.message(pending, lang) else { return }
        (pending, lastPost) = ([], now)
        let content = UNMutableNotificationContent()
        content.title = m.title
        content.body = m.body
        content.threadIdentifier = "queue"
        center?.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { open() }
    }
}
