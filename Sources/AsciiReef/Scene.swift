import Foundation
import simd

/// Everything in the water, and the pass that turns it into characters.
final class ReefScene {
    let cols: Int
    let rows: Int
    let buf: CellBuffer
    private(set) var cam = Camera()
    private(set) var time: Float = 0
    var showHUD = true
    /// How far down the fish swims, 0...1: 0 is all the way to the sand,
    /// 1 keeps it at the top of its range.
    var lowest: Float {
        get { bounds.lowest }
        set { bounds.lowest = clampf(newValue, 0, 1) }
    }

    let fish = Fish()
    let anemone: Anemone
    private(set) var charCount = 0

    /// rgb + glyph index (0 = nothing, otherwise ASCII code - 32), one per cell
    private(set) var cells: [UInt8]
    /// soft light around the characters, rgba per cell
    private(set) var glow: [UInt8]

    private struct Snow { var p: V3; var ph: Float; var sp: Float; var drift: Float }
    private struct Bubble { var p: V3; var v: Float; var ph: Float; var size: Float; var delay: Float }
    private struct Cane { var base: V3; var height: Float; var hook: Float; var side: Float }
    private struct Present { var base: V3; var w: Float; var h: Float; var d: Float; var paper: V3; var ribbon: V3 }

    private var rng: RNG
    private var snow: [Snow] = []
    private var bubbles: [Bubble] = []
    private var canes: [Cane] = []
    private var presents: [Present] = []
    private var nextBurst: Float = 5
    private var acc: Float = 0
    private let visW: Float
    private let visH: Float
    private let topY: Float
    private var bounds: SwimBounds
    private var glowA: [V3]
    private var glowB: [V3]

    init(cols: Int, rows: Int, cellAspect: Float, seed: UInt64) {
        self.cols = max(cols, 8)
        self.rows = max(rows, 4)
        buf = CellBuffer(cols: self.cols, rows: self.rows)
        rng = RNG(seed)
        cells = [UInt8](repeating: 0, count: self.cols * self.rows * 4)
        glow = [UInt8](repeating: 0, count: self.cols * self.rows * 4)
        glowA = [V3](repeating: .zero, count: self.cols * self.rows)
        glowB = glowA

        // Fit the view: a landscape screen shows more water to the sides,
        // a portrait one more water above.
        let gridAspect = Float(self.cols) / (Float(self.rows) * cellAspect)
        let landscape = gridAspect >= 2.5 / 2.35
        if landscape {
            visH = 2.35
            visW = visH * gridAspect
        } else {
            visW = 2.5
            visH = visW / gridAspect
        }
        let horizon: Float = landscape ? 0.69 : 0.74
        cam.aspect = cellAspect
        cam.focal = Float(self.rows) * cam.pos.z / visH
        cam.cx = Float(self.cols) / 2
        cam.cy = Float(self.rows) * horizon
        topY = cam.pos.y + horizon * visH

        let rx = clampf(visW * 0.24, 0.7, 1.1)
        anemone = Anemone(rx: rx, rz: 0.7, count: Int(36 * rx / 0.9), rng: &rng)
        bounds = SwimBounds(
            halfW: min(visW * 0.5, 3.8), top: min(topY, 3.6), eye: cam.pos,
            yLo: 0.30, zLo: -0.7, zHi: 1.1, home: rx, homeZ: anemone.rz)

        for _ in 0..<Int(150 * max(visW, visH) / 2.7) {
            snow.append(Snow(
                p: V3(rng.range(-visW, visW), rng.range(0.05, topY + 0.3), rng.range(-3, 3.2)),
                ph: rng.range(0, TAU), sp: rng.range(0.4, 1.6), drift: rng.range(0.6, 1.4)))
        }

        // candy canes stuck in the sand beside the anemone, and presents
        // left at its foot
        let spots: [Float] = landscape ? [-1.0, 1.0, -1.75] : [-1.0, 1.0]
        for side in spots {
            let x = side * (rx + rng.range(0.35, 0.6))
            if abs(x) > visW * 0.5 + 0.2 { continue }
            canes.append(Cane(base: V3(x, 0, rng.range(-0.4, -0.1)), height: rng.range(0.42, 0.62),
                              hook: rng.range(0.09, 0.12), side: rng.uni() < 0.5 ? -1 : 1))
        }
        let papers = [rgb(40, 150, 80), rgb(210, 40, 50), rgb(70, 110, 230), rgb(235, 235, 240)]
        let ribbons = [rgb(255, 205, 60), rgb(255, 245, 230), rgb(255, 70, 80), rgb(220, 40, 50)]
        let gifts: [(Float, Float)] = landscape ? [(-0.62, 1.15), (0.55, 1.2), (1.45, 0.75)] : [(-0.55, 1.1), (0.5, 1.2)]
        let first = rng.int(papers.count)
        for (k, g) in gifts.enumerated() {
            let pick = (first + k) % papers.count
            presents.append(Present(
                base: V3(g.0 * rx / 0.9, 0, g.1), w: rng.range(0.2, 0.3), h: rng.range(0.13, 0.22),
                d: rng.range(0.16, 0.24), paper: papers[pick], ribbon: ribbons[pick]))
        }

        fish.pos = V3(rx * 0.9, 1.5, 0.6)
        // let the arms settle before the first frame
        for _ in 0..<90 { tick(1 / 60) }
    }

    // MARK: simulation

    func advance(_ dt: Float) {
        acc += min(max(dt, 0), 0.1)
        let h: Float = 1 / 60
        while acc >= h {
            acc -= h
            tick(h)
        }
    }

    private func tick(_ h: Float) {
        time += h
        fish.update(dt: h, t: time, rng: &rng, bounds: bounds)
        anemone.step(dt: h, t: time, fish: fish)

        for i in 0..<snow.count {
            var s = snow[i]
            // snow, drifting down and rocking from side to side
            s.p.x += (0.02 * s.drift + 0.06 * sin(time * 0.7 * s.drift + s.ph)) * h
            s.p.y -= (0.07 + 0.06 * s.sp) * h
            if s.p.x > visW { s.p.x -= 2 * visW }
            if s.p.y < 0.03 {
                s.p.y = topY + 0.3
                s.p.x = rng.range(-visW, visW)
            }
            snow[i] = s
        }

        if time >= nextBurst {
            nextBurst = time + rng.range(6, 15)
            let o = V3(rng.range(-bounds.halfW, bounds.halfW) * 0.9, 0.05, rng.range(-0.6, 1.4))
            var delay: Float = 0
            for _ in 0..<(4 + rng.int(6)) {
                bubbles.append(Bubble(
                    p: o + V3(rng.range(-0.05, 0.05), 0, rng.range(-0.05, 0.05)),
                    v: rng.range(0.28, 0.5), ph: rng.range(0, TAU), size: rng.range(0.15, 0.8), delay: delay))
                delay += rng.range(0.1, 0.45)
            }
        }
        var k = 0
        while k < bubbles.count {
            if bubbles[k].delay > 0 {
                bubbles[k].delay -= h
            } else {
                bubbles[k].p.y += bubbles[k].v * h
                bubbles[k].p.x += 0.07 * sin(time * 3.1 + bubbles[k].ph) * h
                bubbles[k].size += 0.06 * h
            }
            if bubbles[k].p.y > topY + 0.3 {
                bubbles.remove(at: k)
            } else {
                k += 1
            }
        }
    }

    // MARK: drawing

    func render() {
        // the eye drifts a little, enough for the layers to slide over each other
        cam.pos.x = 0.22 * sin(time * 0.045)
        cam.pos.y = 0.45 + 0.03 * sin(time * 0.037)

        buf.clear()
        anemone.draw(buf, cam)
        fish.draw(buf, cam, time: time)
        drawStar()
        drawCanes()
        drawPresents()
        drawParticles()
        resolve()
        if showHUD { drawHUD() }
        pack()
    }

    /// A gold star on the tallest arm: rays that pulse, a bright heart.
    private func drawStar() {
        let c = anemone.starPos
        let pulse = 0.8 + 0.2 * sin(time * 2.1)
        let gold = rgb(255, 214, 80)
        let core = cam.project(c)
        let f = 0.55 + 0.45 * fog(core.z)
        for k in 0..<5 {
            let ang = Float(k) / 5 * TAU + 0.12 * sin(time * 0.3)
            let len: Float = 0.16 * pulse
            let tip = c + V3(sin(ang) * len, cos(ang) * len, 0)
            var a = core, b = cam.project(tip)
            a.z -= 0.03
            b.z -= 0.03
            buf.stroke(a, b, gold * (0.85 * f))
            buf.plot(V3(b.x, b.y, b.z - 0.001), ch("*"), gold * f)
        }
        // short rays between the points, for the twinkle
        for k in 0..<5 {
            let ang = (Float(k) + 0.5) / 5 * TAU
            let len: Float = 0.08 * (0.6 + 0.4 * sin(time * 3.3 + Float(k)))
            var b = cam.project(c + V3(sin(ang) * len, cos(ang) * len, 0))
            b.z -= 0.03
            buf.plot(b, ch("."), gold * (0.7 * f))
        }
        buf.plot(V3(core.x, core.y, core.z - 0.05), ch("@"), rgb(255, 250, 220) * f)
    }

    /// Candy canes: a stem and a hook, two cells thick, striped red and
    /// white along their length.
    private func drawCanes() {
        let red = rgb(232, 36, 48), white = rgb(250, 246, 246)
        for cn in canes {
            // the path in world units: up the stem, then round the hook
            var pts = [V3]()
            let steps = 60
            let stem = cn.height - cn.hook
            for k in 0...steps {
                pts.append(cn.base + V3(0, stem * Float(k) / Float(steps), 0))
            }
            let hc = cn.base + V3(cn.side * cn.hook, stem, 0)
            for k in 1...steps / 2 {
                let a = Float.pi * Float(k) / Float(steps / 2)
                pts.append(hc + V3(-cn.side * cn.hook * cos(a), cn.hook * sin(a), 0))
            }
            var arc: Float = 0
            var prev = pts[0]
            for p in pts {
                arc += simd_length(p - prev)
                prev = p
                let sp = cam.project(p)
                let lit = 0.55 + 0.45 * fog(sp.z)
                // the stripes run round the cane at a slant
                for dc in 0..<2 {
                    let band = Int((arc * 22 + Float(dc) * 0.5).rounded(.down)) & 1
                    let col = (band == 0 ? red : white) * lit * (dc == 0 ? 1 : 0.8)
                    buf.plot(V3(sp.x + Float(dc) - 0.5, sp.y, sp.z), band == 0 ? ch("#") : ch("="), col)
                }
            }
        }
    }

    /// Wrapped boxes on the sand, a ribbon each way and a bow on top.
    private func drawPresents() {
        for g in presents {
            let c0 = cam.project(g.base + V3(-g.w / 2, 0, g.d / 2))
            let c1 = cam.project(g.base + V3(g.w / 2, g.h, g.d / 2))
            let top = cam.project(g.base + V3(-g.w / 2, g.h, -g.d / 2))
            let x0 = Int(c0.x.rounded()), x1 = Int(c1.x.rounded())
            let yb = Int(c0.y.rounded()), yt = Int(c1.y.rounded())
            let ytop = min(Int(top.y.rounded()), yt - 1)
            let mid = (x0 + x1) / 2, midY = (yb + yt) / 2
            let lit = 0.55 + 0.45 * fog(c0.z)
            if x1 - x0 < 3 || yb - yt < 2 { continue }
            // the lid seen from above, then the front
            for y in ytop...yb {
                for x in x0...x1 {
                    let onLid = y < yt
                    let edge = x == x0 || x == x1 || y == yb
                    let rib = x == mid || (!onLid && y == midY)
                    var g8: UInt8 = onLid ? ch(":") : ch("#")
                    var col = g.paper * (onLid ? 0.95 : 0.75)
                    if edge && !onLid { g8 = x == x0 || x == x1 ? ch("|") : ch("_"); col = g.paper * 0.6 }
                    if onLid && y == ytop { g8 = ch("_"); col = g.paper * 0.8 }
                    if rib { g8 = x == mid ? ch("|") : ch("="); col = g.ribbon }
                    buf.plot(V3(Float(x) + 0.5, Float(y) + 0.5, c0.z), g8, col * lit)
                }
            }
            // the bow
            let by = Float(ytop) - 0.5
            for (dx, gl) in [(-1, ch("\\")), (0, ch("o")), (1, ch("/"))] {
                buf.plot(V3(Float(mid + dx) + 0.5, by, c0.z - 0.01), gl, g.ribbon * lit)
            }
        }
    }

    private func drawParticles() {
        let blue = rgb(214, 228, 255)
        for s in snow {
            let p = cam.project(s.p)
            if p.z < 0.6 { continue }
            let w = 0.5 + 0.5 * sin(time * s.sp + s.ph)
            let b = 0.3 + 0.7 * w * w
            let g: UInt8 = b < 0.5 ? ch(".") : (b < 0.8 ? ch("+") : ch("*"))
            buf.plot(p, g, blue * (b * (0.45 + 0.55 * fog(p.z))))
        }
        let pale = rgb(170, 214, 255)
        for b in bubbles where b.delay <= 0 {
            let p = cam.project(b.p)
            if p.z < 0.6 { continue }
            let g: UInt8 = b.size < 0.4 ? ch(".") : (b.size < 0.75 ? ch("o") : ch("O"))
            buf.plot(p, g, pale * (0.85 * fog(p.z)))
        }
    }

    /// What shows through where nothing was drawn: shafts of light and the
    /// dotted sand.
    @inline(__always) private func background(_ c: Int, _ r: Int) -> (UInt8, V3) {
        let dr = Float(r) + 0.5 - cam.cy
        if dr > 0.6 && c & 1 == 0 {
            let zd = cam.focal * cam.pos.y / dr
            if zd < 24 {
                let wx = cam.pos.x + (Float(c) + 0.5 - cam.cx) / (cam.focal * cam.aspect) * zd
                let wz = cam.pos.z - zd
                var b = 0.2 + 0.8 * vnoise(wx * 1.25 + time * 0.07, wz * 1.25 - time * 0.05)
                b *= smooth(24, 8, zd)
                // it is dark under the anemone
                let ex = wx / (anemone.rx * 1.25), ez = wz / 1.0
                b *= 0.15 + 0.85 * smooth(0.45, 1.25, (ex * ex + ez * ez).squareRoot())
                if b > 0.1 {
                    let g: UInt8 = b > 0.52 ? ch(":") : ch(".")
                    return (g, V3(0.56, 0.58, 0.68) * (0.3 + 0.55 * b))
                }
            }
        }

        return (0, .zero)
    }

    private func resolve() {
        var n = 0
        let armN = Float(Anemone.ramp.count)
        let bodyN = Float(Fish.ramp.count)
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                switch buf.mat[i] {
                case Mat.empty:
                    let (g, col) = background(c, r)
                    buf.glyph[i] = g
                    buf.color[i] = col

                case Mat.direct:
                    n += 1

                case Mat.body:
                    n += 1
                    let l = buf.lum[i]
                    let (base, mark) = Fish.skin(buf.par[i])
                    if mark == 3 {
                        // the dark edge of a bar
                        buf.glyph[i] = ch("|")
                        buf.color[i] = base * (0.45 + 0.5 * l)
                        continue
                    }
                    if mark == 4 {
                        buf.glyph[i] = ch("_")
                        buf.color[i] = base * (0.5 + 0.5 * l)
                        continue
                    }
                    if mark == 2 {
                        buf.glyph[i] = ch("@")
                        buf.color[i] = base
                        continue
                    }
                    if mark == 1 {
                        buf.glyph[i] = ch("0")
                        buf.color[i] = base * min(1, 0.6 + 0.6 * l)
                        continue
                    }
                    let e = buf.rim(c, r)
                    if e.edge && l < 0.5 {
                        buf.glyph[i] = rimGlyph(e.gx, e.gy, round: true)
                        buf.color[i] = base * (0.3 + 0.6 * l)
                    } else {
                        let k = min(Int(pow(l, 0.85) * bodyN), Fish.ramp.count - 1)
                        buf.glyph[i] = Fish.ramp[k]
                        buf.color[i] = base * (0.36 + 0.7 * l)
                    }

                case Mat.hat:
                    n += 1
                    let l = buf.lum[i]
                    let fur = buf.par[i].y > 0.5
                    let base = fur ? Fish.hatFur : Fish.hatRed
                    let e = buf.rim(c, r)
                    if e.edge && l < 0.55 {
                        buf.glyph[i] = rimGlyph(e.gx, e.gy, round: true)
                        buf.color[i] = base * (0.35 + 0.6 * l)
                    } else if fur {
                        let k = min(Int(l * 4), 3)
                        buf.glyph[i] = Array("o%&@".utf8)[k]
                        buf.color[i] = base * (0.5 + 0.5 * l)
                    } else {
                        let k = min(Int(pow(l, 0.85) * bodyN), Fish.ramp.count - 1)
                        buf.glyph[i] = Fish.ramp[k]
                        buf.color[i] = base * (0.36 + 0.7 * l)
                    }

                case Mat.arm:
                    let l = buf.lum[i]
                    let p = buf.par[i]
                    let a = Int(buf.oid[i]) - 100
                    if p.x > 0.9 && a >= 0 && a < anemone.arms.count && a != anemone.starArm {
                        // the bulb on the tip
                        n += 1
                        let (bc, on) = anemone.bulb(a, time)
                        let k = min(Int(on * 3.2), 3)
                        buf.glyph[i] = Array("o0O@".utf8)[k]
                        buf.color[i] = bc * min(0.45 + 0.75 * on * (0.6 + 0.4 * l), 1.2)
                        continue
                    }
                    let e = buf.rim(c, r)
                    if e.edge {
                        n += 1
                        let g: UInt8
                        if abs(e.gx) + abs(e.gy) < 0.5 {
                            g = strokeGlyph(p.y, p.z)
                        } else {
                            g = rimGlyph(e.gx, e.gy, round: false)
                        }
                        let lb = max(l, 0.17)
                        buf.glyph[i] = g
                        buf.color[i] = lerp(Anemone.dimTint, Anemone.tipTint, smooth(0.15, 0.7, lb)) * (0.3 + 0.7 * lb)
                    } else if l < 0.09 {
                        buf.glyph[i] = 0
                        buf.color[i] = .zero
                    } else {
                        n += 1
                        let k = min(Int(pow(l, 0.8) * armN), Anemone.ramp.count - 1)
                        buf.glyph[i] = Anemone.ramp[k]
                        buf.color[i] = lerp(Anemone.dimTint, Anemone.tipTint, smooth(0.1, 0.65, l)) * (0.3 + 0.72 * l)
                    }

                default:
                    break
                }
            }
        }
        charCount = n
    }

    private func drawHUD() {
        guard rows > 24, cols > 60 else { return }
        let text = String(format: "tail %.1f Hz   speed %.2f   chars %d", fish.hz, fish.speed, charCount)
        let row = 2
        var col = 4
        let tint = V3(0.50, 0.55, 0.63)
        for b in text.utf8 {
            if col >= cols - 1 { break }
            let i = row * cols + col
            buf.glyph[i] = b == 32 ? 0 : b
            buf.color[i] = tint
            col += 1
        }
    }

    @inline(__always) private func ink(_ g: UInt8) -> Float {
        switch g {
        case 0, 32: return 0
        case 46, 44, 39, 96: return 0.3            // . , ' `
        case 45, 95, 58, 59, 47, 92, 124, 40, 41, 43, 61, 42: return 0.6
        default: return 1
        }
    }

    private func pack() {
        let n = cols * rows
        for i in 0..<n {
            let g = buf.glyph[i]
            let c = buf.color[i]
            cells[i * 4] = UInt8(clamp01(c.x) * 255)
            cells[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
            cells[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
            cells[i * 4 + 3] = g > 32 && g < 127 ? g - 32 : 0
            glowA[i] = c * ink(g)
        }
        // blur: wide across, narrow down (cells are twice as tall as wide)
        blurH(&glowA, &glowB, 3)
        blurH(&glowB, &glowA, 2)
        blurV(&glowA, &glowB, 1)
        blurV(&glowB, &glowA, 1)
        for i in 0..<n {
            let c = glowA[i]
            glow[i * 4] = UInt8(clamp01(c.x) * 255)
            glow[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
            glow[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
            glow[i * 4 + 3] = 255
        }
    }

    private func blurH(_ src: inout [V3], _ dst: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for r in 0..<rows {
            let o = r * cols
            var sum = V3.zero
            for c in -rad...rad { sum += src[o + min(max(c, 0), cols - 1)] }
            for c in 0..<cols {
                dst[o + c] = sum * k
                sum += src[o + min(c + rad + 1, cols - 1)] - src[o + max(c - rad, 0)]
            }
        }
    }

    private func blurV(_ src: inout [V3], _ dst: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for c in 0..<cols {
            var sum = V3.zero
            for r in -rad...rad { sum += src[min(max(r, 0), rows - 1) * cols + c] }
            for r in 0..<rows {
                dst[r * cols + c] = sum * k
                sum += src[min(r + rad + 1, rows - 1) * cols + c] - src[max(r - rad, 0) * cols + c]
            }
        }
    }

    /// The frame as plain text (for tests and curiosity).
    func text() -> String {
        var out = ""
        for r in 0..<rows {
            var line = [UInt8]()
            for c in 0..<cols {
                let g = buf.glyph[r * cols + c]
                line.append(g > 32 && g < 127 ? g : 32)
            }
            out += String(decoding: line, as: UTF8.self) + "\n"
        }
        return out
    }
}
