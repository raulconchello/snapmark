import CoreGraphics
import Foundation

public enum ToolKind: String, CaseIterable, Sendable {
    case freehand
    case arrow
    case rectangle
    case ellipse
    case text
    case crop
    case select

    public var title: String {
        switch self {
        case .freehand: "Draw"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Circle"
        case .text: "Text"
        case .crop: "Crop"
        case .select: "Select"
        }
    }

    public var symbolName: String {
        switch self {
        case .freehand: "scribble.variable"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .crop: "crop"
        case .select: "cursorarrow"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .freehand: "1 / D"
        case .arrow: "2 / A"
        case .rectangle: "3 / R"
        case .ellipse: "4 / O"
        case .text: "5 / T"
        case .crop: "6 / X"
        case .select: "V"
        }
    }
}

public struct RGBAColor: Equatable, Hashable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public var perceivedLuminance: Double {
        0.299 * red + 0.587 * green + 0.114 * blue
    }

    public static let coralRed = RGBAColor(red: 1.0, green: 0.231, blue: 0.188)
    public static let amberYellow = RGBAColor(red: 1.0, green: 0.800, blue: 0.0)
    public static let electricBlue = RGBAColor(red: 0.039, green: 0.518, blue: 1.0)
    public static let emeraldGreen = RGBAColor(red: 0.204, green: 0.780, blue: 0.349)
    public static let pureWhite = RGBAColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let charcoalBlack = RGBAColor(red: 0.075, green: 0.082, blue: 0.098)

    public static let presets: [(name: String, color: RGBAColor)] = [
        ("Red", .coralRed),
        ("Yellow", .amberYellow),
        ("Blue", .electricBlue),
        ("Green", .emeraldGreen),
        ("White", .pureWhite),
        ("Black", .charcoalBlack),
    ]
}

public enum StrokeWidthPreset: Int, CaseIterable, Sendable {
    case thin = 0
    case medium = 1
    case thick = 2

    public var label: String {
        switch self {
        case .thin: "S"
        case .medium: "M"
        case .thick: "L"
        }
    }

    /// Base width in logical points for a ~1200px wide image; scales proportionally with image size.
    public var baseWidth: CGFloat {
        switch self {
        case .thin: 3.0
        case .medium: 6.0
        case .thick: 11.0
        }
    }

    public var baseFontSize: CGFloat {
        switch self {
        case .thin: 22.0
        case .medium: 32.0
        case .thick: 46.0
        }
    }

    public func scaledLineWidth(for imageSize: CGSize) -> CGFloat {
        let factor = Self.scaleFactor(for: imageSize)
        return max(1.5, baseWidth * factor)
    }

    public func scaledFontSize(for imageSize: CGSize) -> CGFloat {
        let factor = Self.scaleFactor(for: imageSize)
        return max(14.0, baseFontSize * factor)
    }

    public static func scaleFactor(for imageSize: CGSize) -> CGFloat {
        let maxDim = max(imageSize.width, imageSize.height)
        guard maxDim > 0 else { return 1.0 }
        return min(max(maxDim / 1200.0, 0.55), 3.0)
    }
}

public enum AnnotationKind: Equatable, Sendable {
    case freehand(points: [CGPoint])
    case arrow(start: CGPoint, end: CGPoint)
    case rectangle(rect: CGRect)
    case ellipse(rect: CGRect)
    case text(origin: CGPoint, text: String)
}

public struct Annotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var kind: AnnotationKind
    public var color: RGBAColor
    public var lineWidth: CGFloat
    public var fontSize: CGFloat

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: RGBAColor,
        lineWidth: CGFloat,
        fontSize: CGFloat = 32
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
        self.fontSize = fontSize
    }

    public func translated(by delta: CGSize) -> Annotation {
        var copy = self
        switch kind {
        case .freehand(let points):
            copy.kind = .freehand(points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) })
        case .arrow(let start, let end):
            copy.kind = .arrow(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case .rectangle(let rect):
            copy.kind = .rectangle(rect: rect.offsetBy(dx: delta.width, dy: delta.height))
        case .ellipse(let rect):
            copy.kind = .ellipse(rect: rect.offsetBy(dx: delta.width, dy: delta.height))
        case .text(let origin, let text):
            copy.kind = .text(
                origin: CGPoint(x: origin.x + delta.width, y: origin.y + delta.height),
                text: text
            )
        }
        return copy
    }

    public var boundingBox: CGRect {
        let pad = max(lineWidth, 6)
        switch kind {
        case .freehand(let points):
            guard let first = points.first else { return .zero }
            var minX = first.x
            var maxX = first.x
            var minY = first.y
            var maxY = first.y
            for p in points {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        case .arrow(let start, let end):
            let rect = CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            return rect.insetBy(dx: -max(pad * 2.5, 16), dy: -max(pad * 2.5, 16))
        case .rectangle(let rect), .ellipse(let rect):
            return rect.standardized.insetBy(dx: -pad, dy: -pad)
        case .text(let origin, let text):
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let maxChars = max(1, lines.map(\.count).max() ?? 1)
            let width = max(fontSize * 1.4, CGFloat(maxChars) * fontSize * 0.62)
            let height = max(fontSize * 1.25, CGFloat(lines.count) * fontSize * 1.28)
            return CGRect(x: origin.x - 6, y: origin.y - 6, width: width + 12, height: height + 12)
        }
    }

    public func hitTest(point: CGPoint, tolerance: CGFloat) -> Bool {
        let tol = max(tolerance, lineWidth * 0.8 + 8)
        switch kind {
        case .freehand(let points):
            guard !points.isEmpty else { return false }
            if points.count == 1 {
                return hypot(point.x - points[0].x, point.y - points[0].y) <= tol
            }
            for i in 0..<(points.count - 1) {
                if Self.distanceFromPoint(point, toSegment: points[i], points[i + 1]) <= tol {
                    return true
                }
            }
            return false
        case .arrow(let start, let end):
            return Self.distanceFromPoint(point, toSegment: start, end) <= max(tol, lineWidth * 1.8)
        case .rectangle(let rect):
            let r = rect.standardized
            let outer = r.insetBy(dx: -tol, dy: -tol)
            let inner = r.insetBy(dx: tol, dy: tol)
            guard outer.contains(point) else { return false }
            if inner.width > 0, inner.height > 0, inner.contains(point) {
                return false
            }
            return true
        case .ellipse(let rect):
            let r = rect.standardized
            let rx = max(r.width / 2, 1)
            let ry = max(r.height / 2, 1)
            let dx = point.x - r.midX
            let dy = point.y - r.midY
            let norm = sqrt((dx * dx) / (rx * rx) + (dy * dy) / (ry * ry))
            let avgR = (rx + ry) / 2
            let band = tol / max(avgR, 1)
            return abs(norm - 1.0) <= max(band, 0.08)
        case .text:
            return boundingBox.insetBy(dx: -tolerance * 0.5, dy: -tolerance * 0.5).contains(point)
        }
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq <= 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

public struct DocumentSnapshot: Sendable {
    public let image: CGImage
    public let annotations: [Annotation]

    public init(image: CGImage, annotations: [Annotation]) {
        self.image = image
        self.annotations = annotations
    }
}

public final class EditorDocument {
    public private(set) var originalImage: CGImage
    public private(set) var currentImage: CGImage
    public private(set) var annotations: [Annotation] = []
    public var sourceURL: URL?

    private var undoStack: [DocumentSnapshot] = []
    private var redoStack: [DocumentSnapshot] = []
    private let maxUndoSteps = 50

    public init(image: CGImage, sourceURL: URL? = nil) {
        self.originalImage = image
        self.currentImage = image
        self.sourceURL = sourceURL
    }

    public var imageSize: CGSize {
        CGSize(width: currentImage.width, height: currentImage.height)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var hasEdits: Bool {
        !annotations.isEmpty || currentImage !== originalImage
    }

    private func pushUndoSnapshot() {
        undoStack.append(DocumentSnapshot(image: currentImage, annotations: annotations))
        if undoStack.count > maxUndoSteps {
            undoStack.removeFirst(undoStack.count - maxUndoSteps)
        }
        redoStack.removeAll()
    }

    public func addAnnotation(_ annotation: Annotation) {
        pushUndoSnapshot()
        annotations.append(annotation)
    }

    public func updateAnnotation(_ annotation: Annotation, recordUndo: Bool = true) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        annotations[idx] = annotation
    }

    public func beginInteractiveEdit() {
        pushUndoSnapshot()
    }

    public func setAnnotationWithoutUndo(_ annotation: Annotation) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        annotations[idx] = annotation
    }

    public func removeAnnotation(id: UUID) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        annotations.remove(at: idx)
    }

    public func clearAnnotations() {
        guard !annotations.isEmpty else { return }
        pushUndoSnapshot()
        annotations.removeAll()
    }

    public func resetToOriginal() {
        guard hasEdits else { return }
        pushUndoSnapshot()
        currentImage = originalImage
        annotations.removeAll()
    }

    /// Crops the image using a top-left-origin pixel rectangle and shifts annotations accordingly.
    @discardableResult
    public func applyCrop(_ pixelRect: CGRect) -> Bool {
        let imageBounds = CGRect(origin: .zero, size: imageSize)
        let clamped = pixelRect.standardized.intersection(imageBounds).integral
        guard clamped.width >= 8, clamped.height >= 8 else { return false }
        guard let cropped = currentImage.cropping(to: clamped) else { return false }

        pushUndoSnapshot()
        currentImage = cropped
        let shift = CGSize(width: -clamped.minX, height: -clamped.minY)
        annotations = annotations.map { $0.translated(by: shift) }
        return true
    }

    @discardableResult
    public func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(DocumentSnapshot(image: currentImage, annotations: annotations))
        currentImage = previous.image
        annotations = previous.annotations
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(DocumentSnapshot(image: currentImage, annotations: annotations))
        currentImage = next.image
        annotations = next.annotations
        return true
    }

    public func hitTest(point: CGPoint, tolerance: CGFloat = 12) -> UUID? {
        for annotation in annotations.reversed() {
            if annotation.hitTest(point: point, tolerance: tolerance) {
                return annotation.id
            }
        }
        return nil
    }
}
