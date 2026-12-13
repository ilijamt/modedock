import AppKit
import ModeDockCore
import SwiftUI

/// Blacks out every screen and swallows keyboard input, so screens and keyboard can be wiped.
/// The pointer still works, for the button that ends it.
@MainActor
final class CleaningMode {
    static let shared = CleaningMode()

    /// In case the button can't be reached, it ends by itself.
    static let timeout: Duration = .seconds(300)
    private static let systemDefined: UInt32 = 14

    private(set) var isActive = false
    private var windows: [NSWindow] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var expiry: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?

    func start() {
        guard !isActive else { return }
        isActive = true
        Telemetry.shared.record(.cleaningMode)
        let keyboardBlocked = startTap()
        showWindows(keyboardBlocked: keyboardBlocked)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.showWindows(keyboardBlocked: self.tap != nil)
            }
        }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: Self.timeout)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        expiry?.cancel()
        expiry = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        for window in windows { window.orderOut(nil) }
        windows = []
    }

    private func showWindows(keyboardBlocked: Bool) {
        for window in windows { window.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let window = NSWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.backgroundColor = .black
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.contentView = NSHostingView(
                rootView: CleaningOverlay(
                    keyboardBlocked: keyboardBlocked, showsControls: screen == NSScreen.main,
                    onDone: { [weak self] in self?.stop() }))
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            return window
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Needs Accessibility; without it the screens still go black.
    private func startTap() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let mask =
            CGEventMask(1) << CGEventType.keyDown.rawValue | CGEventMask(1) << CGEventType.keyUp.rawValue
            | CGEventMask(1) << CGEventType.flagsChanged.rawValue | CGEventMask(1) << Self.systemDefined
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let info {
                        let mode = Unmanaged<CleaningMode>.fromOpaque(info).takeUnretainedValue()
                        MainActor.assumeIsolated {
                            if let tap = mode.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                return nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }
}

private struct CleaningOverlay: View {
    let keyboardBlocked: Bool
    let showsControls: Bool
    let onDone: () -> Void
    @State private var holding = false

    var body: some View {
        ZStack {
            Color.black
            if showsControls {
                VStack(spacing: 14) {
                    Text("Cleaning Mode").font(.title2.weight(.semibold))
                    Text(
                        keyboardBlocked
                            ? "The keyboard is off. Hold the button below to finish."
                            : "The keyboard still works: allow ModeDock under Accessibility to turn it off."
                    )
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    Text("Hold to Finish")
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white.opacity(holding ? 0.35 : 0.15), in: Capsule())
                        .onLongPressGesture(minimumDuration: 1) {
                            onDone()
                        } onPressingChanged: { pressing in
                            holding = pressing
                        }
                        .accessibilityAddTraits(.isButton)
                    Text("Ends by itself after 5 minutes.").font(.caption).foregroundStyle(.tertiary)
                }
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .padding(40)
            }
        }
    }
}
