import AppKit
import SnapMarkCore

@MainActor
protocol AnnotationCanvasDelegate: AnyObject {
    func canvasDidChangeDocument(_ canvas: AnnotationCanvasView)
    func canvasDidChangeTool(_ canvas: AnnotationCanvasView, tool: ToolKind)
    func canvasDidRequestChooseImage(_ canvas: AnnotationCanvasView)
    func canvasDidRequestPasteImage(_ canvas: AnnotationCanvasView)
    func canvas(_ canvas: AnnotationCanvasView, didDropImageURL url: URL)
    func canvasDidRequestClose(_ canvas: AnnotationCanvasView)
}

@MainActor
final class AnnotationCanvasView: NSView {
    weak var delegate: AnnotationCanvasDelegate?

    var document: EditorDocument? {
        didSet {
            cancelInlineText(commit: false)
            activeCropRect = nil
            selectedAnnotationID = nil
            draftAnnotation = nil
            updateEmptyStateVisibility()
            needsDisplay = true
        }
    }

    var activeTool: ToolKind = .freehand {
        didSet {
            if activeTool != .text {
                cancelInlineText(commit: true)
            }
            if activeTool != .crop {
                activeCropRect = nil
                updateCropActionBar()
            } else if activeCropRect == nil, let doc = document {
                // Start with a comfortable default crop box inset slightly so user can drag handles immediately or redraw.
                let insetX = doc.imageSize.width * 0.08
                let insetY = doc.imageSize.height * 0.08
                activeCropRect = CGRect(
                    x: insetX,
                    y: insetY,
                    width: max(20, doc.imageSize.width - insetX * 2),
                    height: max(20, doc.imageSize.height - insetY * 2)
                )
                updateCropActionBar()
            }
            if activeTool != .select {
                selectedAnnotationID = nil
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    var activeColor: RGBAColor = .coralRed {
        didSet {
            if let editingID = editingTextAnnotationID, let doc = document,
               var ann = doc.annotations.first(where: { $0.id == editingID }) {
                ann.color = activeColor
                doc.setAnnotationWithoutUndo(ann)
            }
            updateInlineTextAppearance()
            if let selectedID = selectedAnnotationID, let doc = document,
               var ann = doc.annotations.first(where: { $0.id == selectedID }) {
                ann.color = activeColor
                doc.updateAnnotation(ann)
                delegate?.canvasDidChangeDocument(self)
            }
            needsDisplay = true
        }
    }

    var activeStrokePreset: StrokeWidthPreset = .medium {
        didSet {
            updateInlineTextAppearance()
            if let selectedID = selectedAnnotationID, let doc = document,
               var ann = doc.annotations.first(where: { $0.id == selectedID }) {
                ann.lineWidth = activeStrokePreset.scaledLineWidth(for: doc.imageSize)
                ann.fontSize = activeStrokePreset.scaledFontSize(for: doc.imageSize)
                doc.updateAnnotation(ann)
                delegate?.canvasDidChangeDocument(self)
            }
            needsDisplay = true
        }
    }

    private(set) var selectedAnnotationID: UUID? {
        didSet { needsDisplay = true }
    }

    private var draftAnnotation: Annotation?
    private var dragStartImagePoint: CGPoint?
    private var lastDragImagePoint: CGPoint?
    private var dragMode: DragMode = .none

    // Crop state (in image pixel coordinates)
    private(set) var activeCropRect: CGRect?
    private var cropDragAnchorRect: CGRect?

    // Inline text editing
    private var inlineTextContainer: NSView?
    private var inlineTextView: InlineEditorTextView?
    private var inlineTextOriginImage: CGPoint?
    private var editingTextAnnotationID: UUID?

    // Floating crop apply/cancel bar
    private let cropActionBar = NSVisualEffectView()
    private let cropSizeLabel = NSTextField(labelWithString: "")

    // Empty state overlay
    private let emptyStateView = NSView()

    private let canvasPadding: CGFloat = 24

    private enum CropHandle: Equatable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move, create
    }

    private enum SelectionHandle: Equatable {
        case move
        case arrowStart
        case arrowEnd
        case rectTopLeft
        case rectTopRight
        case rectBottomLeft
        case rectBottomRight
    }

    private enum DragMode: Equatable {
        case none
        case drawing
        case selection(UUID, SelectionHandle, Annotation)
        case crop(CropHandle)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .tiff, .png])
        setupEmptyState()
        setupCropActionBar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isEditingText: Bool {
        inlineTextView != nil
    }

    // MARK: - Coordinate Mapping

    var imageRectInView: CGRect {
        guard let doc = document else { return .zero }
        let imgSize = doc.imageSize
        guard imgSize.width > 0, imgSize.height > 0 else { return .zero }

        let availW = max(1, bounds.width - canvasPadding * 2)
        let availH = max(1, bounds.height - canvasPadding * 2)
        let scale = min(availW / imgSize.width, availH / imgSize.height)
        let drawW = imgSize.width * scale
        let drawH = imgSize.height * scale
        let originX = (bounds.width - drawW) * 0.5
        let originY = (bounds.height - drawH) * 0.5
        return CGRect(x: originX, y: originY, width: drawW, height: drawH)
    }

    var imageScale: CGFloat {
        guard let doc = document, doc.imageSize.width > 0 else { return 1 }
        return imageRectInView.width / doc.imageSize.width
    }

    func viewToImage(_ point: CGPoint) -> CGPoint {
        let rect = imageRectInView
        let scale = max(imageScale, 0.0001)
        return CGPoint(
            x: (point.x - rect.minX) / scale,
            y: (point.y - rect.minY) / scale
        )
    }

    func imageToView(_ point: CGPoint) -> CGPoint {
        let rect = imageRectInView
        let scale = imageScale
        return CGPoint(
            x: rect.minX + point.x * scale,
            y: rect.minY + point.y * scale
        )
    }

    func imageRectToView(_ imageRect: CGRect) -> CGRect {
        let rect = imageRectInView
        let scale = imageScale
        return CGRect(
            x: rect.minX + imageRect.minX * scale,
            y: rect.minY + imageRect.minY * scale,
            width: imageRect.width * scale,
            height: imageRect.height * scale
        )
    }

    // MARK: - Layout & Subviews

    override func layout() {
        super.layout()
        emptyStateView.frame = bounds
        repositionInlineText()
        updateCropActionBar()
    }

    private func setupEmptyState() {
        emptyStateView.wantsLayer = true

        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(white: 1, alpha: 0.04).cgColor
        card.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        card.layer?.borderWidth = 1.5
        card.layer?.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        let symConfig = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
        iconView.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)?
            .withSymbolConfiguration(symConfig)
        iconView.contentTintColor = NSColor(white: 0.72, alpha: 1)

        let title = NSTextField(labelWithString: "No recent screenshot found")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = NSColor(white: 0.92, alpha: 1)

        let subtitle = NSTextField(labelWithString: "Choose an image from your Mac, paste from clipboard, or drop a file here.")
        subtitle.font = .systemFont(ofSize: 12.5, weight: .regular)
        subtitle.textColor = NSColor(white: 0.62, alpha: 1)

        let chooseButton = NSButton(title: "Choose Image…  ⌘O", target: self, action: #selector(handleChooseImage))
        chooseButton.bezelStyle = .rounded
        chooseButton.keyEquivalent = ""
        chooseButton.controlSize = .large
        chooseButton.contentTintColor = .white

        let pasteButton = NSButton(title: "Paste Clipboard  ⌘V", target: self, action: #selector(handlePasteImage))
        pasteButton.bezelStyle = .rounded
        pasteButton.controlSize = .large

        let buttonRow = NSStackView(views: [chooseButton, pasteButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10

        let stack = NSStackView(views: [iconView, title, subtitle, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: subtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(stack)
        emptyStateView.addSubview(card)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 440),
            card.heightAnchor.constraint(equalToConstant: 230),
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])

        addSubview(emptyStateView)
    }

    private func updateEmptyStateVisibility() {
        emptyStateView.isHidden = (document != nil)
    }

    @objc private func handleChooseImage() {
        delegate?.canvasDidRequestChooseImage(self)
    }

    @objc private func handlePasteImage() {
        delegate?.canvasDidRequestPasteImage(self)
    }

    private func setupCropActionBar() {
        cropActionBar.material = .hudWindow
        cropActionBar.state = .active
        cropActionBar.wantsLayer = true
        cropActionBar.layer?.cornerRadius = 9
        cropActionBar.layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        cropActionBar.layer?.borderWidth = 1
        cropActionBar.isHidden = true

        cropSizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        cropSizeLabel.textColor = NSColor(white: 0.9, alpha: 1)

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelCropAction))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.controlSize = .small

        let applyBtn = NSButton(title: "Crop ↩", target: self, action: #selector(applyCropAction))
        applyBtn.bezelStyle = .rounded
        applyBtn.controlSize = .small
        applyBtn.bezelColor = .controlAccentColor

        let stack = NSStackView(views: [cropSizeLabel, cancelBtn, applyBtn])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        cropActionBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cropActionBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cropActionBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: cropActionBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: cropActionBar.bottomAnchor),
        ])
        addSubview(cropActionBar)
    }

    private func updateCropActionBar() {
        guard activeTool == .crop, let crop = activeCropRect?.standardized, crop.width >= 8, crop.height >= 8 else {
            cropActionBar.isHidden = true
            return
        }
        cropSizeLabel.stringValue = "\(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))"
        cropActionBar.isHidden = false
        let barSize = cropActionBar.fittingSize
        let viewCrop = imageRectToView(crop)
        let barX = max(12, min(bounds.width - barSize.width - 12, viewCrop.midX - barSize.width * 0.5))
        let preferredY = viewCrop.maxY + 10
        let barY = preferredY + barSize.height <= bounds.height - 8
            ? preferredY
            : max(8, viewCrop.minY - barSize.height - 10)
        cropActionBar.frame = CGRect(x: barX, y: barY, width: barSize.width, height: barSize.height)
    }

    @objc func applyCropAction() {
        guard let doc = document, let crop = activeCropRect else { return }
        if doc.applyCrop(crop) {
            activeCropRect = nil
            updateCropActionBar()
            activeTool = .freehand
            delegate?.canvasDidChangeTool(self, tool: .freehand)
            delegate?.canvasDidChangeDocument(self)
            needsDisplay = true
        }
    }

    @objc func cancelCropAction() {
        activeCropRect = nil
        updateCropActionBar()
        activeTool = .freehand
        delegate?.canvasDidChangeTool(self, tool: .freehand)
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Deep charcoal canvas backdrop
        ctx.setFillColor(NSColor(srgbRed: 0.095, green: 0.102, blue: 0.122, alpha: 1).cgColor)
        ctx.fill(bounds)

        guard let doc = document else { return }

        let destRect = imageRectInView
        guard destRect.width > 1, destRect.height > 1 else { return }

        // Soft drop shadow behind image
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 6),
            blur: 22,
            color: NSColor(white: 0, alpha: 0.55).cgColor
        )
        ctx.setFillColor(NSColor(white: 0.15, alpha: 1).cgColor)
        ctx.fill(destRect)
        ctx.restoreGState()

        // Draw base image upright inside flipped view
        ctx.saveGState()
        ctx.clip(to: destRect)
        ctx.translateBy(x: destRect.minX, y: destRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(doc.currentImage, in: CGRect(origin: .zero, size: destRect.size))
        ctx.restoreGState()

        // Subtle crisp border around the image
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(destRect.insetBy(dx: -0.5, dy: -0.5))

        // Render vector annotations clipped to image bounds
        let scale = imageScale
        ctx.saveGState()
        ctx.clip(to: destRect)
        ctx.translateBy(x: destRect.minX, y: destRect.minY)
        ctx.scaleBy(x: scale, y: scale)

        for annotation in doc.annotations {
            if annotation.id == editingTextAnnotationID { continue }
            CanvasRenderer.drawAnnotation(annotation, in: ctx)
        }
        if let draft = draftAnnotation {
            CanvasRenderer.drawAnnotation(draft, in: ctx)
        }
        ctx.restoreGState()

        // Selection handles
        if let selectedID = selectedAnnotationID,
           let selected = doc.annotations.first(where: { $0.id == selectedID }) {
            drawSelectionOverlay(for: selected, in: ctx)
        }

        // Crop overlay
        if activeTool == .crop, let cropRect = activeCropRect {
            drawCropOverlay(cropRect, imageDestRect: destRect, in: ctx)
        }
    }

    private func drawSelectionOverlay(for annotation: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let accent = NSColor.controlAccentColor.cgColor
        switch annotation.kind {
        case .arrow(let start, let end):
            let s = imageToView(start)
            let e = imageToView(end)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.move(to: s)
            ctx.addLine(to: e)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawHandleCircle(at: s, in: ctx)
            drawHandleCircle(at: e, in: ctx)
        case .rectangle(let rect), .ellipse(let rect):
            let vr = imageRectToView(rect.standardized)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(vr)
            ctx.setLineDash(phase: 0, lengths: [])
            for pt in [
                CGPoint(x: vr.minX, y: vr.minY),
                CGPoint(x: vr.maxX, y: vr.minY),
                CGPoint(x: vr.minX, y: vr.maxY),
                CGPoint(x: vr.maxX, y: vr.maxY),
            ] {
                drawHandleCircle(at: pt, in: ctx)
            }
        case .freehand, .text:
            let vr = imageRectToView(annotation.boundingBox)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(vr)
        }
    }

    private func drawHandleCircle(at center: CGPoint, in ctx: CGContext) {
        let r: CGFloat = 5
        let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: circle)
    }

    private func drawCropOverlay(_ cropImageRect: CGRect, imageDestRect: CGRect, in ctx: CGContext) {
        let cropViewRect = imageRectToView(cropImageRect.standardized)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Dim area outside crop rect inside image
        ctx.beginPath()
        ctx.addRect(imageDestRect)
        ctx.addRect(cropViewRect)
        ctx.setFillColor(NSColor(white: 0, alpha: 0.56).cgColor)
        ctx.fillPath(using: .evenOdd)

        // Rule of thirds lines
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.28).cgColor)
        ctx.setLineWidth(0.75)
        for i in 1...2 {
            let x = cropViewRect.minX + cropViewRect.width * CGFloat(i) / 3.0
            let y = cropViewRect.minY + cropViewRect.height * CGFloat(i) / 3.0
            ctx.move(to: CGPoint(x: x, y: cropViewRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: cropViewRect.maxY))
            ctx.move(to: CGPoint(x: cropViewRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: cropViewRect.maxX, y: y))
        }
        ctx.strokePath()

        // Crisp border
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(cropViewRect)

        // Corner L brackets
        let arm: CGFloat = min(16, min(cropViewRect.width, cropViewRect.height) * 0.35)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.square)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: cropViewRect.minX, y: cropViewRect.minY), 1, 1),
            (CGPoint(x: cropViewRect.maxX, y: cropViewRect.minY), -1, 1),
            (CGPoint(x: cropViewRect.minX, y: cropViewRect.maxY), 1, -1),
            (CGPoint(x: cropViewRect.maxX, y: cropViewRect.maxY), -1, -1),
        ]
        for (pt, sx, sy) in corners {
            ctx.move(to: CGPoint(x: pt.x + sx * arm, y: pt.y))
            ctx.addLine(to: pt)
            ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + sy * arm))
        }
        ctx.strokePath()
    }

    // MARK: - Cursors

    override func resetCursorRects() {
        guard document != nil else { return }
        let cursor: NSCursor = switch activeTool {
        case .freehand, .arrow, .rectangle, .ellipse, .crop: .crosshair
        case .text: .iBeam
        case .select: .arrow
        }
        addCursorRect(imageRectInView, cursor: cursor)
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let doc = document else { return }

        let viewPt = convert(event.locationInWindow, from: nil)

        if isEditingText {
            if let container = inlineTextContainer, !container.frame.contains(viewPt) {
                cancelInlineText(commit: true)
            } else {
                return
            }
        }

        let rawImgPt = viewToImage(viewPt)
        let imgPt = clampToImage(rawImgPt, size: doc.imageSize)

        if activeTool == .crop {
            let handle = hitTestCropHandle(atViewPoint: viewPt)
            dragMode = .crop(handle)
            dragStartImagePoint = imgPt
            lastDragImagePoint = imgPt
            cropDragAnchorRect = activeCropRect
            if handle == .create {
                activeCropRect = CGRect(origin: imgPt, size: .zero)
                updateCropActionBar()
                needsDisplay = true
            }
            return
        }

        // Double-click any text annotation in Select or Text mode to edit it inline.
        if event.clickCount == 2,
           let hitID = doc.hitTest(point: imgPt, tolerance: 12 / max(imageScale, 0.2)),
           let ann = doc.annotations.first(where: { $0.id == hitID }),
           case .text(let origin, let existingText) = ann.kind {
            beginInlineText(atImagePoint: origin, existingID: ann.id, existingText: existingText)
            return
        }

        if activeTool == .text {
            guard imageRectInView.contains(viewPt) else { return }
            beginInlineText(atImagePoint: imgPt, existingID: nil, existingText: "")
            return
        }

        if activeTool == .select {
            if let selectedID = selectedAnnotationID,
               let ann = doc.annotations.first(where: { $0.id == selectedID }),
               let handle = hitTestSelectionHandle(for: ann, atViewPoint: viewPt) {
                doc.beginInteractiveEdit()
                dragMode = .selection(selectedID, handle, ann)
                dragStartImagePoint = imgPt
                lastDragImagePoint = imgPt
                return
            }

            if let hitID = doc.hitTest(point: imgPt, tolerance: 12 / max(imageScale, 0.2)),
               let ann = doc.annotations.first(where: { $0.id == hitID }) {
                selectedAnnotationID = hitID
                doc.beginInteractiveEdit()
                dragMode = .selection(hitID, .move, ann)
                dragStartImagePoint = imgPt
                lastDragImagePoint = imgPt
                return
            }

            selectedAnnotationID = nil
            dragMode = .none
            return
        }

        // Drawing tools
        guard imageRectInView.insetBy(dx: -10, dy: -10).contains(viewPt) else { return }
        let lineWidth = activeStrokePreset.scaledLineWidth(for: doc.imageSize)
        dragStartImagePoint = imgPt
        lastDragImagePoint = imgPt
        dragMode = .drawing

        switch activeTool {
        case .freehand:
            draftAnnotation = Annotation(kind: .freehand(points: [imgPt]), color: activeColor, lineWidth: lineWidth)
        case .arrow:
            draftAnnotation = Annotation(kind: .arrow(start: imgPt, end: imgPt), color: activeColor, lineWidth: lineWidth)
        case .rectangle:
            draftAnnotation = Annotation(kind: .rectangle(rect: CGRect(origin: imgPt, size: .zero)), color: activeColor, lineWidth: lineWidth)
        case .ellipse:
            draftAnnotation = Annotation(kind: .ellipse(rect: CGRect(origin: imgPt, size: .zero)), color: activeColor, lineWidth: lineWidth)
        case .text, .crop, .select:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let doc = document, let startPt = dragStartImagePoint else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = clampToImage(viewToImage(viewPt), size: doc.imageSize)
        let shift = event.modifierFlags.contains(.shift)

        switch dragMode {
        case .none:
            return

        case .drawing:
            guard var draft = draftAnnotation else { return }
            switch draft.kind {
            case .freehand(var points):
                if let last = points.last {
                    let minDist = max(1.5, 2.0 / max(imageScale, 0.25))
                    if hypot(imgPt.x - last.x, imgPt.y - last.y) >= minDist {
                        points.append(imgPt)
                        draft.kind = .freehand(points: points)
                        draftAnnotation = draft
                    }
                }
            case .arrow(let start, _):
                let end = shift ? snapAngle(from: start, to: imgPt) : imgPt
                draft.kind = .arrow(start: start, end: end)
                draftAnnotation = draft
            case .rectangle:
                draft.kind = .rectangle(rect: makeShapeRect(from: startPt, to: imgPt, constrainSquare: shift))
                draftAnnotation = draft
            case .ellipse:
                draft.kind = .ellipse(rect: makeShapeRect(from: startPt, to: imgPt, constrainSquare: shift))
                draftAnnotation = draft
            case .text:
                break
            }
            needsDisplay = true

        case .selection(let id, let handle, let initial):
            let dx = imgPt.x - startPt.x
            let dy = imgPt.y - startPt.y
            var updated = initial
            switch handle {
            case .move:
                updated = initial.translated(by: CGSize(width: dx, height: dy))
            case .arrowStart:
                if case .arrow(_, let end) = initial.kind {
                    updated.kind = .arrow(start: imgPt, end: end)
                }
            case .arrowEnd:
                if case .arrow(let start, _) = initial.kind {
                    updated.kind = .arrow(start: start, end: shift ? snapAngle(from: start, to: imgPt) : imgPt)
                }
            case .rectTopLeft, .rectTopRight, .rectBottomLeft, .rectBottomRight:
                let origRect: CGRect
                switch initial.kind {
                case .rectangle(let r), .ellipse(let r): origRect = r.standardized
                default: origRect = .zero
                }
                let anchor: CGPoint = switch handle {
                case .rectTopLeft: CGPoint(x: origRect.maxX, y: origRect.maxY)
                case .rectTopRight: CGPoint(x: origRect.minX, y: origRect.maxY)
                case .rectBottomLeft: CGPoint(x: origRect.maxX, y: origRect.minY)
                case .rectBottomRight: CGPoint(x: origRect.minX, y: origRect.minY)
                default: origRect.origin
                }
                let newRect = makeShapeRect(from: anchor, to: imgPt, constrainSquare: shift)
                if case .rectangle = initial.kind {
                    updated.kind = .rectangle(rect: newRect)
                } else if case .ellipse = initial.kind {
                    updated.kind = .ellipse(rect: newRect)
                }
            }
            if updated.id == id {
                doc.setAnnotationWithoutUndo(updated)
                needsDisplay = true
            }

        case .crop(let handle):
            updateCropRect(handle: handle, startPt: startPt, currentPt: imgPt, imageSize: doc.imageSize)
            updateCropActionBar()
            needsDisplay = true
        }

        lastDragImagePoint = imgPt
    }

    override func mouseUp(with event: NSEvent) {
        guard let doc = document else { return }

        switch dragMode {
        case .drawing:
            if let draft = draftAnnotation {
                var shouldCommit = true
                switch draft.kind {
                case .arrow(let s, let e):
                    shouldCommit = hypot(e.x - s.x, e.y - s.y) >= 4
                case .rectangle(let r), .ellipse(let r):
                    shouldCommit = r.width >= 3 || r.height >= 3
                case .freehand, .text:
                    shouldCommit = true
                }
                if shouldCommit {
                    doc.addAnnotation(draft)
                    delegate?.canvasDidChangeDocument(self)
                }
            }
            draftAnnotation = nil

        case .selection:
            delegate?.canvasDidChangeDocument(self)

        case .crop:
            if let rect = activeCropRect?.standardized, rect.width < 8 || rect.height < 8 {
                activeCropRect = nil
            } else if let rect = activeCropRect?.standardized {
                activeCropRect = rect
            }
            updateCropActionBar()

        case .none:
            break
        }

        dragMode = .none
        dragStartImagePoint = nil
        lastDragImagePoint = nil
        cropDragAnchorRect = nil
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let doc = document else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewToImage(viewPt)
        guard let hitID = doc.hitTest(point: imgPt, tolerance: 12 / max(imageScale, 0.2)) else { return }
        selectedAnnotationID = hitID

        let menu = NSMenu()
        let deleteItem = NSMenuItem(title: "Delete Annotation", action: #selector(deleteSelectedAnnotation), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: - Inline Text Editing

    private func beginInlineText(atImagePoint origin: CGPoint, existingID: UUID?, existingText: String) {
        cancelInlineText(commit: true)
        guard let doc = document else { return }

        editingTextAnnotationID = existingID
        inlineTextOriginImage = origin

        let fontSize = activeStrokePreset.scaledFontSize(for: doc.imageSize) * imageScale

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.65).cgColor
        container.layer?.borderColor = NSColor.controlAccentColor.cgColor
        container.layer?.borderWidth = 1.5
        container.layer?.cornerRadius = 6

        let textView = InlineEditorTextView()
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.textContainerInset = NSSize(width: 4, height: 3)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 10000, height: 10000)
        textView.font = .systemFont(ofSize: max(12, fontSize), weight: .bold)
        textView.textColor = NSColor(
            srgbRed: activeColor.red,
            green: activeColor.green,
            blue: activeColor.blue,
            alpha: activeColor.alpha
        )
        textView.insertionPointColor = .white
        textView.string = existingText
        textView.onCommit = { [weak self] in
            self?.cancelInlineText(commit: true)
        }
        textView.onCancel = { [weak self] in
            self?.cancelInlineText(commit: false)
        }
        textView.onTextChange = { [weak self] in
            self?.repositionInlineText()
        }

        container.addSubview(textView)
        addSubview(container)

        inlineTextContainer = container
        inlineTextView = textView
        repositionInlineText()
        window?.makeFirstResponder(textView)
        needsDisplay = true
    }

    private func updateInlineTextAppearance() {
        guard let doc = document, let textView = inlineTextView else { return }
        let fontSize = activeStrokePreset.scaledFontSize(for: doc.imageSize) * imageScale
        textView.font = .systemFont(ofSize: max(12, fontSize), weight: .bold)
        textView.textColor = NSColor(
            srgbRed: activeColor.red,
            green: activeColor.green,
            blue: activeColor.blue,
            alpha: activeColor.alpha
        )
        repositionInlineText()
    }

    private func repositionInlineText() {
        guard let container = inlineTextContainer,
              let textView = inlineTextView,
              let originImg = inlineTextOriginImage else { return }

        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!) ?? .zero
        let minW: CGFloat = 110
        let minH: CGFloat = max(28, (textView.font?.pointSize ?? 18) * 1.45)
        let w = max(minW, used.width + 24)
        let h = max(minH, used.height + 10)

        let viewOrigin = imageToView(originImg)
        let maxW = max(minW, bounds.width - viewOrigin.x - 16)
        let clampedW = min(w, maxW)

        container.frame = CGRect(x: viewOrigin.x - 5, y: viewOrigin.y - 4, width: clampedW, height: h)
        textView.frame = CGRect(x: 0, y: 0, width: clampedW, height: h)
    }

    func cancelInlineText(commit: Bool) {
        guard let textView = inlineTextView else { return }
        let rawText = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = inlineTextOriginImage
        let existingID = editingTextAnnotationID

        inlineTextContainer?.removeFromSuperview()
        inlineTextContainer = nil
        inlineTextView = nil
        inlineTextOriginImage = nil
        editingTextAnnotationID = nil

        if commit, let doc = document, let origin {
            if let existingID {
                if rawText.isEmpty {
                    doc.removeAnnotation(id: existingID)
                } else if var ann = doc.annotations.first(where: { $0.id == existingID }) {
                    ann.kind = .text(origin: origin, text: rawText)
                    ann.color = activeColor
                    ann.fontSize = activeStrokePreset.scaledFontSize(for: doc.imageSize)
                    doc.updateAnnotation(ann)
                }
                delegate?.canvasDidChangeDocument(self)
            } else if !rawText.isEmpty {
                let ann = Annotation(
                    kind: .text(origin: origin, text: rawText),
                    color: activeColor,
                    lineWidth: activeStrokePreset.scaledLineWidth(for: doc.imageSize),
                    fontSize: activeStrokePreset.scaledFontSize(for: doc.imageSize)
                )
                doc.addAnnotation(ann)
                delegate?.canvasDidChangeDocument(self)
            }
        }

        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: - Keyboard Shortcuts on Canvas

    override func keyDown(with event: NSEvent) {
        if isEditingText {
            super.keyDown(with: event)
            return
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Escape: cancel crop -> deselect -> close window
        if event.keyCode == 53 {
            if activeTool == .crop {
                cancelCropAction()
            } else if selectedAnnotationID != nil {
                selectedAnnotationID = nil
            } else {
                delegate?.canvasDidRequestClose(self)
            }
            return
        }

        // Return: apply crop if active
        if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
            if activeTool == .crop && activeCropRect != nil {
                applyCropAction()
                return
            }
        }

        // Backspace / Delete: delete selected annotation
        if (event.keyCode == 51 || event.keyCode == 117) && mods.isEmpty {
            if selectedAnnotationID != nil {
                deleteSelectedAnnotation()
                return
            }
        }

        // Single-key tool shortcuts (only when no command/control/option modifiers)
        if mods.isEmpty {
            switch chars {
            case "1", "d", "p":
                setToolFromKeyboard(.freehand); return
            case "2", "a":
                setToolFromKeyboard(.arrow); return
            case "3", "r":
                setToolFromKeyboard(.rectangle); return
            case "4", "o":
                setToolFromKeyboard(.ellipse); return
            case "5", "t":
                setToolFromKeyboard(.text); return
            case "6", "x":
                setToolFromKeyboard(.crop); return
            case "v":
                setToolFromKeyboard(.select); return
            case "[":
                stepStrokePreset(-1); return
            case "]":
                stepStrokePreset(1); return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    private func setToolFromKeyboard(_ tool: ToolKind) {
        activeTool = tool
        delegate?.canvasDidChangeTool(self, tool: tool)
    }

    private func stepStrokePreset(_ delta: Int) {
        let nextRaw = max(0, min(StrokeWidthPreset.allCases.count - 1, activeStrokePreset.rawValue + delta))
        if let preset = StrokeWidthPreset(rawValue: nextRaw) {
            activeStrokePreset = preset
            delegate?.canvasDidChangeDocument(self)
        }
    }

    @objc func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID, let doc = document else { return }
        doc.removeAnnotation(id: id)
        selectedAnnotationID = nil
        delegate?.canvasDidChangeDocument(self)
        needsDisplay = true
    }

    // MARK: - Drag & Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractImageURL(from: sender.draggingPasteboard) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = extractImageURL(from: sender.draggingPasteboard) else { return false }
        delegate?.canvas(self, didDropImageURL: url)
        return true
    }

    private func extractImageURL(from pb: NSPasteboard) -> URL? {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
        ]) as? [URL] else {
            return nil
        }
        let exts: Set<String> = ["png", "jpg", "jpeg", "tiff", "heic", "webp", "gif", "bmp"]
        return urls.first { exts.contains($0.pathExtension.lowercased()) }
    }

    // MARK: - Geometry Helpers

    private func clampToImage(_ pt: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: max(0, min(size.width, pt.x)),
            y: max(0, min(size.height, pt.y))
        )
    }

    private func snapAngle(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let len = hypot(dx, dy)
        let angle = atan2(dy, dx)
        let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: start.x + cos(snapped) * len, y: start.y + sin(snapped) * len)
    }

    private func makeShapeRect(from start: CGPoint, to end: CGPoint, constrainSquare: Bool) -> CGRect {
        var dx = end.x - start.x
        var dy = end.y - start.y
        if constrainSquare {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        return CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized
    }

    private func hitTestSelectionHandle(for ann: Annotation, atViewPoint pt: CGPoint) -> SelectionHandle? {
        let r: CGFloat = 11
        switch ann.kind {
        case .arrow(let start, let end):
            if hypot(pt.x - imageToView(start).x, pt.y - imageToView(start).y) <= r { return .arrowStart }
            if hypot(pt.x - imageToView(end).x, pt.y - imageToView(end).y) <= r { return .arrowEnd }
            return nil
        case .rectangle(let rect), .ellipse(let rect):
            let vr = imageRectToView(rect.standardized)
            if hypot(pt.x - vr.minX, pt.y - vr.minY) <= r { return .rectTopLeft }
            if hypot(pt.x - vr.maxX, pt.y - vr.minY) <= r { return .rectTopRight }
            if hypot(pt.x - vr.minX, pt.y - vr.maxY) <= r { return .rectBottomLeft }
            if hypot(pt.x - vr.maxX, pt.y - vr.maxY) <= r { return .rectBottomRight }
            return nil
        case .freehand, .text:
            return nil
        }
    }

    private func hitTestCropHandle(atViewPoint pt: CGPoint) -> CropHandle {
        guard let crop = activeCropRect?.standardized else { return .create }
        let vr = imageRectToView(crop)
        let r: CGFloat = 14

        if hypot(pt.x - vr.minX, pt.y - vr.minY) <= r { return .topLeft }
        if hypot(pt.x - vr.maxX, pt.y - vr.minY) <= r { return .topRight }
        if hypot(pt.x - vr.minX, pt.y - vr.maxY) <= r { return .bottomLeft }
        if hypot(pt.x - vr.maxX, pt.y - vr.maxY) <= r { return .bottomRight }

        if abs(pt.y - vr.minY) <= r && pt.x >= vr.minX && pt.x <= vr.maxX { return .top }
        if abs(pt.y - vr.maxY) <= r && pt.x >= vr.minX && pt.x <= vr.maxX { return .bottom }
        if abs(pt.x - vr.minX) <= r && pt.y >= vr.minY && pt.y <= vr.maxY { return .left }
        if abs(pt.x - vr.maxX) <= r && pt.y >= vr.minY && pt.y <= vr.maxY { return .right }

        if vr.contains(pt) { return .move }
        return .create
    }

    private func updateCropRect(handle: CropHandle, startPt: CGPoint, currentPt: CGPoint, imageSize: CGSize) {
        let minSide: CGFloat = 16
        if handle == .create {
            activeCropRect = CGRect(
                x: min(startPt.x, currentPt.x),
                y: min(startPt.y, currentPt.y),
                width: abs(currentPt.x - startPt.x),
                height: abs(currentPt.y - startPt.y)
            )
            return
        }

        guard let anchor = cropDragAnchorRect?.standardized else { return }
        var minX = anchor.minX
        var maxX = anchor.maxX
        var minY = anchor.minY
        var maxY = anchor.maxY

        switch handle {
        case .move:
            let dx = currentPt.x - startPt.x
            let dy = currentPt.y - startPt.y
            let clampedX = max(0, min(imageSize.width - anchor.width, anchor.minX + dx))
            let clampedY = max(0, min(imageSize.height - anchor.height, anchor.minY + dy))
            activeCropRect = CGRect(x: clampedX, y: clampedY, width: anchor.width, height: anchor.height)
            return
        case .topLeft:
            minX = min(currentPt.x, maxX - minSide)
            minY = min(currentPt.y, maxY - minSide)
        case .top:
            minY = min(currentPt.y, maxY - minSide)
        case .topRight:
            maxX = max(currentPt.x, minX + minSide)
            minY = min(currentPt.y, maxY - minSide)
        case .right:
            maxX = max(currentPt.x, minX + minSide)
        case .bottomRight:
            maxX = max(currentPt.x, minX + minSide)
            maxY = max(currentPt.y, minY + minSide)
        case .bottom:
            maxY = max(currentPt.y, minY + minSide)
        case .bottomLeft:
            minX = min(currentPt.x, maxX - minSide)
            maxY = max(currentPt.y, minY + minSide)
        case .left:
            minX = min(currentPt.x, maxX - minSide)
        case .create:
            break
        }

        minX = max(0, minX)
        minY = max(0, minY)
        maxX = min(imageSize.width, maxX)
        maxY = min(imageSize.height, maxY)
        activeCropRect = CGRect(x: minX, y: minY, width: max(minSide, maxX - minX), height: max(minSide, maxY - minY))
    }
}

private final class InlineEditorTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onTextChange: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Escape cancels
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        // Return or Cmd+Return commits (Shift+Return inserts newline)
        if event.keyCode == 36 || event.keyCode == 76 {
            if mods.contains(.shift) {
                super.keyDown(with: event)
                onTextChange?()
            } else {
                onCommit?()
            }
            return
        }
        super.keyDown(with: event)
        onTextChange?()
    }
}
