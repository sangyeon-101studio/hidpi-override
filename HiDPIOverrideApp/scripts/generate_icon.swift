#!/usr/bin/env swift
// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import AppKit
import CoreGraphics
import Foundation

// Renders a crisp, macOS-style 1024x1024 ultrawide HiDPI app icon and compiles AppIcon.icns via iconutil.

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output-icns-path> [preview-png-path]\n", stderr)
    exit(2)
}

let outputICNS = URL(fileURLWithPath: args[1])
let previewPNG = args.count >= 3 ? URL(fileURLWithPath: args[2]) : nil

func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        fatalError("No CGContext")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS icon inset (~9.8% margin around 1024px canvas so Dock sizing matches system apps)
    let pad = s * 0.098
    let tileRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = tileRect.width * 0.225

    // Subtle outer drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.032,
        color: NSColor(calibratedWhite: 0, alpha: 0.34).cgColor
    )
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle tile
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    // Rich deep-slate to cobalt-indigo gradient background
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.14, green: 0.20, blue: 0.36, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.20, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.13, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: []
        )
    }

    // Soft cyan/blue radial glow behind monitor
    let glowColors = [
        NSColor(calibratedRed: 0.24, green: 0.62, blue: 1.0, alpha: 0.34).cgColor,
        NSColor(calibratedRed: 0.24, green: 0.62, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: tileRect.midX, y: tileRect.midY + tileRect.height * 0.06)
        ctx.drawRadialGradient(
            glowGrad,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: tileRect.width * 0.48,
            options: []
        )
    }

    // Subtle inner top specular rim
    ctx.addPath(tilePath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor)
    ctx.setLineWidth(max(1.5, s * 0.008))
    ctx.strokePath()

    // Ultrawide 21:9 monitor silhouette
    let monW = tileRect.width * 0.78
    let monH = monW * 0.48
    let monX = tileRect.midX - monW / 2
    let monY = tileRect.midY - monH * 0.36
    let bezelRect = CGRect(x: monX, y: monY, width: monW, height: monH)
    let bezelRadius = monH * 0.12

    // Monitor stand neck + foot
    let neckW = monW * 0.11
    let neckH = monH * 0.22
    let neckRect = CGRect(x: tileRect.midX - neckW / 2, y: monY - neckH + monH * 0.04, width: neckW, height: neckH)
    let standGradColors = [
        NSColor(calibratedRed: 0.56, green: 0.62, blue: 0.72, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.35, green: 0.40, blue: 0.49, alpha: 1.0).cgColor
    ] as CFArray
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: neckRect, cornerWidth: neckW * 0.2, cornerHeight: neckW * 0.2, transform: nil))
    ctx.clip()
    if let standGrad = CGGradient(colorsSpace: colorSpace, colors: standGradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            standGrad,
            start: CGPoint(x: neckRect.midX, y: neckRect.maxY),
            end: CGPoint(x: neckRect.midX, y: neckRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    let footW = monW * 0.38
    let footH = max(2.0, monH * 0.075)
    let footRect = CGRect(x: tileRect.midX - footW / 2, y: neckRect.minY - footH * 0.35, width: footW, height: footH)
    let footPath = CGPath(roundedRect: footRect, cornerWidth: footH * 0.5, cornerHeight: footH * 0.5, transform: nil)
    ctx.addPath(footPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.68, green: 0.74, blue: 0.84, alpha: 0.95).cgColor)
    ctx.fillPath()

    // Monitor bezel shadow + metallic frame
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.025,
        color: NSColor(calibratedWhite: 0, alpha: 0.45).cgColor
    )
    let bezelPath = CGPath(roundedRect: bezelRect, cornerWidth: bezelRadius, cornerHeight: bezelRadius, transform: nil)
    ctx.addPath(bezelPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.80, green: 0.85, blue: 0.93, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Inner display glass
    let bezelInset = max(1.5, monW * 0.028)
    let screenRect = bezelRect.insetBy(dx: bezelInset, dy: bezelInset)
    let screenRadius = min(max(2.0, bezelRadius - bezelInset * 0.6), min(screenRect.width, screenRect.height) / 2)
    let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenRadius, cornerHeight: screenRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()

    let screenColors = [
        NSColor(calibratedRed: 0.08, green: 0.52, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.16, green: 0.32, blue: 0.82, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.11, green: 0.18, blue: 0.48, alpha: 1.0).cgColor
    ] as CFArray
    if let screenGrad = CGGradient(colorsSpace: colorSpace, colors: screenColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            screenGrad,
            start: CGPoint(x: screenRect.minX, y: screenRect.maxY),
            end: CGPoint(x: screenRect.maxX, y: screenRect.minY),
            options: []
        )
    }

    // Subtle HiDPI crisp grid split (left faint grid vs right crisp Retina sheen)
    if size >= 64 {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.12).cgColor)
        ctx.setLineWidth(max(1.0, s * 0.0025))
        let step = screenRect.height / 5.0
        var x = screenRect.minX + step
        while x < screenRect.maxX {
            ctx.move(to: CGPoint(x: x, y: screenRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: screenRect.maxY))
            x += step
        }
        var y = screenRect.minY + step
        while y < screenRect.maxY {
            ctx.move(to: CGPoint(x: screenRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: screenRect.maxX, y: y))
            y += step
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Diagonal glass reflection
    ctx.saveGState()
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: screenRect.minX, y: screenRect.maxY))
    sheen.addLine(to: CGPoint(x: screenRect.minX + screenRect.width * 0.55, y: screenRect.maxY))
    sheen.addLine(to: CGPoint(x: screenRect.minX + screenRect.width * 0.25, y: screenRect.minY))
    sheen.addLine(to: CGPoint(x: screenRect.minX, y: screenRect.minY))
    sheen.closeSubpath()
    ctx.addPath(sheen)
    ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.10).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp "2×" label inside monitor screen
    let twoXFontSize = screenRect.height * 0.56
    let twoXAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: twoXFontSize, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let twoXStr = NSAttributedString(string: "2×", attributes: twoXAttrs)
    let twoXSize = twoXStr.size()
    let twoXOrigin = CGPoint(
        x: screenRect.midX - twoXSize.width / 2,
        y: screenRect.midY - twoXSize.height / 2 + screenRect.height * 0.02
    )
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.006),
        blur: s * 0.016,
        color: NSColor(calibratedWhite: 0, alpha: 0.35).cgColor
    )
    twoXStr.draw(at: twoXOrigin)
    ctx.restoreGState()

    ctx.restoreGState() // end screen clip

    // Bottom "HiDPI" pill badge (readable at >= 64px)
    if size >= 64 {
        let badgeW = tileRect.width * 0.44
        let badgeH = tileRect.height * 0.145
        let badgeRect = CGRect(
            x: tileRect.midX - badgeW / 2,
            y: tileRect.minY + tileRect.height * 0.095,
            width: badgeW,
            height: badgeH
        )
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeH / 2, cornerHeight: badgeH / 2, transform: nil)
        ctx.addPath(badgePath)
        ctx.setFillColor(NSColor(calibratedRed: 0.18, green: 0.62, blue: 1.0, alpha: 0.24).cgColor)
        ctx.fillPath()
        ctx.addPath(badgePath)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.50, green: 0.80, blue: 1.0, alpha: 0.60).cgColor)
        ctx.setLineWidth(max(1.0, s * 0.004))
        ctx.strokePath()

        let labelFontSize = badgeH * 0.62
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: labelFontSize, weight: .bold),
            .foregroundColor: NSColor(calibratedRed: 0.86, green: 0.95, blue: 1.0, alpha: 1.0)
        ]
        let labelStr = NSAttributedString(string: "HiDPI", attributes: labelAttrs)
        let labelSize = labelStr.size()
        labelStr.draw(at: CGPoint(
            x: badgeRect.midX - labelSize.width / 2,
            y: badgeRect.midY - labelSize.height / 2
        ))
    }

    ctx.restoreGState() // end tile clip
    return image
}

func savePNG(_ image: NSImage, pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bitmap creation failed"])
    }
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    try png.write(to: url)
}

let fm = FileManager.default
let tempRoot = fm.temporaryDirectory.appendingPathComponent("HiDPIAppIcon-\(UUID().uuidString)")
let iconsetDir = tempRoot.appendingPathComponent("AppIcon.iconset")
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tempRoot) }

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    let img = renderIcon(size: spec.pixels)
    try savePNG(img, pixels: spec.pixels, to: iconsetDir.appendingPathComponent(spec.name))
    if spec.pixels == 1024, let previewPNG {
        try fm.createDirectory(at: previewPNG.deletingLastPathComponent(), withIntermediateDirectories: true)
        try savePNG(img, pixels: 1024, to: previewPNG)
    }
}

try fm.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with code \(proc.terminationStatus)\n", stderr)
    exit(proc.terminationStatus)
}
print("Generated: \(outputICNS.path)")
