import AppKit
import CoreText
import Metal

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float ox, oy;      // top-left corner of the grid, pixels
    float cw, ch;      // cell size, pixels
    float gw, gh;      // grid size, cells
    float rw, rh;      // target size, pixels
    float time;
    float glow;
    float pad0, pad1;
};

struct VOut { float4 pos [[position]]; };

vertex VOut reef_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

fragment float4 reef_fragment(VOut in [[stage_in]],
                              constant Uniforms &u [[buffer(0)]],
                              texture2d<float> cells [[texture(0)]],
                              texture2d<float> atlas [[texture(1)]],
                              texture2d<float> glow [[texture(2)]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 frag = in.pos.xy;
    float2 uv = frag / float2(u.rw, u.rh);

    // deep water: a little lighter where the light comes in
    float3 col = mix(float3(0.016, 0.026, 0.050), float3(0.004, 0.006, 0.012), smoothstep(0.0, 0.9, uv.y));
    float2 v = uv - float2(0.5, 0.42);
    col *= 1.0 - 0.55 * dot(v, v);

    float2 px = frag - float2(u.ox, u.oy);
    float2 cf = px / float2(u.cw, u.ch);
    float3 halo = glow.sample(lin, cf / float2(u.gw, u.gh)).rgb;
    col += halo * u.glow;

    int2 ci = int2(floor(cf));
    if (ci.x >= 0 && ci.y >= 0 && ci.x < int(u.gw) && ci.y < int(u.gh)) {
        float4 c = cells.read(uint2(ci));
        int gi = int(c.a * 255.0 + 0.5);
        if (gi > 0) {
            int2 lp = int2(floor(px)) - ci * int2(int(u.cw), int(u.ch));
            float a = atlas.read(uint2(gi * int(u.cw) + lp.x, lp.y)).r;
            col = mix(col, c.rgb, a);
        }
    }
    return float4(col, 1.0);
}
"""

/// Draws the character grid of a scene with Metal: one full-screen pass that
/// looks every pixel up in a glyph atlas.
final class ReefRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private var atlas: MTLTexture?
    private var cellTex: MTLTexture?
    private var glowTex: MTLTexture?

    private(set) var cellW = 0
    private(set) var cellH = 0
    private(set) var cols = 0
    private(set) var rows = 0
    private(set) var targetSize = CGSize.zero
    private var originX: Float = 0
    private var originY: Float = 0

    var cellAspect: Float { cellW > 0 ? Float(cellH) / Float(cellW) : 2 }

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        self.device = device
        guard let q = device.makeCommandQueue() else { return nil }
        queue = q
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "reef_vertex")
            d.fragmentFunction = lib.makeFunction(name: "reef_fragment")
            d.colorAttachments[0].pixelFormat = pixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            NSLog("AsciiChristmas: shader setup failed: \(error)")
            return nil
        }
    }

    /// Choose a cell size for a target of the given size in pixels and build
    /// the atlas for it. Returns false if nothing changed.
    @discardableResult
    func layout(pixels: CGSize, scale: CGFloat) -> Bool {
        guard pixels.width >= 16, pixels.height >= 16 else { return false }
        if pixels == targetSize && atlas != nil { return false }
        targetSize = pixels
        let s = max(scale, 1)
        let wPt = pixels.width / s, hPt = pixels.height / s
        // at least ~110 columns and ~60 rows, whichever asks for smaller cells
        let cwPt = min(wPt / 110, hPt / 60 / 2)
        let cw = max(Int((cwPt * s).rounded()), 4)
        let ch = cw * 2
        let changed = cw != cellW || atlas == nil
        cellW = cw
        cellH = ch
        cols = Int((pixels.width / CGFloat(cw)).rounded(.up))
        rows = Int((pixels.height / CGFloat(ch)).rounded(.up))
        originX = Float((pixels.width - CGFloat(cols * cw)) / 2).rounded()
        originY = Float((pixels.height - CGFloat(rows * ch)) / 2).rounded()
        if changed { atlas = makeAtlas(cw: cw, ch: ch) }

        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: cols, height: rows, mipmapped: false)
        cd.usage = .shaderRead
        cellTex = device.makeTexture(descriptor: cd)
        glowTex = device.makeTexture(descriptor: cd)
        return true
    }

    private func makeAtlas(cw: Int, ch: Int) -> MTLTexture? {
        let n = 96
        let w = cw * n, h = ch
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)

        // size the font so that one advance is exactly one cell
        let probe = NSFont.monospacedSystemFont(ofSize: 100, weight: .medium) as CTFont
        var zero: [UniChar] = [48]
        var pg: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(probe, &zero, &pg, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(probe, .horizontal, &pg, &adv, 1)
        let ratio = adv.width > 1 ? adv.width / 100 : 0.6
        let size = CGFloat(cw) / ratio
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .medium) as CTFont
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let baseline = ((CGFloat(ch) - (ascent + descent)) / 2 + descent).rounded()

        for i in 1..<95 {
            var uc: [UniChar] = [UniChar(32 + i)]
            var g: [CGGlyph] = [0]
            guard CTFontGetGlyphsForCharacters(font, &uc, &g, 1) else { continue }
            var at = [CGPoint(x: CGFloat(i * cw), y: baseline)]
            ctx.saveGState()
            ctx.clip(to: CGRect(x: i * cw, y: 0, width: cw, height: ch))
            CTFontDrawGlyphs(font, &g, &at, 1, ctx)
            ctx.restoreGState()
        }

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d), let data = ctx.data else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return tex
    }

    /// Encode one frame of `scene` into `pass`; the scene must have been
    /// built for this renderer's grid.
    func draw(scene: ReefScene, pass: MTLRenderPassDescriptor, present drawable: MTLDrawable?) -> MTLCommandBuffer? {
        guard let atlas = atlas, let cellTex = cellTex, let glowTex = glowTex,
              scene.cols == cols, scene.rows == rows,
              let cmd = queue.makeCommandBuffer()
        else { return nil }

        let region = MTLRegionMake2D(0, 0, cols, rows)
        scene.cells.withUnsafeBytes {
            cellTex.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
        }
        scene.glow.withUnsafeBytes {
            glowTex.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
        }

        var u: [Float] = [
            originX, originY, Float(cellW), Float(cellH),
            Float(cols), Float(rows), Float(targetSize.width), Float(targetSize.height),
            scene.time, 0.34, 0, 0,
        ]
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Float>.stride * u.count, index: 0)
        enc.setFragmentTexture(cellTex, index: 0)
        enc.setFragmentTexture(atlas, index: 1)
        enc.setFragmentTexture(glowTex, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        if let drawable = drawable { cmd.present(drawable) }
        cmd.commit()
        return cmd
    }
}
