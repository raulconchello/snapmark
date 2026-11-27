import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum CanvasRenderer {
    /// Renders the base image and all annotations into a full-resolution CGImage.
    public static func renderImage(baseImage: CGImage, annotations: [Annotation]) -> CGImage? {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace.model == .rgb ? colorSpace : CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)

        // Draw base image upright in standard CG coordinates (origin bottom-left).
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Flip into top-left origin coordinate space so annotation coordinates match 1:1.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        for annotation in annotations {
            drawAnnotation(annotation, in: ctx)
        }
        ctx.restoreGState()

        return ctx.makeImage()
    }

    /// Draws a single annotation into a top-left-origin (flipped) CGContext.
    public static func drawAnnotation(_ annotation: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let color = annotation.color.cgColor
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch annotation.kind {
        case .freehand(let points):
            drawFreehand(points: points, lineWidth: annotation.lineWidth, in: ctx)
        case .arrow(let start, let end):
            drawArrow(start: start, end: end, lineWidth: annotation.lineWidth, in: ctx)
        case .rectangle(let rect):
            let r = rect.standardized
            guard r.width > 0.5 || r.height > 0.5 else { return }
            let radius = min(annotation.lineWidth * 1.1, min(r.width, r.height) * 0.25)
            let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()
        case .ellipse(let rect):
            let r = rect.standardized
            guard r.width > 0.5 || r.height > 0.5 else { return }
            ctx.strokeEllipse(in: r)
        case .text(let origin, let text):
            drawText(text, at: origin, fontSize: annotation.fontSize, color: annotation.color, in: ctx)
        }
    }

    private static func drawFreehand(points: [CGPoint], lineWidth: CGFloat, in ctx: CGContext) {
        guard let first = points.first else { return }
        if points.count == 1 {
            let dot = CGRect(
                x: first.x - lineWidth / 2,
                y: first.y - lineWidth / 2,
                width: lineWidth,
                height: lineWidth
            )
            ctx.fillEllipse(in: dot)
            return
        }

        let path = CGMutablePath()
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let current = points[i]
                let next = points[i + 1]
                let mid = CGPoint(x: (current.x + next.x) * 0.5, y: (current.y + next.y) * 0.5)
                path.addQuadCurve(to: mid, control: current)
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawArrow(start: CGPoint, end: CGPoint, lineWidth: CGFloat, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(max(lineWidth * 3.8, 16), length * 0.55)
        let headAngle: CGFloat = .pi / 6.2 // ~29 degrees half-angle

        // Shorten shaft slightly so the rounded cap stays neatly inside the arrowhead.
        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let rightWing = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )
        let notch = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.78),
            y: end.y - sin(angle) * (headLength * 0.78)
        )

        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: notch)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func drawText(
        _ text: String,
        at origin: CGPoint,
        fontSize: CGFloat,
        color: RGBAColor,
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }

        let nsContext = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let nsColor = NSColor(
            srgbRed: color.red,
            green: color.green,
            blue: color.blue,
            alpha: color.alpha
        )

        // Subtle contrasting outline & shadow ensures readability on both light and dark screenshots.
        let outlineColor: NSColor = color.perceivedLuminance > 0.55
            ? NSColor(white: 0.05, alpha: 0.85)
            : NSColor(white: 1.0, alpha: 0.88)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
        shadow.shadowBlurRadius = max(2, fontSize * 0.09)
        shadow.shadowOffset = NSSize(width: 0, height: -max(1, fontSize * 0.04))

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize * 0.12

        let strokeAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: nsColor,
            .strokeColor: outlineColor,
            .strokeWidth: 4.0,
            .shadow: shadow,
            .paragraphStyle: paragraph,
        ]
        let fillAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: nsColor,
            .paragraphStyle: paragraph,
        ]

        let nsText = text as NSString
        nsText.draw(at: origin, withAttributes: strokeAttrs)
        nsText.draw(at: origin, withAttributes: fillAttrs)
    }

    public static func encodePNG(image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
