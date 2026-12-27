// The status line's three parts: the pill in the footer, the words as they're heard, and the answer that fades.
import LumoraStudio
import SwiftUI

struct StatusPill: View {
    let status: StatusLine

    var body: some View {
        HStack(spacing: 10) {
            // A new dot for each kind, so a pulse doesn't carry over into the next.
            Dot(kind: status.kind).id(status.kind)
            Text(status.text)
        }
        .modifier(Pill())
        .accessibilityElement(children: .combine)
    }

    private struct Dot: View {
        let kind: StatusLine.Kind
        @State private var isLarge = false

        var body: some View {
            Circle().fill(color).frame(width: 9, height: 9)
                .scaleEffect(isLarge ? 1.6 : 1)
                .opacity(isLarge ? 0.5 : 1)
                .onAppear {
                    guard let period else { return }
                    withAnimation(.easeInOut(duration: period / 2).repeatForever()) { isLarge = true }
                }
        }

        private var color: Color {
            switch kind {
            case .idle: .white.opacity(0.5)
            case .listening: Theme.hearing
            case .thinking: Theme.number
            case .recording: Theme.recording
            case .warn: Theme.warning
            }
        }

        /// Seconds a pulse takes; nil doesn't pulse.
        private var period: Double? {
            switch kind {
            case .listening: 1.6
            case .thinking: 0.6
            case .recording: 0.5
            case .idle, .warn: nil
            }
        }
    }
}

struct CaptionView: View {
    let status: StatusLine
    @Environment(\.stage) private var stage

    var body: some View {
        Text(status.caption)
            .font(.system(size: stage.clamp(18, 2.4, 42), weight: .medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.ink.opacity(0.95))
            .shadow(color: Theme.shadow.opacity(0.7), radius: 7, y: 2)
    }
}

/// The last answer, for four and a half seconds, and longer when it names what changed.
struct AnswerView: View {
    let status: StatusLine
    @Environment(\.stage) private var stage
    @State private var isShown = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if let text = status.answer?.text, !text.isEmpty {
                Text(text).font(.system(size: stage.clamp(16, 1.7, 30), weight: .semibold))
            }
            // What it did, in plain words with the real term beside each.
            ForEach(status.answer?.changes ?? [], id: \.self) { line in
                Text(line).font(.system(size: stage.clamp(12, 1.1, 19), weight: .medium)).foregroundStyle(Theme.ink.opacity(0.8))
            }
        }
            .multilineTextAlignment(.trailing)
            .foregroundStyle(Theme.ink)
            .shadow(color: Theme.shadow.opacity(0.7), radius: 7, y: 2)
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown ? 0 : -6)
            .onChange(of: status.answer) { _, answer in
                if let answer { AccessibilityNotification.Announcement(([answer.text] + answer.changes).filter { !$0.isEmpty }.joined(separator: ". ")).post() }
            }
            .task(id: status.answer?.id) {
                guard status.answer != nil else { return }
                isShown = false
                withAnimation(.easeOut(duration: 0.36)) { isShown = true }
                // Another answer cancels this: that one's own timing takes over.
                // A line for each change is more to read.
                let reading = 3.4 + 1.5 * Double(status.answer?.changes.count ?? 0)
                guard (try? await Task.sleep(for: .seconds(reading))) != nil else { return }
                withAnimation(.easeIn(duration: 1.1)) { isShown = false }
            }
    }
}
