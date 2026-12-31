import Foundation
import IOKit.ps

/// Keeps the Mac from falling asleep by itself while it is plugged in, so an iPhone can reach it at any time.
/// The screen still turns off, and closing the lid still puts the Mac to sleep.
final class StayAwake {
    private(set) var isPluggedIn = true
    /// Nil on a Mac without a battery.
    private(set) var battery: Int?
    private(set) var isHolding = false
    var isWanted = false { didSet { if isWanted != oldValue { update() } } }
    /// Plugged in or out.
    var onChange: () -> Void = {}

    private var token: NSObjectProtocol?
    private var source: CFRunLoopSource?
    private let read: () -> (pluggedIn: Bool, battery: Int?)

    init(read: @escaping () -> (pluggedIn: Bool, battery: Int?) = StayAwake.power) {
        self.read = read
        update()
        let me = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<StayAwake>.fromOpaque(context).takeUnretainedValue().update() }
        }, me)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    isolated deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let token { ProcessInfo.processInfo.endActivity(token) }
    }

    func update() {
        let before = isPluggedIn
        (isPluggedIn, battery) = read()
        let hold = isWanted && isPluggedIn
        if hold, token == nil {
            token = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Bimo can be reached from the iPhone")
        } else if !hold, let token {
            ProcessInfo.processInfo.endActivity(token)
            self.token = nil
        }
        isHolding = token != nil
        if before != isPluggedIn { onChange() }
    }

    nonisolated static func power() -> (pluggedIn: Bool, battery: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (true, nil) }
        let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let level = list.compactMap { (IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any])?[kIOPSCurrentCapacityKey] as? Int }.first
        return (kind != kIOPSBatteryPowerValue, level)
    }
}
