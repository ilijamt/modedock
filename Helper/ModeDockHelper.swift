import Foundation
import IOKit
import IOKit.ps

/// Runs as root through launchd: `ModeDockHelper <mach service> <app identifier> <team id>`.
/// Lid sleep stays off only while some ModeDock connection asks for it, so a quit or crashed
/// app gives it back.
@main
enum ModeDockHelper {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 4 else {
            FileHandle.standardError.write(Data("usage: ModeDockHelper <mach service> <app id> <team id>\n".utf8))
            exit(64)
        }
        let lid = LidSleep(requirement: LidSleepHelperInfo.requirement(identifier: arguments[2], team: arguments[3]))

        // launchd sends SIGTERM when the helper is removed in Login Items and at shutdown.
        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler {
            lid.releaseAll(sleepIfClosed: false)
            exit(0)
        }
        terminate.resume()

        let listener = NSXPCListener(machServiceName: arguments[1])
        listener.delegate = lid
        listener.resume()
        withExtendedLifetime((listener, terminate)) { dispatchMain() }
    }
}

final class LidSleep: NSObject, NSXPCListenerDelegate, LidSleepHelping, @unchecked Sendable {
    /// Below this, on battery, lid sleep comes back whatever the app asked for.
    private static let minimumBattery = 10

    private let requirement: String
    private let queue = DispatchQueue(label: "lid-sleep")
    // Touched only on `queue`.
    private var holders = Set<ObjectIdentifier>()
    private var disabled = false
    private var batteryCheck: DispatchSourceTimer?

    init(requirement: String) {
        self.requirement = requirement
        super.init()
        // A crash or power loss can leave it set, so start from macOS's default.
        queue.sync { _ = setSleepDisabled(false) }
        exitWhenIdle()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: LidSleepHelping.self)
        connection.exportedObject = self
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in
            guard let self else { return }
            queue.async {
                self.holders.remove(id)
                self.update()
            }
        }
        connection.resume()
        return true
    }

    func setLidSleepDisabled(_ disabled: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        guard let connection = NSXPCConnection.current() else { return reply(false) }
        let id = ObjectIdentifier(connection)
        queue.async {
            if disabled { self.holders.insert(id) } else { self.holders.remove(id) }
            reply(self.update())
        }
    }

    func releaseAll(sleepIfClosed: Bool) {
        queue.sync {
            holders.removeAll()
            update(sleepIfClosed: sleepIfClosed)
        }
    }

    @discardableResult private func update(sleepIfClosed: Bool = true) -> Bool {
        let wanted = !holders.isEmpty
        guard wanted != disabled else { return true }
        guard setSleepDisabled(wanted) else { return false }
        if wanted {
            startBatteryCheck()
        } else {
            stopBatteryCheck()
            // macOS only decides to sleep as the lid closes, so a lid that's already shut stays
            // awake (with an app that crashed or a timer that ran out) until it's opened again.
            if sleepIfClosed, Self.lidClosedCausesSleep() { _ = Self.pmset("sleepnow") }
            exitWhenIdle()
        }
        return true
    }

    /// launchd starts it again on the next request, so an updated app gets its updated helper.
    private func exitWhenIdle() {
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, holders.isEmpty, !disabled else { return }
            exit(0)
        }
    }

    /// False with an external display in clamshell mode, where the Mac is meant to stay awake.
    private static func lidClosedCausesSleep() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        func flag(_ key: String) -> Bool {
            IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Bool ?? false
        }
        return flag("AppleClamshellState") && flag("AppleClamshellCausesSleep")
    }

    private func setSleepDisabled(_ value: Bool) -> Bool {
        guard Self.pmset("-a", "disablesleep", value ? "1" : "0") else { return false }
        disabled = value
        return true
    }

    private static func pmset(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        return process.terminationStatus == 0
    }

    private func startBatteryCheck() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 60, repeating: 60)
        timer.setEventHandler { [weak self] in
            guard let self, Self.batteryIsLow() else { return }
            holders.removeAll()
            update()
        }
        timer.resume()
        batteryCheck = timer
    }

    private func stopBatteryCheck() {
        batteryCheck?.cancel()
        batteryCheck = nil
    }

    private static func batteryIsLow() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey,
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { return false }
            return current * 100 / maximum <= minimumBattery
        }
    }
}
