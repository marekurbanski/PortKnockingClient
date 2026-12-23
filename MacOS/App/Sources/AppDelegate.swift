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
    private var icon: (symbol: String, color: NSColor?) = ("lock.shield", nil)
    private var iconReset: DispatchWorkItem?
    private let keeper = Keeper()
    private let watcher = Watcher()
    private var saved: [Connection] = []        // as last read from the folder
    private var reconnectReported = false
    private var keptLine: NSMenuItem?                                  // in the open menu
    private var connectionItems: [(conn: Connection, item: NSMenuItem)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        ConnectionStore.ensureFolder()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showRestingIcon()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updater.isBusy = { [weak self] in self.map { $0.knocking || $0.keeper.isReconnecting } ?? false }
        updater.onBlink = { [weak self] in self?.drawIcon() }
        updater.start()
        keeper.isBlocked = { [weak self] in self?.knocking ?? false }
        keeper.onChange = { [weak self] in self?.keeperChanged() }
        keeper.onReconnect = { [weak self] conn, error in self?.reconnected(conn, error) }
        keeper.onNetworkChange = { [weak self] in self?.watcher.checkNow() }
        watcher.onChange = { [weak self] in self?.keeperChanged() }
        resumeKeeping()
        reloadWatched()
    }

    // MARK: Menu (rebuilt every time it opens, so files added by hand show up too)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        keptLine = nil
        connectionItems = []
        let (connections, broken) = ConnectionStore.load()
        saved = connections
        watchOthers()

        if let kept = keeper.connection {
            let status = NSMenuItem(title: "\(kept.name): \(keeperText)", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
            keptLine = status
            menu.addItem(ClosureMenuItem(kept.vpn.map { "Disconnect \($0)" } ?? "Stop Checking \(kept.name)") { [weak self] in
                self?.stopKeeping(disconnect: true)
            })
            menu.addItem(.separator())
        }

        if connections.isEmpty {
            let empty = NSMenuItem(title: "No connections yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for conn in connections {
            let item = ClosureMenuItem(conn.name) { [weak self] in self?.knock(conn) }
            item.toolTip = "Knock on \(conn.host): \(conn.knocks.count) UDP packets"
                + (conn.vpn.map { ", then connect the VPN \"\($0)\"" } ?? "")
            item.isEnabled = !knocking && !keeper.isReconnecting
            menu.addItem(item)
            connectionItems.append((conn, item))
        }
        markConnected()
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
        // The same connection again: no checking while it's being connected by hand.
        let wasKept = keeper.connection != nil && keeper.connection?.fileURL == conn.fileURL
        if wasKept { stopKeeping(disconnect: false) }
        iconReset?.cancel()
        iconReset = nil
        setIcon("dot.radiowaves.right")
        statusItem.button?.toolTip = "Knocking on \(conn.name)…"

        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var failure: Error?
            do { try Knocker.knock(conn) } catch { failure = error }
            let seconds = Date().timeIntervalSince(started)

            if failure == nil, let vpn = conn.vpn {
                self.connectVPN(vpn, conn, wasKept)
                return
            }
            DispatchQueue.main.async { [self] in
                knocking = false
                statusItem.button?.toolTip = "PortKnocker"
                if let failure {
                    if wasKept { startKeeping(conn) }
                    setIcon("exclamationmark.triangle")
                    resetIcon(after: 6)
                    Toast.show("\(conn.name): knock failed", "See the message for details",
                               success: false, near: statusItem.button)
                    showAlert("Knock on \(conn.name) failed", failure.localizedDescription)
                } else {
                    setIcon("lock.open")
                    resetIcon(after: 4)
                    startKeeping(conn)
                    let n = conn.knocks.count
                    Toast.show("\(conn.name): knock sent",
                               "\(n) UDP packet\(n == 1 ? "" : "s") to \(conn.host) in "
                               + String(format: "%.1f s", seconds) + " - you can connect now",
                               near: statusItem.button)
                }
            }
        }
    }

    /// After a knock (in the background): waits, connects the VPN and reports the result.
    private func connectVPN(_ vpn: String, _ conn: Connection, _ wasKept: Bool) {
        DispatchQueue.main.async { [self] in
            statusItem.button?.toolTip = "Connecting to \(vpn)…"
            Toast.show("\(conn.name): knock sent", "Connecting to \(vpn)…", near: statusItem.button)
        }
        Thread.sleep(forTimeInterval: Double(conn.vpnDelayMs) / 1000)
        let result = Result { try VPN.connect(vpn) }
        DispatchQueue.main.async { [self] in
            knocking = false
            statusItem.button?.toolTip = "PortKnocker"
            switch result {
            case .success(let new):
                startKeeping(conn)
                setIcon("lock.open")
                resetIcon(after: 4)
                Toast.show("\(conn.name): VPN connected", new ? vpn : "\(vpn) was connected already", near: statusItem.button)
            case .failure(let error):
                if wasKept { startKeeping(conn) }
                setIcon("exclamationmark.triangle")
                resetIcon(after: 6)
                Toast.show("\(conn.name): VPN not connected", "The knock was sent. See the message for details",
                           success: false, near: statusItem.button)
                showAlert("The knock was sent, but the VPN didn't connect", error.localizedDescription)
            }
        }
    }

    // MARK: Keeping the connection alive

    private static let keptKey = "keptConnection"

    /// After a successful knock. A connection without "ping every" leaves the kept one alone.
    private func startKeeping(_ conn: Connection) {
        guard conn.pingEvery != nil, conn.checkHost != nil else { return }
        reconnectReported = false
        keeper.start(conn)
        UserDefaults.standard.set(conn.fileURL?.lastPathComponent, forKey: Self.keptKey)
    }

    private func stopKeeping(disconnect: Bool) {
        let vpn = keeper.connection?.vpn
        keeper.stop()
        UserDefaults.standard.removeObject(forKey: Self.keptKey)
        if disconnect, let vpn { DispatchQueue.global(qos: .userInitiated).async { VPN.disconnect(vpn) } }
    }

    /// PortKnocker was restarted (e.g. updated) while a VPN it keeps is still connected: go on.
    private func resumeKeeping() {
        guard let file = UserDefaults.standard.string(forKey: Self.keptKey) else { return }
        let conn = ConnectionStore.load().connections.first { $0.fileURL?.lastPathComponent == file }
        if let conn, let vpn = conn.vpn, VPN.isConnected(vpn) {
            startKeeping(conn)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.keptKey)
        }
    }

    private var keeperText: String {
        let host = keeper.connection?.checkHost ?? ""
        switch keeper.state {
        case .checking: return "checking \(host)…"
        case .alive: return keeper.isDirect ? "\(host) answers without the VPN" : "connected, \(host) answers"
        case .failing(let since): return "no answer for \(Int(Date().timeIntervalSince(since))) s"
        case .reconnecting: return "reconnecting…"
        case .waitingForNetwork: return "waiting for the network"
        case .neverAnswered: return "⚠︎ \(host) doesn't answer - check \"Host to check\""
        }
    }

    private func isKept(_ conn: Connection) -> Bool {
        keeper.connection != nil && conn.fileURL?.lastPathComponent == keeper.connection?.fileURL?.lastPathComponent
    }

    private func reloadWatched() {
        saved = ConnectionStore.load().connections
        watchOthers()
    }

    /// The kept connection is checked by the keeper, the others by the watcher.
    private func watchOthers() { watcher.watch(saved.filter { !isKept($0) }) }

    /// The host to check answers: through the VPN, or without it when the connection allows that.
    private func reach(_ conn: Connection) -> Reach {
        guard isKept(conn) else { return watcher.reach(conn) }
        guard conn.vpn != nil, keeper.state == .alive else { return .no }
        return keeper.isDirect ? .direct : .vpn
    }

    /// Several connections have "Mark as working…" and only some of them work: the names for the tooltip.
    /// The ones not checked yet don't count. nil = all of them work, or none.
    private var partlyWorking: (up: [String], down: [String])? {
        let marked = saved.filter { $0.directOK && $0.vpn != nil && $0.checkHost != nil && $0.pingEvery != nil }
        let up = marked.filter { reach($0) != .no }
        let down = marked.filter { conn in
            guard isKept(conn) else { return watcher.isDown(conn) }
            return keeper.state != .alive && keeper.state != .checking
        }
        return up.isEmpty || down.isEmpty ? nil : (up.map(\.name), down.map(\.name))
    }

    private func keeperChanged() {
        watchOthers()
        if !knocking && iconReset == nil { showRestingIcon() }
        // The menu may be open right now.
        if let kept = keeper.connection { keptLine?.title = "\(kept.name): \(keeperText)" }
        markConnected()
    }

    /// Connections that work are green in the menu.
    private func markConnected() {
        for (conn, item) in connectionItems {
            let reach = self.reach(conn)
            guard reach != .no else { item.attributedTitle = nil; continue }
            let title = NSMutableAttributedString(string: conn.name, attributes: [
                .foregroundColor: NSColor.systemGreen,
                .font: NSFontManager.shared.convert(.menuFont(ofSize: 0), toHaveTrait: .boldFontMask),
            ])
            if reach == .direct {
                title.append(NSAttributedString(string: "  works without the VPN", attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                ]))
            }
            item.attributedTitle = title
        }
    }

    /// Shown once per outage: when a reconnect fails, and when the connection is back.
    private func reconnected(_ conn: Connection, _ error: Error?) {
        if let error {
            if !reconnectReported {
                Toast.show("\(conn.name): still trying to reconnect", error.localizedDescription,
                           success: false, near: statusItem.button)
            }
            reconnectReported = true
        } else {
            reconnectReported = false
            Toast.show("\(conn.name): connected again", conn.vpn ?? "Knock sent again", near: statusItem.button)
        }
    }

    /// Green = works, yellow = only some of the marked connections work.
    private func showRestingIcon() {
        let partly = partlyWorking
        let good: NSColor = partly == nil ? .systemGreen : .systemYellow
        var tip = "PortKnocker"
        if let kept = keeper.connection {
            switch keeper.state {
            case .checking, .alive:
                setIcon("lock.shield.fill", color: reach(kept) != .no || partly != nil ? good : nil)
            case .reconnecting: setIcon("dot.radiowaves.right")
            case .failing, .waitingForNetwork, .neverAnswered:
                setIcon("exclamationmark.shield", color: partly == nil ? nil : good)
            }
            tip = "\(kept.name): \(keeperText)"
        } else if let (conn, reach) = watcher.working {
            setIcon("lock.shield.fill", color: good)
            tip = "\(conn.name): \(conn.checkHost ?? "") answers" + (reach == .direct ? " without the VPN" : "")
        } else {
            setIcon("lock.shield")
        }
        if let partly {
            tip = "Works: \(partly.up.joined(separator: ", "))\nNo answer: \(partly.down.joined(separator: ", "))"
        }
        statusItem.button?.toolTip = tip
    }

    private func setIcon(_ symbol: String, color: NSColor? = nil) {
        icon = (symbol, color)
        drawIcon()
    }

    /// The current icon, or its red version when an update is waiting (the updater makes it blink).
    private func drawIcon() {
        statusItem.button?.image = Self.icon(icon.symbol, color: updater.isRed ? .systemRed : icon.color)
    }

    /// Without a color the menu bar picks black or white by itself (template image).
    static func icon(_ symbol: String, color: NSColor?) -> NSImage? {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PortKnocker") else { return nil }
        guard let color else {
            image.isTemplate = true
            return image
        }
        let state = color == .systemRed ? "update available" : color == .systemYellow ? "partly connected" : "connected"
        return Updater.tinted(image, color, description: "PortKnocker - \(state)")
    }

    private func resetIcon(after seconds: Double) {
        iconReset?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.iconReset = nil
            self?.showRestingIcon()
        }
        iconReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Create / edit / delete

    private func openEditor(_ conn: Connection?) {
        if let editor { editor.bringToFront(); return }   // one editor at a time
        let window = EditorWindow(editing: conn, onSave: { [weak self] updated in
            do {
                let url = try ConnectionStore.save(updated)
                // Edited while it's kept: use the new settings from now on.
                if let self, let kept = self.keeper.connection, kept.fileURL == updated.fileURL {
                    var conn = updated
                    conn.fileURL = url
                    self.stopKeeping(disconnect: false)
                    self.startKeeping(conn)
                }
                self?.reloadWatched()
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
            if keeper.connection?.fileURL == conn.fileURL { stopKeeping(disconnect: false) }
            reloadWatched()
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
