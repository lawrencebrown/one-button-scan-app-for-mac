// Draws the ScanDesk app icon and writes Resources/AppIcon.icns.
// Run: swift make_icon.swift
import AppKit

let sizes = [16, 32, 64, 128, 256, 512, 1024]
let set = URL(fileURLWithPath: "Resources/AppIcon.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.95, alpha: 1),
                        NSColor(calibratedRed: 0.10, green: 0.28, blue: 0.75, alpha: 1)])!.draw(in: bg, angle: -90)
    // a sheet of paper
    let paper = NSRect(x: s * 0.30, y: s * 0.24, width: s * 0.40, height: s * 0.52)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: paper, xRadius: s * 0.03, yRadius: s * 0.03).fill()
    NSColor(calibratedWhite: 0.75, alpha: 1).setFill()
    for i in 0..<5 {
        let w = i == 0 ? 0.24 : (i == 4 ? 0.16 : 0.28)
        NSBezierPath(roundedRect: NSRect(x: s * 0.36, y: s * (0.64 - Double(i) * 0.075), width: s * w, height: s * 0.03),
                     xRadius: s * 0.015, yRadius: s * 0.015).fill()
    }
    // the scan line
    NSColor(calibratedRed: 0.35, green: 1.0, blue: 0.75, alpha: 0.95).setFill()
    NSBezierPath(roundedRect: NSRect(x: s * 0.22, y: s * 0.47, width: s * 0.56, height: s * 0.045),
                 xRadius: s * 0.02, yRadius: s * 0.02).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for px in sizes {
    if px <= 512 { try! render(px).write(to: set.appendingPathComponent("icon_\(px)x\(px).png")) }
    if px >= 32 { try! render(px).write(to: set.appendingPathComponent("icon_\(px / 2)x\(px / 2)@2x.png")) }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
print("wrote Resources/AppIcon.icns")
