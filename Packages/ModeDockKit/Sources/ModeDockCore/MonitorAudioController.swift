import CoreGraphics
import DisplayKit
import Observation

/// Volume and mute of a monitor's built-in speakers, over DDC.
@MainActor
@Observable
public final class MonitorAudioController {
    public struct Speakers: Equatable, Sendable {
        /// 0...1
        public var volume: Double
        /// nil when the monitor has no mute control.
        public var muted: Bool?
    }

    public private(set) var screens: [CGDirectDisplayID: Speakers] = [:]
    public private(set) var lastError: String? {
        // Only the error kind is counted, never its text.
        didSet { if lastError != nil, lastError != oldValue { Telemetry.shared.record(.errorSpeakers) } }
    }

    private let ddc: DDCControlling
    private var identities: [CGDirectDisplayID: DisplayIdentity] = [:]
    private var maximums: [DisplayIdentity: UInt16] = [:]
    /// Monitors without speakers fail the read every time; they stop being asked after a few.
    private var failedReads: [DisplayIdentity: Int] = [:]
    static let readAttempts = 3
    private var pendingVolume: [CGDirectDisplayID: Double] = [:]
    private var writing: Set<CGDirectDisplayID> = []

    public init(ddc: DDCControlling) {
        self.ddc = ddc
    }

    public func refresh(displays: [Display]) async {
        var updated: [CGDirectDisplayID: Speakers] = [:]
        for display in displays where display.isEnabled && !display.isBuiltin {
            let identity = display.identity
            identities[display.id] = identity
            guard failedReads[identity, default: 0] < Self.readAttempts else { continue }
            guard let reply = try? await ddc.read(DDCPacket.VCP.audioVolume, from: identity), reply.maximum > 0
            else {
                failedReads[identity, default: 0] += 1
                continue
            }
            failedReads[identity] = nil
            maximums[identity] = reply.maximum
            let mute = try? await ddc.read(DDCPacket.VCP.audioMute, from: identity)
            updated[display.id] = Speakers(
                volume: min(1, Double(reply.current) / Double(reply.maximum)),
                muted: mute.flatMap { [1, 2].contains($0.current) ? $0.current == 1 : nil })
        }
        screens = updated
    }

    /// Writes go out one at a time; values that arrive meanwhile collapse into the latest.
    public func setVolume(_ volume: Double, for display: CGDirectDisplayID) async {
        guard screens[display] != nil else { return }
        screens[display]?.volume = volume
        pendingVolume[display] = volume
        guard !writing.contains(display) else { return }
        writing.insert(display)
        defer { writing.remove(display) }
        while let value = pendingVolume.removeValue(forKey: display) {
            guard let identity = identities[display], let maximum = maximums[identity] else { return }
            lastError = await errorMessage {
                try await ddc.write(
                    DDCPacket.VCP.audioVolume, value: UInt16((value * Double(maximum)).rounded()), to: identity)
            }
        }
    }

    public func setMuted(_ muted: Bool, for display: CGDirectDisplayID) async {
        guard screens[display]?.muted != nil, let identity = identities[display] else { return }
        Telemetry.shared.record(.speakerMute)
        lastError = await errorMessage {
            try await ddc.write(DDCPacket.VCP.audioMute, value: muted ? 1 : 2, to: identity)
        }
        if lastError == nil { screens[display]?.muted = muted }
    }
}
