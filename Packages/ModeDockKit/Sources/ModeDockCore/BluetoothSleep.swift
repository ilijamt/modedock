import Foundation
import PrivateAPI

@MainActor
public protocol BluetoothPower {
    /// nil when it can't be read.
    func isOn() -> Bool?
    func setOn(_ on: Bool)
}

@MainActor
public struct SystemBluetoothPower: BluetoothPower {
    public init() {}

    public func isOn() -> Bool? {
        PrivateAPI.bluetoothPower.map { $0() == 1 }
    }

    public func setOn(_ on: Bool) {
        PrivateAPI.setBluetoothPower?(on ? 1 : 0)
    }
}

/// Turns Bluetooth off while the Mac sleeps, and back on at wake only if it was turned off here.
@MainActor
public final class BluetoothSleep {
    public var isEnabled = false
    private let power: BluetoothPower
    private let defaults: UserDefaults
    /// Persisted so Bluetooth still comes back if ModeDock quit or crashed while the Mac slept.
    private static let turnedOffKey = "bluetoothTurnedOffForSleep"

    public init(power: BluetoothPower = SystemBluetoothPower(), defaults: UserDefaults = .standard) {
        self.power = power
        self.defaults = defaults
    }

    private var turnedOff: Bool {
        get { defaults.bool(forKey: Self.turnedOffKey) }
        set { defaults.set(newValue, forKey: Self.turnedOffKey) }
    }

    public func willSleep() {
        guard isEnabled, power.isOn() == true else { return }
        Telemetry.shared.record(.bluetoothSleep)
        turnedOff = true
        power.setOn(false)
    }

    /// Also called at launch, for a wake ModeDock didn't see.
    public func didWake() {
        guard turnedOff else { return }
        turnedOff = false
        power.setOn(true)
    }
}
