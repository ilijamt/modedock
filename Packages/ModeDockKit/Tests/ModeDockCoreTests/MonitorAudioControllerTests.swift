import CoreGraphics
import DisplayKit
import Testing

@testable import ModeDockCore

private actor FakeAudioDDC: DDCControlling {
    var values: [UInt8: DDCPacket.Reply]
    private(set) var reads = 0
    private(set) var writes: [(UInt8, UInt16)] = []

    init(values: [UInt8: DDCPacket.Reply]) { self.values = values }

    func refresh() {}

    func read(_ code: UInt8, from display: DisplayIdentity) throws -> DDCPacket.Reply {
        reads += 1
        guard let reply = values[code] else { throw DDCError.badReply }
        return reply
    }

    func write(_ code: UInt8, value: UInt16, to display: DisplayIdentity, attempts: Int) throws {
        writes.append((code, value))
    }

    func capabilities(of display: DisplayIdentity) throws -> String { "" }
}

private let monitor = Display(
    id: 5, identity: DisplayIdentity(vendor: 1, model: 2, serial: 3), name: "Monitor", isBuiltin: false,
    isEnabled: true)

@MainActor
struct MonitorAudioControllerTests {
    @Test func readsVolumeAndMute() async throws {
        let ddc = FakeAudioDDC(values: [
            DDCPacket.VCP.audioVolume: .init(current: 25, maximum: 100),
            DDCPacket.VCP.audioMute: .init(current: 1, maximum: 2),
        ])
        let controller = MonitorAudioController(ddc: ddc)
        await controller.refresh(displays: [monitor])
        #expect(controller.screens[5] == .init(volume: 0.25, muted: true))

        await controller.setVolume(0.5, for: 5)
        await controller.setMuted(false, for: 5)
        let writes = await ddc.writes
        #expect(writes.map(\.0) == [DDCPacket.VCP.audioVolume, DDCPacket.VCP.audioMute])
        #expect(writes.map(\.1) == [50, 2])
        #expect(controller.screens[5] == .init(volume: 0.5, muted: false))
    }

    @Test func monitorWithoutSpeakersStopsBeingAsked() async {
        let ddc = FakeAudioDDC(values: [:])
        let controller = MonitorAudioController(ddc: ddc)
        for _ in 0..<5 { await controller.refresh(displays: [monitor]) }
        #expect(controller.screens.isEmpty)
        #expect(await ddc.reads == MonitorAudioController.readAttempts)
    }

    @Test func noMuteControlLeavesMuteUnset() async {
        let ddc = FakeAudioDDC(values: [DDCPacket.VCP.audioVolume: .init(current: 0, maximum: 100)])
        let controller = MonitorAudioController(ddc: ddc)
        await controller.refresh(displays: [monitor])
        #expect(controller.screens[5]?.muted == nil)
    }
}
