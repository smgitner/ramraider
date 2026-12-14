import Foundation

/// Decides when to notify. Fires when the system enters an alert state (headroom under the
/// threshold, or critical pressure), escalates once from low-headroom to critical, and never
/// posts more than one notification per `debounce` interval. If an alert is held back by the
/// debounce and the condition is still true when the window ends, it fires then.
struct AlertPolicy: Sendable {
    enum Reason: Sendable, Equatable {
        case lowHeadroom(bytes: Int)
        case criticalPressure
    }

    var debounce: TimeInterval
    private(set) var lastAlert: Date?
    private var activeReasonIsCritical: Bool?
    private var pending = false

    init(debounce: TimeInterval = 300) {
        self.debounce = debounce
    }

    mutating func evaluate(headroom: Int, threshold: Int, pressure: PressureLevel, now: Date) -> Reason? {
        let reason: Reason?
        if pressure == .critical {
            reason = .criticalPressure
        } else if headroom < threshold {
            reason = .lowHeadroom(bytes: max(0, headroom))
        } else {
            reason = nil
        }

        guard let reason else {
            activeReasonIsCritical = nil
            pending = false
            return nil
        }

        let isCritical = reason == .criticalPressure
        switch activeReasonIsCritical {
        case nil:
            pending = true                      // newly entered an alert state
        case false? where isCritical:
            pending = true                      // escalated to critical
        default:
            break
        }
        activeReasonIsCritical = (activeReasonIsCritical ?? false) || isCritical

        guard pending else { return nil }
        if let lastAlert, now.timeIntervalSince(lastAlert) < debounce { return nil }
        pending = false
        lastAlert = now
        return reason
    }
}
