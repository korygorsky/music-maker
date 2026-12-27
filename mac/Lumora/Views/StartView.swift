// The start screen: what to say, the song it picked up again, and Start.
import LumoraStudio
import SwiftUI

struct StartView: View {
    let studio: Studio
    @Environment(\.stage) private var stage

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 40 / 255, green: 0, blue: 50 / 255).opacity(0.35), Color(red: 20 / 255, green: 0, blue: 30 / 255).opacity(0.75)],
                           center: .center, startRadius: 0, endRadius: max(stage.width, stage.height) * 0.7)
            card.frame(width: min(680, stage.vw(90)))
        }
        .contentShape(.rect) // nothing behind it can be clicked
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Lumora").font(.system(size: 34, weight: .bold)).foregroundStyle(Theme.ink).padding(.bottom, 6)
            Text("Make a track with your voice. Talk to change the music; sing to add a melody.")
                .font(.system(size: 17)).foregroundStyle(Theme.dim).padding(.bottom, 18)
            VStack(alignment: .leading, spacing: 8) {
                step(1, Text("Say how it should feel: \(quote("Something for a rainy Sunday.")) \(quote("A night drive through the city.")) No music words needed."))
                step(2, Text("Then say what to change: \(quote("Make it happier.")) \(quote("Try a few bass lines.")) \(quote("Add a tambourine.")) \(quote("Make it a song.")) Or ask \(quote("What can I say?"))"))
                step(3, Text("Say \(quote("I'll sing you a lead line")), wait for the count-in, and sing over the loop. Then: \(quote("make it a female vocal"))."))
            }
            .padding(.bottom, 22)
            if let problem = studio.songsProblem {
                Text(problem).foregroundStyle(Theme.ink).textSelection(.enabled).padding(.bottom, 18)
            }
            if let resume = studio.resumeText {
                VStack(alignment: .leading, spacing: 4) {
                    Text(resume).foregroundStyle(Theme.ink)
                    HStack(spacing: 5) {
                        Button("Start a new song instead") { studio.startNewSong() }.buttonStyle(LinkButtonStyle())
                        Text("(it stays in Songs)").foregroundStyle(Theme.dim)
                    }
                }
                .padding(.bottom, 18)
            }
            Button("Start") { studio.start() }.buttonStyle(StartButtonStyle())
            keys.padding(.top, 16)
            HStack(spacing: 6) {
                Button("Test the Claude connection") { Task { await studio.checkClaude() } }.buttonStyle(LinkButtonStyle())
                Text(studio.claudeCheck)
            }
            .padding(.top, 14)
            Text("Headphones keep the music out of what it hears.").padding(.top, 14)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.dim)
        .modifier(Card(opacity: 0.6))
    }

    private func quote(_ text: String) -> Text { Text("“\(text)”").foregroundStyle(Theme.string) }

    private func step(_ number: Int, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
            text.fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 16))
        .lineSpacing(4)
        .foregroundStyle(Theme.ink)
        .accessibilityElement(children: .combine)
    }

    private var keys: some View {
        Text("""
        \(key("M")) hands-free / push-to-talk (hold \(key("Space"))) · \(key("Shift+M")) mute · \(key("Enter")) type · \(key("R")) sing a line · \
        \(key("P")) play/stop · \(key("T")) tap the tempo · \(key("S")) songs · \(key("H")) stage look (nothing written) · \(key("F")) full screen · click a lane to talk about that part · say “export it” for a file to send
        """)
        .lineSpacing(5)
    }

    private func key(_ name: String) -> Text {
        Text(name).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.ink)
    }
}

private struct StartButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(Theme.backdrop)
            .padding(.horizontal, 36).padding(.vertical, 12)
            .background(.white, in: .capsule)
            .shadow(color: Color(red: 1, green: 180 / 255, blue: 230 / 255).opacity(0.6), radius: 20)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.capsule)
    }
}
