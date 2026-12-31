// Icône Rade — trois voiles à l'abri derrière la jetée et son feu, en trame (charte Robōtariis).
// Rendu en basse résolution (128×128) puis agrandi au plus proche (×8).
// Usage : swift make_icon.swift sortie.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let N = 128, scale = 8, S = N * scale
let bayer: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

func noise(_ x: Int, _ y: Int) -> Double {
    var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
    h = (h ^ (h >> 13)) &* 1_274_126_177
    return Double((h ^ (h >> 16)) & 0xFFFF) / 65535.0
}
func threshold(_ x: Int, _ y: Int) -> Double { 0.65 * (bayer[y % 4][x % 4] + 0.5) / 16 + 0.35 * noise(x, y) }

typealias RGB = (Double, Double, Double)
let bg: RGB = (0x0A / 255.0, 0x0A / 255.0, 0x0A / 255.0)
let ink: RGB = (0xE8 / 255.0, 0xE4 / 255.0, 0xDC / 255.0)
let orange: RGB = (0xF9 / 255.0, 0x73 / 255.0, 0x16 / 255.0)

var low = [RGB?](repeating: nil, count: N * N)  // nil = transparent (hors squircle)
let c = Double(N) / 2

/// distance signée à la droite a→b, positive à droite du trajet (y vers le bas)
func side(_ p: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double {
    let d = (b.0 - a.0, b.1 - a.1), l = (d.0 * d.0 + d.1 * d.1).squareRoot()
    return (d.0 * (p.1 - a.1) - d.1 * (p.0 - a.0)) / l
}
// mât, bas de voile, tête, largeur, couleur
let boats: [(Double, Double, Double, Double, RGB)] = [(-0.62, 0.16, -0.34, 0.36, ink), (-0.16, 0.20, -0.66, 0.50, orange), (0.44, 0.14, -0.22, 0.28, ink)]

for y in 0..<N {
    for x in 0..<N {
        let px = (Double(x) + 0.5 - c) / (c * 0.80), py = (Double(y) + 0.5 - c) / (c * 0.80), p = (px, py)
        if pow(abs(px), 5) + pow(abs(py), 5) > 1 { continue }
        let t = threshold(x, y)
        var col = bg
        // la mer : quatre bandes de houle, de plus en plus rares
        if py > 0.50 {
            let wave = py + 0.018 * sin(px * 11 + py * 30), band = (wave - 0.50) / 0.105
            if band - floor(band) < 0.34, 0.95 - (py - 0.5) * 1.3 > t { col = ink }
        }
        for (mast, foot, head, wide, color) in boats {
            let k = (py - head) / (foot - head)         // 0 en tête, 1 au pied
            if k >= 0, k <= 1, px > mast + 0.03, px < mast + 0.03 + wide * pow(k, 0.85) { col = 1.15 - (px - mast) / wide * 0.75 > t ? color : bg }
            if abs(px - mast) < 0.016, py > head - 0.05, py < foot + 0.08 { col = ink }
            let h = (py - foot - 0.05) / 0.11
            if h >= 0, h <= 1, px > mast - 0.13 + 0.06 * h, px < mast + wide + 0.06 - 0.10 * h { col = ink }
        }
        // la jetée, et son feu
        if py > 0.36, py < 0.47, px > -0.02 { col = 0.9 - (py - 0.36) * 4 > t ? ink : bg }
        if px > 0.79, px < 0.87, py > -0.02, py < 0.36 { col = ink }
        if px > 0.76, px < 0.90, py > -0.13, py < -0.03 { col = orange }
        low[y * N + x] = col
    }
}
var pixels = [UInt8](repeating: 0, count: S * S * 4)
for y in 0..<S {
    for x in 0..<S {
        guard let p = low[(y / scale) * N + (x / scale)] else { continue }
        let i = (y * S + x) * 4
        pixels[i] = UInt8(min(255, p.0 * 255)); pixels[i + 1] = UInt8(min(255, p.1 * 255)); pixels[i + 2] = UInt8(min(255, p.2 * 255)); pixels[i + 3] = 255
    }
}
let ctx = CGContext(data: &pixels, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
