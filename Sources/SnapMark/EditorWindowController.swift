import AppKit
import SnapMarkCore
import UniformTypeIdentifiers

@MainActor
protocol EditorWindowControllerDelegate: AnyObject {
    func editorDidFinishAndClose(_ controller: EditorWindowController, savedURL: URL?)
    func editorSettingsMenu(_ controller: EditorWindowController) -> NSMenu
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, AnnotationCanvasDelegate {
    weak var editorDelegate: EditorWindowControllerDelegate?

    private let store: ScreenshotStore
    private let canvasView = AnnotationCanvasView(frame: .zero)
    private let toolbarView = NSVisualEffectView()
    private let footerView = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let toastLabel = NSTextField(labelWithString: "")

    private var toolButtons: [ToolKind: NSButton] = [:]
    private var colorButtons: [(RGBAColor, NSButton)] = []
    private var strokeButtons: [StrokeWidthPreset: NSButton] = [:]
    private let colorWell = NSColorWell(style: .minimal)
    private let undoButton = NSButton()
    private let redoButton = NSButton()
    private let clearButton = NSButton()
    private let settingsButton = NSButton()
    private let copyButton = NSButton()
    private let saveButton = NSButton()
    private var toastHideWorkItem: DispatchWorkItem?

    private var editorDocument: EditorDocument? {
        didSet {
            canvasView.document = editorDocument
            refreshUIState()
        }
    }

    init(store: ScreenshotStore) {
        self.store = store
        let window = EditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "SnapMark"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.095, green: 0.102, blue: 0.122, alpha: 1)
        window.minSize = NSSize(width: 870, height: 480)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self
        window.onKeyCommand = { [weak self] event in
            self?.handleWindowKeyCommand(event) ?? false
        }

        buildUI()
        canvasView.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Loading API

    func openWithLatestScreenshot() {
        if let latest = store.findLatestScreenshot(), let image = CanvasRenderer.loadCGImage(from: latest) {
            loadImage(image, sourceURL: latest)
        } else {
            editorDocument = nil
            presentWindow(forImageSize: nil)
        }
    }

    func openWithFile(_ url: URL) {
        guard let image = CanvasRenderer.loadCGImage(from: url) else {
            showToast("Could not open \(url.lastPathComponent)")
            return
        }
        loadImage(image, sourceURL: url)
    }

    func openWithImage(_ image: CGImage, sourceURL: URL? = nil) {
        loadImage(image, sourceURL: sourceURL)
    }

    private func loadImage(_ image: CGImage, sourceURL: URL?) {
        canvasView.activeTool = .freehand
        editorDocument = EditorDocument(image: image, sourceURL: sourceURL)
        syncToolSelection()
        presentWindow(forImageSize: CGSize(width: image.width, height: image.height))
    }

    private func presentWindow(forImageSize imageSize: CGSize?) {
        guard let window else { return }

        // Pick the screen under the mouse pointer (works smoothly on multi-monitor setups).
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLoc) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let maxW = visible.width * 0.86
        let maxH = visible.height * 0.86
        let minW: CGFloat = 900
        let minH: CGFloat = 520
        let chromeHeight: CGFloat = 52 + 24 + 48 // toolbar + footer + canvas padding
        let chromeWidth: CGFloat = 48

        let windowSize: NSSize
        if let img = imageSize, img.width > 0, img.height > 0 {
            let backingScale = targetScreen?.backingScaleFactor ?? 2.0
            let logicalW = img.width / backingScale
            let logicalH = img.height / backingScale
            let idealW = max(logicalW + chromeWidth, minW)
            let idealH = max(logicalH + chromeHeight, minH)
            let fitScale = min(1.0, min(maxW / idealW, maxH / idealH))
            windowSize = NSSize(
                width: max(minW, min(maxW, (idealW * fitScale).rounded())),
                height: max(minH, min(maxH, (idealH * fitScale).rounded()))
            )
        } else {
            windowSize = NSSize(width: min(920, maxW), height: min(580, maxH))
        }

        let origin = NSPoint(
            x: visible.midX - windowSize.width * 0.5,
            y: visible.midY - windowSize.height * 0.5
        )
        window.setFrame(NSRect(origin: origin, size: windowSize), display: true)

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvasView)
    }

    // MARK: - UI Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // Top toolbar
        toolbarView.material = .titlebar
        toolbarView.state = .active
        toolbarView.wantsLayer = true
        toolbarView.translatesAutoresizingMaskIntoConstraints = false

        let bottomBorder = NSView()
        bottomBorder.wantsLayer = true
        bottomBorder.layer?.backgroundColor = NSColor(white: 1, alpha: 0.09).cgColor
        bottomBorder.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(bottomBorder)

        // Tool buttons
        let toolStack = NSStackView()
        toolStack.orientation = .horizontal
        toolStack.spacing = 3

        for tool in ToolKind.allCases {
            let btn = makeIconButton(
                symbol: tool.symbolName,
                tooltip: "\(tool.title) (\(tool.shortcutHint))",
                action: #selector(selectToolButton(_:))
            )
            btn.tag = ToolKind.allCases.firstIndex(of: tool) ?? 0
            toolButtons[tool] = btn
            toolStack.addArrangedSubview(btn)
        }

        // Color swatches
        let colorStack = NSStackView()
        colorStack.orientation = .horizontal
        colorStack.spacing = 5

        for (index, preset) in RGBAColor.presets.enumerated() {
            let btn = ColorSwatchButton(color: preset.color)
            btn.toolTip = preset.name
            btn.tag = index
            btn.target = self
            btn.action = #selector(selectColorPreset(_:))
            colorButtons.append((preset.color, btn))
            colorStack.addArrangedSubview(btn)
        }

        colorWell.color = NSColor(srgbRed: 1, green: 0.231, blue: 0.188, alpha: 1)
        colorWell.target = self
        colorWell.action = #selector(customColorChanged(_:))
        colorWell.toolTip = "Custom Color"
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 24),
            colorWell.heightAnchor.constraint(equalToConstant: 22),
        ])
        colorStack.addArrangedSubview(colorWell)

        // Stroke size presets
        let strokeStack = NSStackView()
        strokeStack.orientation = .horizontal
        strokeStack.spacing = 3

        for preset in StrokeWidthPreset.allCases {
            let btn = StrokeDotButton(preset: preset)
            btn.toolTip = "Size \(preset.label) ([ / ])"
            btn.tag = preset.rawValue
            btn.target = self
            btn.action = #selector(selectStrokePreset(_:))
            strokeButtons[preset] = btn
            strokeStack.addArrangedSubview(btn)
        }

        // Undo / Redo / Clear
        configureIconButton(undoButton, symbol: "arrow.uturn.backward", tooltip: "Undo (⌘Z)", action: #selector(performUndo))
        configureIconButton(redoButton, symbol: "arrow.uturn.forward", tooltip: "Redo (⇧⌘Z)", action: #selector(performRedo))
        configureIconButton(clearButton, symbol: "trash", tooltip: "Clear Annotations", action: #selector(performClear))

        let editStack = NSStackView(views: [undoButton, redoButton, clearButton])
        editStack.orientation = .horizontal
        editStack.spacing = 2

        // Open / Recent / Settings / Copy / Save
        let openBtn = makeIconButton(symbol: "folder", tooltip: "Choose Image… (⌘O)", action: #selector(chooseImageAction))
        let recentBtn = makeIconButton(symbol: "clock.arrow.circlepath", tooltip: "Recent Screenshots", action: #selector(showRecentScreenshotsMenu(_:)))
        configureIconButton(settingsButton, symbol: "gearshape", tooltip: "Settings (⌘,)", action: #selector(showSettingsMenu(_:)))

        copyButton.title = "Copy"
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
        copyButton.imagePosition = .imageLeading
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .regular
        copyButton.toolTip = "Copy Edited Image to Clipboard (⌘C)"
        copyButton.target = self
        copyButton.action = #selector(copyToClipboardAction)

        saveButton.title = "Save"
        saveButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Save")
        saveButton.imagePosition = .imageLeading
        saveButton.bezelStyle = .rounded
        saveButton.controlSize = .regular
        saveButton.bezelColor = .controlAccentColor
        saveButton.toolTip = "Save for ⌥⌘P & Close (⌘S / ⌘↩)"
        saveButton.target = self
        saveButton.action = #selector(saveAndCloseAction)

        let rightStack = NSStackView(views: [openBtn, recentBtn, settingsButton, copyButton, saveButton])
        rightStack.orientation = .horizontal
        rightStack.spacing = 5

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toolbarRow = NSStackView(views: [
            toolStack,
            makeDivider(),
            colorStack,
            makeDivider(),
            strokeStack,
            makeDivider(),
            editStack,
            spacer,
            rightStack,
        ])
        toolbarRow.orientation = .horizontal
        toolbarRow.alignment = .centerY
        toolbarRow.spacing = 7
        toolbarRow.translatesAutoresizingMaskIntoConstraints = false

        toolbarView.addSubview(toolbarRow)

        // Canvas
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        // Footer bar
        footerView.wantsLayer = true
        footerView.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.086, blue: 0.105, alpha: 1).cgColor
        footerView.translatesAutoresizingMaskIntoConstraints = false

        let footerBorder = NSView()
        footerBorder.wantsLayer = true
        footerBorder.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        footerBorder.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(footerBorder)

        statusLabel.font = .systemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = NSColor(white: 0.65, alpha: 1)
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.stringValue = "⌘S Save for ⌥⌘P · ⌘C Copy · 1–6 Tools · Esc Close"
        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = NSColor(white: 0.48, alpha: 1)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        footerView.addSubview(statusLabel)
        footerView.addSubview(hintLabel)

        // Toast pill
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastLabel.wantsLayer = true
        toastLabel.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.9).cgColor
        toastLabel.layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        toastLabel.layer?.borderWidth = 1
        toastLabel.layer?.cornerRadius = 12
        toastLabel.isHidden = true
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(toolbarView)
        contentView.addSubview(canvasView)
        contentView.addSubview(footerView)
        contentView.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(equalTo: contentView.topAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 48),

            toolbarRow.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 78),
            toolbarRow.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -12),
            toolbarRow.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            bottomBorder.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor),
            bottomBorder.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor),
            bottomBorder.bottomAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            bottomBorder.heightAnchor.constraint(equalToConstant: 1),

            canvasView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            footerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 24),

            footerBorder.topAnchor.constraint(equalTo: footerView.topAnchor),
            footerBorder.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            footerBorder.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            footerBorder.heightAnchor.constraint(equalToConstant: 1),

            statusLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 12),
            statusLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintLabel.leadingAnchor, constant: -12),

            hintLabel.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -12),
            hintLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            toastLabel.centerXAnchor.constraint(equalTo: canvasView.centerXAnchor),
            toastLabel.topAnchor.constraint(equalTo: canvasView.topAnchor, constant: 14),
            toastLabel.heightAnchor.constraint(equalToConstant: 26),
            toastLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
        ])

        syncToolSelection()
        syncColorSelection()
        syncStrokeSelection()
        refreshUIState()
    }

    private func makeDivider() -> NSView {
        let div = NSView()
        div.wantsLayer = true
        div.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        div.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            div.widthAnchor.constraint(equalToConstant: 1),
            div.heightAnchor.constraint(equalToConstant: 20),
        ])
        return div
    }

    private func makeIconButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton()
        configureIconButton(btn, symbol: symbol, tooltip: tooltip, action: action)
        return btn
    }

    private func configureIconButton(_ btn: NSButton, symbol: String, tooltip: String, action: Selector) {
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?.withSymbolConfiguration(cfg)
        btn.contentTintColor = NSColor(white: 0.85, alpha: 1)
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 28),
            btn.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    // MARK: - Toolbar Actions

    @objc private func selectToolButton(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < ToolKind.allCases.count else { return }
        canvasView.activeTool = ToolKind.allCases[sender.tag]
        syncToolSelection()
    }

    @objc private func selectColorPreset(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < RGBAColor.presets.count else { return }
        let color = RGBAColor.presets[sender.tag].color
        canvasView.activeColor = color
        colorWell.color = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        syncColorSelection()
    }

    @objc private func customColorChanged(_ sender: NSColorWell) {
        guard let rgb = sender.color.usingColorSpace(.sRGB) else { return }
        canvasView.activeColor = RGBAColor(
            red: rgb.redComponent,
            green: rgb.greenComponent,
            blue: rgb.blueComponent,
            alpha: rgb.alphaComponent
        )
        syncColorSelection()
    }

    @objc private func selectStrokePreset(_ sender: NSButton) {
        guard let preset = StrokeWidthPreset(rawValue: sender.tag) else { return }
        canvasView.activeStrokePreset = preset
        syncStrokeSelection()
    }

    @objc func performUndo() {
        canvasView.cancelInlineText(commit: true)
        if editorDocument?.undo() == true {
            canvasView.needsDisplay = true
            refreshUIState()
        }
    }

    @objc func performRedo() {
        canvasView.cancelInlineText(commit: true)
        if editorDocument?.redo() == true {
            canvasView.needsDisplay = true
            refreshUIState()
        }
    }

    @objc private func performClear() {
        canvasView.cancelInlineText(commit: false)
        editorDocument?.clearAnnotations()
        canvasView.needsDisplay = true
        refreshUIState()
    }

    @objc func chooseImageAction() {
        let panel = NSOpenPanel()
        panel.title = "Choose Image to Annotate"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            openWithFile(url)
        }
    }

    @objc private func showRecentScreenshotsMenu(_ sender: NSButton) {
        let recents = store.recentScreenshots(limit: 8)
        let menu = NSMenu()
        if recents.isEmpty {
            let empty = NSMenuItem(title: "No screenshots found", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for url in recents {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                if editorDocument?.sourceURL?.standardizedFileURL == url.standardizedFileURL {
                    item.state = .on
                }
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func openRecentItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openWithFile(url)
    }

    @objc private func showSettingsMenu(_ sender: NSButton) {
        guard let menu = editorDelegate?.editorSettingsMenu(self) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func copyToClipboardAction() {
        canvasView.cancelInlineText(commit: true)
        guard let pngData = renderCurrentPNG() else { return }
        writePNGToClipboard(pngData)
        showToast("Copied to Clipboard")
    }

    @objc func saveAndCloseAction() {
        canvasView.cancelInlineText(commit: true)
        if canvasView.activeTool == .crop && canvasView.activeCropRect != nil {
            canvasView.applyCropAction()
        }
        guard let pngData = renderCurrentPNG() else { return }

        do {
            let alwaysNew = SnapMarkPreferences.alwaysSaveAsNew()
            let result = try store.saveEditedScreenshot(
                pngData: pngData,
                sourceURL: editorDocument?.sourceURL,
                alwaysCreateNew: alwaysNew
            )
            if SnapMarkPreferences.copyToClipboardOnSave() {
                writePNGToClipboard(pngData)
            }
            window?.orderOut(nil)
            editorDelegate?.editorDidFinishAndClose(self, savedURL: result.url)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc func saveAsAction() {
        canvasView.cancelInlineText(commit: true)
        guard let pngData = renderCurrentPNG() else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = editorDocument?.sourceURL?.lastPathComponent ?? "Annotated.png"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try pngData.write(to: url, options: .atomic)
                showToast("Saved \(url.lastPathComponent)")
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc func pasteImageFromClipboardAction() {
        let pb = NSPasteboard.general
        if let image = NSImage(pasteboard: pb),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            loadImage(cgImage, sourceURL: nil)
            showToast("Loaded from Clipboard")
            return
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first,
           let cgImage = CanvasRenderer.loadCGImage(from: first) {
            loadImage(cgImage, sourceURL: first)
            return
        }
        showToast("No image on Clipboard")
    }

    // MARK: - Helpers

    private func renderCurrentPNG() -> Data? {
        guard let doc = editorDocument,
              let rendered = CanvasRenderer.renderImage(baseImage: doc.currentImage, annotations: doc.annotations) else {
            return nil
        }
        return CanvasRenderer.encodePNG(image: rendered)
    }

    private func writePNGToClipboard(_ pngData: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        if let nsImg = NSImage(data: pngData), let tiff = nsImg.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
    }

    private func syncToolSelection() {
        for (tool, btn) in toolButtons {
            let selected = (tool == canvasView.activeTool)
            btn.layer?.backgroundColor = selected
                ? NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
                : NSColor.clear.cgColor
            btn.contentTintColor = selected ? .white : NSColor(white: 0.82, alpha: 1)
        }
    }

    private func syncColorSelection() {
        for (color, btn) in colorButtons {
            (btn as? ColorSwatchButton)?.isChosen = (color == canvasView.activeColor)
        }
    }

    private func syncStrokeSelection() {
        for (preset, btn) in strokeButtons {
            (btn as? StrokeDotButton)?.isChosen = (preset == canvasView.activeStrokePreset)
        }
    }

    private func refreshUIState() {
        let hasDoc = editorDocument != nil
        undoButton.isEnabled = editorDocument?.canUndo ?? false
        redoButton.isEnabled = editorDocument?.canRedo ?? false
        clearButton.isEnabled = !(editorDocument?.annotations.isEmpty ?? true)
        copyButton.isEnabled = hasDoc
        saveButton.isEnabled = hasDoc

        undoButton.alphaValue = undoButton.isEnabled ? 1.0 : 0.35
        redoButton.alphaValue = redoButton.isEnabled ? 1.0 : 0.35
        clearButton.alphaValue = clearButton.isEnabled ? 1.0 : 0.35

        syncStrokeSelection()

        if let doc = editorDocument {
            let name = doc.sourceURL?.lastPathComponent ?? "Unsaved Image"
            let w = Int(doc.imageSize.width)
            let h = Int(doc.imageSize.height)
            let count = doc.annotations.count
            let annPart = count > 0 ? " · \(count) edit\(count == 1 ? "" : "s")" : ""
            statusLabel.stringValue = "\(name) · \(w) × \(h)\(annPart)"
        } else {
            statusLabel.stringValue = "Ready — choose or drop an image"
        }
    }

    private func showToast(_ text: String) {
        toastHideWorkItem?.cancel()
        toastLabel.stringValue = "  \(text)  "
        toastLabel.isHidden = false
        toastLabel.alphaValue = 1
        let item = DispatchWorkItem { [weak self] in
            self?.toastLabel.isHidden = true
        }
        toastHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    // MARK: - Window Keyboard Commands

    private func handleWindowKeyCommand(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Cmd+S or Cmd+Return always saves and closes (even while editing inline text!)
        if mods == .command && (chars == "s" || event.keyCode == 36 || event.keyCode == 76) {
            saveAndCloseAction()
            return true
        }
        if mods == [.command, .shift] && chars == "s" {
            saveAsAction()
            return true
        }
        if mods == .command && chars == "o" {
            chooseImageAction()
            return true
        }
        if mods == .command && chars == "," {
            showSettingsMenu(settingsButton)
            return true
        }
        if mods == .command && chars == "w" {
            closeWithoutSaving()
            return true
        }

        // Let inline text editor handle standard text editing keys (Cmd+C/V/Z/A/X).
        if canvasView.isEditingText {
            return false
        }

        if mods == .command && chars == "z" {
            performUndo()
            return true
        }
        if mods == [.command, .shift] && chars == "z" {
            performRedo()
            return true
        }
        if mods == .command && chars == "c" {
            copyToClipboardAction()
            return true
        }
        if mods == .command && chars == "v" {
            pasteImageFromClipboardAction()
            return true
        }
        return false
    }

    private func closeWithoutSaving() {
        canvasView.cancelInlineText(commit: false)
        window?.orderOut(nil)
        editorDelegate?.editorDidFinishAndClose(self, savedURL: nil)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closeWithoutSaving()
        return false
    }

    // MARK: - AnnotationCanvasDelegate

    func canvasDidChangeDocument(_ canvas: AnnotationCanvasView) {
        refreshUIState()
    }

    func canvasDidChangeTool(_ canvas: AnnotationCanvasView, tool: ToolKind) {
        syncToolSelection()
    }

    func canvasDidRequestChooseImage(_ canvas: AnnotationCanvasView) {
        chooseImageAction()
    }

    func canvasDidRequestPasteImage(_ canvas: AnnotationCanvasView) {
        pasteImageFromClipboardAction()
    }

    func canvas(_ canvas: AnnotationCanvasView, didDropImageURL url: URL) {
        openWithFile(url)
    }

    func canvasDidRequestClose(_ canvas: AnnotationCanvasView) {
        closeWithoutSaving()
    }
}

// MARK: - Custom Controls

private final class EditorWindow: NSWindow {
    var onKeyCommand: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyCommand?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class ColorSwatchButton: NSButton {
    let swatchColor: RGBAColor
    var isChosen: Bool = false { didSet { needsDisplay = true } }

    init(color: RGBAColor) {
        self.swatchColor = color
        super.init(frame: .zero)
        isBordered = false
        title = ""
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ringRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let dotRect = bounds.insetBy(dx: 4, dy: 4)

        if isChosen {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: ringRect)
        }

        ctx.setFillColor(swatchColor.cgColor)
        ctx.fillEllipse(in: dotRect)

        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.28).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: dotRect)
    }
}

private final class StrokeDotButton: NSButton {
    let preset: StrokeWidthPreset
    var isChosen: Bool = false { didSet { needsDisplay = true } }

    init(preset: StrokeWidthPreset) {
        self.preset = preset
        super.init(frame: .zero)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isChosen {
            ctx.setFillColor(NSColor(white: 1, alpha: 0.16).cgColor)
            let bg = CGPath(roundedRect: bounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(bg)
            ctx.fillPath()
        }
        let diameter: CGFloat = switch preset {
        case .thin: 5
        case .medium: 8.5
        case .thick: 12.5
        }
        let dot = CGRect(
            x: bounds.midX - diameter * 0.5,
            y: bounds.midY - diameter * 0.5,
            width: diameter,
            height: diameter
        )
        ctx.setFillColor(NSColor(white: isChosen ? 1.0 : 0.72, alpha: 1).cgColor)
        ctx.fillEllipse(in: dot)
    }
}
