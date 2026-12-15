import AppKit

/// Small message that shows up under the menu bar for a few seconds and fades out.
/// Used for "knock sent" - no clicking needed, it doesn't take focus.
final class Toast {
    private static var current: NSPanel?

    static func show(_ title: String, _ detail: String, success: Bool = true, near button: NSStatusBarButton?) {
        current?.orderOut(nil)

        let icon = NSImageView()
        let symbol = success ? "checkmark.circle.fill" : "xmark.octagon.fill"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 24, weight: .regular))
        icon.contentTintColor = success ? .systemGreen : .systemRed

        let t = NSTextField(labelWithString: title)
        t.font = .boldSystemFont(ofSize: 13)
        let d = NSTextField(labelWithString: detail)
        d.font = .systemFont(ofSize: 11)
        d.textColor = .secondaryLabelColor
        let texts = NSStackView(views: [t, d])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2

        let row = NSStackView(views: [icon, texts])
        row.orientation = .horizontal
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 18)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            row.topAnchor.constraint(equalTo: effect.topAnchor),
            row.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        let size = row.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.ignoresMouseEvents = true
        panel.contentView = effect

        // Under the menu bar icon, or top-right of the main screen.
        var origin = NSPoint.zero
        if let button, let win = button.window {
            let r = win.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = win.screen ?? NSScreen.main
            origin = NSPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 8)
            if let vf = screen?.visibleFrame {
                origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
            }
        } else if let vf = NSScreen.main?.visibleFrame {
            origin = NSPoint(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        current = panel

        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + (success ? 3 : 6)) {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; panel.animator().alphaValue = 0 },
                                                completionHandler: {
                panel.orderOut(nil)
                if current === panel { current = nil }
            })
        }
    }
}
