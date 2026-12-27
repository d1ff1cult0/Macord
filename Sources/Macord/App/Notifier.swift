import AppKit
import UserNotifications

/// Notification banners, the dock badge and replying from a banner.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// The notification centre only exists for apps in a bundle.
    private static let available = Bundle.main.bundleIdentifier != nil

    static var enabled: Bool { get { UserDefaults.standard.object(forKey: "notify") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notify") } }
    static var sound: Bool { get { UserDefaults.standard.object(forKey: "notifySound") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notifySound") } }
    static var preview: Bool { get { UserDefaults.standard.object(forKey: "notifyPreview") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "notifyPreview") } }

    func start() {
        Store.shared.onNotify = { [weak self] m, c in self?.show(m, c) }
        guard Notifier.available, Endpoint.mock == nil else { return }
        let n = UNUserNotificationCenter.current()
        n.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let read = UNNotificationAction(identifier: "read", title: "Mark as Read")
        n.setNotificationCategories([UNNotificationCategory(identifier: "message", actions: [reply, read], intentIdentifiers: [])])
        n.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func updateBadge() {
        let n = Store.shared.totalMentions
        NSApp.dockTile.badgeLabel = n > 0 ? (n > 99 ? "99+" : String(n)) : nil
    }

    private func show(_ m: Message, _ c: Channel) {
        guard Notifier.enabled, Notifier.available, Endpoint.mock == nil else { return }
        let s = Store.shared
        let n = UNMutableNotificationContent()
        let who = s.name(m.author, in: c.guildID)
        n.title = c.type == .dm ? who : c.guildID == 0 ? "\(who) in \(s.title(c))" : "\(who) (#\(c.name))"
        if let g = s.guilds[c.guildID] { n.subtitle = g.name }
        n.body = Notifier.preview ? RowBuilder.preview(m, s, guild: c.guildID) : "New message"
        n.threadIdentifier = String(c.id)
        n.categoryIdentifier = "message"
        n.userInfo = ["channel": String(c.id), "message": String(m.id)]
        if Notifier.sound { n.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: String(m.id), content: n, trigger: nil))
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list, .sound]) }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let info = r.notification.request.content.userInfo
        DispatchQueue.main.async {
            defer { done() }
            guard let id = (info["channel"] as? String).flatMap(UInt64.init), let c = Store.shared.channels[id] else { return }
            switch r.actionIdentifier {
            case "reply": if let t = (r as? UNTextInputNotificationResponse)?.userText, !t.isEmpty { Actions.send(t, to: c); Store.shared.acknowledge(c) }
            case "read": Store.shared.acknowledge(c)
            default: Navigator.shared?.show(); Navigator.shared?.open(c)
            }
        }
    }
}
