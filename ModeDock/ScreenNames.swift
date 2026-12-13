import DisplayKit
import Foundation
import ModeDockCore
import SwiftUI

/// Custom screen names, stored as one JSON string so they export with the other settings.
@MainActor
enum ScreenNames {
    static func load() -> [DisplayIdentity: String] {
        let stored = UserDefaults.standard.string(forKey: SettingsKey.screenNames) ?? ""
        let names = (try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8))) ?? [:]
        return names.reduce(into: [:]) { result, entry in
            if let identity = identity(from: entry.key) { result[identity] = entry.value }
        }
    }

    static func set(_ name: String, for identity: DisplayIdentity) {
        var names = load()
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        names[identity] = trimmed.isEmpty ? nil : name
        let encoded = Dictionary(uniqueKeysWithValues: names.map { (key(for: $0.key), $0.value) })
        let data = (try? JSONEncoder().encode(encoded)) ?? Data()
        UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: SettingsKey.screenNames)
    }

    private static func key(for identity: DisplayIdentity) -> String {
        "\(identity.vendor)-\(identity.model)-\(identity.serial)"
    }

    private static func identity(from key: String) -> DisplayIdentity? {
        let parts = key.split(separator: "-").compactMap { UInt32($0) }
        guard parts.count == 3 else { return nil }
        return DisplayIdentity(vendor: parts[0], model: parts[1], serial: parts[2])
    }
}

/// Typed in place, below the screen's card or row.
struct ScreenRenameEditor: View {
    let screen: ScreenController.Screen
    let controller: ScreenController
    let onDone: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField(controller.systemName(of: screen.display), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
            Button("Cancel", action: onDone)
            Button("Save", action: save).keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(10)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            name = controller.customNames[screen.display.identity] ?? ""
            focused = true
        }
    }

    private func save() {
        ScreenNames.set(name, for: screen.display.identity)
        onDone()
    }
}

struct ScreenNameMenu: View {
    let screen: ScreenController.Screen
    let controller: ScreenController
    let onRename: () -> Void

    var body: some View {
        Button("Rename…", action: onRename)
        if controller.customNames[screen.display.identity] != nil {
            Button("Use the Name macOS Gives It") { ScreenNames.set("", for: screen.display.identity) }
        }
    }
}
