import AppKit

// The same file is used in PortKnocker, MacLocker and iDracPaste: change it in all of them.

/// A menu option that leaves the menu open when it's clicked, so several options can be changed one after another.
/// macOS closes a menu after a click on any normal item; only an item with its own view can prevent that, so this
/// one draws itself to look like the others.
///
/// The title, the check mark and the availability are asked for again after every change of any option.
/// Return and the space bar work the same way. A shortcut closes the menu, as usual.
final class StickyMenuItem: NSMenuItem {
    private let currentTitle: () -> String
    private let isOn: () -> Bool
    private let isAvailable: () -> Bool
    private let change: () -> Void

    init(_ title: @autoclosure @escaping () -> String, key: String = "", isOn: @escaping () -> Bool = { false },
         isAvailable: @escaping () -> Bool = { true }, change: @escaping () -> Void) {
        currentTitle = title
        self.isOn = isOn
        self.isAvailable = isAvailable
        self.change = change
        super.init(title: title(), action: #selector(chosen), keyEquivalent: key)
        target = self
        offStateImage = Self.empty
        view = StickyRow(self)
        refresh()
    }

    required init(coder: NSCoder) { fatalError("not used") }

    /// macOS leaves out the column for check marks when nothing in the menu is checked. With this it's always there,
    /// so the titles stay in line and don't move when an option is turned on.
    private static let empty = NSImage(size: NSSize(width: 13, height: 11), flipped: false) { _ in true }

    @objc private func chosen() { change() }

    fileprivate func clicked() {
        guard isEnabled, let root = StickyMenu.main(menu) else { return }
        StickyMenu.keepOpen(root)
        change()
        StickyMenu.refresh(root)
        StickyMenu.onChange?()
    }

    fileprivate func refresh() {
        title = currentTitle()
        state = isOn() ? .on : .off
        isEnabled = isAvailable()
        (view as? StickyRow)?.refresh()
    }
}

/// What is common for all the options in the open menu.
enum StickyMenu {
    /// After a change the menu closes by itself when neither the mouse nor the keyboard is used for so long.
    static var closeAfter: TimeInterval = 10
    /// Called after every change, to update the normal items of the open menu.
    static var onChange: (() -> Void)?
    /// Seconds without any input (replaced in tests).
    static var idleTime: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private static weak var open: NSMenu?       // the main one, not its submenu
    private static var timer: Timer?

    fileprivate static func main(_ menu: NSMenu?) -> NSMenu? {
        var menu = menu
        while let parent = menu?.supermenu { menu = parent }
        return menu
    }

    /// From the first change until the menu closes.
    fileprivate static func keepOpen(_ root: NSMenu) {
        guard timer == nil else { return }
        open = root
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            if idleTime() >= closeAfter { open?.cancelTracking() }
        }
        RunLoop.main.add(timer, forMode: .common)       // .common: works while the menu is open
        self.timer = timer
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: root, queue: nil) { _ in
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            self.timer?.invalidate()
            self.timer = nil
            open = nil
        }
    }

    fileprivate static func refresh(_ menu: NSMenu) {
        for item in menu.items {
            (item as? StickyMenuItem)?.refresh()
            if let submenu = item.submenu { refresh(submenu) }
        }
    }

    /// Runs this right away, or, after a change in the menu that is still open, closes the menu first: a message
    /// box would be stuck behind it.
    static func whenClosed(_ work: @escaping () -> Void) {
        guard let open else { return work() }
        open.cancelTracking()
        RunLoop.main.perform(inModes: [.default], block: work)      // the menu runs in another mode
    }
}

/// Looks and behaves like a normal menu item.
private final class StickyRow: NSView {
    /// Sizes of the system's menu items: they are bigger since macOS 26.
    private static let new = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    private static let height: CGFloat = new ? 24 : 22
    private static let checkX: CGFloat = new ? 12 : 9
    private static let titleX: CGFloat = new ? 28 : 22
    private static let textY: CGFloat = new ? 4 : 3
    private static let radius: CGFloat = new ? 8 : 4
    private static let right: CGFloat = 17

    private unowned let item: StickyMenuItem
    private let title = NSTextField(labelWithString: "")
    private let command = NSTextField(labelWithString: "⌘")
    private let key = NSTextField(labelWithString: "")
    private let check = NSImageView()

    init(_ item: StickyMenuItem) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: Self.height))
        autoresizingMask = .width           // as wide as the menu
        for label in [title, command, key] {
            label.font = .menuFont(ofSize: 0)
            addSubview(label)
        }
        for label in [command, key] { label.autoresizingMask = .minXMargin }
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        check.sizeToFit()
        check.setFrameOrigin(NSPoint(x: Self.checkX, y: ((Self.height - check.frame.height) / 2).rounded()))
        addSubview(check)

        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func refresh() {
        title.stringValue = item.title
        key.stringValue = item.keyEquivalent.uppercased()
        for label in [title, command, key] { label.sizeToFit() }
        title.setFrameOrigin(NSPoint(x: Self.titleX, y: Self.textY))

        let width = title.frame.maxX + (item.keyEquivalent.isEmpty ? 0 : 50) + Self.right
        // Never narrower than the open menu.
        setFrameSize(NSSize(width: max(width, window == nil ? 0 : superview?.bounds.width ?? 0), height: Self.height))
        key.setFrameOrigin(NSPoint(x: bounds.width - 27, y: Self.textY))
        command.setFrameOrigin(NSPoint(x: bounds.width - 41, y: Self.textY))
        key.isHidden = item.keyEquivalent.isEmpty
        command.isHidden = key.isHidden
        check.isHidden = item.state != .on

        setAccessibilityLabel(item.title)
        setAccessibilityValue(item.state == .on ? 1 : 0)
        setAccessibilityEnabled(item.isEnabled)
        needsDisplay = true
    }

    // Waits for the release here: after using the keyboard the menu would keep the first one for itself.
    override func mouseDown(with event: NSEvent) {
        if let up = window?.nextEvent(matching: .leftMouseUp, until: Date().addingTimeInterval(5), inMode: .eventTracking,
                                      dequeue: true) { mouseUp(with: up) }
    }

    // Comes from the menu when the button was pressed on the menu bar icon and released here.
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { item.clicked() }
    }

    // The menu gives the keyboard to the row that is highlighted with the arrows.
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let returnKey: UInt16 = 36, enter: UInt16 = 76, space: UInt16 = 49
        if [returnKey, enter, space].contains(event.keyCode) { item.clicked() } else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        item.clicked()
        return item.isEnabled
    }

    /// Called by the menu every time the highlight changes.
    override func draw(_ dirtyRect: NSRect) {
        let highlighted = item.isHighlighted && item.isEnabled
        if highlighted {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: Self.radius, yRadius: Self.radius).fill()
        }
        let color: NSColor = !item.isEnabled ? .tertiaryLabelColor : highlighted ? .selectedMenuItemTextColor : .labelColor
        title.textColor = color
        check.contentTintColor = color
        for label in [command, key] { label.textColor = highlighted ? color : .tertiaryLabelColor }
    }
}
