import Foundation
import Network

/// Keeps the last connection you started alive: pings its "host to check" and, when the host stops
/// answering (VPN dropped, other Wi-Fi or internet provider), knocks again and connects the VPN again.
///
/// Used on the main thread only; pings, knocks and VPN calls run in the background.
final class Keeper {
    enum State: Equatable {
        case checking                   // no answer yet since the start
        case alive
        case failing(since: Date)
        case reconnecting
        case waitingForNetwork
        case neverAnswered              // probably a wrong address: a working VPN isn't touched
    }

    /// What it does in the outside world (replaced in tests).
    struct Actions {
        var ping: (String) -> Bool = Keeper.ping
        var vpnConnected: (String) -> Bool = VPN.isConnected
        var disconnectVPN: (String) -> Void = VPN.disconnect
        var knock: (Connection) throws -> Void = { try Knocker.knock($0) }
        var connectVPN: (String) throws -> Void = { try VPN.connect($0) }
    }

    /// Lets background work notice that the connection was stopped in the meantime.
    private final class Token {
        private let lock = NSLock()
        private var stopped = false
        var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func stop() { lock.lock(); stopped = true; lock.unlock() }
    }

    private(set) var connection: Connection?
    private(set) var state = State.checking { didSet { if state != oldValue { onChange?() } } }
    /// True when the host answers, but not through the VPN (only with `directOK`).
    private(set) var isDirect = false { didSet { if isDirect != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    /// Another Wi-Fi, cable or router; called also when nothing is kept.
    var onNetworkChange: (() -> Void)?
    /// After every try to reconnect: nil = it worked.
    var onReconnect: ((Connection, Error?) -> Void)?
    /// True while the user knocks on something by hand: no reconnecting at the same time.
    var isBlocked: () -> Bool = { false }
    var isReconnecting: Bool { connection != nil && state == .reconnecting }

    private let actions: Actions
    private let minimumPause: TimeInterval      // between two tries to reconnect
    private var token = Token()
    private var next: DispatchWorkItem?
    private var working = false
    private var everAnswered = false
    private var failingSince: Date?
    private var attempts = 0
    private var nextAttempt = Date.distantPast
    private var online = true
    private var link = ""
    private var activity: NSObjectProtocol?
    private let network = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])     // without VPNs
    private static let retryPing: TimeInterval = 5
    private static let firstAnswer: TimeInterval = 15       // routes and DNS need a moment after connecting

    init(actions: Actions = Actions(), minimumPause: TimeInterval = 10) {
        self.actions = actions
        self.minimumPause = minimumPause
        network.pathUpdateHandler = { [weak self] path in 
            // macOS also reports changes that don't matter here, so compare what does.
            let link = "\(path.status) \(path.availableInterfaces.map(\.name)) \(path.gateways)"
            self?.networkChanged(path.status == .satisfied, link)
        }
        network.start(queue: .main)
    }

    // MARK: Start and stop

    /// Starts watching this connection instead of the previous one. Without "ping every" it only stops.
    func start(_ conn: Connection) {
        stop()
        guard let every = conn.pingEvery, conn.checkHost != nil else { return }
        connection = conn
        everAnswered = false
        isDirect = false
        failingSince = nil
        attempts = 0
        nextAttempt = .distantPast
        state = .checking
        // Without this macOS slows down timers of an app that has no windows (App Nap). The Mac can still sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Keeping a connection alive")
        Log.write("\(conn.name): checking every \(every) s"
                  + (conn.reconnectAfter.map { ", reconnecting after \($0) s without an answer" } ?? ""))
        onChange?()
        schedule(min(TimeInterval(every), 2))
    }

    /// Stops watching. The VPN isn't disconnected.
    func stop() {
        guard let conn = connection else { return }
        Log.write("\(conn.name): checking stopped")
        token.stop()
        token = Token()
        next?.cancel()
        next = nil
        working = false
        connection = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        onChange?()
    }

    private func schedule(_ seconds: TimeInterval) {
        next?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Wi-Fi, cable or router changed: check now instead of waiting for the next ping.
    private func networkChanged(_ online: Bool, _ link: String) {
        self.online = online
        guard link != self.link else { return }
        self.link = link
        onNetworkChange?()
        guard let connection else { return }
        Log.write("\(connection.name): network changed" + (online ? "" : " - offline"))
        attempts = 0
        nextAttempt = min(nextAttempt, Date().addingTimeInterval(minimumPause))
        if !working { schedule(1) }
    }

    // MARK: Checking

    private func check() {
        guard let conn = connection, let host = conn.checkHost, !working else { return }
        working = true
        let token = self.token, actions = self.actions
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Without the VPN another device could answer on the same local address, so that counts
            // only when the connection allows it.
            let vpnUp = conn.vpn.map(actions.vpnConnected) ?? true
            // Two tries: a single lost packet isn't an outage.
            let alive = (vpnUp || conn.directOK) && (actions.ping(host) || actions.ping(host))
            DispatchQueue.main.async {
                guard let self, !token.isStopped else { return }
                self.working = false
                self.checked(conn, alive: alive, vpnUp: vpnUp)
            }
        }
    }

    private func checked(_ conn: Connection, alive: Bool, vpnUp: Bool) {
        let every = TimeInterval(conn.pingEvery ?? 10)
        let now = Date()
        isDirect = alive && !vpnUp
        if alive {
            if failingSince != nil || !everAnswered { Log.write("\(conn.name): \(conn.checkHost ?? "") answers") }
            everAnswered = true
            failingSince = nil
            attempts = 0
            state = .alive
            return schedule(every)
        }

        let since = failingSince ?? now
        if failingSince == nil {
            Log.write("\(conn.name): " + (vpnUp ? "\(conn.checkHost ?? "") doesn't answer" : "the VPN is disconnected"))
        }
        failingSince = since
        if vpnUp && !everAnswered {
            let late = now.timeIntervalSince(since) >= Self.firstAnswer
            state = late ? .neverAnswered : .checking
            return schedule(late ? every : min(every, Self.retryPing))
        }
        if !online {
            state = .waitingForNetwork
        } else if let limit = conn.reconnectAfter, now.timeIntervalSince(since) >= TimeInterval(limit), now >= nextAttempt, !isBlocked() {
            return reconnect(conn)
        } else {
            state = .failing(since: since)
        }
        schedule(min(every, Self.retryPing))
    }

    // MARK: Reconnecting

    private func reconnect(_ conn: Connection) {
        working = true
        state = .reconnecting
        Log.write("\(conn.name): reconnecting")
        let token = self.token, actions = self.actions
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result<Void, Error> {
                // The old VPN goes first: its packets from the new address, sent before the knock, could
                // get that address blocked by the router. It would also carry the knock itself.
                if let vpn = conn.vpn { actions.disconnectVPN(vpn) }
                if token.isStopped { return }
                try actions.knock(conn)
                guard let vpn = conn.vpn else { return }
                Thread.sleep(forTimeInterval: Double(conn.vpnDelayMs) / 1000)
                if token.isStopped { return }
                try actions.connectVPN(vpn)
                if token.isStopped { actions.disconnectVPN(vpn) }     // "Disconnect" was chosen meanwhile
            }
            DispatchQueue.main.async {
                guard let self, !token.isStopped else { return }
                self.working = false
                self.reconnected(conn, result)
            }
        }
    }

    private func reconnected(_ conn: Connection, _ result: Result<Void, Error>) {
        // Every try without an answer from the host doubles the pause, up to 5 minutes.
        let pause = min(300, max(minimumPause, TimeInterval(conn.reconnectAfter ?? 0)) * pow(2, Double(min(attempts, 6))))
        attempts += 1
        nextAttempt = Date().addingTimeInterval(pause)
        switch result {
        case .success:
            Log.write("\(conn.name): " + (conn.vpn == nil ? "knocked again" : "VPN connected again"))
            failingSince = nil
            state = .checking
            onReconnect?(conn, nil)
        case .failure(let error):
            Log.write("\(conn.name): didn't reconnect: \(error.localizedDescription) Next try in \(Int(pause)) s.")
            state = .failing(since: failingSince ?? Date())
            onReconnect?(conn, error)
        }
        schedule(2)
    }

    // MARK: Ping

    /// One ping. Blocking - up to 3 seconds.
    static func ping(_ host: String) -> Bool {
        let v6 = host.contains(":")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: v6 ? "/sbin/ping6" : "/sbin/ping")
        p.arguments = v6 ? ["-c", "1", "-q", host] : ["-c", "1", "-t", "3", "-q", host]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { if p.isRunning { p.terminate() } }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

/// Short event log: when a connection stopped answering and when it was connected again.
/// Never contains the knock sequence. ~/Library/Logs/PortKnocker.log
enum Log {
    static var url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PortKnocker.log")
    private static let queue = DispatchQueue(label: "portknocker.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ message: String) {
        let time = Date()
        queue.async {
            let line = Data("\(formatter.string(from: time))  \(message.replacingOccurrences(of: "\n", with: " "))\n".utf8)
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                let old = url.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(line)
                try? handle.close()
            } else {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? line.write(to: url)
            }
        }
    }
}
