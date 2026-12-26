import Metal
import Synchronization

public enum TunnelRendererError: Error {
    case noMetalDevice
    case noCommandQueue
    case cannotAllocate(String)
}

/// Draws a `TunnelSimulation` with Metal: the scene into a multisampled HDR target, a bloom mip chain off that,
/// and both composited into the output texture (an sRGB drawable, or an offscreen texture for captures).
///
/// One renderer serves one view. It keeps `maxFramesInFlight` sets of per-frame buffers, so the CPU writes frame
/// N+1 while the GPU still reads frame N. It hands them out itself and takes each back when its frame's command
/// buffer completes; when all are out, `encodeFrame` declines instead of waiting.
final class TunnelRenderer {
    static let maxFramesInFlight = 3
    static let outputFormat: MTLPixelFormat = .bgra8Unorm_srgb
    private static let sceneFormat: MTLPixelFormat = .rgba16Float
    private static let bloomFormat: MTLPixelFormat = .rg11b10Float
    private static let depthFormat: MTLPixelFormat = .depth32Float
    private static let sampleCount = 4

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipelines: Pipelines
    private let labels: LabelAtlas
    private let kernels = Bloom.kernelRadii.map(BloomKernel.init(radius:))
    private let slots: [FrameSlot]
    private var nextSlot = 0
    private let slotsInFlight = SlotCounter()
    private let gpuTime = GPUTimeTally()
    private var targets: Targets?
    private var instances = SceneInstances()

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw TunnelRendererError.noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw TunnelRendererError.noCommandQueue }
        self.device = device
        self.queue = queue
        queue.label = "Tunnel"
        pipelines = try Pipelines(device: device)
        labels = try LabelAtlas(device: device)
        slots = try (0..<Self.maxFramesInFlight).map { try FrameSlot(device: device, index: $0) }
    }

    /// Whether `encodeFrame` would take a frame now. Only the caller takes slots, so a true here holds until it
    /// encodes. Ask before acquiring a drawable, so a skipped frame doesn't hold one.
    var hasFreeSlot: Bool {
        slotsInFlight.count < slots.count
    }

    /// Encodes one frame of `simulation` into `output` (`outputFormat`, any size), and frees its slot when
    /// `commandBuffer` completes. Returns false, encoding nothing, if every slot is still in flight.
    func encodeFrame(
        _ simulation: TunnelSimulation, output: MTLTexture, into commandBuffer: MTLCommandBuffer
    ) throws -> Bool {
        guard slotsInFlight.take(limit: slots.count) else { return false }
        do {
            let size = RenderScale.sceneSize(width: output.width, height: output.height)
            let targets = try targets(width: size.width, height: size.height)
            let frame = slots[nextSlot]

            simulation.instances(
                into: &instances,
                aspect: Float(output.width) / Float(max(output.height, 1)),
                sceneSize: [Float(size.width), Float(size.height)]
            )
            frame.write(instances, labels: labels)

            try encodeScene(frame: frame, targets: targets, into: commandBuffer)
            try encodeBloom(targets: targets, into: commandBuffer)
            try encodeComposite(frame: frame, targets: targets, output: output, into: commandBuffer)
        } catch {
            slotsInFlight.release()
            throw error
        }
        nextSlot = (nextSlot + 1) % slots.count
        let slotsInFlight = slotsInFlight, gpuTime = gpuTime
        commandBuffer.addCompletedHandler { buffer in
            gpuTime.add(buffer.gpuEndTime - buffer.gpuStartTime)
            slotsInFlight.release()
        }
        return true
    }

    /// Average GPU seconds per frame since the last call.
    func takeAverageGPUSeconds() -> Double {
        gpuTime.takeAverage()
    }

    // MARK: - Passes

    private func encodeScene(frame: FrameSlot, targets: Targets, into commandBuffer: MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.msaaColor
        pass.colorAttachments[0].resolveTexture = targets.scene
        pass.colorAttachments[0].loadAction = .dontCare // the background covers every pixel
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = targets.msaaDepth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        let encoder = try commandBuffer.renderEncoder(pass, label: "Scene")
        encoder.setVertexBuffer(frame.uniforms, offset: 0, index: 0)
        encoder.setFragmentBuffer(frame.uniforms, offset: 0, index: 0)

        encoder.setRenderPipelineState(pipelines.background)
        encoder.setDepthStencilState(pipelines.depthIgnore)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // Opaque-ish boxes first, writing depth, then everything that glows on top of them.
        if frame.solidCount > 0 {
            encoder.setRenderPipelineState(pipelines.solid)
            encoder.setDepthStencilState(pipelines.depthWrite)
            encoder.setVertexBuffer(frame.solids, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: frame.solidCount)
        }

        encoder.setDepthStencilState(pipelines.depthTest)
        encoder.setRenderPipelineState(pipelines.lane)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        if frame.ringCount > 0 {
            encoder.setRenderPipelineState(pipelines.ring)
            encoder.setVertexBuffer(frame.rings, offset: 0, index: 1)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: Shaders.ringVertexCount, instanceCount: frame.ringCount
            )
        }

        if frame.sparkCount > 0 {
            encoder.setRenderPipelineState(pipelines.spark)
            encoder.setVertexBuffer(frame.sparks, offset: 0, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: frame.sparkCount)
        }

        if frame.labelCount > 0 {
            encoder.setRenderPipelineState(pipelines.label)
            encoder.setVertexBuffer(frame.labels, offset: 0, index: 1)
            encoder.setFragmentTexture(labels.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: frame.labelCount)
        }
        encoder.endEncoding()
    }

    private func encodeBloom(targets: Targets, into commandBuffer: MTLCommandBuffer) throws {
        var threshold = Bloom.threshold
        let highPass = try commandBuffer.renderEncoder(.drawing(into: targets.bright), label: "Bloom high pass")
        highPass.setRenderPipelineState(pipelines.bloomHighPass)
        highPass.setFragmentTexture(targets.scene, index: 0)
        highPass.setFragmentBytes(&threshold, length: MemoryLayout<Float>.stride, index: 0)
        highPass.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        highPass.endEncoding()

        // Each mip blurs the one above it, across then down.
        var source = targets.bright
        for (level, kernel) in kernels.enumerated() {
            let horizontal = targets.horizontal[level], vertical = targets.vertical[level]
            let size = (width: horizontal.width, height: horizontal.height)
            try blur(source, into: horizontal, kernel.parameters(direction: [1, 0], size: size), label: "Bloom \(level) across", commandBuffer)
            try blur(horizontal, into: vertical, kernel.parameters(direction: [0, 1], size: size), label: "Bloom \(level) down", commandBuffer)
            source = vertical
        }
    }

    private func blur(
        _ source: MTLTexture, into destination: MTLTexture, _ parameters: BlurParameters, label: String,
        _ commandBuffer: MTLCommandBuffer
    ) throws {
        var parameters = parameters
        let encoder = try commandBuffer.renderEncoder(.drawing(into: destination), label: label)
        encoder.setRenderPipelineState(pipelines.bloomBlur)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout<BlurParameters>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeComposite(
        frame: FrameSlot, targets: Targets, output: MTLTexture, into commandBuffer: MTLCommandBuffer
    ) throws {
        let encoder = try commandBuffer.renderEncoder(.drawing(into: output), label: "Composite")
        encoder.setRenderPipelineState(pipelines.composite)
        encoder.setFragmentBuffer(frame.uniforms, offset: 0, index: 0)
        encoder.setFragmentTexture(targets.scene, index: 0)
        encoder.setFragmentTextures(targets.vertical, range: 1..<(1 + targets.vertical.count))
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    // MARK: - Targets

    private func targets(width: Int, height: Int) throws -> Targets {
        if let targets, targets.width == width, targets.height == height { return targets }
        let made = try Targets(device: device, width: width, height: height)
        targets = made
        return made
    }

    /// The textures sized to the scene. Rebuilt when the window's size changes.
    private struct Targets {
        let width: Int
        let height: Int
        let msaaColor: MTLTexture
        let msaaDepth: MTLTexture
        let scene: MTLTexture
        /// The high pass, at half size.
        let bright: MTLTexture
        /// Each bloom mip after blurring across, then after blurring down (the result).
        let horizontal: [MTLTexture]
        let vertical: [MTLTexture]

        init(device: MTLDevice, width: Int, height: Int) throws {
            self.width = width
            self.height = height
            // The multisampled color and depth only live in tile memory: resolved, never stored.
            msaaColor = try device.texture(
                TunnelRenderer.sceneFormat, width, height, samples: TunnelRenderer.sampleCount,
                usage: .renderTarget, storage: .memoryless, label: "Scene MSAA"
            )
            msaaDepth = try device.texture(
                TunnelRenderer.depthFormat, width, height, samples: TunnelRenderer.sampleCount,
                usage: .renderTarget, storage: .memoryless, label: "Scene depth"
            )
            scene = try device.texture(
                TunnelRenderer.sceneFormat, width, height, usage: [.renderTarget, .shaderRead], label: "Scene"
            )
            let sizes = Bloom.mipSizes(width: width, height: height)
            func mip(_ size: (width: Int, height: Int), _ label: String) throws -> MTLTexture {
                try device.texture(
                    TunnelRenderer.bloomFormat, size.width, size.height, usage: [.renderTarget, .shaderRead], label: label
                )
            }
            bright = try mip(sizes[0], "Bloom bright")
            horizontal = try sizes.enumerated().map { try mip($1, "Bloom \($0) across") }
            vertical = try sizes.enumerated().map { try mip($1, "Bloom \($0)") }
        }
    }

    // MARK: - Per-frame buffers

    /// One frame's worth of uniforms and instances, written by the CPU and read by the GPU.
    private final class FrameSlot {
        let uniforms: MTLBuffer
        let rings: MTLBuffer
        let solids: MTLBuffer
        let sparks: MTLBuffer
        let labels: MTLBuffer
        private(set) var labelCount = 0
        private(set) var ringCount = 0
        private(set) var solidCount = 0
        private(set) var sparkCount = 0

        init(device: MTLDevice, index: Int) throws {
            uniforms = try device.buffer(MemoryLayout<FrameUniforms>.stride, label: "Uniforms \(index)")
            rings = try device.buffer(MemoryLayout<RingInstance>.stride * SceneInstances.maxRings, label: "Rings \(index)")
            solids = try device.buffer(MemoryLayout<SolidInstance>.stride * SceneInstances.maxSolids, label: "Solids \(index)")
            sparks = try device.buffer(MemoryLayout<SparkInstance>.stride * SceneInstances.maxSparks, label: "Sparks \(index)")
            labels = try device.buffer(MemoryLayout<LabelInstance>.stride * SceneInstances.maxLabels, label: "Labels \(index)")
        }

        func write(_ scene: SceneInstances, labels atlas: LabelAtlas) {
            let aspect = scene.uniforms.aspect
            labelCount = Self.copy(scene.labels.map { atlas.instance(of: $0, aspect: aspect) }, into: labels)
            uniforms.contents().storeBytes(of: scene.uniforms, as: FrameUniforms.self)
            ringCount = Self.copy(scene.rings, into: rings)
            solidCount = Self.copy(scene.solids, into: solids)
            sparkCount = Self.copy(scene.sparks, into: sparks)
        }

        private static func copy<T>(_ items: [T], into buffer: MTLBuffer) -> Int {
            let bytes = items.count * MemoryLayout<T>.stride
            // The buffers are sized by SceneInstances' maximums; more would be a bug there, not something to trim.
            precondition(bytes <= buffer.length, "\(items.count) \(T.self)s overflow their buffer")
            items.withUnsafeBytes { source in
                if let base = source.baseAddress { buffer.contents().copyMemory(from: base, byteCount: bytes) }
            }
            return items.count
        }
    }

    // MARK: - Pipelines

    private struct Pipelines {
        let background: MTLRenderPipelineState
        let solid: MTLRenderPipelineState
        let lane: MTLRenderPipelineState
        let ring: MTLRenderPipelineState
        let spark: MTLRenderPipelineState
        let label: MTLRenderPipelineState
        let bloomHighPass: MTLRenderPipelineState
        let bloomBlur: MTLRenderPipelineState
        let composite: MTLRenderPipelineState
        let depthIgnore: MTLDepthStencilState
        let depthTest: MTLDepthStencilState
        let depthWrite: MTLDepthStencilState

        init(device: MTLDevice) throws {
            let library = try device.makeLibrary(source: Shaders.source, options: nil)

            func pipeline(
                _ vertex: String, _ fragment: String, format: MTLPixelFormat, scene: Bool = false, blended: Bool = false
            ) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.label = fragment
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = format
                if scene {
                    d.rasterSampleCount = TunnelRenderer.sampleCount
                    d.depthAttachmentPixelFormat = TunnelRenderer.depthFormat
                }
                if blended {
                    // Premultiplied alpha: alpha 0 adds light, alpha 1 covers.
                    let c = d.colorAttachments[0]!
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = .one
                    c.sourceAlphaBlendFactor = .one
                    c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }

            let scene = TunnelRenderer.sceneFormat
            let bloom = TunnelRenderer.bloomFormat
            background = try pipeline("fullscreenVertex", "backgroundFragment", format: scene, scene: true)
            solid = try pipeline("solidVertex", "colorFragment", format: scene, scene: true, blended: true)
            lane = try pipeline("laneVertex", "laneFragment", format: scene, scene: true, blended: true)
            ring = try pipeline("ringVertex", "colorFragment", format: scene, scene: true, blended: true)
            spark = try pipeline("sparkVertex", "sparkFragment", format: scene, scene: true, blended: true)
            label = try pipeline("labelVertex", "labelFragment", format: scene, scene: true, blended: true)
            bloomHighPass = try pipeline("fullscreenVertex", "bloomHighPass", format: bloom)
            bloomBlur = try pipeline("fullscreenVertex", "bloomBlur", format: bloom)
            composite = try pipeline("fullscreenVertex", "compositeFragment", format: TunnelRenderer.outputFormat)

            func depth(compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
                let d = MTLDepthStencilDescriptor()
                d.depthCompareFunction = compare
                d.isDepthWriteEnabled = write
                guard let state = device.makeDepthStencilState(descriptor: d) else {
                    throw TunnelRendererError.cannotAllocate("depth state")
                }
                return state
            }
            depthIgnore = try depth(compare: .always, write: false)
            depthTest = try depth(compare: .less, write: false)
            depthWrite = try depth(compare: .less, write: true)
        }
    }
}

// MARK: - Small Metal helpers

private extension MTLDevice {
    func texture(
        _ format: MTLPixelFormat, _ width: Int, _ height: Int, samples: Int = 1, usage: MTLTextureUsage,
        storage: MTLStorageMode = .private, label: String
    ) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false
        )
        if samples > 1 {
            d.textureType = .type2DMultisample
            d.sampleCount = samples
        }
        d.usage = usage
        d.storageMode = storage
        guard let texture = makeTexture(descriptor: d) else { throw TunnelRendererError.cannotAllocate(label) }
        texture.label = label
        return texture
    }

    func buffer(_ length: Int, label: String) throws -> MTLBuffer {
        guard let buffer = makeBuffer(length: length, options: .storageModeShared) else {
            throw TunnelRendererError.cannotAllocate(label)
        }
        buffer.label = label
        return buffer
    }
}

private extension MTLRenderPassDescriptor {
    /// A pass that overwrites every pixel of `texture`.
    static func drawing(into texture: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        return pass
    }
}

private extension MTLCommandBuffer {
    func renderEncoder(_ pass: MTLRenderPassDescriptor, label: String) throws -> MTLRenderCommandEncoder {
        guard let encoder = makeRenderCommandEncoder(descriptor: pass) else {
            throw TunnelRendererError.cannotAllocate("encoder for \(label)")
        }
        encoder.label = label
        return encoder
    }
}

// MARK: - Shared with completion handlers

/// Frames handed out but not yet completed by the GPU. Taken on the caller's thread, released from command-buffer
/// completion handlers (any thread).
private final class SlotCounter: Sendable {
    private let inFlight = Mutex(0)

    var count: Int {
        inFlight.withLock { $0 }
    }

    func take(limit: Int) -> Bool {
        inFlight.withLock { count in
            guard count < limit else { return false }
            count += 1
            return true
        }
    }

    func release() {
        inFlight.withLock { $0 -= 1 }
    }
}

/// GPU seconds per frame, added from completion handlers and read about once a second.
private final class GPUTimeTally: Sendable {
    private let tally = Mutex<(total: Double, count: Int)>((0, 0))

    func add(_ seconds: Double) {
        guard seconds > 0 else { return }
        tally.withLock { $0.total += seconds; $0.count += 1 }
    }

    /// The average since the last call, and starts over.
    func takeAverage() -> Double {
        tally.withLock { value in
            defer { value = (0, 0) }
            return value.count > 0 ? value.total / Double(value.count) : 0
        }
    }
}

/// The scene's render size.
enum RenderScale {
    /// The scene is drawn at no more than this many pixels and scaled up; the tunnel is soft and bloomed, so a
    /// 6K window doesn't need 20 million shaded pixels a frame. (A 4K frame's worth.)
    static let scenePixelBudget = 3840 * 2160

    /// The scene's size for a drawable of `width` × `height` pixels: the same aspect, within the budget.
    static func sceneSize(width: Int, height: Int, budget: Int = scenePixelBudget) -> (width: Int, height: Int) {
        let pixels = width * height
        guard pixels > budget, pixels > 0 else { return (max(width, 1), max(height, 1)) }
        let scale = (Double(budget) / Double(pixels)).squareRoot()
        return (max(1, Int((Double(width) * scale).rounded(.down))), max(1, Int((Double(height) * scale).rounded(.down))))
    }
}
