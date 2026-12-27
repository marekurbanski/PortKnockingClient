import Foundation

/// Keeps one connection alive: pings its "host to check" and, when the host stops answering (VPN dropped,
/// other Wi-Fi or internet provider), knocks again and connects the VPN again. Keepers has one of these for
/// every connection you started.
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
        case elsewhere(vpn: String)     // the host's address goes through another VPN, so this one can't be checked
        case conflict(vpn: String)      // a VPN connected in the meantime uses the same addresses
    }

    /// What it does in the outside world (replaced in tests).
    struct Actions {
        var ping: (String) -> Bool = Keeper.ping
        var vpnConnected: (String) -> Bool = { VPN.isConnected($0) }
        /// The other VPN that packets to this host go through, nil = none.
        var otherVPN: (_ host: String, _ vpn: String) -> String? = { VPN.carrying($0, otherThan: $1) }
        var disconnectVPN: (String) -> Void = VPN.disconnect
        var prepare: (Connection) throws -> Void = { try Routing.prepare($0, ask: false) }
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

    let connection: Connection
    private(set) var state = State.checking { didSet { if state != oldValue { onChange?() } } }
    /// True when the host answers, but not through the VPN (only with `directOK`).
    private(set) var isDirect = false { didSet { if isDirect != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    /// After every try to reconnect: nil = it worked.
    var onReconnect: ((Connection, Error?) -> Void)?
    /// True while something else is being connected: no reconnecting at the same time.
    var isBlocked: () -> Bool = { false }

    private let actions: Actions
    private let minimumPause: TimeInterval      // between two tries to reconnect
    private let queue: DispatchQueue            // for knocking and connecting
    private let token = Token()
    private var next: DispatchWorkItem?
    private var working = false
    private var everAnswered = false
    private var failingSince: Date?
    private var attempts = 0
    private var beforeReconnect = State.checking
    private var nextAttempt = Date.distantPast
    private var online: Bool
    private var activity: NSObjectProtocol?
    private static let retryPing: TimeInterval = 5
    private static let firstAnswer: TimeInterval = 15       // routes and DNS need a moment after connecting
    private static let conflictPause: TimeInterval = 30     // nothing is sent then, so no need to wait longer

    init(_ conn: Connection, actions: Actions, minimumPause: TimeInterval, queue: DispatchQueue, online: Bool) {
        connection = conn
        self.actions = actions
        self.minimumPause = minimumPause
        self.queue = queue
        self.online = online
    }

    // MARK: Start and stop

    func start() {
        let every = connection.pingEvery ?? 10
        // Without this macOS slows down timers of an app that has no windows (App Nap). The Mac can still sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Keeping a connection alive")
        Log.write("\(connection.name): checking every \(every) s"
                  + (connection.reconnectAfter.map { ", reconnecting after \($0) s without an answer" } ?? ""))
        schedule(min(TimeInterval(every), 2))
    }

    /// For good. The VPN isn't disconnected.
    func stop() {
        Log.write("\(connection.name): checking stopped")
        token.stop()
        next?.cancel()
        next = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func schedule(_ seconds: TimeInterval) {
        next?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Wi-Fi, cable or router changed: check now instead of waiting for the next ping.
    func networkChanged(online: Bool, changed: Bool) {
        self.online = online
        guard changed else { return }
        Log.write("\(connection.name): network changed" + (online ? "" : " - offline"))
        attempts = 0
        nextAttempt = min(nextAttempt, Date().addingTimeInterval(minimumPause))
        if !working { schedule(1) }
    }

    // MARK: Checking

    private func check() {
        guard !working, !token.isStopped, let host = connection.checkHost else { return }
        working = true
        let conn = connection, token = self.token, actions = self.actions
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Without the VPN another device could answer on the same local address, so that counts
            // only when the connection allows it.
            let vpnUp = conn.vpn.map(actions.vpnConnected) ?? true
            // An answer, or no answer, that came through another VPN says nothing about this one.
            let other = vpnUp ? conn.vpn.flatMap { actions.otherVPN(host, $0) } : nil
            // Two tries: a single lost packet isn't an outage.
            let alive = other == nil && (vpnUp || conn.directOK) && (actions.ping(host) || actions.ping(host))
            DispatchQueue.main.async {
                guard let self, !token.isStopped else { return }
                self.working = false
                self.checked(conn, alive: alive, vpnUp: vpnUp, other: other)
            }
        }
    }

    private func checked(_ conn: Connection, alive: Bool, vpnUp: Bool, other: String?) {
        let every = TimeInterval(conn.pingEvery ?? 10)
        let now = Date()
        isDirect = alive && !vpnUp
        if let other {
            if state != .elsewhere(vpn: other) {
                Log.write("\(conn.name): \(conn.checkHost ?? "") goes through the VPN \(other), so it can't be checked")
            }
            failingSince = nil
            state = .elsewhere(vpn: other)
            return schedule(every)
        }
        if alive {
            if failingSince != nil || state != .alive { Log.write("\(conn.name): \(conn.checkHost ?? "") answers") }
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
        } else if case .conflict = state {
            // Until the next try: keep telling why it isn't connected.
        } else {
            state = .failing(since: since)
        }
        schedule(min(every, Self.retryPing))
    }

    // MARK: Reconnecting

    private func reconnect(_ conn: Connection) {
        working = true
        if case .conflict = state {} else { Log.write("\(conn.name): reconnecting") }
        beforeReconnect = state
        state = .reconnecting
        let token = self.token, actions = self.actions
        queue.async { [weak self] in
            let result = Result<Void, Error> {
                // The old VPN goes first: its packets from the new address, sent before the knock, could
                // get that address blocked by the router. It would also carry the knock itself.
                if token.isStopped { return }
                if let vpn = conn.vpn { actions.disconnectVPN(vpn) }
                if token.isStopped { return }
                try actions.prepare(conn)       // another VPN may use the same addresses by now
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
        if case .failure(let error as Routing.Conflict) = result {
            nextAttempt = Date().addingTimeInterval(Self.conflictPause)
            let known = beforeReconnect == .conflict(vpn: error.vpn)
            state = .conflict(vpn: error.vpn)
            if !known {
                Log.write("\(conn.name): not reconnected, the VPN \(error.vpn) uses the same addresses")
                onReconnect?(conn, error)
            }
            return schedule(Self.retryPing)
        }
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
