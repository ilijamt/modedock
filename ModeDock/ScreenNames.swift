import DisplayKit
import Foundation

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
