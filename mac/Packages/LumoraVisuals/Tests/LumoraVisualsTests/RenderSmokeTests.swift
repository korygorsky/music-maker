import Metal
import Testing
@testable import LumoraVisuals

/// Compiles the shaders and draws real frames, so a broken shader fails here rather than at launch.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct RenderSmokeTests {
    @Test func aFrameIsTheTunnelsPinkWithBrighterRings() throws {
        let tunnel = try TunnelOffscreen(seed: 1)
        tunnel.input.play(TunnelNote(role: .drums, sound: .hit(.kick), velocity: 1, duration: 0.1, time: 0))
        tunnel.step(dt: 1.0 / 60)
        let width = 160, height = 90
        let pixels = [UInt8](try tunnel.renderBGRA(width: width, height: height))

        var red = 0.0, green = 0.0, blue = 0.0, brightest = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            blue += Double(pixels[i])
            green += Double(pixels[i + 1])
            red += Double(pixels[i + 2])
            brightest = max(brightest, Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]))
        }
        // Pink-violet overall: red and blue well over green.
        #expect(red > green * 1.3 && blue > green * 1.3)
        // The rings and lane glow near white somewhere.
        #expect(brightest > 700)
    }

    @Test func theSameNotesGiveTheSameFrame() throws {
        func frame() throws -> Data {
            let tunnel = try TunnelOffscreen(seed: 4)
            tunnel.input.play(TunnelNote(role: .chords, sound: .pitched([57, 60]), velocity: 0.8, duration: 0.3, time: 0))
            for _ in 0..<30 { tunnel.step(dt: 1.0 / 60) }
            return try tunnel.renderBGRA(width: 64, height: 36)
        }
        #expect(try frame() == frame())
    }
}
