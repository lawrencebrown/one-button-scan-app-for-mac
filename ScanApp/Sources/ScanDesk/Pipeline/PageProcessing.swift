import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ColourMode: String, Codable, CaseIterable, Identifiable {
    case colour, grey, blackAndWhite
    var id: String { rawValue }
    var label: String {
        switch self {
        case .colour: return "Colour"
        case .grey: return "Greyscale"
        case .blackAndWhite: return "Black & white"
        }
    }
}

/// A finished page, ready for OCR and the PDF.
struct ProcessedPage {
    var image: CGImage        // what goes in the PDF
    var ocrImage: CGImage     // continuous-tone version for text recognition
    var jpeg: Data?           // pre-encoded JPEG for colour/grey (passed through into the PDF)
    var dpi: Int
    var size: CGSize { CGSize(width: image.width, height: image.height) }

    /// Drops the full-size bitmaps once text recognition is done: colour and
    /// grey pages keep only their JPEG (decoded again when the PDF is drawn).
    func compacted() -> ProcessedPage {
        guard let j = jpeg, let small = PageProcessing.decode(j) else {
            return ProcessedPage(image: image, ocrImage: image, jpeg: jpeg, dpi: dpi)
        }
        return ProcessedPage(image: small, ocrImage: small, jpeg: j, dpi: dpi)
    }
}

enum PageProcessing {
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// 8-bit grey copy; row 0 is the top of the image.
    static func greyBuffer(_ img: CGImage) -> (pixels: [UInt8], w: Int, h: Int)? {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 255, count: w * h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (px, w, h) : nil
    }

    /// Height to keep: cuts the empty feeder area below a short sheet
    /// (the scanner always sends the full 15.5 in length).
    static func contentHeight(_ g: (pixels: [UInt8], w: Int, h: Int)) -> Int {
        let (px, w, h) = g
        guard h > 40 else { return h }
        let bg = Int(px[(h - 3) * w + w / 2])
        var bottom = -1
        for y in stride(from: h - 1, through: 0, by: -1) {
            let row = y * w
            var hit = false
            for x in stride(from: 0, to: w, by: 2) where abs(Int(px[row + x]) - bg) > 40 { hit = true; break }
            if hit { bottom = y; break }
        }
        if bottom < 0 || bottom > h - 20 { return h }
        return min(h, bottom + 10)
    }

    /// True if a page is (almost) empty: very few dark pixels away from the edges.
    static func isBlank(_ g: (pixels: [UInt8], w: Int, h: Int), height: Int) -> Bool {
        let (px, w, _) = g
        let x0 = w / 20, x1 = w - w / 20, y0 = height / 20, y1 = height - height / 20
        var dark = 0, total = 0
        for y in stride(from: y0, to: y1, by: 4) {
            let row = y * w
            for x in stride(from: x0, to: x1, by: 4) {
                total += 1
                if px[row + x] < 170 { dark += 1 }
            }
        }
        return total > 0 && Double(dark) / Double(total) < 0.003
    }

    static func rotate(_ img: CGImage, clockwise degrees: Int) -> CGImage {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return img }
        let w = img.width, h = img.height
        let (ow, oh) = (d == 180) ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(d) * .pi / 180)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage() ?? img
    }

    static func toGrey(_ img: CGImage) -> CGImage {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return img }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage() ?? img
    }

    /// 1-bit black & white (small, sharp text in the PDF).
    static func toBlackAndWhite(_ img: CGImage, threshold: UInt8 = 150) -> CGImage {
        guard let g = greyBuffer(img) else { return img }
        let w = g.w, h = g.h, rowBytes = (w + 7) / 8
        var bits = [UInt8](repeating: 0, count: rowBytes * h)
        for y in 0..<h {
            for x in 0..<w where g.pixels[y * w + x] >= threshold {
                bits[y * rowBytes + x / 8] |= UInt8(0x80 >> (x % 8))  // 1 = white
            }
        }
        guard let provider = CGDataProvider(data: Data(bits) as CFData),
              let out = CGImage(width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: rowBytes,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return img }
        return out
    }

    static func jpegData(_ img: CGImage, quality: Int) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // ImageIO's scale runs higher than most apps' (its 0.7 looks like a typical 85),
        // so map the profile's familiar 1-100 value down to match.
        let q = min(1.0, Double(quality) / 100 * 0.82)
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Decode, trim, rotate, drop blanks, convert colour. Returns nil for a blank page.
    static func process(_ raw: RawPage, profile: Profile) -> ProcessedPage? {
        guard var img = decode(raw.jpeg), let g = greyBuffer(img) else { return nil }
        let keep = profile.trimBottom ? contentHeight(g) : g.h
        if profile.skipBlankPages && isBlank(g, height: keep) { return nil }
        if keep < img.height, let c = img.cropping(to: CGRect(x: 0, y: 0, width: img.width, height: keep)) { img = c }
        img = rotate(img, clockwise: profile.rotate)

        switch profile.colour {
        case .colour:
            let j = jpegData(img, quality: profile.jpegQuality)
            return ProcessedPage(image: img, ocrImage: img, jpeg: j, dpi: profile.resolution)
        case .grey:
            let grey = toGrey(img)
            return ProcessedPage(image: grey, ocrImage: grey, jpeg: jpegData(grey, quality: profile.jpegQuality),
                                 dpi: profile.resolution)
        case .blackAndWhite:
            return ProcessedPage(image: toBlackAndWhite(img), ocrImage: img, jpeg: nil, dpi: profile.resolution)
        }
    }
}
