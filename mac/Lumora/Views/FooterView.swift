// Along the bottom: the tracks, the controls, and the box to type a request in.
import AppKit
import LumoraCore
import LumoraStudio
import SwiftUI

struct FooterView: View {
    let studio: Studio
    let keyboard: Keyboard
    @Environment(\.stage) private var stage

    var body: some View {
        VStack(spacing: 10) {
            SongStripView(studio: studio)
            if studio.trying.isShown {
                TryView(studio: studio, panel: studio.trying)
            } else if !studio.hints.isEmpty {
                HintsView(studio: studio)
            }
            rows
        }
        .animation(.easeOut(duration: 0.2), value: studio.trying.isShown)
    }

    @ViewBuilder private var rows: some View {
        if stage.width >= Self.oneRowWidth {
            // The controls stay in the middle; the tracks and the text box share what's left.
            HStack(alignment: .bottom, spacing: stage.vw(2)) {
                TracksView(studio: studio).frame(maxWidth: .infinity, alignment: .bottomLeading)
                controls.layoutPriority(1)
                entry.frame(maxWidth: entryWidth).frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            VStack(spacing: 10) {
                HStack(alignment: .bottom, spacing: stage.vw(2)) {
                    TracksView(studio: studio).frame(maxWidth: .infinity, alignment: .bottomLeading)
                    entry.frame(width: entryWidth)
                }
                controls
            }
        }
    }

    /// Narrower than this, the controls get a row of their own.
    private static let oneRowWidth = 1200.0

    private var entry: some View { TextEntry(studio: studio, keyboard: keyboard) }
    private var entryWidth: Double { min(stage.vw(30), 420) }

    private var controls: some View {
        HStack(spacing: 8) {
            StatusPill(status: studio.status)
            TapView(studio: studio, button: studio.tapButton)
            Button(studio.lineUp.label) { studio.lineUp.toggle() }
                .buttonStyle(PillButtonStyle())
                .help("If notes reach the line before or after you hear them: play something slow, turn this on, then tap the beat as you hear it with TAP or T, eight times. Do it again after changing headphones.")
            Button { studio.togglePlaying() } label: {
                Image(systemName: studio.isPlaying ? "pause.fill" : "play.fill").frame(minWidth: stage.controlSize * 1.4)
            }
            .buttonStyle(PillButtonStyle())
            .help("Pause or play the music (or press P)")
            .accessibilityLabel(studio.isPlaying ? "Pause" : "Play")
            Button { studio.toggleMicMute() } label: {
                Image(systemName: studio.isMicMuted ? "mic.slash.fill" : "mic.fill").frame(minWidth: stage.controlSize * 1.2)
            }
            .buttonStyle(PillButtonStyle(isOn: studio.isMicMuted))
            .help(studio.isMicMuted ? "Unmute the mic (or press Shift+M)" : "Mute the mic: no commands, no singing (or press Shift+M)")
            .accessibilityLabel("Mute the mic")
            .accessibilityAddTraits(studio.isMicMuted ? .isSelected : [])
            MicMeterView(meter: studio.micMeter)
            Button("SONGS") { studio.songs.open() }
                .buttonStyle(PillButtonStyle())
                .help("Save, load or start a song (or press S)")
        }
    }
}

/// Taps count when the mouse goes down, at the time it did: on release would be late.
private struct TapView: View {
    let studio: Studio
    let button: LumoraStudio.TapButton

    var body: some View {
        Button {} label: {
            HStack(spacing: 7) {
                Text("TAP").bold()
                Text(button.tempo).foregroundStyle(Theme.number).monospacedDigit().frame(minWidth: 34, alignment: .trailing)
                Text("BPM").foregroundStyle(Theme.dim)
                if !button.count.isEmpty { Text(button.count).foregroundStyle(Theme.dim) }
            }
        }
        .buttonStyle(PressStyle { studio.tapTempo(at: NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime) })
        .overlay { Flash(count: button.beats, duration: 0.18) }
        .help("Tap on the beat to set the tempo (or press T)")
        .accessibilityLabel("Tap the tempo, \(button.tempo) BPM")
        .accessibilityAction { studio.tapTempo(at: ProcessInfo.processInfo.systemUptime) }
    }

    private struct PressStyle: ButtonStyle {
        let onPress: () -> Void

        func makeBody(configuration: Configuration) -> some View {
            PillButtonStyle().makeBody(configuration: configuration)
                .onChange(of: configuration.isPressed) { if $1 { onPress() } }
        }
    }
}

/// "You could say": a few sentences that fit the song as it is. A click says one.
private struct HintsView: View {
    let studio: Studio
    @Environment(\.stage) private var stage

    var body: some View {
        let size = stage.clamp(10, 0.8, 14)
        HStack(spacing: 8) {
            Text(studio.pointedName.map { "ABOUT THE \($0.uppercased()), YOU COULD SAY" } ?? "YOU COULD SAY").font(.system(size: size, design: .monospaced)).foregroundStyle(Theme.dim)
            if let name = studio.pointedName {
                Button("let go", action: studio.letGo)
                    .buttonStyle(.plain)
                    .font(.system(size: size, design: .monospaced))
                    .foregroundStyle(Theme.hot)
                    .help("Stop pointing at the \(name)")
            }
            ForEach(studio.hints, id: \.self) { hint in
                Button("“\(hint)”") { studio.submit(hint) }
                    .buttonStyle(.plain)
                    .font(.system(size: size * 1.1))
                    .foregroundStyle(Theme.ink.opacity(0.75))
                    .help("Say this, or click to do it")
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("You could say")
    }
}

/// "Try a few": the versions in a row, the one that's playing lit. A click keeps one, or none.
private struct TryView: View {
    let studio: Studio
    let panel: TryPanel
    @Environment(\.stage) private var stage

    var body: some View {
        HStack(spacing: 8) {
            Text("TRYING \(panel.title.uppercased())")
                .font(.system(size: stage.clamp(10, 0.8, 14), design: .monospaced))
                .foregroundStyle(Theme.dim)
            ForEach(panel.choices) { choice in
                Button("\(choice.id + 1)  \(choice.name)") { studio.keepTried(choice.id) }
                    .buttonStyle(PillButtonStyle(isOn: choice.isPlaying))
                    .help("Keep this one (or say “the \(placeWord(choice.id)) one”)")
                    .accessibilityAddTraits(choice.isPlaying ? .isSelected : [])
            }
            Button("None") { studio.keepNoneTried() }
                .buttonStyle(PillButtonStyle())
                .help("Keep none of them: the song as it was (or say “none of them”)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity.combined(with: .offset(y: 8)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trying \(panel.title)")
    }
}

private struct TracksView: View {
    let studio: Studio

    var body: some View {
        WrappingRow(spacing: 6) {
            ForEach(studio.chips.chips) { chip in
                ChipView(chip: chip, toggle: { studio.toggleTrack(chip.id) }, point: { studio.point(atPart: chip.id) })
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .animation(.easeOut(duration: 0.3), value: studio.chips.chips.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
    }
}

private struct ChipView: View {
    let chip: TrackChip
    let toggle: () -> Void
    let point: () -> Void
    @Environment(\.stage) private var stage
    @State private var hovering = false

    var body: some View {
        let size = stage.clamp(10, 0.8, 14)
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text(chip.id).bold().strikethrough(chip.isMuted)
                Text(chip.instrument).foregroundStyle(Theme.dim)
                ForEach(chip.badges, id: \.self) { Text($0).font(.system(size: size * 0.85, design: .monospaced)).foregroundStyle(Theme.number) }
            }
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.panel, in: .capsule)
            .overlay { Flash(count: chip.hits, duration: 0.25) }
            .overlay { Capsule().strokeBorder(chip.isPointed ? Theme.hot : .white.opacity(hovering ? 0.6 : 0.22), lineWidth: chip.isPointed ? 1.5 : 1) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .opacity(chip.isMuted ? 0.35 : 1)
        .animation(.easeOut(duration: 0.25), value: chip.isMuted)
        .help(chip.isMuted ? "Bring back the \(chip.id)" : "Mute the \(chip.id)")
        .accessibilityLabel("\(chip.id), \(chip.instrument)\(chip.isPointed ? ", pointed at" : "")")
        .accessibilityAddTraits(chip.isMuted ? [] : .isSelected)
        .accessibilityAction(named: chip.isPointed ? "Stop pointing at it" : "Point at it") { point() }
    }
}

/// Lights a capsule up for a moment each time the count goes up.
private struct Flash: View {
    let count: Int
    let duration: Double

    var body: some View {
        Capsule()
            .fill(.white)
            .keyframeAnimator(initialValue: 0.0, trigger: count) { capsule, brightness in
                capsule.opacity(brightness)
            } keyframes: { _ in
                MoveKeyframe(0.5)
                LinearKeyframe(0, duration: duration, timingCurve: .easeOut)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct TextEntry: View {
    let studio: Studio
    let keyboard: Keyboard
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Environment(\.stage) private var stage

    var body: some View {
        TextField("Type a request", text: $text, prompt: Text("…or type a request and press Enter").foregroundStyle(Theme.dim))
            .font(.system(size: stage.clamp(12, 0.95, 16)))
            .focused($isFocused)
            .modifier(EntryBox(isFocused: isFocused))
            .onSubmit {
                studio.submit(text)
                text = ""
                isFocused = true // ready for the next one; Escape gives the keys back
            }
            .onChange(of: keyboard.textEntryRequests) { isFocused = true }
    }
}

/// Rows that wrap, filling up from the bottom left of the footer.
private struct WrappingRow: Layout {
    var spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: Double) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x = 0.0, y = 0.0, rowHeight = 0.0, widest = 0.0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, rowHeight) = (0, y + rowHeight + spacing, 0) }
            origins.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}
