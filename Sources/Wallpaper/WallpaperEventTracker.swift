import Foundation

/// Decides whether a timestamp read from the power log represents a genuinely
/// new "Display is turned on" event.
///
/// The guard is purely event-driven: it is only consulted after an unlock /
/// display-wake / system-wake notification (plus a short debounce), never on a
/// timer. Events at or before `reference` are historical and never trigger —
/// this replaces the old "read `pmset` at startup to establish a baseline"
/// step (which cost ~0.55 s CPU and a 4 MB log read on every launch) and also
/// lets enabling the auto switch simply ignore anything that happened earlier.
struct WallpaperEventTracker {
    private var reference: Date
    private(set) var lastTriggeredEvent: String?

    init(reference: Date = Date()) {
        self.reference = reference
    }

    /// Parser for the "yyyy-MM-dd HH:mm:ss" prefix of pmset log lines.
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.calendar = Calendar(identifier: .gregorian)
        return f
    }()

    static func parse(_ event: String) -> Date? {
        formatter.date(from: event)
    }

    /// Move the reference instant forward (used when the user re-enables auto).
    /// Any event logged before now is treated as already handled.
    mutating func setReference(_ date: Date) {
        reference = date
        lastTriggeredEvent = nil
    }

    /// Returns the event when it is newer than `reference` and differs from the
    /// last triggered one; returns nil for empty/unparseable/old/duplicate data.
    mutating func observe(_ event: String) -> String? {
        guard !event.isEmpty, let date = Self.parse(event) else { return nil }
        guard date > reference else { return nil }
        guard event != lastTriggeredEvent else { return nil }
        lastTriggeredEvent = event
        return event
    }
}

struct WallpaperSnapshot: Equatable {
    var autoEnabled: Bool
    var isRecovering: Bool = false
    var recoveringDetail: String?
    var baselineReady: Bool = false
    var lastRecoveryAt: Date?
    var lastRecoverySucceeded: Bool?
    var lastRecoveryWasManual: Bool = false
    var lastError: String?
    var lastEvent: String?
}
