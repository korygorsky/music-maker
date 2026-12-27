// The song along the bottom: its sections (or, for one loop, its chords) with a playhead. Click or drag to jump.
import LumoraStudio
import SwiftUI

struct SongStripView: View {
    let studio: Studio
    @Environment(\.stage) private var stage
    /// The bar a drag is over: the jump happens once, when it's let go, so a drag doesn't play a note per bar.
    @State private var draggingOver: Int?

    var body: some View {
        let map = studio.strip.map
        HStack(spacing: 12) {
            GeometryReader { box in
                let perBar = box.size.width / Double(max(1, map.totalBars))
                ZStack(alignment: .topLeading) {
                    PartsRow(map: map, pointed: studio.strip.pointed, perBar: perBar, height: box.size.height)
                    // Only this moves: drawn each frame while the music plays, and not at all while it doesn't.
                    TimelineView(.animation(paused: !studio.isPlaying)) { _ in
                        Playhead(map: map, bar: studio.strip.bar(), perBar: perBar, size: box.size)
                    }
                    if let draggingOver {
                        Capsule().fill(Theme.hot).frame(width: 2, height: box.size.height + 6)
                            .offset(x: Double(draggingOver) * perBar - 1, y: -3)
                    }
                }
                .contentShape(.rect)
                .gesture(scrub(map, width: box.size.width))
            }
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(studio.strip.bar().map(map.clockText(atBar:)) ?? "")
                    .font(.system(size: stage.clamp(10, 0.8, 14), design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.dim)
                    .frame(minWidth: stage.clamp(10, 0.8, 14) * (map.isSong ? 8 : 4.5), alignment: .trailing)
            }
        }
        .frame(height: stage.controlSize * 1.1 + 12)
        .opacity(studio.isPlaying ? 1 : 0.45)
        .help(map.isSong ? "Click or drag to jump to a section" : "Click or drag to jump to a bar of the loop")
        .accessibilityElement()
        .accessibilityLabel(map.isSong ? "Where the song is" : "Where the loop is")
        .accessibilityValue(studio.strip.bar().map(map.placeText(atBar:)) ?? "not playing")
        .accessibilityAdjustableAction { direction in
            guard let bar = studio.strip.bar() else { return }
            studio.scrub(toBar: Int(bar) + (direction == .increment ? 1 : -1))
        }
    }

    private func scrub(_ map: SongMap, width: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                draggingOver = min(map.totalBars - 1, max(0, Int(drag.location.x / max(1, width) * Double(map.totalBars))))
            }
            .onEnded { drag in
                if let draggingOver { studio.scrub(toBar: draggingOver) }
                // A click, not a drag along it, also points at the section clicked.
                if let draggingOver, abs(drag.translation.width) < 4 { studio.point(atBar: draggingOver) }
                draggingOver = nil
            }
    }
}

/// The parts, each as wide as it is long. Redrawn when the song changes, not as it plays.
private struct PartsRow: View {
    let map: SongMap
    var pointed: Int?
    let perBar: Double
    let height: Double
    @Environment(\.stage) private var stage

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(map.parts) { part in
                let isLooped = part.id == map.looping
                let isPointed = map.isSong && part.id == pointed
                let width = max(2, Double(part.bars) * perBar - 2)
                Text(map.isSong ? part.label.uppercased() : part.label)
                    .font(.system(size: stage.clamp(9, 0.72, 13), design: .monospaced))
                    .kerning(map.isSong ? 0.8 : 0)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .opacity(width >= 30 ? 1 : 0)
                    .frame(width: width, height: height, alignment: .leading)
                    .background(isPointed ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(Theme.panel), in: .rect(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(isLooped ? Theme.hot : .white.opacity(isPointed ? 0.9 : 0.22), lineWidth: isLooped || isPointed ? 1.5 : 1)
                    }
                    .clipShape(.rect(cornerRadius: 6))
                    // While one section loops, the others are where the song isn't going.
                    .opacity(map.looping == nil || isLooped ? 1 : 0.4)
                    .offset(x: Double(part.startBar) * perBar)
            }
        }
    }
}

/// The line where the song is, and the part it's in lit up as far as it has played.
private struct Playhead: View {
    let map: SongMap
    let bar: Double?
    let perBar: Double
    let size: CGSize

    var body: some View {
        if let bar {
            let part = map.part(atBar: bar)
            let width = max(2, Double(part.bars) * perBar - 2)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.16))
                    .frame(width: min(width, max(0, (bar - Double(part.startBar)) * perBar)), height: size.height)
                    .offset(x: Double(part.startBar) * perBar)
                RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.6))
                    .frame(width: width, height: size.height)
                    .offset(x: Double(part.startBar) * perBar)
                Capsule().fill(Theme.ink)
                    .frame(width: 2, height: size.height + 6)
                    .offset(x: min(size.width - 2, bar * perBar) - 1, y: -3)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }
}
