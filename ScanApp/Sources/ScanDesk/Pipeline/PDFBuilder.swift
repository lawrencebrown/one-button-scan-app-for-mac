import CoreGraphics
import CoreText
import Foundation
import Vision

struct TextLine {
    var text: String
    var box: CGRect   // Vision's normalised box, origin bottom-left
}

enum OCR {
    /// Recognises text on a page with macOS's built-in text recognition.
    static func recognise(_ img: CGImage) -> [TextLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        } catch { return [] }
        return (req.results ?? []).compactMap { obs in
            obs.topCandidates(1).first.map { TextLine(text: $0.string, box: obs.boundingBox) }
        }
    }
}

enum PDFBuilder {
    /// Writes the pages to `url`. With `text`, each page gets an invisible text
    /// layer so the PDF is searchable and its text can be copied.
    static func write(_ pages: [ProcessedPage], text: [[TextLine]]?, title: String, to url: URL) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL) else { throw ScanError.failed("Can't write \(url.path)") }
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "ScanDesk"]
        var box = CGRect.zero
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else {
            throw ScanError.failed("Can't create the PDF")
        }
        for (i, page) in pages.enumerated() {
            let scale = 72.0 / Double(page.dpi)
            var media = CGRect(x: 0, y: 0, width: Double(page.image.width) * scale, height: Double(page.image.height) * scale)
            let mediaData = Data(bytes: &media, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: mediaData] as CFDictionary)
            ctx.draw(pdfImage(page), in: media)
            if let lines = text?[safe: i] { drawInvisibleText(lines, in: media, ctx: ctx) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// A JPEG-backed image is embedded as-is (no re-compression); others
    /// (1-bit black & white) are compressed by Core Graphics.
    private static func pdfImage(_ page: ProcessedPage) -> CGImage {
        if let j = page.jpeg, let provider = CGDataProvider(data: j as CFData),
           let img = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return img
        }
        return page.image
    }

    private static func drawInvisibleText(_ lines: [TextLine], in media: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines where !line.text.isEmpty {
            let r = CGRect(x: line.box.minX * media.width, y: line.box.minY * media.height,
                           width: line.box.width * media.width, height: line.box.height * media.height)
            guard r.width > 1, r.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, r.height * 0.85, nil)
            let str = NSAttributedString(string: line.text, attributes: [.init(kCTFontAttributeName as String): font])
            let ctLine = CTLineCreateWithAttributedString(str)
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard width > 0 else { continue }
            ctx.textMatrix = CGAffineTransform(scaleX: r.width / width, y: 1)
            ctx.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.15)
            CTLineDraw(ctLine, ctx)
        }
        ctx.restoreGState()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
