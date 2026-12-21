import CoreGraphics
import Foundation
import Metal

/// The tunnel without a window: stepped by hand at a fixed rate and rendered to images, for review captures and
/// clips. The same seed and the same notes give the same frames.
///
/// Its clock is its own: post notes with `time` in seconds since this offscreen tunnel started.
public final class TunnelOffscreen {
    public let input = TunnelInput()
    private let renderer: TunnelRenderer
    private var simulation: TunnelSimulation
    private var output: MTLTexture?

    public init(seed: UInt64 = 1) throws {
        renderer = try TunnelRenderer()
        simulation = TunnelSimulation(seed: seed)
    }

    /// Seconds stepped so far.
    public var time: Double {
        simulation.time
    }

    /// Moves the tunnel on by `dt` seconds, taking in the notes due by then.
    public func step(dt: Double) {
        simulation.advance(taking: input.take(dueBy: simulation.time + dt), dt: dt)
    }

    /// Renders the current frame as tightly packed 8-bit BGRA, sRGB-encoded rows (`width * 4` bytes each).
    public func renderBGRA(width: Int, height: Int) throws -> Data {
        let texture = try outputTexture(width: width, height: height)
        guard let commandBuffer = renderer.queue.makeCommandBuffer() else {
            throw TunnelRendererError.cannotAllocate("command buffer")
        }
        // Each render waits for the GPU, so a slot is always free.
        guard try renderer.encodeFrame(simulation, output: texture, into: commandBuffer) else {
            throw TunnelRendererError.cannotAllocate("frame slot")
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw error }

        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            texture.getBytes(
                bytes.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0
            )
        }
        return data
    }

    public func renderImage(width: Int, height: Int) throws -> CGImage {
        let data = try renderBGRA(width: width, height: height)
        guard
            let provider = CGDataProvider(data: data as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)
                    .union(.byteOrder32Little),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        else { throw TunnelRendererError.cannotAllocate("image") }
        return image
    }

    private func outputTexture(width: Int, height: Int) throws -> MTLTexture {
        if let output, output.width == width, output.height == height { return output }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: TunnelRenderer.outputFormat, width: width, height: height, mipmapped: false
        )
        d.usage = .renderTarget
        d.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: d) else {
            throw TunnelRendererError.cannotAllocate("capture texture")
        }
        output = texture
        return texture
    }
}
