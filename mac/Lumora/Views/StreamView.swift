// The JSON stream, top left: the song's header line and what was said, newest at the bottom.
import LumoraStudio
import SwiftUI

struct StreamView: View {
    let stream: StreamLog
    @Environment(\.stage) private var stage
    @State private var contentHeight = 0.0
    @State private var shownHeight = 0.0

    var body: some View {
        let size = stage.clamp(11, 1.05, 19)
        VStack(alignment: .leading, spacing: 0) {
            Text("JSON_STREAM")
                .font(.system(size: size * 0.72, design: .monospaced))
                .kerning(size * 0.09)
                .foregroundStyle(Theme.dim)
                .padding(.bottom, size * 0.4)
            Text(printed(stream.header))
                .opacity(0.9)
                .padding(.bottom, size * 0.6)
            Tail {
                VStack(alignment: .leading, spacing: size * 0.35) {
                    ForEach(stream.entries) { EntryView(entry: $0) }
                }
                .onGeometryChange(for: Double.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .onGeometryChange(for: Double.self) { $0.size.height } action: { shownHeight = $0 }
            .clipped()
            .mask {
                // Older entries fade out at the top.
                LinearGradient(stops: [.init(color: contentHeight > shownHeight + 1 ? .clear : .black, location: 0), .init(color: .black, location: 0.22)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .font(.system(size: size, design: .monospaced))
        .lineSpacing(size * 0.2)
        .shadow(color: Theme.shadow.opacity(0.65), radius: 4, y: 1)
        .frame(width: min(stage.vw(52), 900), alignment: .leading)
        .frame(maxHeight: stage.vh(64), alignment: .top)
        .padding(.leading, stage.vw(2.5))
        .padding(.top, max(34, stage.vh(3))) // clear of the window's buttons
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A dark wash, so it stays readable on the bright tunnel.
        .background(alignment: .leading) {
            let wash = Color(red: 22 / 255, green: 0, blue: 32 / 255)
            LinearGradient(stops: [.init(color: wash.opacity(0.62), location: 0), .init(color: wash.opacity(0.35), location: 0.6),
                                   .init(color: wash.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: stage.vw(62))
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Intent stream")
    }
}

/// Shows the end of something too tall to fit.
private struct Tail: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: whole.width, height: min(whole.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct EntryView: View {
    let entry: StreamLog.Entry

    var body: some View {
        Text(printed(entry.tokens))
            .padding(.horizontal, 5)
            .background(.white.opacity(entry.isFresh ? 0.08 : 0), in: .rect(cornerRadius: 6))
            .animation(.easeInOut(duration: 1), value: entry.isFresh)
    }
}

private func printed(_ tokens: [StreamToken]) -> AttributedString {
    tokens.reduce(into: AttributedString()) { text, token in
        var run = AttributedString(token.text)
        run.foregroundColor = switch token.kind {
        case .punctuation, .key: Theme.ink
        case .string: Theme.string
        case .number: Theme.number
        }
        text += run
    }
}
