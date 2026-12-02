import AppKit
import ServiceManagement
import SnapMarkCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, EditorWindowControllerDelegate {
    private let hotKeyManager = GlobalHotKeyManager()
    private let store = ScreenshotStore()
    private lazy var editorController = EditorWindowController(store: store)
    private var shortcutRecorder: ShortcutRecorderWindowController?
    private var previousApp: NSRunningApplication?
    private var currentShortcut: ShortcutConfig = SnapMarkPreferences.loadShortcut()
    private var hotKeyRegistrationFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ProcessInfo.processInfo.disableAutomaticTermination("Keep SnapMark running for global shortcut")
        setupMainMenu()
        editorController.editorDelegate = self
        configureLaunchAtLoginOnce()
        registerShortcut(currentShortcut)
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
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let defaults = UserDefaults.standard
        let key = "didConfigureLaunchAtLoginV2"
        guard !defaults.bool(forKey: key) else { return }
        do {
            let status = SMAppService.mainApp.status
            if status == .notRegistered || status == .notFound {
                try SMAppService.mainApp.register()
            }
            defaults.set(true, forKey: key)
        } catch {
            // Retry on next launch if registration fails (e.g. dev/unsigned context).
        }
    }

    private func registerShortcut(_ shortcut: ShortcutConfig) {
        currentShortcut = shortcut
        SnapMarkPreferences.saveShortcut(shortcut)
        hotKeyRegistrationFailed = !hotKeyManager.register(shortcut) { [weak self] in
            self?.openLatestFromTrigger()
        }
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

    @objc private func openShortcutRecorder() {
        let recorder = ShortcutRecorderWindowController(currentShortcut: currentShortcut) { [weak self] updated in
            self?.registerShortcut(updated)
        }
        shortcutRecorder = recorder
        recorder.present()
    }

    @objc private func toggleAlwaysSaveAsNew() {
        SnapMarkPreferences.setAlwaysSaveAsNew(!SnapMarkPreferences.alwaysSaveAsNew())
    }

    @objc private func toggleCopyOnSave() {
        SnapMarkPreferences.setCopyToClipboardOnSave(!SnapMarkPreferences.copyToClipboardOnSave())
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            case .notRegistered, .notFound:
                try SMAppService.mainApp.register()
            @unknown default:
                break
            }
        } catch {
            // Keep menu responsive if login item toggle fails in unsigned/dev mode.
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - EditorWindowControllerDelegate

    func editorSettingsMenu(_ controller: EditorWindowController) -> NSMenu {
        let menu = NSMenu()

        if hotKeyRegistrationFailed {
            let warn = NSMenuItem(
                title: "Shortcut \(currentShortcut.displayString) unavailable — choose another",
                action: nil,
                keyEquivalent: ""
            )
            warn.isEnabled = false
            menu.addItem(warn)
            menu.addItem(.separator())
        }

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

        let loginStatus = SMAppService.mainApp.status
        let loginItem = NSMenuItem(
            title: loginStatus == .requiresApproval ? "Launch at Login (Approve in Settings…)" : "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (loginStatus == .enabled) ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SnapMark", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    func editorDidFinishAndClose(_ controller: EditorWindowController, savedURL: URL?) {
        if let app = previousApp, !app.isTerminated {
            app.activate(options: [])
        }
        previousApp = nil
    }
}
