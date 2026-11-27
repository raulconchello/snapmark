import AppKit
import ServiceManagement
import SnapMarkCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, EditorWindowControllerDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let hotKeyManager = GlobalHotKeyManager()
    private let store = ScreenshotStore()
    private lazy var editorController = EditorWindowController(store: store)
    private var shortcutRecorder: ShortcutRecorderWindowController?
    private var previousApp: NSRunningApplication?
    private var currentShortcut: ShortcutConfig = SnapMarkPreferences.loadShortcut()
    private var hotKeyRegistrationFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusItem()
        editorController.editorDelegate = self
        configureLaunchAtLoginOnce()
        registerShortcut(currentShortcut)
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregister()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openLatestFromTrigger()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let first = urls.first {
            rememberPreviousAppIfNeeded()
            editorController.openWithFile(first)
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        if let button = statusItem.button {
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: "scribble.variable", accessibilityDescription: "SnapMark")?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = true
            button.image = img
            button.toolTip = "SnapMark (\(currentShortcut.displayString))"
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit SnapMark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func configureLaunchAtLoginOnce() {
        let key = "didConfigureLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if SMAppService.mainApp.status == .notRegistered {
            try? SMAppService.mainApp.register()
        }
    }

    private func registerShortcut(_ shortcut: ShortcutConfig) {
        currentShortcut = shortcut
        SnapMarkPreferences.saveShortcut(shortcut)
        hotKeyRegistrationFailed = !hotKeyManager.register(shortcut) { [weak self] in
            self?.openLatestFromTrigger()
        }
        statusItem.button?.toolTip = "SnapMark (\(shortcut.displayString))"
        rebuildMenu()
    }

    // MARK: - Trigger Flow

    private func rememberPreviousAppIfNeeded() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        previousApp = front
    }

    @objc private func openLatestFromTrigger() {
        rememberPreviousAppIfNeeded()
        editorController.openWithLatestScreenshot()
    }

    @objc private func openChooseImage() {
        rememberPreviousAppIfNeeded()
        editorController.openWithLatestScreenshot()
        editorController.chooseImageAction()
    }

    @objc private func openRecentScreenshot(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        rememberPreviousAppIfNeeded()
        editorController.openWithFile(url)
    }

    @objc private func openShortcutRecorder() {
        let recorder = ShortcutRecorderWindowController(currentShortcut: currentShortcut) { [weak self] updated in
            self?.registerShortcut(updated)
        }
        shortcutRecorder = recorder
        recorder.present()
    }

    @objc private func toggleAlwaysSaveAsNew() {
        SnapMarkPreferences.setAlwaysSaveAsNew(!SnapMarkPreferences.alwaysSaveAsNew())
        rebuildMenu()
    }

    @objc private func toggleCopyOnSave() {
        SnapMarkPreferences.setCopyToClipboardOnSave(!SnapMarkPreferences.copyToClipboardOnSave())
        rebuildMenu()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Keep menu responsive if login item toggle fails in unsigned/dev mode.
        }
        rebuildMenu()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Menu

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let openItem = NSMenuItem(
            title: "Edit Latest Screenshot  (\(currentShortcut.displayString))",
            action: #selector(openLatestFromTrigger),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        if hotKeyRegistrationFailed {
            let warn = NSMenuItem(title: "Shortcut \(currentShortcut.displayString) unavailable — choose another", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }

        let chooseItem = NSMenuItem(title: "Choose Image…", action: #selector(openChooseImage), keyEquivalent: "")
        chooseItem.target = self
        menu.addItem(chooseItem)

        let recentsItem = NSMenuItem(title: "Recent Screenshots", action: nil, keyEquivalent: "")
        let recentsSubmenu = NSMenu()
        let recents = store.recentScreenshots(limit: 8)
        if recents.isEmpty {
            let none = NSMenuItem(title: "None found", action: nil, keyEquivalent: "")
            none.isEnabled = false
            recentsSubmenu.addItem(none)
        } else {
            for url in recents {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentScreenshot(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                recentsSubmenu.addItem(item)
            }
        }
        recentsItem.submenu = recentsSubmenu
        menu.addItem(recentsItem)

        menu.addItem(.separator())

        let shortcutItem = NSMenuItem(
            title: "Change Shortcut…  (\(currentShortcut.displayString))",
            action: #selector(openShortcutRecorder),
            keyEquivalent: ""
        )
        shortcutItem.target = self
        menu.addItem(shortcutItem)

        let saveNewItem = NSMenuItem(
            title: "Always Save as New Screenshot",
            action: #selector(toggleAlwaysSaveAsNew),
            keyEquivalent: ""
        )
        saveNewItem.target = self
        saveNewItem.state = SnapMarkPreferences.alwaysSaveAsNew() ? .on : .off
        menu.addItem(saveNewItem)

        let copySaveItem = NSMenuItem(
            title: "Also Copy to Clipboard on Save",
            action: #selector(toggleCopyOnSave),
            keyEquivalent: ""
        )
        copySaveItem.target = self
        copySaveItem.state = SnapMarkPreferences.copyToClipboardOnSave() ? .on : .off
        menu.addItem(copySaveItem)

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SnapMark", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    // MARK: - EditorWindowControllerDelegate

    func editorDidFinishAndClose(_ controller: EditorWindowController, savedURL: URL?) {
        if let app = previousApp, !app.isTerminated {
            app.activate(options: [])
        }
        previousApp = nil
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }
}
