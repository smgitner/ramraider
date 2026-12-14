import Foundation
import os
import UserNotifications

/// Posts banner notifications. A menu bar app counts as "frontmost" while its popover is open,
/// so the delegate asks for banners even in the foreground.
@MainActor
final class AlertManager: NSObject {
    private let log = Logger(subsystem: "app.ramraider.RamRaider", category: "alerts")
    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        center.delegate = self
    }

    func requestAuthorizationIfNeeded() {
        let log = self.log
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                log.error("Notification authorization failed: \(error.localizedDescription)")
            } else if !granted {
                log.notice("Notifications not allowed by the user")
            }
        }
    }

    func post(_ reason: AlertPolicy.Reason) {
        let content = UNMutableNotificationContent()
        switch reason {
        case .lowHeadroom(let bytes):
            content.title = "Memory headroom is low"
            content.body = "Only \(ByteFormat.gigabytes(bytes)) left for apps before macOS starts compressing and swapping heavily. Consider unloading a model."
        case .criticalPressure:
            content.title = "Memory pressure is critical"
            content.body = "macOS is compressing and swapping memory. Unload a local model or quit large apps to recover."
        }
        content.sound = .default

        let request = UNNotificationRequest(identifier: "ramraider.memory", content: content, trigger: nil)
        let log = self.log
        center.add(request) { error in
            if let error { log.error("Failed to post notification: \(error.localizedDescription)") }
        }
    }
}

extension AlertManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
