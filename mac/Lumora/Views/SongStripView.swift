// The song along the bottom: its sections (or, for one loop, its chords) with a playhead. Click or drag to jump.
import LumoraStudio
import SwiftUI

struct SongStripView: View {
    let studio: Studio
    @Environment(\.stage) private var stage
    /// The bar the drag last jumped to, so a drag jumps once per bar.
    @State private var draggedTo: Int?

    var body: some View {
        let map = studio.strip.map
        // The playhead moves all the time: drawn each frame while the music plays, and not at all while it doesn't.
        TimelineView(.animation(paused: !studio.isPlaying)) { _ in
            let bar = studio.strip.bar()
            HStack(spacing: 12) {
                GeometryReader { box in
                    track(map, bar: bar, width: box.size.width, height: box.size.height)
                        .contentShape(.rect)
                        .gesture(scrub(map, width: box.size.width))
                }
                Text(bar.map(map.clockText(atBar:)) ?? "")
                    .font(.system(size: stage.clamp(10, 0.8, 14), design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Theme.dim)
                    .frame(minWidth: stage.clamp(10, 0.8, 14) * (map.isSong ? 8 : 4.5), alignment: .trailing)
            }
            .frame(height: stage.controlSize * 1.1 + 12)
            .opacity(bar == nil ? 0.45 : 1)
            .accessibilityElement()
            .accessibilityLabel(map.isSong ? "Where the song is" : "Where the loop is")
            .accessibilityValue(bar.map(map.placeText(atBar:)) ?? "not playing")
            .accessibilityAdjustableAction { direction in
                guard let bar else { return }
                studio.scrub(toBar: Int(bar) + (direction == .increment ? 1 : -1))
            }
        }
        .help(map.isSong ? "Click or drag to jump to a section" : "Click or drag to jump to a bar of the loop")
    }

    private func track(_ map: SongMap, bar: Double?, width: Double, height: Double) -> some View {
        let perBar = width / Double(max(1, map.totalBars))
        let current = bar.map { map.part(atBar: $0).id }
        return ZStack(alignment: .topLeading) {
            ForEach(map.parts) { part in
                let isCurrent = part.id == current
                let isLooped = part.id == map.looping
                let partWidth = max(2, Double(part.bars) * perBar - 2)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.panel)
                    // What's been played of the part the song is in.
                    if isCurrent, let bar {
                        RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.16))
                            .frame(width: min(partWidth, max(0, (bar - Double(part.startBar)) * perBar)))
                    }
                    Text(map.isSong ? part.label.uppercased() : part.label)
                        .font(.system(size: stage.clamp(9, 0.72, 13), weight: isCurrent ? .bold : .regular, design: .monospaced))
                        .kerning(map.isSong ? 0.8 : 0)
                        .foregroundStyle(isCurrent ? Theme.ink : Theme.dim)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .opacity(partWidth >= 30 ? 1 : 0)
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isLooped ? Theme.hot : .white.opacity(isCurrent ? 0.6 : 0.22), lineWidth: isLooped ? 1.5 : 1)
                }
                .frame(width: partWidth, height: height)
                .clipShape(.rect(cornerRadius: 6))
                // While one section loops, the others are where the song isn't going.
                .opacity(map.looping == nil || isLooped ? 1 : 0.4)
                .offset(x: Double(part.startBar) * perBar)
            }
            if let bar {
                Capsule().fill(Theme.ink)
                    .frame(width: 2, height: height + 6)
                    .shadow(color: .white.opacity(0.8), radius: 4)
                    .offset(x: min(width - 2, bar * perBar) - 1, y: -3)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func scrub(_ map: SongMap, width: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let bar = min(map.totalBars - 1, max(0, Int(drag.location.x / max(1, width) * Double(map.totalBars))))
                guard bar != draggedTo else { return }
                draggedTo = bar
                studio.scrub(toBar: bar)
            }
            .onEnded { _ in draggedTo = nil }
    }
}
