import Foundation

/// What ModeDock asks of its privileged helper over XPC. Built into both targets.
@objc protocol LidSleepHelping {
    /// Holds lid sleep off for as long as this connection lasts; replies whether macOS took the setting.
    func setLidSleepDisabled(_ disabled: Bool, reply: @escaping @Sendable (Bool) -> Void)
}

enum LidSleepHelperInfo {
    /// The helper's code-signing identifier, set in project.yml.
    static let identifier = "com.matoski.modedock.helper"

    static func requirement(identifier: String, team: String) -> String {
        "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}
