import DisplayKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import PrivateAPI

public struct BatteryStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case onBattery, charging, charged
        /// For example with Optimized Battery Charging.
        case notCharging
    }

    public var percent: Int
    public var state: State
    public var minutesRemaining: Int?

    public init(percent: Int, state: State, minutesRemaining: Int? = nil) {
        self.percent = percent
        self.state = state
        self.minutesRemaining = minutesRemaining
    }

    /// UPSs and accessories also show up there.
    public init?(description: [String: Any]) {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            description[kIOPSIsPresentKey] as? Bool ?? true,
            let current = description[kIOPSCurrentCapacityKey] as? Int,
            let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
        else { return nil }
        percent = min(100, current * 100 / maximum)

        let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let charging = description[kIOPSIsChargingKey] as? Bool ?? false
        let charged = description[kIOPSIsChargedKey] as? Bool ?? false
        let minutes: Int?
        switch (onAC, charging) {
        case (false, _):
            state = .onBattery
            minutes = description[kIOPSTimeToEmptyKey] as? Int
        case (true, true):
            state = .charging
            minutes = description[kIOPSTimeToFullChargeKey] as? Int
        default:
            state = charged || percent >= 100 ? .charged : .notCharging
            minutes = nil
        }
        // -1 means macOS is still calculating.
        minutesRemaining = minutes.flatMap { $0 > 0 ? $0 : nil }
    }
}

@MainActor
public protocol PowerSystem {
    func preventSleep(keepScreensOn: Bool, reason: String) -> UInt32?
    func allowSleep(_ assertion: UInt32)
    func sleep() throws
    func lockScreen() throws
    func battery() -> BatteryStatus?
}

@MainActor
public struct IOKitPowerSystem: PowerSystem {
    public init() {}

    public func preventSleep(keepScreensOn: Bool, reason: String) -> UInt32? {
        let type = keepScreensOn ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    public func allowSleep(_ assertion: UInt32) {
        IOPMAssertionRelease(assertion)
    }

    public func sleep() throws {
        guard try PMSet.run("sleepnow") else { throw PowerError.commandFailed }
    }

    public func lockScreen() throws {
        guard let lock = PrivateAPI.lockScreen else { throw PowerError.unsupported }
        guard lock() == 0 else { throw PowerError.commandFailed }
    }

    public func battery() -> BatteryStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any],
                let status = BatteryStatus(description: description)
            {
                return status
            }
        }
        return nil
    }
}

/// Keeps the Mac awake with the lid closed. That takes root, so the app provides it through a helper.
@MainActor
public protocol LidSleepControl: AnyObject {
    /// Calls back with nil once macOS has the setting.
    func setLidSleepDisabled(_ disabled: Bool, completion: @escaping @MainActor ((any Error)?) -> Void)
}

/// What starts Keep Awake on its own. It runs while any of these applies.
public struct KeepAwakeTriggers: Equatable, Sendable {
    public var apps: Set<String>
    public var onPower: Bool
    public var externalDisplay: Bool

    public init(apps: Set<String> = [], onPower: Bool = false, externalDisplay: Bool = false) {
        self.apps = apps
        self.onPower = onPower
        self.externalDisplay = externalDisplay
    }

    public var isEmpty: Bool { apps.isEmpty && !onPower && !externalDisplay }

    public func applies(runningApps: Set<String>, onPower: Bool, externalDisplays: Int) -> Bool {
        !apps.isDisjoint(with: runningApps) || (self.onPower && onPower) || (externalDisplay && externalDisplays > 0)
    }
}

public enum PowerError: Error, LocalizedError {
    case unsupported, commandFailed, assertionRefused

    public var errorDescription: String? {
        switch self {
        case .unsupported: String(localized: "This isn't supported on this version of macOS.", bundle: .module)
        case .commandFailed: String(localized: "macOS didn't carry out the request.", bundle: .module)
        case .assertionRefused: String(localized: "macOS refused to keep the Mac awake.", bundle: .module)
        }
    }
}

@MainActor
@Observable
public final class PowerController {
    public static let presets: [Int?] = [nil, 15, 30, 60, 120, 240, 480]

    public static func title(minutes: Int?) -> String {
        guard let minutes else { return String(localized: "Until turned off", bundle: .module) }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        switch (hours, rest) {
        case (0, _): return String(localized: "\(rest) minutes", bundle: .module)
        case (_, 0): return String(localized: "\(hours) hours", bundle: .module)
        default: return String(localized: "\(hours) h \(rest) min", bundle: .module)
        }
    }

    /// Accepts "90" (minutes), "45m", "2h", "1h30", "1h 30m", "1:30" or "1.5h".
    public static func minutes(from text: String) -> Int? {
        let text = text.lowercased().replacingOccurrences(of: " ", with: "")
        guard !text.isEmpty else { return nil }
        let total: Double?
        if let match = text.wholeMatch(of: /(\d+):(\d{1,2})/) {
            total = Double(match.1).flatMap { hours in Double(match.2).map { hours * 60 + $0 } }
        } else if let match = text.wholeMatch(
            of: /(?:(\d+(?:[.,]\d+)?)h(?:ours?|rs?)?)?(?:(\d+)m(?:in(?:utes?|s)?)?)?/),
            match.1 != nil || match.2 != nil
        {
            let hours = match.1.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 0
            let minutes = match.2.flatMap { Double($0) } ?? 0
            total = hours * 60 + minutes
        } else if let match = text.wholeMatch(of: /(\d+)h(\d+)/) {
            total = Double(match.1).flatMap { hours in Double(match.2).map { hours * 60 + $0 } }
        } else {
            total = Double(text)
        }
        guard let total, total >= 1, total <= 7 * 24 * 60 else { return nil }
        return Int(total.rounded())
    }

    public static func minutes(until time: Date, from now: Date = Date(), calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let next =
            calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(24 * 3600)
        return max(1, Int((next.timeIntervalSince(now) / 60).rounded(.up)))
    }

    public struct KeepAwake: Equatable, Sendable {
        public var minutes: Int?
        public var endsAt: Date?
        /// Started by a trigger, so it ends when the trigger no longer applies.
        public var automatic = false
    }

    public private(set) var keepAwake: KeepAwake?
    public private(set) var battery: BatteryStatus?
    public private(set) var lastError: String?
    /// Whether Keep Awake is also holding off sleep when the lid closes.
    public private(set) var isHoldingLid = false
    public var lidSleep: LidSleepControl?

    private let system: PowerSystem
    private var assertion: UInt32?
    private var expiry: Task<Void, Never>?
    private var triggered = false
    /// Turned off by hand while a trigger applied: stays off until the trigger stops applying.
    private var triggerPaused = false
    private var triggerOptions = (keepScreensOn: true, lidClosed: false)

    public init(system: PowerSystem = IOKitPowerSystem()) {
        self.system = system
    }

    public var isKeepingAwake: Bool { keepAwake != nil }

    public func startKeepAwake(minutes: Int?, keepScreensOn: Bool, lidClosed: Bool = false) {
        Telemetry.shared.record(.keepAwake)
        start(minutes: minutes, keepScreensOn: keepScreensOn, lidClosed: lidClosed, automatic: false)
    }

    /// A manual session is never ended here.
    public func setTriggered(_ applies: Bool, keepScreensOn: Bool, lidClosed: Bool) {
        triggered = applies
        triggerOptions = (keepScreensOn, lidClosed)
        if !applies {
            triggerPaused = false
            if keepAwake?.automatic == true { stop() }
        } else if !triggerPaused, !isKeepingAwake {
            Telemetry.shared.record(.keepAwakeAutomatic)
            start(minutes: nil, keepScreensOn: keepScreensOn, lidClosed: lidClosed, automatic: true)
        }
    }

    private func start(minutes: Int?, keepScreensOn: Bool, lidClosed: Bool, automatic: Bool) {
        // Not stopKeepAwake(): letting go of the lid only to take it again would ask the helper twice.
        endSession()
        guard let id = preventSleep(keepScreensOn: keepScreensOn) else {
            setHoldingLid(false)
            return
        }
        assertion = id
        lastError = nil
        let minutes = minutes.flatMap { $0 > 0 ? $0 : nil }
        let endsAt = minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) }
        keepAwake = KeepAwake(minutes: minutes, endsAt: endsAt, automatic: automatic)
        if let minutes {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled, let self else { return }
                stop()
                resumeTrigger()
            }
        }
        setHoldingLid(lidClosed)
    }

    public func setLidClosed(_ lidClosed: Bool) {
        guard isKeepingAwake else { return }
        setHoldingLid(lidClosed)
    }

    public func setKeepScreensOn(_ keepScreensOn: Bool) {
        guard let old = assertion else { return }
        guard let id = preventSleep(keepScreensOn: keepScreensOn) else { return }
        // The new assertion is in place before the old one goes, so there's no gap to fall asleep in.
        assertion = id
        system.allowSleep(old)
    }

    /// Turning it off by hand also holds off a trigger that applies until it stops applying.
    public func stopKeepAwake() {
        if triggered { triggerPaused = true }
        stop()
    }

    /// The Mac is going to sleep anyway. A trigger that still applies starts it again with `resumeTrigger()`.
    public func endForSleep() {
        stop()
    }

    public func resumeTrigger() {
        guard triggered, !triggerPaused, !isKeepingAwake else { return }
        start(
            minutes: nil, keepScreensOn: triggerOptions.keepScreensOn, lidClosed: triggerOptions.lidClosed,
            automatic: true)
    }

    private func stop() {
        endSession()
        setHoldingLid(false)
    }

    private func endSession() {
        expiry?.cancel()
        expiry = nil
        if let assertion { system.allowSleep(assertion) }
        assertion = nil
        keepAwake = nil
    }

    /// Keep Awake only holds off idle sleep, so it doesn't block this.
    /// With the lid held the Mac can't sleep at all, so that goes first.
    public func sleep() {
        Telemetry.shared.record(.macSleep)
        setHoldingLid(false) { [weak self] in
            guard let self else { return }
            lastError = errorMessage { try system.sleep() }
        }
    }

    public func lockScreen() {
        Telemetry.shared.record(.screenLock)
        lastError = errorMessage { try system.lockScreen() }
    }

    public func refreshBattery() {
        battery = system.battery()
    }

    private func setHoldingLid(_ hold: Bool, then done: (@MainActor () -> Void)? = nil) {
        guard let lidSleep, hold != isHoldingLid else {
            done?()
            return
        }
        isHoldingLid = hold
        lidSleep.setLidSleepDisabled(hold) { [weak self] error in
            if let error, let self {
                lastError = error.localizedDescription
                // Only a failed hold changes the state: a failed release still leaves nothing to undo here.
                if hold, isHoldingLid { isHoldingLid = false }
            }
            done?()
        }
    }

    private func preventSleep(keepScreensOn: Bool) -> UInt32? {
        let id = system.preventSleep(keepScreensOn: keepScreensOn, reason: "Keep Awake in ModeDock")
        if id == nil { lastError = PowerError.assertionRefused.localizedDescription }
        return id
    }
}
