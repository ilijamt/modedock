import AppKit
import DisplayKit
import IOKit
import ModeDockCore
import ServiceManagement

/// Talks to ModeDockHelper, the root daemon that keeps the Mac awake with the lid closed. macOS
/// asks the user to allow it once, in Login Items; after that it needs no password.
@MainActor
final class LidSleepHelper: LidSleepControl {
    static let shared = LidSleepHelper()

    enum HelperError: Error, LocalizedError {
        case needsApproval, failed

        var errorDescription: String? {
            switch self {
            case .needsApproval:
                String(localized: "Allow ModeDock in System Settings → General → Login Items, then try again.")
            case .failed: String(localized: "macOS didn't keep the Mac awake with the lid closed.")
            }
        }
    }

    /// Desktops have no lid, so the option is hidden there.
    static let hasLid: Bool = {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() != nil
    }()

    // The dev build gets its own daemon, like it gets its own settings. The plist is written by a
    // build phase in project.yml.
    private let label = (Bundle.main.bundleIdentifier ?? "com.matoski.modedock") + ".helper"
    private var service: SMAppService { .daemon(plistName: label + ".plist") }
    private var connection: NSXPCConnection?

    /// Registers the helper, sending the user to Login Items if macOS wants approval first.
    @discardableResult func prepare() -> Bool {
        switch service.status {
        case .enabled: return true
        case .notRegistered, .notFound:
            do {
                try service.register()
            } catch {
                AppLog.app.error("Registering the lid helper failed: \(error)")
            }
        default: break
        }
        guard service.status == .enabled else {
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            return false
        }
        return true
    }

    func setLidSleepDisabled(_ disabled: Bool, completion: @escaping @MainActor ((any Error)?) -> Void) {
        // Nothing to undo if the helper never ran.
        guard disabled || service.status == .enabled else { return completion(nil) }
        guard prepare() else { return completion(HelperError.needsApproval) }
        let proxy =
            helperConnection().remoteObjectProxyWithErrorHandler { error in
                AppLog.app.error("Lid helper connection failed: \(error)")
                Task { @MainActor in completion(HelperError.failed) }
            } as? LidSleepHelping
        guard let proxy else { return completion(HelperError.failed) }
        proxy.setLidSleepDisabled(disabled) { ok in
            Task { @MainActor in completion(ok ? nil : HelperError.failed) }
        }
    }

    private func helperConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(machServiceName: label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: LidSleepHelping.self)
        if let team = Bundle.main.object(forInfoDictionaryKey: "ModeDockTeamID") as? String {
            connection.setCodeSigningRequirement(
                LidSleepHelperInfo.requirement(identifier: LidSleepHelperInfo.identifier, team: team))
        }
        // The helper lets go of the lid when this closes, so a new one starts without a hold.
        connection.invalidationHandler = { [weak self] in
            Task { @MainActor in self?.connection = nil }
        }
        connection.resume()
        self.connection = connection
        return connection
    }
}
