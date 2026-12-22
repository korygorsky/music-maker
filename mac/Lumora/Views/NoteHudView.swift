// The live note display while someone sings.
import LumoraStudio
import SwiftUI

struct NoteHudView: View {
    let hud: NoteHud
    @Environment(\.stage) private var stage

    var body: some View {
        let note = hud.display
        let small = stage.clamp(11, 1, 17)
        VStack(spacing: 0) {
            HStack {
                Text("\(Text("03").foregroundStyle(Theme.hot)) / LIVE_NOTE_TRANSCRIPTION")
                Spacer()
                Text("● SUNG_VOCAL // \(hud.phase)").monospacedDigit()
            }
            .kerning(small * 0.06)
            .padding(.bottom, small / 2)
            rule
            HStack(spacing: stage.vw(4)) {
                let letter = stage.clamp(64, 9, 160)
                HStack(alignment: .firstTextBaseline, spacing: letter * 0.05) {
                    Text(note.letter).font(.system(size: letter, weight: .medium))
                    Text(note.octave).font(.system(size: letter * 0.38, weight: .medium)).foregroundStyle(Theme.blue)
                }
                .frame(minWidth: letter * 1.3, alignment: .leading)
                .opacity(hud.isSilent ? 0.35 : 1)
                duration(note)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, stage.vw(1.5))
            .padding(.vertical, stage.vh(2))
            .overlay(alignment: .topLeading) { Corner().padding(.top, 6) }
            .overlay(alignment: .bottomTrailing) { Corner().rotationEffect(.degrees(180)).padding(.bottom, 6) }
            rule
            HStack(spacing: stage.vw(3)) {
                Text("FREQ  \(note.frequency)")
                Text("MIDI  \(note.midi)")
                Text("LEVEL  \(note.level)")
                Spacer(minLength: 0)
                tuning(note)
            }
            .padding(.top, small / 2)
        }
        .font(.system(size: small, design: .monospaced))
        .foregroundStyle(Theme.ink)
        .lineLimit(1)
        .shadow(color: Theme.shadow.opacity(0.5), radius: 6, y: 2)
        .animation(.easeInOut(duration: 0.2), value: hud.isSilent)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live note transcription")
        .accessibilityHidden(!hud.isVisible)
    }

    private var rule: some View { Rectangle().fill(.white.opacity(0.35)).frame(height: 1) }

    private func duration(_ note: NoteHud.Display) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("DURATION")
                .font(.system(size: stage.clamp(10, 0.8, 14), design: .monospaced))
                .foregroundStyle(Theme.dim)
            Text(note.duration)
                .font(.system(size: stage.clamp(28, 3.3, 58), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.blue)
                .opacity(hud.isSilent ? 0.35 : 1)
            Text(note.durationDetail).font(.system(size: stage.clamp(12, 1.1, 19), design: .monospaced))
            Rectangle().fill(.white.opacity(0.35))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.blue).scaleEffect(x: note.held, anchor: .leading)
                }
                .frame(width: min(stage.vw(28), 420), height: 4)
                .padding(.top, 10)
        }
    }

    /// How far off the note: the needle is in the middle when it's in tune.
    private func tuning(_ note: NoteHud.Display) -> some View {
        HStack(spacing: 12) {
            Rectangle().fill(.white.opacity(0.5)).frame(width: 140, height: 1)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.blue).frame(width: 3, height: 13).offset(x: 140 * note.needle)
                }
            Text(note.cents).frame(minWidth: 40, alignment: .trailing)
        }
    }
}

/// The top left corner of the frame around the note.
private struct Corner: View {
    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 14))
            p.addLine(to: .zero)
            p.addLine(to: CGPoint(x: 14, y: 0))
        }
        .stroke(Theme.blue, lineWidth: 1.5)
        .frame(width: 14, height: 14)
    }
}
