import Foundation
import Permissions
import UserNotifications

/// Delivers suggestions as notifications while the panel and the palette are closed, with their actions on
/// the notification itself.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Category: String {
        /// Start a timer from when the activity began, or not now.
        case start
        /// A proposed description for the session that just stopped.
        case describe
        /// A finished month to prepare a statement for, on the web.
        case billing
    }

    enum Action: String {
        case primary, dismiss
        /// The notification itself was clicked.
        case open
    }

    /// A notification answered: its identifier and the action taken.
    var answered: (String, Action) -> Void = { _, _ in }
    private let center = UNUserNotificationCenter.current()
    /// Posts and removals run one after the other: a removal never overtakes the post it takes back.
    private var last: Task<Void, Never>?

    override init() {
        super.init()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Category.start.rawValue,
                actions: [
                    UNNotificationAction(identifier: Action.primary.rawValue, title: String(localized: "Start")),
                    UNNotificationAction(identifier: Action.dismiss.rawValue, title: String(localized: "Not now")),
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Category.describe.rawValue,
                actions: [
                    UNNotificationAction(identifier: Action.primary.rawValue, title: String(localized: "Accept")),
                    UNNotificationAction(identifier: Action.dismiss.rawValue, title: String(localized: "Skip")),
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Category.billing.rawValue,
                actions: [
                    UNNotificationAction(identifier: Action.primary.rawValue, title: String(localized: "Prepare")),
                    UNNotificationAction(identifier: Action.dismiss.rawValue, title: String(localized: "Later")),
                ], intentIdentifiers: []),
        ])
    }

    /// Posts or replaces the notification `id`; asks for permission the first time.
    func post(_ id: String, _ category: Category, title: String, body: String) {
        enqueue { [center] in
            if await Permissions.status(.notifications) == .notDetermined {
                await Permissions.request(.notifications)
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category.rawValue
            content.interruptionLevel = .active
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    func remove(_ id: String) {
        enqueue { [center] in
            center.removeDeliveredNotifications(withIdentifiers: [id])
            center.removePendingNotificationRequests(withIdentifiers: [id])
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        last = Task { [last] in
            await last?.value
            await work()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.identifier
        let action = Action(rawValue: response.actionIdentifier) ?? .open
        await MainActor.run { answered(id, action) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
