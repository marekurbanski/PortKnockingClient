import AppKit

/// Updates from GitHub Releases. The same file is used in iDracPaste, PortKnocker and MacLocker.
///
/// - Automatic check (can be turned off): shortly after the app starts, then every hour. A new version is
///   shown with its release notes, in a window that doesn't take the keyboard focus.
/// - Until you choose something there, the menu bar icon and "Updates" in the menu blink red. "Later" is
///   quiet for a day, "Don't Notify Me About This Version" for good.
/// - Check Now: always answers, and shows such a version too.
/// - Update: downloads the source code of that release and runs its own install script. The app is
///   built on this Mac and signed with the same local certificate, so macOS keeps its permissions.
///   The script quits the running copy, replaces it in /Applications and starts the new one.
final class Updater: NSObject {
    struct Release: Equatable {
        let version: String     // "2.1"
        let tag: String         // "v2.1"
        let notes: String
        let page: URL
    }

    private static let api = "https://api.github.com"
    private static let site = "https://github.com"
    private static let checkEvery: TimeInterval = 3600
    private static let remindEvery: TimeInterval = 24 * 3600

    private let name: String
    private let repo: String
    private let script: String
    private let environment: [String: String]
    /// True when a window shouldn't pop up right now (e.g. iDracPaste is typing).
    var isBusy: () -> Bool = { false }

    /// The app should draw its menu bar icon again, in red when `isRed`.
    var onBlink: (() -> Void)?
    private(set) var isRed = false

    private let defaults = UserDefaults.standard
    private var latest: Release?
    private var remindedVersion: String?            // the two dates below are about this version
    private var nextWindow = Date.distantPast       // the window isn't opened by itself before
    private var quietUntil = Date.distantPast       // "Later": no blinking before
    private var blinkTimer: Timer?
    private weak var menuItem: NSMenuItem?          // "Updates" in the menu
    private var lastCheck = Date.distantPast
    private var timer: Timer?
    private var panel: NSPanel?
    private var installing = false { didSet { updateBlinking() } }

    /// - repo: "owner/name" on GitHub; script: install script inside the project;
    ///   environment: extra variables for the script (e.g. where the settings are kept).
    init(name: String, repo: String, script: String, environment: [String: String] = [:]) {
        self.name = name
        self.repo = repo
        self.script = script
        self.environment = environment
        super.init()
        defaults.register(defaults: ["updateAutoCheck": true])
    }

    // MARK: Versions

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "0"
    }
    static var currentVersion: String { info("CFBundleShortVersionString") }

    /// "v2.1" -> "2.1". nil for anything that isn't a plain version number.
    static func parseTag(_ tag: String) -> String? {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard v.range(of: #"^[0-9]{1,6}(\.[0-9]{1,6}){0,3}$"#, options: .regularExpression) != nil else { return nil }
        return v
    }

    /// Compares numbers, not text: 1.10 is newer than 1.9, and 2.0 is the same as 2.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: Settings

    private var autoCheck: Bool {
        get { defaults.bool(forKey: "updateAutoCheck") }
        set { defaults.set(newValue, forKey: "updateAutoCheck") }
    }
    private var skipped: String? {
        get { defaults.string(forKey: "updateSkippedVersion") }
        set { defaults.set(newValue, forKey: "updateSkippedVersion"); updateBlinking() }
    }

    // MARK: Start and menu

    func start() {
        reportLastUpdate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.automaticCheck() }
        let timer = Timer(timeInterval: 600, repeats: true) { [weak self] _ in self?.automaticCheck() }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Adds "Updates ▸", with "Update to …" inside when a new version is waiting.
    func addMenuItems(to menu: NSMenu) {
        let sub = NSMenu()
        sub.autoenablesItems = false
        if let latest, latest.version != skipped, !installing {
            sub.addItem(ClosureMenuItem("Update to \(latest.version)…") { [weak self] in
                self?.offer(latest, byUser: true)
            })
            sub.addItem(.separator())
        }
        sub.addItem(ClosureMenuItem("Check Now") { [weak self] in self?.checkNow() })
        sub.addItem(StickyMenuItem("Check Automatically", isOn: { [weak self] in self?.autoCheck ?? false }) { [weak self] in
            guard let self else { return }
            self.autoCheck.toggle()
            self.updateBlinking()
            self.lastCheck = .distantPast
            self.automaticCheck()
        })
        sub.addItem(.separator())
        var lines = ["Version \(Self.currentVersion) (build \(Self.info("CFBundleVersion")))"]
        if let skipped, Self.isNewer(skipped, than: Self.currentVersion) { lines.append("No notifications about \(skipped)") }
        for line in lines {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            sub.addItem(item)
        }
        let item = NSMenuItem(title: "Updates", action: nil, keyEquivalent: "")
        item.submenu = sub
        menu.addItem(item)
        menuItem = item
        paintMenuItem()
    }

    // MARK: Blinking

    /// A new version is waiting and nothing was chosen yet.
    private var needsAttention: Bool {
        guard autoCheck, !installing, let latest else { return false }
        return latest.version != skipped && Date() >= quietUntil
    }

    private func updateBlinking() {
        guard needsAttention != (blinkTimer != nil) else { return }
        if needsAttention {
            // .common: it blinks in an open menu too.
            let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.blink() }
            RunLoop.main.add(timer, forMode: .common)
            blinkTimer = timer
            blink()
        } else {
            blinkTimer?.invalidate()
            blinkTimer = nil
            isRed = false
            paintMenuItem()
            onBlink?()
        }
    }

    private func blink() {
        // Steady red when "Reduce motion" is on in System Settings.
        let red = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isRed
        guard red != isRed else { return }
        isRed = red
        paintMenuItem()
        onBlink?()
    }

    /// A menu bar symbol in one color. (Without a color the menu bar picks black or white by itself.)
    static func tinted(_ image: NSImage, _ color: NSColor, description: String) -> NSImage {
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        tinted.accessibilityDescription = description
        return tinted
    }

    private func paintMenuItem() {
        guard let menuItem else { return }
        menuItem.attributedTitle = !isRed ? nil : NSAttributedString(string: menuItem.title, attributes: [
            .foregroundColor: NSColor.systemRed, .font: NSFont.menuFont(ofSize: 0),
        ])
    }

    // MARK: Checking

    private enum CheckError: LocalizedError {
        case server(Int), answer
        var errorDescription: String? {
            switch self {
            case .server(403), .server(429): return "GitHub limits the number of checks. Try again in an hour."
            case .server(let code): return "GitHub answered with an error (\(code))."
            case .answer: return "GitHub's answer couldn't be read."
            }
        }
    }

    /// Quiet: errors are ignored (it tries again later), a skipped version isn't shown.
    private func automaticCheck() {
        guard autoCheck, !installing else { return }
        // A bit less than an hour, so the timer's inaccuracy doesn't make it wait for one more tick.
        guard Date().timeIntervalSince(lastCheck) >= Self.checkEvery - 120 else { return }
        fetchLatest { [weak self] result in
            guard let self, case .success(let release) = result else { return }
            self.lastCheck = Date()
            guard let release, release.version != self.skipped, Date() >= self.nextWindow else { return }
            self.offerWhenFree(release)
        }
    }

    private var offered: Release?       // the version in the window, nil when it shows something else

    private func offerWhenFree(_ release: Release) {
        // A window about this or an older version may still be open; other messages aren't replaced.
        let open = panel?.isVisible == true
        guard !installing, autoCheck, release == latest, release.version != skipped, Date() >= nextWindow,
              !open || offered != nil else { return }
        if isBusy() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.offerWhenFree(release) }
        } else {
            offer(release, byUser: false)
        }
    }

    /// From the menu: always says something, and shows a skipped version too.
    func checkNow() {
        if installing { panel?.orderFrontRegardless(); return }
        fetchLatest { [weak self] result in
            guard let self, !self.installing else { return }
            switch result {
            case .success(let release?):
                self.lastCheck = Date()
                self.offer(release, byUser: true)
            case .success(nil):
                self.lastCheck = Date()
                self.show("\(self.name) is up to date", "Version \(Self.currentVersion) is the newest one.",
                          buttons: [("OK", {})], byUser: true)
            case .failure(let error):
                self.show("Couldn't check for updates", error.localizedDescription,
                          buttons: [("OK", {})], byUser: true)
            }
        }
    }

    /// The newest release, or nil when this version is the newest. Calls back on the main thread.
    private func fetchLatest(_ done: @escaping (Result<Release?, Error>) -> Void) {
        var request = URLRequest(url: URL(string: "\(Self.api)/repos/\(repo)/releases/latest")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let result = Result<Release?, Error> {
                if let error { throw error }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { return nil }       // no releases yet
                guard code == 200 else { throw CheckError.server(code) }
                guard let data, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String, let version = Self.parseTag(tag),
                      let repo = self?.repo, let page = URL(string: "\(Self.site)/\(repo)/releases/tag/\(tag)")
                else { throw CheckError.answer }
                guard Self.isNewer(version, than: Self.currentVersion) else { return nil }
                return Release(version: version, tag: tag, notes: json["body"] as? String ?? "", page: page)
            }
            DispatchQueue.main.async {
                if let self, case .success(let release) = result {
                    self.latest = release
                    if let release, release.version != self.remindedVersion {
                        self.remindedVersion = release.version
                        self.nextWindow = .distantPast
                        self.quietUntil = .distantPast
                    }
                    self.updateBlinking()
                }
                done(result)
            }
        }.resume()
    }

    private func offer(_ release: Release, byUser: Bool) {
        nextWindow = Date().addingTimeInterval(Self.remindEvery)
        show("\(name) \(release.version) is available",
             "You have version \(Self.currentVersion). The update is downloaded from GitHub and built on this "
             + "Mac, then \(name) restarts. Your settings stay.",
             notes: release.notes,
             buttons: [
                ("Update", { [weak self] in self?.install(release) }),
                ("Later", { [weak self] in
                    guard let self else { return }
                    self.quietUntil = Date().addingTimeInterval(Self.remindEvery)
                    self.nextWindow = self.quietUntil
                    self.updateBlinking()
                }),
                ("Don't Notify Me About This Version", { [weak self] in self?.skipped = release.version }),
             ], byUser: byUser)
        offered = release
    }

    // MARK: Installing

    private var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(name)-update.log")
    }

    private struct InstallError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private func install(_ release: Release) {
        guard !installing else { return }
        installing = true
        skipped = nil
        progress(release, "Downloading…")
        let source = URL(string: "\(Self.site)/\(repo)/archive/refs/tags/\(release.tag).tar.gz")!
        URLSession.shared.downloadTask(with: source) { [weak self] file, response, error in
            guard let self else { return }
            do {
                if let error { throw error }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let file, code == 200 else { throw CheckError.server(code) }
                let folder = try self.unpack(file, release)
                DispatchQueue.main.async {
                    self.progress(release, "Building and installing… \(self.name) will restart by itself.")
                    self.runInstaller(folder, release)
                }
            } catch {
                DispatchQueue.main.async { self.failed(release.page, error.localizedDescription) }
            }
        }.resume()
    }

    /// Unpacks the source code into a new temporary folder and checks that it is the right version.
    private func unpack(_ archive: URL, _ release: Release) throws -> URL {
        guard run("/usr/bin/xcode-select", ["-p"]) == 0 else {
            throw InstallError("The Xcode Command Line Tools are needed to build the app. "
                               + "Install them in Terminal with: xcode-select --install")
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            guard run("/usr/bin/tar", ["-xzf", archive.path, "-C", folder.path, "--strip-components", "1"]) == 0 else {
                throw InstallError("The downloaded file couldn't be unpacked.")
            }
            let version = (try? String(contentsOf: folder.appendingPathComponent("VERSION"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard version == release.version,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(script).path) else {
                throw InstallError("The downloaded files don't look like \(name) \(release.version).")
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    private func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func runInstaller(_ folder: URL, _ release: Release) {
        // The script quits this app halfway, so everything after that is done by this small wrapper:
        // if the installation failed and the app isn't running any more, start the old copy again.
        let wrapper = """
        /bin/bash "$1"; code=$?
        if [ $code -ne 0 ] && ! /usr/bin/pgrep -a -x "$2" >/dev/null; then /usr/bin/open "$3"; fi
        /bin/rm -rf "$4"
        exit $code
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", wrapper, "update", folder.appendingPathComponent(script).path,
                       Bundle.main.executableURL?.lastPathComponent ?? name, Bundle.main.bundlePath, folder.path]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        var env = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        do {
            // A file, not a pipe: the script keeps writing after this app quits.
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("\(name) \(Self.currentVersion) -> \(release.version)\n".utf8).write(to: logURL)
            let log = try FileHandle(forWritingTo: logURL)
            log.seekToEndOfFile()
            p.standardOutput = log
            p.standardError = log
            p.terminationHandler = { [weak self] p in
                // Normally the script quits this app before it ends. Still here: something went wrong,
                // or the new copy is installed and only the restart is missing.
                DispatchQueue.main.async {
                    if p.terminationStatus == 0 { self?.relaunch(); return }
                    self?.defaults.removeObject(forKey: "updateInstalling")
                    self?.failed(release.page, "The installer stopped with an error (\(p.terminationStatus)).", log: true)
                }
            }
            defaults.set(release.version, forKey: "updateInstalling")   // read after the restart
            defaults.synchronize()
            try p.run()
        } catch {
            defaults.removeObject(forKey: "updateInstalling")
            try? FileManager.default.removeItem(at: folder)
            failed(release.page, error.localizedDescription)
        }
    }

    private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    /// After a restart: says whether the update worked.
    private func reportLastUpdate() {
        guard let version = defaults.string(forKey: "updateInstalling") else { return }
        defaults.removeObject(forKey: "updateInstalling")
        if Self.isNewer(version, than: Self.currentVersion) {
            failed(URL(string: "\(Self.site)/\(repo)/releases")!,
                   "\(name) is still version \(Self.currentVersion).", log: true)
        } else {
            show("\(name) was updated", "You have version \(Self.currentVersion) now.", buttons: [("OK", {})], byUser: false)
        }
    }

    private func failed(_ page: URL, _ text: String, log: Bool = false) {
        installing = false
        var buttons: [(String, () -> Void)] = [("OK", {}), ("Open GitHub", { NSWorkspace.shared.open(page) })]
        if log { buttons.append(("Show Log", { [logURL] in NSWorkspace.shared.open(logURL) })) }
        show("The update didn't work", text, buttons: buttons, byUser: false)
    }

    // MARK: Window

    private static let width: CGFloat = 430

    private func progress(_ release: Release, _ text: String) {
        show("Updating to \(name) \(release.version)", text, buttons: [], byUser: false)
    }

    /// Release notes are Markdown: shown as plain text, with every point as one paragraph.
    static func plainText(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        for (pattern, replacement) in [
            (#"(?m)^#+ +|\*\*|`"#, ""),                    // headings, bold, code
            (#"\*(\w[^*\n]*(\n[^*\n]+)?)\*"#, "$1"),     // italics
            (#"(?<=\S)\n +(?=[^\s\-*])"#, " "),           // a point continued in the next line
            (#"(?m)^[-*] +"#, "• "),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// byUser = false: the window appears without taking the focus, so it never catches keys you type
    /// in another app. No buttons = something is in progress.
    private func show(_ title: String, _ text: String, notes: String = "",
                      buttons: [(String, () -> Void)], byUser: Bool) {
        offered = nil
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                                          backing: .buffered, defer: true)
        self.panel = panel
        panel.title = "\(name) Update"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace]

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 14)
        let body = NSTextField(wrappingLabelWithString: text)
        body.isSelectable = false
        body.preferredMaxLayoutWidth = Self.width
        let column = NSStackView(views: [heading, body])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8

        let trimmed = Self.plainText(notes)
        if !trimmed.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.borderType = .bezelBorder
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
            if let view = scroll.documentView as? NSTextView {
                view.isEditable = false
                view.font = .systemFont(ofSize: 11)
                view.textContainerInset = NSSize(width: 4, height: 6)
                view.string = trimmed
            }
            column.addArrangedSubview(scroll)
        }
        if buttons.isEmpty {
            let bar = NSProgressIndicator()
            bar.isIndeterminate = true
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            bar.startAnimation(nil)
            column.addArrangedSubview(bar)
        } else {
            let row = NSStackView()
            row.spacing = 8
            for (i, (label, action)) in buttons.enumerated() {
                let button = ClosureButton(label) { [weak panel] in
                    panel?.orderOut(nil)
                    action()
                }
                if i == 0 && byUser { button.keyEquivalent = "\r" }
                row.insertArrangedSubview(button, at: 0)    // the main button is on the right
            }
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            row.insertArrangedSubview(spacer, at: 0)
            column.addArrangedSubview(row)
            column.setCustomSpacing(14, after: column.arrangedSubviews[column.arrangedSubviews.count - 2])
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }

        let stack = NSStackView(views: [icon, column])
        stack.alignment = .top
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        column.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        column.bottomAnchor.constraint(lessThanOrEqualTo: stack.bottomAnchor, constant: -18).isActive = true
        panel.contentView = stack
        let wasVisible = panel.isVisible
        panel.setContentSize(stack.fittingSize)
        if !wasVisible { panel.center() }
        if byUser {
            if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            panel.makeKeyAndOrderFront(nil)
        }
        panel.orderFrontRegardless()
    }
}

/// NSButton that runs a closure.
private final class ClosureButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(_ title: String, handler: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler() }
}
