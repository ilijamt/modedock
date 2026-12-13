import AppKit
import ModeDockCore
import SwiftUI

/// Quits apps the polite way, so each can still ask about unsaved work.
@MainActor
enum QuitApps {
    /// The app in front, unless that's ModeDock.
    static var frontApp: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        return front?.processIdentifier == getpid() ? nil : front
    }

    static func targets(keepingFront: Bool) -> [NSRunningApplication] {
        let running = NSWorkspace.shared.runningApplications
        let apps = running.map {
            AppQuitter.App(
                pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, isRegular: $0.activationPolicy == .regular)
        }
        let pids = Set(
            AppQuitter.targets(
                apps, ownPID: getpid(), keepingFront: keepingFront ? frontApp?.processIdentifier : nil
            ).map(\.pid))
        return running.filter { pids.contains($0.processIdentifier) }
    }

    static func quit(keepingFront: Bool) {
        Telemetry.shared.record(.quitApps)
        for app in targets(keepingFront: keepingFront) { app.terminate() }
    }
}

/// Inside the panel, since a dialog would need ModeDock to become the active app.
struct QuitAppsConfirmation: View {
    let onDone: () -> Void
    private let front = QuitApps.frontApp

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quit every open app? Apps ask about unsaved changes first.").font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onDone)
                if let name = front?.localizedName {
                    Button("All but \(name)") {
                        QuitApps.quit(keepingFront: true)
                        onDone()
                    }
                }
                Button("Quit All") {
                    QuitApps.quit(keepingFront: false)
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.small)
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
