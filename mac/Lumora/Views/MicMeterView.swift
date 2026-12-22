// The mic pill: a live line of what the mic hears, and the menu that picks the input.
import LumoraStudio
import SwiftUI

struct MicMeterView: View {
    let meter: MicMeter
    /// A voice at a normal level is quiet in full-scale terms, so the line is magnified to be visible.
    private static let gain = 6.0

    var body: some View {
        HStack(spacing: 8) {
            switch meter.state {
            case .off: Text("MIC")
            case .blocked: Text("NO MIC")
            case .quiet, .hearing, .muted:
                trace
                picker
            }
        }
        .foregroundStyle(color)
        .modifier(Pill(border: border))
        .help(meter.help)
    }

    private var trace: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            // Read here, not in the Canvas: it redraws only when what it's given changes.
            let samples = meter.trace.latest
            Canvas { canvas, size in
                var line = Path()
                for x in stride(from: 0.0, to: size.width, by: 0.5) {
                    let value = Double(samples[Int(x / size.width * Double(samples.count))]) * Self.gain
                    let point = CGPoint(x: x, y: size.height / 2 - max(-1, min(1, value)) * (size.height / 2 - 1))
                    if x == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                canvas.stroke(line, with: .foreground, lineWidth: 1.5)
            }
        }
        .frame(width: 64, height: 20)
        .accessibilityHidden(true)
    }

    private var picker: some View {
        Picker("Microphone", selection: Binding { meter.inputID } set: { meter.pick($0) }) {
            ForEach(meter.inputs, id: \.id) { Text($0.label).tag($0.id) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .buttonStyle(.plain)
        .frame(maxWidth: 130)
    }

    private var color: Color {
        switch meter.state {
        case .off, .quiet: Theme.dim
        case .hearing: Theme.hearing
        case .muted, .blocked: Theme.blocked
        }
    }

    private var border: Color {
        switch meter.state {
        case .hearing: Theme.hearing.opacity(0.6)
        case .blocked: Theme.blocked.opacity(0.6)
        case .off, .quiet, .muted: .white.opacity(0.3)
        }
    }
}
