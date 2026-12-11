import Foundation
import Observation
import Sparkle

enum UpdateChannel: String, CaseIterable, Identifiable {
    case stable, beta, nightly
    var id: Self { self }
    var title: String {
        switch self {
        case .stable: String(localized: "Stable")
        case .beta: String(localized: "Beta")
        case .nightly: String(localized: "Nightly")
        }
    }
    /// Stable releases have no Sparkle channel and are always eligible.
    var allowedChannels: Set<String> {
        switch self {
        case .stable: []
        case .beta: ["beta"]
        case .nightly: ["beta", "nightly"]
        }
    }
}

/// Sparkle owns checking, downloads and installation, from one signed appcast; the channel only filters it.
/// Development builds (`BallastUpdatesEnabled` false) never check.
@MainActor @Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    private(set) var channel: UpdateChannel
    private(set) var canCheck = false
    private(set) var automaticallyChecks = false
    private(set) var unavailableReason: String?
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        channel =
            UserDefaults.standard.string(forKey: "updateChannel").flatMap(UpdateChannel.init(rawValue:))
            ?? (info["BallastReleaseChannel"] as? String).flatMap(UpdateChannel.init(rawValue:)) ?? .stable
        if info["BallastUpdatesEnabled"] as? Bool != true {
            unavailableReason = String(localized: "Updates come with the distributed versions of Ballast for Mac.")
        } else if Data(base64Encoded: info["SUPublicEDKey"] as? String ?? "")?.count != 32 {
            unavailableReason = String(localized: "The update configuration is invalid.")
        }
        super.init()
    }

    func start() {
        guard unavailableReason == nil, controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            },
        ]
        do { try updater.start() } catch { unavailableReason = error.localizedDescription }
        refresh()
    }

    func select(_ channel: UpdateChannel) {
        guard controller?.updater.sessionInProgress != true else { return }
        self.channel = channel
        UserDefaults.standard.set(channel.rawValue, forKey: "updateChannel")
        controller?.updater.resetUpdateCycle()
    }

    func check() { if canCheck { controller?.checkForUpdates(nil) } }

    func setAutomaticChecks(_ on: Bool) {
        controller?.updater.automaticallyChecksForUpdates = on
        refresh()
    }

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        MainActor.assumeIsolated { channel.allowedChannels }
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        canCheck = unavailableReason == nil && updater.canCheckForUpdates
        automaticallyChecks = updater.automaticallyChecksForUpdates
    }
}
