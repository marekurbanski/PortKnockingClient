import AppKit

/// Window for creating a new connection or editing an existing one.
final class EditorWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow!
    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let delayField = NSTextField()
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
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 420, height: 400)

        nameField.placeholderString = "e.g. Office router"
        hostField.placeholderString = "router's public IP or host name"
        delayField.placeholderString = "500"

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        sequenceView.isRichText = false
        sequenceView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        sequenceView.isAutomaticQuoteSubstitutionEnabled = false
        sequenceView.isAutomaticDashSubstitutionEnabled = false
        sequenceView.isAutomaticTextReplacementEnabled = false
        sequenceView.isAutomaticSpellingCorrectionEnabled = false
        sequenceView.autoresizingMask = [.width]
        sequenceView.isVerticallyResizable = true
        sequenceView.textContainer?.widthTracksTextView = true
        scroll.documentView = sequenceView
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

        let grid = NSGridView(views: [
            [label("Name:"), nameField],
            [label("Host:"), hostField],
            [label("Delay (ms):"), delayField],
        ])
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

        let text = "name = \(name)\nhost = \(host)\ndelay = \(delay.isEmpty ? "500" : delay)\n" + sequenceView.string
        do {
            var conn = try Connection.parse(text, defaultName: name)
            conn.fileURL = original?.fileURL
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
