// The look, from src/style.css: its colours, and type that grows with the window.
import SwiftUI

enum Theme {
    static let backdrop = Color(red: 42 / 255, green: 8 / 255, blue: 48 / 255)
    static let ink = Color(red: 1, green: 246 / 255, blue: 251 / 255)
    static let dim = Color(red: 1, green: 240 / 255, blue: 250 / 255, opacity: 0.62)
    static let hot = Color(red: 1, green: 138 / 255, blue: 92 / 255)
    static let string = Color(red: 1, green: 178 / 255, blue: 122 / 255)
    static let number = Color(red: 108 / 255, green: 200 / 255, blue: 1)
    static let blue = Color(red: 73 / 255, green: 182 / 255, blue: 1)
    static let panel = Color(red: 18 / 255, green: 4 / 255, blue: 26 / 255, opacity: 0.5)
    static let card = Color(red: 25 / 255, green: 5 / 255, blue: 35 / 255)
    static let shadow = Color(red: 40 / 255, green: 0, blue: 40 / 255)
    static let hearing = Color(red: 125 / 255, green: 1, blue: 176 / 255)
    static let blocked = Color(red: 1, green: 155 / 255, blue: 155 / 255)
    static let recording = Color(red: 1, green: 74 / 255, blue: 90 / 255)
    static let warning = Color(red: 1, green: 195 / 255, blue: 74 / 255)
}

/// The window's size, for type and spacing that follow it (CSS's vw, vh and clamp).
struct Stage: Equatable {
    var width = 1280.0
    var height = 800.0

    func vw(_ percent: Double) -> Double { width * percent / 100 }
    func vh(_ percent: Double) -> Double { height * percent / 100 }
    func clamp(_ low: Double, _ vw: Double, _ high: Double) -> Double { min(high, max(low, self.vw(vw))) }

    /// The size of the pills along the bottom.
    var controlSize: Double { clamp(11, 0.95, 16) }
}

extension EnvironmentValues {
    @Entry var stage = Stage()
}

/// The rounded pill the footer's controls share.
struct Pill: ViewModifier {
    var border = Color.white.opacity(0.3)
    var fill = Theme.panel
    @Environment(\.stage) private var stage

    func body(content: Content) -> some View {
        content
            .font(.system(size: stage.controlSize, design: .monospaced))
            .kerning(stage.controlSize * 0.08)
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: stage.controlSize * 1.3 + 18)
            .background(fill, in: .capsule)
            .overlay { Capsule().strokeBorder(border) }
            .contentShape(.capsule)
    }
}

struct PillButtonStyle: ButtonStyle {
    var isOn = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(Pill(border: isOn ? Theme.blocked.opacity(0.8) : .white.opacity(hovering ? 0.7 : 0.3),
                           fill: isOn ? Theme.recording.opacity(0.35) : Theme.panel))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}

/// An underlined text button, like the web app's links.
struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.underline().foregroundStyle(Theme.ink).contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1).pointerStyle(.link)
    }
}

/// The boxes text is typed in.
struct EntryBox: ViewModifier {
    var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.panel, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(isFocused ? 0.7 : 0.22)) }
    }
}

/// The start card and the songs panel.
struct Card: ViewModifier {
    var opacity: Double

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .background(Theme.card.opacity(opacity), in: .rect(cornerRadius: 20))
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.18)) }
    }
}
