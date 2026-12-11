#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make-icon.swift <output-png-path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size = 1024
let rect = CGRect(x: 0, y: 0, width: size, height: size)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let ctx = NSGraphicsContext.current!.cgContext

// Inset macOS Big Sur / Sequoia icon squircle
let pad: CGFloat = 96
let iconRect = rect.insetBy(dx: pad, dy: pad)
let radius: CGFloat = 186
let path = CGPath(roundedRect: iconRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Subtle drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(path)
ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.09, blue: 0.11, alpha: 1).cgColor)
ctx.fillPath()
ctx.restoreGState()

// Background gradient (AltSlate deep charcoal plum)
ctx.saveGState()
ctx.addPath(path)
ctx.clip()
let colors = [
    NSColor(srgbRed: 0.21, green: 0.14, blue: 0.18, alpha: 1).cgColor,
    NSColor(srgbRed: 0.09, green: 0.08, blue: 0.10, alpha: 1).cgColor
] as CFArray
let space = CGColorSpaceCreateDeviceRGB()
if let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.midX, y: iconRect.minY),
        options: []
    )
}
ctx.restoreGState()

// Hairline inner border
ctx.saveGState()
ctx.addPath(path)
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// AltSlate Nickel Amber accent spine
let spineRect = CGRect(x: 276, y: 296, width: 58, height: 432)
let spinePath = CGPath(roundedRect: spineRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 28, color: NSColor(srgbRed: 1.0, green: 0.6, blue: 0.0, alpha: 0.45).cgColor)
ctx.addPath(spinePath)
ctx.setFillColor(NSColor(srgbRed: 1.0, green: 0.60, blue: 0.0, alpha: 1.0).cgColor)
ctx.fillPath()
ctx.restoreGState()

// Minimal reading lines (ivory/stone)
let lineSpecs: [(y: CGFloat, w: CGFloat, alpha: CGFloat)] = [
    (646, 360, 0.92),
    (544, 286, 0.72),
    (442, 340, 0.56),
    (340, 224, 0.40)
]

for spec in lineSpecs {
    let r = CGRect(x: 382, y: spec.y, width: spec.w, height: 44)
    let p = CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil)
    ctx.addPath(p)
    ctx.setFillColor(NSColor(srgbRed: 0.94, green: 0.92, blue: 0.90, alpha: spec.alpha).cgColor)
    ctx.fillPath()
}

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: outputPath))
