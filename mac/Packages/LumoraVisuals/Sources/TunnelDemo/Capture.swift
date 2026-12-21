import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import LumoraVisuals
import UniformTypeIdentifiers

/// Renders the disco loop offscreen at a steady 60 fps of simulated time: PNG stills at chosen moments, and
/// optionally an H.264 clip. The same options always give the same frames.
struct Capture {
    var directory: URL
    var width = 1920
    var height = 1080
    var stills: [Double] = [2.5, 5.25, 8.6, 12.0, 16.5]
    var clipSeconds: Double = 0
    static let fps = 60

    func run() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tunnel = try TunnelOffscreen(seed: 7)
        tunnel.input.setTempo(DiscoLoop.bpm)
        let clip = clipSeconds > 0 ? try ClipWriter(url: directory.appending(path: "tunnel.mp4"), width: width, height: height) : nil

        let lastFrame = Int((max(stills.max() ?? 0, clipSeconds) * Double(Self.fps)).rounded(.up))
        var pendingStills = stills.sorted()
        var nextStep = 0
        let dt = 1 / Double(Self.fps)
        for frame in 0...lastFrame {
            let frameTime = Double(frame) * dt
            // Post the loop's notes a little ahead of their time, as the live feeder does.
            while Double(nextStep) * DiscoLoop.stepSeconds <= frameTime + 0.1 {
                let time = Double(nextStep) * DiscoLoop.stepSeconds
                for note in DiscoLoop.notes(atStep: nextStep, time: time) { tunnel.input.play(note) }
                tunnel.input.setEnergy(DiscoLoop.energy(atStep: nextStep))
                nextStep += 1
            }
            if frame > 0 { tunnel.step(dt: dt) }

            if let clip, frameTime <= clipSeconds {
                try await clip.append(tunnel.renderBGRA(width: width, height: height), frame: frame, fps: Self.fps)
            }
            if let still = pendingStills.first, frameTime + dt / 2 >= still {
                pendingStills.removeFirst()
                let url = directory.appending(path: String(format: "tunnel-%05.2fs.png", still))
                try writePNG(tunnel.renderImage(width: width, height: height), to: url)
                print(url.path)
            }
        }
        if let clip {
            try await clip.finish()
            print(directory.appending(path: "tunnel.mp4").path)
        }
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// Writes BGRA frames to an H.264 movie.
private final class ClipWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int
    private let height: Int

    init(url: URL, width: Int, height: Int) throws {
        try? FileManager.default.removeItem(at: url)
        self.width = width
        self.height = height
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ bgra: Data, frame: Int, fps: Int) async throws {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer
        else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!
        bgra.withUnsafeBytes { source in
            for row in 0..<height {
                (base + row * rowBytes).copyMemory(from: source.baseAddress! + row * width * 4, byteCount: width * 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
