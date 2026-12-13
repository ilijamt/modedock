import AppKit
import KeyboardShortcuts
import ModeDockCore
import SwiftUI
import Vision

extension KeyboardShortcuts.Name {
    static let copyText = Self("copyText")
    static let pickColor = Self("pickColor")
}

/// Things in the Screenshots section that read the screen rather than save it.
enum ScreenTool: String, CaseIterable, Identifiable {
    case copyText, pickColor

    var id: String { rawValue }

    var item: PanelItem {
        switch self {
        case .copyText: .copyText
        case .pickColor: .pickColor
        }
    }

    var title: String {
        switch self {
        case .copyText: String(localized: "Copy Text")
        case .pickColor: String(localized: "Pick Color")
        }
    }

    var systemImage: String {
        switch self {
        case .copyText: "text.viewfinder"
        case .pickColor: "eyedropper"
        }
    }

    var help: String {
        switch self {
        case .copyText: String(localized: "Select an area to copy its text, or the contents of a QR code in it.")
        case .pickColor: String(localized: "Click anywhere on screen to copy that color.")
        }
    }

    var shortcut: KeyboardShortcuts.Name {
        switch self {
        case .copyText: .copyText
        case .pickColor: .pickColor
        }
    }

    var needsScreenRecording: Bool { self == .copyText }
}

/// Reads text and QR codes from a picture, offline with Vision.
enum ScreenText {
    enum Found: Equatable {
        case code(String)
        case text(String)
        case nothing
    }

    /// A QR code wins over text: the text around a code is rarely what's wanted.
    static func read(_ file: URL) async -> Found {
        await Task.detached(priority: .userInitiated) {
            guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return .nothing }
            let codes = VNDetectBarcodesRequest()
            codes.symbologies = [.qr]
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            try? VNImageRequestHandler(cgImage: image).perform([codes, text])
            if let payload = codes.results?.compactMap(\.payloadStringValue).first(where: { !$0.isEmpty }) {
                return .code(payload)
            }
            let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.isEmpty ? .nothing : .text(lines.joined(separator: "\n"))
        }.value
    }
}

/// The right-click menu of a tool's tile or row.
struct ScreenToolMenu: View {
    let tool: ScreenTool
    @AppStorage(SettingsKey.colorFormat) private var colorFormat = ColorFormat.hex.rawValue

    var body: some View {
        if tool == .pickColor {
            Picker("Copy As", selection: $colorFormat) {
                ForEach(ColorFormat.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline)
        }
    }
}

extension ScreenshotCoordinator {
    func visibleTools(hidden: Set<PanelItem>) -> [ScreenTool] {
        ScreenTool.allCases.filter { !hidden.contains($0.item) }
    }

    func canUse(_ tool: ScreenTool) -> Bool {
        !tool.needsScreenRecording || canCapture
    }

    func run(_ tool: ScreenTool) {
        switch tool {
        case .copyText: copyText()
        case .pickColor: pickColor()
        }
    }

    func pickColor() {
        if ScreenshotSettings.hidesPanel { closePanel() }
        NSColorSampler().show { [hud] color in
            guard let color = color?.usingColorSpace(.sRGB) else { return }
            Telemetry.shared.record(.captureColor)
            let format =
                UserDefaults.standard.string(forKey: SettingsKey.colorFormat).flatMap(ColorFormat.init) ?? .hex
            let text = format.text(
                red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            hud.show(String(localized: "Copied \(text)"), systemImage: "eyedropper")
        }
    }

    func copyText() {
        if ScreenshotSettings.hidesPanel { closePanel() }
        controller.refreshPermission()
        guard controller.hasPermission else {
            showPermissionNotice()
            return
        }
        Task {
            if ScreenshotSettings.hidesPanel { try? await Task.sleep(for: .milliseconds(300)) }
            guard let file = await controller.captureAreaToRead() else { return }
            defer { try? FileManager.default.removeItem(at: file) }
            Telemetry.shared.record(.captureText)
            let found = await ScreenText.read(file)
            switch found {
            case .code(let value), .text(let value):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            case .nothing:
                break
            }
            hud.show(found.message, systemImage: found.systemImage)
        }
    }
}

extension ScreenText.Found {
    var message: String {
        switch self {
        case .code: String(localized: "Copied the QR code")
        case .text(let text):
            text.count > 60 ? String(localized: "Copied the text") : String(localized: "Copied: \(text)")
        case .nothing: String(localized: "No text found")
        }
    }

    var systemImage: String {
        switch self {
        case .code: "qrcode"
        case .text: "text.viewfinder"
        case .nothing: "text.magnifyingglass"
        }
    }
}
