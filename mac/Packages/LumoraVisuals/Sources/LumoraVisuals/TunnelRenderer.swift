import Metal

public enum TunnelRendererError: Error {
    case noMetalDevice
    case noCommandQueue
    case cannotAllocate(String)
}

/// Draws a `TunnelSimulation` with Metal: the scene into a multisampled HDR target, a bloom mip chain off that,
/// and both composited into the output texture (an sRGB drawable, or an offscreen texture for captures).
///
/// One renderer serves one view. It keeps `maxFramesInFlight` sets of per-frame buffers, so the CPU writes frame
/// N+1 while the GPU still reads frame N; the caller picks the slot and must not reuse it until that frame's
/// command buffer completes.
final class TunnelRenderer {
    static let maxFramesInFlight = 3
    static let outputFormat: MTLPixelFormat = .bgra8Unorm_srgb
    private static let sceneFormat: MTLPixelFormat = .rgba16Float
    private static let bloomFormat: MTLPixelFormat = .rg11b10Float
    private static let depthFormat: MTLPixelFormat = .depth32Float
    private static let sampleCount = 4
    private static let ringVertexCount = 2 * (160 + 1)

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipelines: Pipelines
    private let kernels = Bloom.kernelRadii.map(BloomKernel.init(radius:))
    private let slots: [FrameSlot]
    private var targets: Targets?
    private var instances = SceneInstances()

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw TunnelRendererError.noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw TunnelRendererError.noCommandQueue }
        self.device = device
        self.queue = queue
        queue.label = "Tunnel"
        pipelines = try Pipelines(device: device)
        slots = try (0..<Self.maxFramesInFlight).map { try FrameSlot(device: device, index: $0) }
        instances.rings.reserveCapacity(FrameSlot.ringCapacity)
        instances.solids.reserveCapacity(FrameSlot.solidCapacity)
        instances.sparks.reserveCapacity(FrameSlot.sparkCapacity)
    }

    /// Encodes one frame of `simulation` into `output` (`outputFormat`, any size).
    func encode(_ simulation: TunnelSimulation, slot: Int, output: MTLTexture, into commandBuffer: MTLCommandBuffer) throws {
        let size = RenderScale.sceneSize(width: output.width, height: output.height)
        let targets = try targets(width: size.width, height: size.height)
        let frame = slots[slot % slots.count]

        simulation.instances(
            into: &instances,
            aspect: Float(output.width) / Float(max(output.height, 1)),
            sceneSize: [Float(size.width), Float(size.height)]
        )
        frame.write(instances)

        try encodeScene(frame: frame, targets: targets, into: commandBuffer)
        try encodeBloom(targets: targets, into: commandBuffer)
        try encodeComposite(frame: frame, targets: targets, output: output, into: commandBuffer)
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
                type: .triangleStrip, vertexStart: 0, vertexCount: Self.ringVertexCount, instanceCount: frame.ringCount
            )
        }

        if frame.sparkCount > 0 {
            encoder.setRenderPipelineState(pipelines.spark)
            encoder.setVertexBuffer(frame.sparks, offset: 0, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: frame.sparkCount)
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
        for (level, mip) in targets.vertical.enumerated() {
            encoder.setFragmentTexture(mip, index: 1 + level)
        }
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
        static let ringCapacity = Layout.ringCount + 1 + Layout.drifterCount * 2
        static let solidCapacity = Layout.blockCapacity + Layout.drifterCount * 4
        static let sparkCapacity = Layout.sparkCapacity

        let uniforms: MTLBuffer
        let rings: MTLBuffer
        let solids: MTLBuffer
        let sparks: MTLBuffer
        private(set) var ringCount = 0
        private(set) var solidCount = 0
        private(set) var sparkCount = 0

        init(device: MTLDevice, index: Int) throws {
            uniforms = try device.buffer(MemoryLayout<FrameUniforms>.stride, label: "Uniforms \(index)")
            rings = try device.buffer(MemoryLayout<RingInstance>.stride * Self.ringCapacity, label: "Rings \(index)")
            solids = try device.buffer(MemoryLayout<SolidInstance>.stride * Self.solidCapacity, label: "Solids \(index)")
            sparks = try device.buffer(MemoryLayout<SparkInstance>.stride * Self.sparkCapacity, label: "Sparks \(index)")
        }

        func write(_ scene: SceneInstances) {
            uniforms.contents().storeBytes(of: scene.uniforms, as: FrameUniforms.self)
            ringCount = Self.copy(scene.rings, into: rings, capacity: Self.ringCapacity)
            solidCount = Self.copy(scene.solids, into: solids, capacity: Self.solidCapacity)
            sparkCount = Self.copy(scene.sparks, into: sparks, capacity: Self.sparkCapacity)
        }

        private static func copy<T>(_ items: [T], into buffer: MTLBuffer, capacity: Int) -> Int {
            let count = min(items.count, capacity)
            items.withUnsafeBytes { bytes in
                buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: count * MemoryLayout<T>.stride)
            }
            return count
        }
    }

    // MARK: - Pipelines

    private struct Pipelines {
        let background: MTLRenderPipelineState
        let solid: MTLRenderPipelineState
        let lane: MTLRenderPipelineState
        let ring: MTLRenderPipelineState
        let spark: MTLRenderPipelineState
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
