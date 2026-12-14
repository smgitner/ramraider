import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@Observable
@MainActor
final class AppSettings {
    private enum Key {
        static let safetyBufferGB = "safetyBufferGB"
        static let refreshInterval = "refreshInterval"
        static let alertThresholdGB = "alertThresholdGB"
        static let alertsEnabled = "alertsEnabled"
        static let showPercent = "showPercent"
        static let llmPatterns = "llmPatterns"
    }

    static let defaultSafetyBufferGB = 2.0
    static let defaultRefreshInterval = 2.0
    static let defaultAlertThresholdGB = 3.0

    @ObservationIgnored private let defaults: UserDefaults

    /// Memory held back from the headroom number so it reflects "comfortable", not "zero".
    var safetyBufferGB: Double { didSet { defaults.set(safetyBufferGB, forKey: Key.safetyBufferGB) } }
    /// Seconds between memory samples.
    var refreshInterval: Double { didSet { defaults.set(refreshInterval, forKey: Key.refreshInterval) } }
    var alertThresholdGB: Double { didSet { defaults.set(alertThresholdGB, forKey: Key.alertThresholdGB) } }
    var alertsEnabled: Bool { didSet { defaults.set(alertsEnabled, forKey: Key.alertsEnabled) } }
    var showPercent: Bool { didSet { defaults.set(showPercent, forKey: Key.showPercent) } }
    var llmPatterns: [String] { didSet { defaults.set(llmPatterns, forKey: Key.llmPatterns) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        safetyBufferGB = defaults.object(forKey: Key.safetyBufferGB) as? Double ?? Self.defaultSafetyBufferGB
        refreshInterval = defaults.object(forKey: Key.refreshInterval) as? Double ?? Self.defaultRefreshInterval
        alertThresholdGB = defaults.object(forKey: Key.alertThresholdGB) as? Double ?? Self.defaultAlertThresholdGB
        alertsEnabled = defaults.object(forKey: Key.alertsEnabled) as? Bool ?? true
        showPercent = defaults.object(forKey: Key.showPercent) as? Bool ?? false
        llmPatterns = defaults.stringArray(forKey: Key.llmPatterns) ?? LLMNameMatcher.defaultPatterns
    }

    var safetyBufferBytes: Int { .bytes(gigabytes: safetyBufferGB) }
    var alertThresholdBytes: Int { .bytes(gigabytes: alertThresholdGB) }
    var clampedRefreshInterval: Double { min(max(refreshInterval, 1), 30) }
}
