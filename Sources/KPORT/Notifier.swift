import Foundation
import UserNotifications

public enum Notifier {
    private static let authorization: Void = {
        guard Bundle.main.bundleIdentifier != nil else {
            print("KPORT: notifications are unavailable outside an app bundle.")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { print("KPORT notifications: \(error.localizedDescription)") }
        }
    }()

    /// Requests notification authorization once per launch, when bundled.
    public static func setup() { _ = authorization }

    public static func post(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else {
            print("KPORT: \(title) — \(body)")
            return
        }
        setup()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { print("KPORT notifications: \(error.localizedDescription)") }
        }
    }
}
