// Writes raw frames of the scene: for each time, cols, rows, then rgb+glyph
// and glow rgba per cell. render.py turns them into PNGs.
import Foundation

var cols = 189, rows = 62, seed: UInt64 = 7
var times: [Float] = [14.5]
var out = "frames.bin"
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    let v = args.isEmpty ? "" : args.removeFirst()
    switch a {
    case "--grid": let p = v.split(separator: "x").compactMap { Int($0) }; cols = p[0]; rows = p[1]
    case "--seed": seed = UInt64(v) ?? 7
    case "--times": times = v.split(separator: ",").compactMap { Float($0) }
    case "--out": out = v
    default: break
    }
}
let scene = ReefScene(cols: cols, rows: rows, cellAspect: 2, seed: seed)
scene.showHUD = false
var data = Data()
var t0: Float = 0
for t in times {
    var left = t - t0
    while left > 0 { let s = min(left, 0.05); scene.advance(s); left -= s }
    t0 = t
    scene.render()
    var hdr = [Int32(cols), Int32(rows)]
    data.append(Data(bytes: &hdr, count: 8))
    data.append(contentsOf: scene.cells)
    data.append(contentsOf: scene.glow)
}
try! data.write(to: URL(fileURLWithPath: out))
