import CoreGraphics
import DisplayKit
import Foundation
import Observation

@MainActor
@Observable
public final class BrightnessController {
    public struct ScreenBrightness: Equatable, Sendable {
        public var value: Double
        public var backend: BrightnessBackend
        public var autoBrightness: Bool? = nil
        /// Below 0 the hardware stays at its minimum and software dimming takes over.
        public var dimsBelowMinimum = false

        public var minimum: Double {
            if backend == .software { return BrightnessController.softwareMinimum }
            return dimsBelowMinimum ? -BrightnessController.extraDimmingRange : 0
        }

        /// 0...1 across the whole slider, for showing the level.
        public var fraction: Double { (value - minimum) / (1 - minimum) }
    }

    /// Dimming never reaches black, so the screen stays usable.
    public nonisolated static let softwareMinimum = 0.15
    /// How far below 0 the slider goes when dimming past a screen's minimum.
    public nonisolated static let extraDimmingRange = 0.25

    public private(set) var screens: [CGDirectDisplayID: ScreenBrightness] = [:]
    public private(set) var lastError: String? {
        // Only the error kind is counted, never its text.
        didSet { if lastError != nil, lastError != oldValue { Telemetry.shared.record(.errorBrightness) } }
    }

    private let system: BrightnessSystem
    private let ddc: DDCControlling
    /// Longer reduces flicker on monitors that fade their backlight with every change, but the
    /// monitor follows the slider less closely.
    public var ddcWriteInterval: Duration
    /// Lets the slider of a hardware-controlled screen go on past its minimum with software dimming.
    public var dimBelowMinimum = false {
        didSet {
            guard dimBelowMinimum != oldValue else { return }
            for (id, screen) in screens where screen.backend != .software {
                screens[id]?.dimsBelowMinimum = dimBelowMinimum
                if !dimBelowMinimum, screen.value < 0 { set(0, for: id) }
            }
        }
    }
    private var extraDimmed: Set<CGDirectDisplayID> = []
    private var identities: [CGDirectDisplayID: DisplayIdentity] = [:]
    private var pendingDDC: [CGDirectDisplayID: Double] = [:]
    private var ddcWriters: Set<CGDirectDisplayID> = []
    /// Bumped on every user change, so a refresh that was reading in the meantime
    /// doesn't overwrite the slider with an older value.
    private var changes: [CGDirectDisplayID: Int] = [:]

    public init(
        system: BrightnessSystem = CoreBrightnessSystem(),
        ddc: DDCControlling,
        ddcWriteInterval: Duration = .milliseconds(50)
    ) {
        self.system = system
        self.ddc = ddc
        self.ddcWriteInterval = ddcWriteInterval
    }

    public func refresh(displays: [Display]) async {
        let enabled = displays.filter(\.isEnabled)
        let changesAtStart = changes
        identities = Dictionary(uniqueKeysWithValues: enabled.map { ($0.id, $0.identity) })
        var updated: [CGDirectDisplayID: ScreenBrightness] = [:]

        for display in enabled {
            if system.canControl(display.id) {
                var value = system.brightness(of: display.id) ?? screens[display.id]?.value ?? 1
                value = keepingExtraDimming(value, for: display.id)
                updated[display.id] = ScreenBrightness(
                    value: value, backend: .system, autoBrightness: system.autoBrightness(of: display.id),
                    dimsBelowMinimum: dimBelowMinimum)
            } else if pendingDDC[display.id] != nil || ddcWriters.contains(display.id),
                let current = screens[display.id]
            {
                // Mid-drag: the monitor hasn't caught up yet, so keep the slider's value.
                updated[display.id] = current
            } else if !display.isBuiltin,
                let reply = try? await ddc.read(DDCPacket.VCP.brightness, from: display.identity),
                reply.maximum > 0
            {
                updated[display.id] = ScreenBrightness(
                    value: keepingExtraDimming(Double(reply.current) / Double(reply.maximum), for: display.id),
                    backend: .ddc(maximum: reply.maximum), dimsBelowMinimum: dimBelowMinimum)
            } else {
                let value = screens[display.id]?.backend == .software ? screens[display.id]?.value ?? 1 : 1
                updated[display.id] = ScreenBrightness(value: value, backend: .software)
                // macOS resets gamma tables when displays change, so dimming is applied again.
                if value < 1 { system.setSoftwareDimming(value, of: display.id) }
            }
        }
        for (id, count) in changes where changesAtStart[id] != count {
            updated[id] = screens[id] ?? updated[id]
        }
        extraDimmed = extraDimmed.filter { (updated[$0]?.value ?? 0) < 0 }
        screens = updated
    }

    /// The hardware reads 0 while extra dimming is on; the level below it lives only here.
    /// macOS resets gamma tables when displays change, so the dimming is applied again.
    private func keepingExtraDimming(_ hardware: Double, for display: CGDirectDisplayID) -> Double {
        guard dimBelowMinimum, hardware <= 0.001, let value = screens[display]?.value, value < 0 else {
            return hardware
        }
        system.setSoftwareDimming(Self.dimming(for: value), of: display)
        return value
    }

    private static func dimming(for value: Double) -> Double {
        1 + max(value, -extraDimmingRange) / extraDimmingRange * (1 - softwareMinimum)
    }

    /// Cheap enough to call every second while the panel is open.
    public func syncSystemBrightness() {
        for (id, screen) in screens where screen.backend == .system {
            var synced = screen
            if let value = system.brightness(of: id), !(screen.value < 0 && value <= 0.001) { synced.value = value }
            synced.autoBrightness = system.autoBrightness(of: id)
            if synced != screen { screens[id] = synced }
        }
    }

    /// Returns this change's error. DDC writes happen later and report theirs in `lastError`.
    @discardableResult
    public func set(_ value: Double, for display: CGDirectDisplayID) -> String? {
        guard var screen = screens[display] else { return nil }
        screen.value = min(max(value, screen.minimum), 1)
        screens[display] = screen
        changes[display, default: 0] += 1

        let hardware = max(screen.value, 0)
        if screen.backend != .software {
            if screen.value < 0 {
                system.setSoftwareDimming(Self.dimming(for: screen.value), of: display)
                if extraDimmed.insert(display).inserted { Telemetry.shared.record(.dimBelowMinimum) }
            } else if extraDimmed.remove(display) != nil {
                system.setSoftwareDimming(1, of: display)
            }
        }
        switch screen.backend {
        case .system:
            lastError = errorMessage { try system.setBrightness(hardware, of: display) }
            return lastError
        case .ddc(let maximum):
            pendingDDC[display] = hardware
            startDDCWriter(for: display, maximum: maximum)
        case .software:
            system.setSoftwareDimming(screen.value, of: display)
        }
        return nil
    }

    public func setAutoBrightness(_ enabled: Bool, for display: CGDirectDisplayID) {
        guard screens[display]?.autoBrightness != nil else { return }
        lastError = errorMessage {
            try system.setAutoBrightness(enabled, of: display)
            screens[display]?.autoBrightness = system.autoBrightness(of: display)
        }
    }

    /// DDC and built-in levels have no factory value to go back to, so they're left alone.
    public func resetToDefault(for display: CGDirectDisplayID) {
        guard let screen = screens[display] else { return }
        if screen.backend == .software || screen.value < 0 { set(screen.backend == .software ? 1 : 0, for: display) }
        if screen.autoBrightness == false { setAutoBrightness(true, for: display) }
    }

    public func resetSoftwareDimming() {
        system.resetSoftwareDimming()
        extraDimmed.removeAll()
        for (id, screen) in screens where screen.value < 0 {
            screens[id]?.value = 0
        }
        for (id, screen) in screens where screen.backend == .software {
            screens[id]?.value = 1
        }
    }

    /// Each value goes out once while dragging, which keeps the steps the monitor fades through to a
    /// minimum; once the slider stops, the final value is sent again in case the monitor missed it.
    private func startDDCWriter(for display: CGDirectDisplayID, maximum: UInt16) {
        guard !ddcWriters.contains(display), let identity = identities[display] else { return }
        ddcWriters.insert(display)
        Task { [weak self] in
            var unconfirmed: UInt16?
            while let self {
                let raw: UInt16
                if let value = self.pendingDDC.removeValue(forKey: display) {
                    raw = UInt16((value * Double(maximum)).rounded())
                    unconfirmed = raw
                } else if let last = unconfirmed {
                    raw = last
                    unconfirmed = nil
                } else {
                    break
                }
                self.lastError = await errorMessage {
                    try await self.ddc.write(DDCPacket.VCP.brightness, value: raw, to: identity, attempts: 1)
                }
                try? await Task.sleep(for: self.ddcWriteInterval)
            }
            self?.ddcWriters.remove(display)
        }
    }
}
