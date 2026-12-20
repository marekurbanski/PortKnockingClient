import AppKit
import ServiceManagement

/// Menu bar app: every saved connection is a menu item - click it to knock.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let about = AboutWindow()
    private var editor: EditorWindow?
    private var knocking = false
    private let updater = Updater(name: "PortKnocker", repo: "marekurbanski/PortKnockingClient", script: "MacOS/build.sh",
                                  environment: ["PORTKNOCKER_DIR": ConnectionStore.folder.path])
    private var iconReset: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ConnectionStore.ensureFolder()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("lock.shield")
        statusItem.button?.toolTip = "PortKnocker"
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updater.isBusy = { [weak self] in self?.knocking ?? false }
        updater.start()
    }

    // MARK: Menu (rebuilt every time it opens, so files added by hand show up too)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let (connections, broken) = ConnectionStore.load()

        if connections.isEmpty {
            let empty = NSMenuItem(title: "No connections yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for conn in connections {
            let item = ClosureMenuItem(conn.name) { [weak self] in self?.knock(conn) }
            item.toolTip = "Knock on \(conn.host): \(conn.knocks.count) UDP packets"
            item.isEnabled = !knocking
            menu.addItem(item)
        }
        for (url, error) in broken {
            let item = NSMenuItem(title: "⚠︎ \(url.lastPathComponent) - can't read", action: nil, keyEquivalent: "")
            item.toolTip = error
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("New Connection…", key: "n") { [weak self] in self?.openEditor(nil) })
        if !connections.isEmpty {
            menu.addItem(submenu("Edit", connections) { [weak self] c in self?.openEditor(c) })
            menu.addItem(submenu("Delete", connections) { [weak self] c in self?.confirmDelete(c) })
        }
        menu.addItem(ClosureMenuItem("Open Connections Folder") {
            NSWorkspace.shared.open(ConnectionStore.folder)
        })

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Launch at Login", checked: SMAppService.mainApp.status == .enabled) {
            [weak self] in self?.toggleLaunchAtLogin()
        })
        updater.addMenuItems(to: menu)
        menu.addItem(ClosureMenuItem("About PortKnocker") { [weak self] in self?.about.show() })
        menu.addItem(ClosureMenuItem("Quit PortKnocker", key: "q") { NSApp.terminate(nil) })
    }

    private func submenu(_ title: String, _ list: [Connection], _ action: @escaping (Connection) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for c in list { sub.addItem(ClosureMenuItem(c.name) { action(c) }) }
        item.submenu = sub
        return item
    }

    // MARK: Knocking

    private func knock(_ conn: Connection) {
        guard !knocking else { return }
        knocking = true
        iconReset?.cancel()
        setIcon("dot.radiowaves.right")
        statusItem.button?.toolTip = "Knocking on \(conn.name)…"

        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var failure: Error?
            do { try Knocker.knock(conn) } catch { failure = error }
            let seconds = Date().timeIntervalSince(started)

            DispatchQueue.main.async { [self] in
                knocking = false
                statusItem.button?.toolTip = "PortKnocker"
                if let failure {
                    setIcon("exclamationmark.triangle")
                    resetIcon(after: 6)
                    Toast.show("\(conn.name): knock failed", "See the message for details",
                               success: false, near: statusItem.button)
                    showAlert("Knock on \(conn.name) failed", failure.localizedDescription)
                } else {
                    setIcon("lock.open")
                    resetIcon(after: 4)
                    let n = conn.knocks.count
                    Toast.show("\(conn.name): knock sent",
                               "\(n) UDP packet\(n == 1 ? "" : "s") to \(conn.host) in "
                               + String(format: "%.1f s", seconds) + " - you can connect now",
                               near: statusItem.button)
                }
            }
        }
    }

    private func setIcon(_ symbol: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PortKnocker")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    private func resetIcon(after seconds: Double) {
        let work = DispatchWorkItem { [weak self] in self?.setIcon("lock.shield") }
        iconReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Create / edit / delete

    private func openEditor(_ conn: Connection?) {
        if let editor { editor.bringToFront(); return }   // one editor at a time
        let window = EditorWindow(editing: conn, onSave: { [weak self] updated in
            do {
                try ConnectionStore.save(updated)
            } catch {
                self?.showAlert("Couldn't save \(updated.name)", error.localizedDescription)
            }
        }, onClose: { [weak self] in
            self?.editor = nil
        })
        editor = window
        window.show()
    }

    private func confirmDelete(_ conn: Connection) {
        activate()
        let alert = NSAlert()
        alert.messageText = "Delete \(conn.name)?"
        alert.informativeText = "The connection file will be moved to the Trash."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try ConnectionStore.delete(conn)
        } catch {
            showAlert("Couldn't delete \(conn.name)", error.localizedDescription)
        }
    }

    // MARK: Launch at login

    private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval {
                    showAlert("Approve PortKnocker",
                              "Turn on PortKnocker in System Settings > General > Login Items.")
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            showAlert("Couldn't change Launch at Login",
                      error.localizedDescription + "\n\nMake sure the app is in /Applications.")
        }
    }

    // MARK: Helpers

    private func activate() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func showAlert(_ title: String, _ text: String) {
        activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", checked: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
