#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]

func renderIconPNG(size: Int) -> Data {
    let scale = CGFloat(size) / 1024.0

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: scale, y: scale)

    let fullRect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let cardRect = fullRect.insetBy(dx: 100, dy: 100)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 192, cornerHeight: 192, transform: nil)

    // Soft outer shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 44, color: CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.50))
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip card
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    // Pure Apple-style obsidian metallic graphite backdrop
    let bgColors = [
        CGColor(red: 0.155, green: 0.155, blue: 0.170, alpha: 1.0),
        CGColor(red: 0.082, green: 0.082, blue: 0.092, alpha: 1.0),
        CGColor(red: 0.045, green: 0.045, blue: 0.052, alpha: 1.0)
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: cardRect.midX, y: cardRect.maxY), end: CGPoint(x: cardRect.midX, y: cardRect.minY), options: [])
    }

    // Subtle top specular sheen
    let sheenColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.02),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawRadialGradient(
            sheen,
            startCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY - 60),
            startRadius: 20,
            endCenter: CGPoint(x: cardRect.midX, y: cardRect.maxY - 60),
            endRadius: 560,
            options: []
        )
    }

    // Subtle frosted cinema aperture ring
    let center = CGPoint(x: 512, y: 512)
    let discRect = CGRect(x: center.x - 246, y: center.y - 246, width: 492, height: 492)
    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.055))
    ctx.fillEllipse(in: discRect)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.18))
    ctx.setLineWidth(4.5)
    ctx.strokeEllipse(in: discRect)

    // Crisp silver-white play emblem with delicate warm sheen
    let playPath = CGMutablePath()
    let p1 = CGPoint(x: center.x - 84, y: center.y + 130)
    let p2 = CGPoint(x: center.x + 152, y: center.y)
    let p3 = CGPoint(x: center.x - 84, y: center.y - 130)
    playPath.move(to: CGPoint(x: (p1.x + p3.x) * 0.5, y: (p1.y + p3.y) * 0.5))
    playPath.addArc(tangent1End: p1, tangent2End: p2, radius: 34)
    playPath.addArc(tangent1End: p2, tangent2End: p3, radius: 34)
    playPath.addArc(tangent1End: p3, tangent2End: p1, radius: 34)
    playPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 34, color: CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.55))
    ctx.addPath(playPath)
    ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(playPath)
    ctx.clip()
    let triColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.89, green: 0.89, blue: 0.92, alpha: 1.0)
    ] as CFArray
    if let triGrad = CGGradient(colorsSpace: colorSpace, colors: triColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(triGrad, start: CGPoint(x: center.x, y: center.y + 140), end: CGPoint(x: center.x, y: center.y - 140), options: [])
    }
    ctx.restoreGState()

    // Crisp rim highlight
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.20))
    ctx.setLineWidth(5)
    ctx.addPath(cardPath)
    ctx.strokePath()
    ctx.restoreGState()

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])!
}

let entries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512)
]

var cache: [Int: Data] = [:]
var body = Data()

func appendBigEndian(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

for (tag, sz) in entries {
    let png = cache[sz] ?? {
        let d = renderIconPNG(size: sz)
        cache[sz] = d
        return d
    }()
    body.append(contentsOf: tag.utf8)
    appendBigEndian(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendBigEndian(UInt32(8 + body.count), to: &icns)
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outputPath))
print("Generated valid ICNS (\(icns.count) bytes) at \(outputPath)")
