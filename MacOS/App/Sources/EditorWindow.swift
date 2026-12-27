import AppKit

/// Window for creating a new connection or editing an existing one.
final class EditorWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let delayField = NSTextField()
    private let vpnPopup = NSPopUpButton()
    private let vpnDelayField = NSTextField()
    private let allTrafficBox = NSButton(checkboxWithTitle: "Send all traffic through this VPN", target: nil, action: nil)
    private let routesBox = NSButton(checkboxWithTitle: "Send only these addresses through this VPN:", target: nil, action: nil)
    private let routesView = NSTextView()
    private let routesHelp = NSTextField(labelWithString: "One per line:  a.b.c.d   a.b.c.d/e   a.b.c.d-e.f.g.h")
    private let checkHostField = NSTextField()
    private let pingBox = NSButton(checkboxWithTitle: "Keep connected: ping every", target: nil, action: nil)
    private let pingField = NSTextField()
    private let pingLabel = NSTextField(labelWithString: "seconds")
    private let reconnectBox = NSButton(checkboxWithTitle: "Reconnect when there is no answer for", target: nil, action: nil)
    private let reconnectField = NSTextField()
    private let reconnectLabel = NSTextField(labelWithString: "seconds")
    private let directBox = NSButton(checkboxWithTitle: "Mark as working when the ping works without the VPN", target: nil, action: nil)
    private let vpnDelayLabel = NSTextField(labelWithString: "seconds after the knock")
    private let sequenceView = NSTextView()
    private var original: Connection?
    private let onSave: (Connection) -> Void
    private let onClose: () -> Void

    init(editing conn: Connection?, onSave: @escaping (Connection) -> Void, onClose: @escaping () -> Void) {
        self.original = conn
        self.onSave = onSave
        self.onClose = onClose
        super.init()
        build()
        if let conn {
            nameField.stringValue = conn.name
            hostField.stringValue = conn.host
            delayField.stringValue = String(conn.delayMs)
            sequenceView.string = conn.sequenceText
            window.title = "Edit Connection"
        } else {
            delayField.stringValue = "500"
            window.title = "New Connection"
        }
        fillVPN(conn)
        allTrafficBox.state = conn?.routing == .all ? .on : .off
        routesBox.state = conn?.routing == .list ? .on : .off
        routesView.string = conn?.routes.joined(separator: "\n") ?? ""
        routingChanged(nil)
        checkHostField.stringValue = conn?.checkHost ?? ""
        pingBox.state = conn?.pingEvery != nil ? .on : .off
        pingField.stringValue = String(conn?.pingEvery ?? 10)
        reconnectBox.state = conn?.reconnectAfter != nil ? .on : .off
        reconnectField.stringValue = String(conn?.reconnectAfter ?? 30)
        directBox.state = conn?.directOK == true ? .on : .off
        checkChanged()
    }

    /// The VPNs from System Settings. A saved VPN that no longer exists stays on the list, marked.
    private func fillVPN(_ conn: Connection?) {
        let names = VPN.list().map(\.name)
        vpnPopup.removeAllItems()
        // Through the menu: addItem(withTitle:) would drop VPNs with the same name.
        func add(_ title: String, _ value: String?) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = value
            vpnPopup.menu?.addItem(item)
        }
        add("Don't connect", nil)
        vpnPopup.menu?.addItem(.separator())
        for name in names { add(name, name) }
        if let saved = conn?.vpn, !names.contains(saved) { add("\(saved) (not found)", saved) }
        if names.isEmpty && conn?.vpn == nil {
            let none = NSMenuItem(title: "No VPN in System Settings", action: nil, keyEquivalent: "")
            none.isEnabled = false
            vpnPopup.menu?.addItem(none)
            vpnPopup.autoenablesItems = false
        }
        let index = vpnPopup.itemArray.firstIndex { $0.representedObject as? String == conn?.vpn && !$0.isSeparatorItem }
        vpnPopup.selectItem(at: index ?? 0)
        let ms = conn?.vpnDelayMs ?? Connection.defaultVPNDelayMs
        vpnDelayField.stringValue = ms % 1000 == 0 ? String(ms / 1000) : String(Double(ms) / 1000)
        vpnChanged()
    }

    /// Reconnecting depends on the ping, so it can be chosen only with the ping on.
    @objc private func checkChanged() {
        let ping = pingBox.state == .on
        let reconnect = ping && reconnectBox.state == .on
        pingField.isEnabled = ping
        pingLabel.textColor = ping ? .labelColor : .disabledControlTextColor
        reconnectBox.isEnabled = ping
        directBox.isEnabled = ping && vpnPopup.selectedItem?.representedObject != nil
        reconnectField.isEnabled = reconnect
        reconnectLabel.textColor = reconnect ? .labelColor : .disabledControlTextColor
    }

    @objc private func vpnChanged() {
        let on = vpnPopup.selectedItem?.representedObject != nil
        vpnDelayField.isEnabled = on
        vpnDelayLabel.textColor = on ? .labelColor : .disabledControlTextColor
        routingChanged(nil)
        checkChanged()
    }

    /// All traffic or only the listed addresses: turning one on turns the other off. With both off the VPN keeps
    /// its settings from System Settings.
    @objc private func routingChanged(_ sender: NSButton?) {
        if sender === allTrafficBox, allTrafficBox.state == .on { routesBox.state = .off }
        if sender === routesBox, routesBox.state == .on { allTrafficBox.state = .off }
        let on = vpnPopup.selectedItem?.representedObject != nil
        allTrafficBox.isEnabled = on
        routesBox.isEnabled = on
        let list = on && routesBox.state == .on
        routesView.isEditable = list
        routesView.textColor = list ? .labelColor : .disabledControlTextColor
        routesView.backgroundColor = list ? .textBackgroundColor : .controlBackgroundColor
        routesHelp.textColor = list ? .secondaryLabelColor : .disabledControlTextColor
        if sender === routesBox && list { window.makeFirstResponder(routesView) }
    }

    func show() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(nameField)
    }

    func bringToFront() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func build() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 740),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 540, height: 700)

        nameField.placeholderString = "e.g. Office router"
        hostField.placeholderString = "router's public IP or host name"
        delayField.placeholderString = "500"

        let scroll = scrollView(sequenceView)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        let routes = scrollView(routesView)
        routes.heightAnchor.constraint(equalToConstant: 76).isActive = true
        for box in [allTrafficBox, routesBox] {
            box.target = self
            box.action = #selector(routingChanged(_:))
        }
        allTrafficBox.toolTip = "Only one connected VPN can get all the traffic."
        routesBox.toolTip = "Everything else goes as usual, so several VPNs can be connected at the same time. "
            + "PortKnocker doesn't connect a VPN whose addresses overlap with a connected one."
        routesHelp.font = .systemFont(ofSize: 11)

        vpnPopup.target = self
        vpnPopup.action = #selector(vpnChanged)
        vpnPopup.toolTip = "VPNs from System Settings > VPN. macOS uses the passwords saved there."
        vpnPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 290).isActive = true
        vpnDelayField.placeholderString = "1"
        vpnDelayField.alignment = .right
        vpnDelayField.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let vpnDelay = NSStackView(views: [vpnDelayField, vpnDelayLabel])
        vpnDelay.spacing = 6

        checkHostField.placeholderString = "IP that answers when connected, e.g. 192.168.88.1"
        for box in [pingBox, reconnectBox] {
            box.target = self
            box.action = #selector(checkChanged)
        }
        reconnectBox.toolTip = "Disconnects the VPN, knocks again and connects the VPN again - "
            + "for example after you switch to another Wi-Fi or internet provider."
        directBox.toolTip = "For networks where you don't need the VPN, e.g. in the office: the connection is green when "
            + "the host answers directly, also before you click it."
        for field in [pingField, reconnectField] {
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 50).isActive = true
        }
        let ping = NSStackView(views: [pingBox, pingField, pingLabel])
        let reconnect = NSStackView(views: [reconnectBox, reconnectField, reconnectLabel])
        for row in [ping, reconnect] { row.spacing = 6 }

        let grid = NSGridView(views: [
            [label("Name:"), nameField],
            [label("Host:"), hostField],
            [label("Delay (ms):"), delayField],
            [label("Then connect VPN:"), vpnPopup],
            [NSGridCell.emptyContentView, vpnDelay],
            [NSGridCell.emptyContentView, allTrafficBox],
            [NSGridCell.emptyContentView, routesBox],
            [NSGridCell.emptyContentView, routes],
            [NSGridCell.emptyContentView, routesHelp],
            [label("Host to check:"), checkHostField],
            [NSGridCell.emptyContentView, ping],
            [NSGridCell.emptyContentView, reconnect],
            [NSGridCell.emptyContentView, directBox],
        ])
        grid.cell(for: vpnPopup)?.xPlacement = .leading
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        delayField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        grid.cell(for: delayField)?.xPlacement = .leading

        let seqLabel = label("Knock sequence - one UDP packet per line: port,text")
        let help = NSTextField(wrappingLabelWithString:
            "Example:\n  41234,K\n  52011,n\n  33870,7\n"
            + "Packets go to the host above, in this order, with the delay between them. "
            + "The sequence must match the router's rules (see Tools/mikrotik_rules.py).")
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "Save", target: self, action: #selector(saveClicked))
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, save])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [grid, seqLabel, scroll, help, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: grid)
        stack.setCustomSpacing(14, after: help)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        for v in [grid, scroll, help, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        window.contentView = stack
    }

    /// A plain text box with a scroll bar.
    private func scrollView(_ view: NSTextView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.isRichText = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return scroll
    }

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: 13)
        return l
    }

    @objc private func cancelClicked() { window.close() }

    @objc private func saveClicked() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        let host = hostField.stringValue.trimmingCharacters(in: .whitespaces)
        let delay = delayField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return complain("Enter a name for this connection.") }
        guard !host.isEmpty else { return complain("Enter the router's address (IP or host name).") }

        let vpn = vpnPopup.selectedItem?.representedObject as? String
        let seconds = vpnDelayField.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let vpnDelay = seconds.isEmpty ? 1 : Double(seconds)
        if vpn != nil {
            guard let vpnDelay, (0...60).contains(vpnDelay) else {
                return complain("The VPN delay must be 0-60 seconds, e.g. 1 or 0.5.")
            }
        }

        let routing: Routing.Mode? = vpn == nil ? nil : allTrafficBox.state == .on ? .all : routesBox.state == .on ? .list : nil
        var routes: [String] = []
        for (index, raw) in routesView.string.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            do {
                _ = try AddressRange(line)
                routes.append(line)
            } catch where routing == .list {
                return complain("Address line \(index + 1): \(error.localizedDescription)")
            } catch {}      // not used now, so a line that can't be read is dropped
        }
        if routing == .list && routes.isEmpty {
            return complain("Enter the addresses to send through this VPN, one per line, for example 192.168.88.0/24.")
        }
        if routing != nil, let service = VPN.list().first(where: { $0.name == vpn }), Routing.read(service.id) == nil {
            return complain("macOS doesn't let other apps change the routing of this VPN (\(service.type)). "
                            + "It works with L2TP and Cisco IPSec VPNs.")
        }

        let checkHost = checkHostField.stringValue.trimmingCharacters(in: .whitespaces)
        guard checkHost.isEmpty || Connection.isValidHost(checkHost) else {
            return complain("\"\(checkHost)\" isn't an IP address or host name.")
        }
        var pingEvery: Int?, reconnectAfter: Int?
        if pingBox.state == .on {
            guard !checkHost.isEmpty else {
                return complain("Enter the host to check: an address that answers pings when you're connected, "
                                + "for example the router's address inside the VPN.")
            }
            pingEvery = Int(pingField.stringValue.trimmingCharacters(in: .whitespaces))
            guard let pingEvery, Connection.pingEveryRange.contains(pingEvery) else {
                return complain("Ping every: enter 1-3600 seconds.")
            }
            if reconnectBox.state == .on {
                reconnectAfter = Int(reconnectField.stringValue.trimmingCharacters(in: .whitespaces))
                guard let reconnectAfter, Connection.reconnectAfterRange.contains(reconnectAfter) else {
                    return complain("Reconnect: enter 5-3600 seconds.")
                }
            }
        }

        let text = "name = \(name)\nhost = \(host)\ndelay = \(delay.isEmpty ? "500" : delay)\n" + sequenceView.string
        do {
            var conn = try Connection.parse(text, defaultName: name)
            conn.fileURL = original?.fileURL
            conn.vpn = vpn
            conn.routing = routing
            conn.routes = vpn == nil ? [] : routes
            conn.checkHost = checkHost.isEmpty ? nil : checkHost
            conn.pingEvery = pingEvery
            conn.reconnectAfter = reconnectAfter
            conn.directOK = pingEvery != nil && vpn != nil && directBox.state == .on
            if vpn != nil, let vpnDelay { conn.vpnDelayMs = Int((vpnDelay * 1000).rounded()) }
            onSave(conn)
            window.close()
        } catch {
            // Line numbers in the error refer to the sequence box (the 3 settings lines come first).
            var message = error.localizedDescription
            if let pe = error as? Connection.ParseError, pe.line > 3 {
                message = "Sequence line \(pe.line - 3): \(pe.message)"
            }
            complain(message)
        }
    }

    private func complain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Can't save this connection"
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}
