import ActivityKit
import AppKit
import ApplicationServices
import EventKit
import UserNotifications

/// Where macOS stands on a permission.
public enum PermissionStatus: Sendable, Equatable {
    case granted
    case denied
    /// Never asked: a request shows the system prompt.
    case notDetermined
    /// The app it is about isn't running, so macOS can't say (automation).
    case unknown
}

/// Every permission the sources need, in one place: its status, a request that shows the system prompt, and the
/// pane of System Settings where the user changes their mind.
@MainActor
public enum Permissions {
    public static func status(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notDetermined
        case .automation(let bundleID):
            return await automation(bundleID, ask: false)
        case .calendars:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .notifications:
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
    }

    /// Shows the system prompt when macOS still allows one, else opens the right pane of System Settings.
    @discardableResult
    public static func request(_ permission: Permission) async -> PermissionStatus {
        let current = await status(permission)
        guard current != .granted else { return current }
        if current == .denied {
            openSettings(for: permission)
            return current
        }
        switch permission {
        case .accessibility:
            // macOS shows its prompt once, and it only points at System Settings: go there directly after that.
            // Nothing says when the user flips the switch; the status is read again when the app comes back.
            let asked = "permissions.accessibilityPrompted"
            if UserDefaults.standard.bool(forKey: asked) {
                openSettings(for: permission)
            } else {
                UserDefaults.standard.set(true, forKey: asked)
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        case .automation(let bundleID):
            if current == .unknown, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                // macOS asks only while the target runs: launch it in the background first.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            }
            return await automation(bundleID, ask: true)
        case .calendars:
            _ = try? await EKEventStore().requestFullAccessToEvents()
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
        return await status(permission)
    }

    public static func openSettings(for permission: Permission) {
        let pane =
            switch permission {
            case .accessibility: "com.apple.preference.security?Privacy_Accessibility"
            case .automation: "com.apple.preference.security?Privacy_Automation"
            case .calendars: "com.apple.preference.security?Privacy_Calendars"
            case .notifications:
                "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
            }
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }

    /// Whether a permission applies on this Mac: a browser's only when it is installed. Settings lists only
    /// these, and only these are checked.
    public static func isApplicable(_ permission: Permission) -> Bool {
        guard case .automation(let bundleID) = permission else { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    /// Whether turning a source on asks for it at once. Automation is asked per browser, from Settings: asking
    /// launches the browser.
    public static func asksWhenEnabled(_ permission: Permission) -> Bool {
        if case .automation = permission { return false }
        return true
    }

    /// An app's name as Finder shows it ("Google Chrome"), or its bundle identifier when it isn't installed.
    public static func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            FileManager.default.displayName(atPath: $0.path).replacing(".app", with: "")
        } ?? bundleID
    }

    /// `AEDeterminePermissionToAutomateTarget` blocks while the prompt shows: off the main thread.
    private static func automation(_ bundleID: String, ask: Bool) async -> PermissionStatus {
        await Task.detached {
            var target = AEAddressDesc()
            let data = Array(bundleID.utf8)
            guard AECreateDesc(DescType(typeApplicationBundleID), data, data.count, &target) == noErr else {
                return PermissionStatus.unknown
            }
            defer { AEDisposeDesc(&target) }
            let status = AEDeterminePermissionToAutomateTarget(
                &target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
            switch Int(status) {
            case Int(noErr): return .granted
            case Int(errAEEventNotPermitted): return .denied
            case Int(errAEEventWouldRequireUserConsent): return .notDetermined
            default: return .unknown  // procNotFound: the app isn't running.
            }
        }.value
    }
}
