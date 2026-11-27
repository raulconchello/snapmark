import AppKit
import SnapMarkCore

@MainActor
final class ShortcutRecorderWindowController: NSWindowController {
    private let onShortcutSelected: (ShortcutConfig) -> Void
    private let recorderField = ShortcutCaptureView()
    private var currentShortcut: ShortcutConfig

    init(currentShortcut: ShortcutConfig, onShortcutSelected: @escaping (ShortcutConfig) -> Void) {
        self.currentShortcut = currentShortcut
        self.onShortcutSelected = onShortcutSelected

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 165),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "SnapMark Shortcut"
        panel.isFloatingPanel = true
        panel.center()
        super.init(window: panel)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let label = NSTextField(labelWithString: "Press a new shortcut (include ⌘, ⌥, or ⌃):")
        label.font = .systemFont(ofSize: 12.5, weight: .medium)

        recorderField.shortcut = currentShortcut
        recorderField.onCaptured = { [weak self] captured in
            self?.currentShortcut = captured
        }
        recorderField.translatesAutoresizingMaskIntoConstraints = false

        let resetBtn = NSButton(title: "Reset to ⌥⌘O", target: self, action: #selector(resetDefault))
        resetBtn.bezelStyle = .rounded

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelBtn.bezelStyle = .rounded

        let saveBtn = NSButton(title: "Save", target: self, action: #selector(save))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"

        let spacer = NSView()
        let buttonRow = NSStackView(views: [resetBtn, spacer, cancelBtn, saveBtn])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [label, recorderField, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            recorderField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            recorderField.heightAnchor.constraint(equalToConstant: 42),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(recorderField)
    }

    @objc private func resetDefault() {
        currentShortcut = .defaultOpenShortcut
        recorderField.shortcut = currentShortcut
    }

    @objc private func cancel() {
        window?.close()
    }

    @objc private func save() {
        onShortcutSelected(currentShortcut)
        window?.close()
    }
}

private final class ShortcutCaptureView: NSView {
    var shortcut: ShortcutConfig = .defaultOpenShortcut {
        didSet { label.stringValue = shortcut.displayString }
    }
    var onCaptured: ((ShortcutConfig) -> Void)?

    private let label = NSTextField(labelWithString: "")

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 1.5

        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            window?.close()
            return
        }
        if let captured = ShortcutConfig.from(event: event) {
            shortcut = captured
            onCaptured?(captured)
        } else {
            NSSound.beep()
        }
    }
}
