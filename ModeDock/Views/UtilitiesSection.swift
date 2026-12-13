import ModeDockCore
import SwiftUI

struct UtilityToggle: Identifiable {
    let item: PanelItem
    let systemImage: String
    let isOn: Bool
    let set: @MainActor (Bool) -> Void

    var id: PanelItem { item }
    var title: String { item.title }

    @MainActor
    static func visible(_ utilities: UtilitiesController, hidden: Set<PanelItem>) -> [UtilityToggle] {
        let state = utilities.state
        let all: [UtilityToggle?] = [
            state.darkMode.map {
                UtilityToggle(
                    item: .darkMode, systemImage: "circle.lefthalf.filled", isOn: $0, set: utilities.setDarkMode)
            },
            state.nightShift.map {
                UtilityToggle(item: .nightShift, systemImage: "sunset.fill", isOn: $0, set: utilities.setNightShift)
            },
            state.trueTone.map {
                UtilityToggle(item: .trueTone, systemImage: "sun.max.fill", isOn: $0, set: utilities.setTrueTone)
            },
            state.dockAutoHide.map {
                UtilityToggle(
                    item: .dockAutoHide, systemImage: "dock.rectangle", isOn: $0, set: utilities.setDockAutoHide)
            },
            UtilityToggle(
                item: .desktopIcons, systemImage: "square.grid.2x2", isOn: state.desktopIcons,
                set: utilities.setDesktopIcons),
            UtilityToggle(
                item: .hiddenFiles, systemImage: "eye", isOn: state.hiddenFiles, set: utilities.setHiddenFiles),
            UtilityToggle(
                item: .bluetoothSleep, systemImage: "antenna.radiowaves.left.and.right.slash",
                isOn: UserDefaults.standard.bool(forKey: SettingsKey.bluetoothOffDuringSleep),
                set: { on in
                    UserDefaults.standard.set(on, forKey: SettingsKey.bluetoothOffDuringSleep)
                    // Reading it once asks for Bluetooth access now rather than at the next sleep.
                    if on { _ = SystemBluetoothPower().isOn() }
                }),
        ]
        return all.compactMap { $0 }.filter { !hidden.contains($0.item) }
    }

    var help: String {
        switch item {
        case .darkMode: String(localized: "Switch between dark and light appearance.")
        case .nightShift: String(localized: "Warmer colours on every screen.")
        case .trueTone: String(localized: "Match colours to the light around you.")
        case .dockAutoHide: String(localized: "Hide the Dock until the pointer reaches it.")
        case .desktopIcons: String(localized: "Show desktop files. Finder restarts to apply this.")
        case .hiddenFiles: String(localized: "Show hidden files. Finder restarts to apply this.")
        case .bluetoothSleep:
            String(localized: "Turn Bluetooth off while the Mac sleeps, and back on at wake if it was on.")
        default: ""
        }
    }
}

extension UtilitiesController {
    var ejectTitle: String {
        isEjecting
            ? String(localized: "Ejecting…")
            : state.ejectableVolumes > 0
                ? String(localized: "Eject All (\(state.ejectableVolumes))") : String(localized: "Eject All")
    }
}

struct UtilitiesSection: View {
    let utilities: UtilitiesController
    @AppStorage(SettingsKey.hiddenItems) private var hiddenItems = PanelItem.defaultHidden
    @State private var confirmingTrash = false
    @State private var confirmingQuit = false
    /// Read here so the Bluetooth tile updates when it changes.
    @AppStorage(SettingsKey.bluetoothOffDuringSleep) private var bluetoothOffDuringSleep = false

    private var hidden: Set<PanelItem> { PanelItem.hidden(in: hiddenItems) }

    var body: some View {
        VStack(spacing: 8) {
            TileGrid {
                ForEach(UtilityToggle.visible(utilities, hidden: hidden)) { toggle in
                    ActionTile(title: toggle.title, systemImage: toggle.systemImage, isOn: toggle.isOn) {
                        toggle.set(!toggle.isOn)
                    }
                    .tip(verbatim: toggle.help)
                }
                if !hidden.contains(.emptyTrash) {
                    ActionTile(title: String(localized: "Empty Trash…"), systemImage: "trash") {
                        confirmingTrash = true
                    }
                    .tip("Empty the Trash. ModeDock asks first.")
                }
                if !hidden.contains(.ejectDisks) {
                    ActionTile(title: utilities.ejectTitle, systemImage: "eject.fill") {
                        Task { await utilities.ejectAll() }
                    }
                    .disabled(utilities.state.ejectableVolumes == 0 || utilities.isEjecting)
                    .tip("Eject every external disk and disk image.")
                }
                if !hidden.contains(.cleaningMode) {
                    ActionTile(title: String(localized: "Cleaning Mode"), systemImage: "bubbles.and.sparkles") {
                        CleaningMode.shared.start()
                    }
                    .tip("Black out the screens and turn off the keyboard while you clean them.")
                }
                if !hidden.contains(.quitApps) {
                    ActionTile(title: String(localized: "Quit Apps…"), systemImage: "xmark.app") {
                        confirmingQuit = true
                    }
                    .tip("Quit every open app, or all but the one in front. ModeDock asks first.")
                }
            }

            if confirmingTrash {
                TrashConfirmation(utilities: utilities) { confirmingTrash = false }
            }
            if confirmingQuit {
                QuitAppsConfirmation { confirmingQuit = false }
            }
            ErrorLabel(utilities.lastError)
        }
        .onAppear(perform: utilities.refresh)
    }
}

/// Inside the panel, since a dialog would need ModeDock to become the active app.
private struct TrashConfirmation: View {
    let utilities: UtilitiesController
    let onDone: () -> Void

    var body: some View {
        HStack {
            Text("Empty the Trash? This can't be undone.").font(.callout)
            Spacer()
            Button("Cancel", action: onDone)
            Button("Empty") {
                utilities.emptyTrash()
                onDone()
            }
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct RowsUtilitiesSection: View {
    let utilities: UtilitiesController
    @AppStorage(SettingsKey.hiddenItems) private var hiddenItems = PanelItem.defaultHidden
    @State private var confirmingTrash = false
    @State private var confirmingQuit = false
    /// Read here so the Bluetooth tile updates when it changes.
    @AppStorage(SettingsKey.bluetoothOffDuringSleep) private var bluetoothOffDuringSleep = false

    private var hidden: Set<PanelItem> { PanelItem.hidden(in: hiddenItems) }

    var body: some View {
        VStack(spacing: 10) {
            let toggles = UtilityToggle.visible(utilities, hidden: hidden)
            if !toggles.isEmpty {
                RowGroup {
                    ForEach(Array(toggles.enumerated()), id: \.element.id) { index, toggle in
                        if index > 0 { Divider() }
                        Row {
                            Text(toggle.title)
                            Spacer()
                            Toggle(toggle.title, isOn: Binding(get: { toggle.isOn }, set: toggle.set))
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                        .tip(verbatim: toggle.help)
                    }
                }
            }

            if !hidden.contains(.emptyTrash) || !hidden.contains(.ejectDisks) {
                RowGroup {
                    if !hidden.contains(.emptyTrash) {
                        Row {
                            Button("Empty Trash…") { confirmingTrash = true }.buttonStyle(.plain)
                            Spacer()
                        }
                    }
                    if !hidden.contains(.ejectDisks) {
                        if !hidden.contains(.emptyTrash) { Divider() }
                        Row {
                            Button(utilities.ejectTitle) { Task { await utilities.ejectAll() } }
                                .buttonStyle(.plain)
                                .disabled(utilities.state.ejectableVolumes == 0 || utilities.isEjecting)
                            Spacer()
                        }
                    }
                }
            }

            if !hidden.contains(.cleaningMode) {
                RowGroup {
                    Row {
                        Button("Cleaning Mode") { CleaningMode.shared.start() }.buttonStyle(.plain)
                        Spacer()
                    }
                    .tip("Black out the screens and turn off the keyboard while you clean them.")
                }
            }

            if !hidden.contains(.quitApps) {
                RowGroup {
                    Row {
                        Button("Quit Apps…") { confirmingQuit = true }.buttonStyle(.plain)
                        Spacer()
                    }
                    .tip("Quit every open app, or all but the one in front. ModeDock asks first.")
                }
            }

            if confirmingTrash {
                TrashConfirmation(utilities: utilities) { confirmingTrash = false }
            }
            if confirmingQuit {
                QuitAppsConfirmation { confirmingQuit = false }
            }
            ErrorLabel(utilities.lastError)
        }
        .controlSize(.small)
        .onAppear(perform: utilities.refresh)
    }
}
