import AppKit
import IOKit.ps
import ModeDockCore
import SwiftUI

/// Starts and ends Keep Awake as the chosen apps, the power adapter and external displays come and go.
@MainActor
final class KeepAwakeTriggerMonitor {
    private let power: PowerController
    private var powerSource: CFRunLoopSource?

    init(power: PowerController) {
        self.power = power
    }

    static var apps: [String] {
        get {
            (UserDefaults.standard.string(forKey: SettingsKey.keepAwakeApps) ?? "").split(separator: ",").map(
                String.init)
        }
        set { UserDefaults.standard.set(newValue.joined(separator: ","), forKey: SettingsKey.keepAwakeApps) }
    }

    /// Power and display triggers only make sense on a Mac that has a battery and a screen of its own.
    static var triggers: KeepAwakeTriggers {
        let defaults = UserDefaults.standard
        return KeepAwakeTriggers(
            apps: Set(apps),
            onPower: LidSleepHelper.hasLid && defaults.bool(forKey: SettingsKey.keepAwakeOnPower),
            externalDisplay: LidSleepHelper.hasLid && defaults.bool(forKey: SettingsKey.keepAwakeExternalDisplay))
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didWakeNotification,
        ] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                let monitor = Unmanaged<KeepAwakeTriggerMonitor>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.update() }
            }, context)?.takeRetainedValue()
        {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
        update()
    }

    func update() {
        let triggers = Self.triggers
        let applies =
            !triggers.isEmpty
            && triggers.applies(
                runningApps: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)),
                onPower: Self.isOnPower, externalDisplays: Self.externalDisplays)
        power.setTriggered(
            applies, keepScreensOn: KeepAwakeSettings.keepScreensOn, lidClosed: KeepAwakeSettings.lidClosed)
    }

    fileprivate static var isOnPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    fileprivate static var externalDisplays: Int {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 0 }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return 0 }
        return displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }
}

/// One line of the "Automatically" part of the Keep Awake menus.
struct KeepAwakeTriggerChoice: Identifiable {
    let id: String
    let title: String
    let isOn: Bool
    let toggle: @MainActor () -> Void
}

extension KeepAwakeTriggerMonitor {
    /// The power and display triggers, the chosen apps, and the app in front if it isn't one of them.
    static func choices() -> [KeepAwakeTriggerChoice] {
        let defaults = UserDefaults.standard
        var choices: [KeepAwakeTriggerChoice] = []
        if LidSleepHelper.hasLid {
            for (key, title) in [
                (SettingsKey.keepAwakeOnPower, String(localized: "On the Power Adapter")),
                (SettingsKey.keepAwakeExternalDisplay, String(localized: "With an External Display")),
            ] {
                let isOn = defaults.bool(forKey: key)
                choices.append(.init(id: key, title: title, isOn: isOn) { defaults.set(!isOn, forKey: key) })
            }
        }
        let apps = Self.apps
        for bundleID in apps {
            choices.append(
                .init(id: bundleID, title: String(localized: "While \(appName(bundleID)) Runs"), isOn: true) {
                    Self.apps.removeAll { $0 == bundleID }
                })
        }
        if let front = QuitApps.frontApp, front.activationPolicy == .regular, let bundleID = front.bundleIdentifier,
            !apps.contains(bundleID)
        {
            choices.append(
                .init(id: bundleID, title: String(localized: "While \(appName(bundleID)) Runs"), isOn: false) {
                    Self.apps.append(bundleID)
                })
        }
        return choices
    }

    /// What's keeping the Mac awake right now, for the status line.
    static var activeReason: String? {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if let app = apps.first(where: running.contains) {
            return String(localized: "On while \(appName(app)) runs")
        }
        let triggers = Self.triggers
        if triggers.onPower, isOnPower { return String(localized: "On while on power") }
        if triggers.externalDisplay, externalDisplays > 0 {
            return String(localized: "On with an external display")
        }
        return nil
    }

    static func appURL(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func appName(_ bundleID: String) -> String {
        appURL(bundleID).map { FileManager.default.displayName(atPath: $0.path).replacing(/\.app$/, with: "") }
            ?? bundleID
    }
}

struct KeepAwakeTriggerSettings: View {
    @AppStorage(SettingsKey.keepAwakeOnPower) private var onPower = false
    @AppStorage(SettingsKey.keepAwakeExternalDisplay) private var externalDisplay = false
    @AppStorage(SettingsKey.keepAwakeApps) private var appList = ""

    private var apps: [String] { appList.split(separator: ",").map(String.init) }

    var body: some View {
        if LidSleepHelper.hasLid {
            Toggle("While on the power adapter", isOn: $onPower)
                .labeledSettingsRow("Turn on automatically:")
            Toggle("While an external display is connected", isOn: $externalDisplay)
        }
        LabeledContent {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(apps, id: \.self) { bundleID in
                    HStack(spacing: 6) {
                        Image(nsImage: Self.icon(bundleID)).resizable().frame(width: 16, height: 16)
                        Text(verbatim: KeepAwakeTriggerMonitor.appName(bundleID))
                        Spacer()
                        Button {
                            KeepAwakeTriggerMonitor.apps.removeAll { $0 == bundleID }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                    .frame(width: 260)
                }
                Button("Add App…", action: addApp)
            }
        } label: {
            if LidSleepHelper.hasLid { Text(verbatim: "") } else { Text("Turn on automatically:") }
        }
        .help("Keep Awake stays on while any of these apps is running.")
        SettingsNote(
            "Keep Awake turns off again once none of these applies. If you turn it off yourself, it stays off until then."
        )
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        KeepAwakeTriggerMonitor.apps = apps + added.filter { !apps.contains($0) }
    }

    private static func icon(_ bundleID: String) -> NSImage {
        KeepAwakeTriggerMonitor.appURL(bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application)
    }
}
