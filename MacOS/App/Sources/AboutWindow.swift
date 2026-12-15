import AppKit

/// About window. It is brought back to the front every time "About PortKnocker" is chosen.
final class AboutWindow {
    private var window: NSWindow?

    static var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (build \(build))"
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        if !window.isVisible { window.center() }
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()   // works even if macOS doesn't let a menu bar app activate
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 340),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "About PortKnocker"
        window.isReleasedWhenClosed = false

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let name = NSTextField(labelWithString: "PortKnocker")
        name.font = .boldSystemFont(ofSize: 18)

        let version = NSTextField(labelWithString: AboutWindow.versionString)
        version.font = .systemFont(ofSize: 11)
        version.textColor = .secondaryLabelColor

        let credits = NSTextField(labelWithAttributedString: creditsText())
        credits.isSelectable = true                 // needed for clickable links
        credits.allowsEditingTextAttributes = true
        credits.preferredMaxLayoutWidth = 320
        credits.lineBreakMode = .byWordWrapping
        credits.maximumNumberOfLines = 0

        let copyright = NSTextField(labelWithString:
            Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "")
        copyright.font = .systemFont(ofSize: 10)
        copyright.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [icon, name, version, credits, copyright])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(14, after: version)
        stack.setCustomSpacing(14, after: credits)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        return window
    }

    private func creditsText() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]
        let text = NSMutableAttributedString()
        func add(_ s: String, link: String? = nil, bold: Bool = false) {
            var attrs = base
            if bold { attrs[.font] = NSFont.boldSystemFont(ofSize: 12) }
            if let link, let url = URL(string: link) { attrs[.link] = url }
            text.append(NSAttributedString(string: s, attributes: attrs))
        }
        add("Port knocking client for MikroTik and other routers. Sends a secret sequence of UDP "
            + "packets, and the router opens its ports for your IP address only.\n\n")
        add("Author: ", bold: true); add("Marek\n")
        add("E-mail: ", bold: true); add("marek@www2.pl", link: "mailto:marek@www2.pl"); add("\n")
        add("Updates: ", bold: true)
        add("github.com/marekurbanski/PortKnockingClient",
            link: "https://github.com/marekurbanski/PortKnockingClient")
        return text
    }
}
