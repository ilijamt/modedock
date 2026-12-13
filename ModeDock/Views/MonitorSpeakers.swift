import CoreGraphics
import ModeDockCore
import SwiftUI

/// Mute button and volume slider for a monitor's built-in speakers.
struct SpeakerSlider: View {
    let display: CGDirectDisplayID
    let speakers: MonitorAudioController.Speakers
    @Environment(MonitorAudioController.self) private var audio

    var body: some View {
        HStack(spacing: 6) {
            Button {
                Task { await audio.setMuted(!(speakers.muted ?? false), for: display) }
            } label: {
                Image(systemName: speakers.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .disabled(speakers.muted == nil)
            .help(speakers.muted == true ? "Unmute the monitor's speakers" : "Mute the monitor's speakers")
            Slider(
                value: Binding(
                    get: { speakers.volume },
                    set: { volume in Task { await audio.setVolume(volume, for: display) } }),
                in: 0...1
            ) { editing in
                if !editing { Telemetry.shared.record(.speakerVolume) }
            }
            .accessibilityLabel("Speaker volume")
        }
    }
}

struct SpeakerCard: View {
    let display: CGDirectDisplayID
    let speakers: MonitorAudioController.Speakers

    var body: some View {
        HStack(spacing: 8) {
            Text("Speakers").font(.callout)
            SpeakerSlider(display: display, speakers: speakers).controlSize(.small)
        }
        .padding(10)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
