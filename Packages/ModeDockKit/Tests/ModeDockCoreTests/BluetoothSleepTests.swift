import Foundation
import Testing

@testable import ModeDockCore

@MainActor
private final class FakeBluetooth: BluetoothPower {
    var on: Bool?
    private(set) var sets: [Bool] = []

    init(on: Bool?) { self.on = on }

    func isOn() -> Bool? { on }
    func setOn(_ on: Bool) {
        sets.append(on)
        self.on = on
    }
}

@MainActor
struct BluetoothSleepTests {
    private func defaults() -> UserDefaults {
        let name = "BluetoothSleepTests-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    @Test func turnsOffAtSleepAndBackOnAtWake() {
        let bluetooth = FakeBluetooth(on: true)
        let sleep = BluetoothSleep(power: bluetooth, defaults: defaults())
        sleep.isEnabled = true
        sleep.willSleep()
        sleep.didWake()
        #expect(bluetooth.sets == [false, true])
    }

    @Test func leavesBluetoothThatWasAlreadyOff() {
        let bluetooth = FakeBluetooth(on: false)
        let sleep = BluetoothSleep(power: bluetooth, defaults: defaults())
        sleep.isEnabled = true
        sleep.willSleep()
        sleep.didWake()
        #expect(bluetooth.sets.isEmpty)
    }

    @Test func doesNothingWhenDisabled() {
        let bluetooth = FakeBluetooth(on: true)
        let sleep = BluetoothSleep(power: bluetooth, defaults: defaults())
        sleep.willSleep()
        #expect(bluetooth.sets.isEmpty)
    }

    @Test func restoresAfterARestartDuringSleep() {
        let store = defaults()
        let bluetooth = FakeBluetooth(on: true)
        let before = BluetoothSleep(power: bluetooth, defaults: store)
        before.isEnabled = true
        before.willSleep()
        // Turning the option off before waking still brings Bluetooth back.
        BluetoothSleep(power: bluetooth, defaults: store).didWake()
        #expect(bluetooth.sets == [false, true])
    }
}
