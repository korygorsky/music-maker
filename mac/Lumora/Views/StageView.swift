// Everything in the window (index.html): the tunnel, with the panels laid over it.
import LumoraStudio
import LumoraVisuals
import SwiftUI

struct StageView: View {
    let studio: Studio
    let keyboard: Keyboard
    let onStats: @MainActor (TunnelStats) -> Void

    var body: some View {
        GeometryReader { window in
            let stage = Stage(width: window.size.width, height: window.size.height)
            ZStack {
                // A click on a part's lane mutes it or brings it back, as its chip does.
                TunnelView(input: studio.playback.tunnel, onStats: onStats) { part in
                    keyboard.leaveFocus()
                    if let part, studio.isStarted { studio.toggleTrack(part) }
                }
                .accessibilityHidden(true)
                overlays(stage)
                    .opacity(studio.hidesOverlays ? 0 : 1)
                    .allowsHitTesting(!studio.hidesOverlays)
                    .accessibilityHidden(studio.hidesOverlays)
                // The note display stays when the rest is hidden.
                NoteHudView(hud: studio.hud)
                    .frame(width: min(stage.vw(60), 900))
                    .padding(.leading, stage.vw(3))
                    .padding(.top, stage.vh(30))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .opacity(studio.hud.isVisible ? 1 : 0)
                    .allowsHitTesting(false)
                if studio.songs.isOpen { SongsView(songs: studio.songs).transition(.opacity) }
                if !studio.isStarted, !studio.songs.isOpen { StartView(studio: studio).transition(.opacity) }
            }
            .environment(\.stage, stage)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: studio.hidesOverlays)
        // H: the stage look, nothing written and more glow.
        .onChange(of: studio.hidesOverlays, initial: true) { studio.playback.tunnel.setLook($1 ? .stage : .studio) }
        .animation(.easeInOut(duration: 0.4), value: studio.hud.isVisible)
        .animation(.easeInOut(duration: 0.4), value: studio.isStarted)
        .animation(.easeOut(duration: 0.15), value: studio.songs.isOpen)
    }

    private func overlays(_ stage: Stage) -> some View {
        ZStack {
            StreamView(stream: studio.stream)
                .opacity(studio.hud.isVisible ? 0 : 1)
            AnswerView(status: studio.status)
                .frame(maxWidth: stage.vw(36), alignment: .trailing)
                .padding(.trailing, stage.vw(3))
                .padding(.top, max(32, stage.vh(4)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .allowsHitTesting(false)
            CaptionView(status: studio.status)
                .frame(maxWidth: min(stage.vw(80), 1300))
                .padding(.bottom, stage.vh(17))
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            FooterView(studio: studio, keyboard: keyboard)
                .padding(.horizontal, stage.vw(2.5))
                .padding(.bottom, max(14, stage.vh(2.2)))
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}
