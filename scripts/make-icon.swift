// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin

// Renders the app icon (1024 master + iconset sizes). Run: swift scripts/make-icon.swift <out.iconset>
import AppKit
import CoreGraphics

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> CGImage {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    // macOS squircle-ish plate with 100 px inset (Big Sur icon grid)
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.10, green: 0.11, blue: 0.20, alpha: 1), CGColor(srgbRed: 0.20, green: 0.16, blue: 0.38, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // sheet of paper
    let sheet = CGRect(x: 250, y: 215, width: 524, height: 600)
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: CGColor(gray: 0, alpha: 0.45))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(sheet)
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // overlapping CMY + spot ink discs, multiplied like real inks
    ctx.setBlendMode(.multiply)
    let discs: [(CGFloat, CGFloat, CGColor)] = [
        (440, 560, CGColor(srgbRed: 0, green: 0.68, blue: 0.94, alpha: 1)),
        (584, 560, CGColor(srgbRed: 0.93, green: 0, blue: 0.55, alpha: 1)),
        (512, 436, CGColor(srgbRed: 1, green: 0.93, blue: 0, alpha: 1)),
    ]
    for (x, y, c) in discs { ctx.setFillColor(c); ctx.fillEllipse(in: CGRect(x: x - 105, y: y - 105, width: 210, height: 210)) }
    ctx.setBlendMode(.normal)
    // trim box + crop marks
    let trim = sheet.insetBy(dx: 46, dy: 46)
    ctx.setStrokeColor(CGColor(srgbRed: 0.05, green: 0.75, blue: 0.15, alpha: 1)); ctx.setLineWidth(9)
    ctx.setLineDash(phase: 0, lengths: [26, 14]); ctx.stroke(trim); ctx.setLineDash(phase: 0, lengths: [])
    ctx.setStrokeColor(CGColor(gray: 0.95, alpha: 1)); ctx.setLineWidth(10); ctx.setLineCap(.round)
    for (cx, cy, dx, dy) in [(sheet.minX, sheet.minY, -1.0, -1.0), (sheet.maxX, sheet.minY, 1.0, -1.0), (sheet.minX, sheet.maxY, -1.0, 1.0), (sheet.maxX, sheet.maxY, 1.0, 1.0)] {
        let x = cx + CGFloat(dx) * 14, y = cy + CGFloat(dy) * 14
        ctx.strokeLineSegments(between: [CGPoint(x: x, y: cy - CGFloat(dy) * 46 + CGFloat(dy) * 46), CGPoint(x: x + CGFloat(dx) * 60, y: cy - CGFloat(dy) * 46 + CGFloat(dy) * 46)])
        ctx.strokeLineSegments(between: [CGPoint(x: cx, y: y), CGPoint(x: cx, y: y + CGFloat(dy) * 60)])
    }
    // gloss
    let gloss = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 0.16), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
    ctx.restoreGState()
    return ctx.makeImage()!
}

for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
                   ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    let rep = NSBitmapImageRep(cgImage: render(px))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
print("wrote \(out)")
