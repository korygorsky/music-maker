// Words in the tunnel: chord names, section names, the bar count.
import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

/// A word or a plain rectangle to draw, before anyone knows how wide the word is.
struct Label: Equatable {
    enum Place: Equatable {
        /// Standing in the tunnel, facing the camera, in world units.
        case world(SIMD3<Float>)
        /// On the glass, from its middle: y up, 1 at the top edge, and x in the same units (so the edges are at
        /// plus and minus the picture's width over its height). Heights are in these units too.
        case screen(SIMD2<Float>)
    }

    /// The word; nil for a rectangle `width` wide.
    var text: String?
    /// Its middle.
    var place: Place
    var height: Float
    /// A rectangle's width, in the units of its height. A word is as wide as its letters.
    var width: Float = 0
    /// Premultiplied.
    var color: SIMD4<Float>
}

/// The words drawn so far, each rasterised once into one texture.
final class LabelAtlas {
    struct Region: Equatable {
        /// Origin and size in texture coordinates.
        var uv: SIMD4<Float>
        /// Width over height.
        var aspect: Float
    }

    static let size = (width: 2048, height: 1024)
    static let rowHeight = 64
    static let pointSize: CGFloat = 44

    let texture: MTLTexture
    /// A few texels of solid white, for plain rectangles.
    let white: Region
    private var regions: [String: Region] = [:]
    /// Where the next word goes.
    private var cursor = (x: 8, row: 0)
    private let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, pointSize, nil)
        ?? CTFontCreateWithName("Helvetica-Bold" as CFString, pointSize, nil)

    init(device: MTLDevice) throws {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: Self.size.width, height: Self.size.height, mipmapped: false
        )
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw TunnelRendererError.cannotAllocate("label atlas") }
        texture.label = "Labels"
        self.texture = texture
        white = Region(uv: Self.uv(x: 2, y: 2, width: 2, height: 2), aspect: 1)
        clear()
    }

    /// Where `text` is in the texture, drawing it there the first time it's asked for.
    func region(for text: String) -> Region {
        if let known = regions[text] { return known }
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorFromContextAttributeName as String): true]
        ))
        let padding = 6
        let width = min(Int(CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)) + padding * 2, Self.size.width - 16)
        if cursor.x + width > Self.size.width {
            cursor = (8, cursor.row + 1)
        }
        // Full: start over. What's on screen is asked for again next frame, so nothing is lost but a frame's work.
        if (cursor.row + 1) * Self.rowHeight > Self.size.height { clear() }

        var pixels = [UInt8](repeating: 0, count: width * Self.rowHeight)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: Self.rowHeight, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.textPosition = CGPoint(x: CGFloat(padding), y: (CGFloat(Self.rowHeight) - CTFontGetCapHeight(font)) / 2)
            CTLineDraw(line, context)
        }
        let origin = (x: cursor.x, y: cursor.row * Self.rowHeight)
        pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(origin.x, origin.y, width, Self.rowHeight), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: width
            )
        }
        let region = Region(
            uv: Self.uv(x: origin.x, y: origin.y, width: width, height: Self.rowHeight),
            aspect: Float(width) / Float(Self.rowHeight)
        )
        regions[text] = region
        cursor.x += width + 4
        return region
    }

    var count: Int { regions.count }

    private func clear() {
        regions.removeAll(keepingCapacity: true)
        cursor = (8, 0)
        let blank = [UInt8](repeating: 0, count: Self.size.width * Self.size.height)
        texture.replace(
            region: MTLRegionMake2D(0, 0, Self.size.width, Self.size.height), mipmapLevel: 0, withBytes: blank,
            bytesPerRow: Self.size.width
        )
        texture.replace(region: MTLRegionMake2D(0, 0, 6, 6), mipmapLevel: 0, withBytes: [UInt8](repeating: 255, count: 36), bytesPerRow: 6)
    }

    private static func uv(x: Int, y: Int, width: Int, height: Int) -> SIMD4<Float> {
        [Float(x) / Float(size.width), Float(y) / Float(size.height), Float(width) / Float(size.width), Float(height) / Float(size.height)]
    }

    /// A label as the GPU draws it: the unit square stretched over it, and where its word is in the texture.
    func instance(of label: Label, aspect: Float) -> LabelInstance {
        let region = label.text.map(region(for:)) ?? white
        let width = label.text == nil ? label.width : label.height * region.aspect
        switch label.place {
        case .world(let center):
            return LabelInstance(
                model: .translation(center) * .scale([width, label.height, 1]), uv: region.uv, color: label.color, space: .zero
            )
        case .screen(let center):
            // The picture is `aspect` times wider than tall, so a width in height's units shrinks by that much.
            return LabelInstance(
                model: .translation([center.x / aspect, center.y, 0]) * .scale([width / aspect, label.height, 1]), uv: region.uv,
                color: label.color, space: [1, 0, 0, 0]
            )
        }
    }
}
