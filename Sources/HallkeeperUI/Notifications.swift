import HallkeeperCore
import UserNotifications

/// macOS's own notifications. macOS asks Raafay for permission at the first one, and without it nothing shows:
/// the line in the menu says the same.
@MainActor public final class MacNotifications: NSObject, Notifier, UNUserNotificationCenterDelegate {
    public override init() { super.init() }

    public func notify(_ title: String, _ text: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title; content.body = text
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
    /// Also while Hallkeeper itself is in front.
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
}
