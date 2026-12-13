import CoreGraphics

/// Seconds since the last keyboard, mouse or trackpad event in this login session.
///
/// This reads the system's idle counter. It does not see which keys were pressed or where
/// the mouse went, and it needs no Accessibility or Input Monitoring permission.
nonisolated enum SystemIdleTime {
    static func seconds() -> Double {
        guard let anyEvent = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
    }
}
