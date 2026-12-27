import Foundation

/// How the host to check of a connection can be reached right now.
enum Reach: Equatable {
    case no
    case vpn        // through the connected VPN
    case direct     // without the VPN, e.g. in the office
}

/// Connections with "mark as working without the VPN" that nobody clicked: pings their hosts and tells
/// which ones answer. Only looks - never knocks and never connects a VPN. (The connections you clicked are
/// looked after by Keepers.) Main thread only; pings run in the background.
final class Watcher {
    private final class Entry {
        let conn: Connection
        var reach = Reach.no
        var checked = false     // false until the first answer or timeout
        var next: DispatchWorkItem?
        var working = false
        var again = false       // asked to check while checking
        var removed = false
        init(_ conn: Connection) { self.conn = conn }
    }

    var onChange: (() -> Void)?
    private var entries: [String: Entry] = [:]      // by file name
    private var activity: NSObjectProtocol?
    private let ping: (String) -> Bool
    private let vpnConnected: (String) -> Bool
    private let idlePause: TimeInterval             // between pings of a host that doesn't answer

    init(ping: @escaping (String) -> Bool = Keeper.ping, vpnConnected: @escaping (String) -> Bool = { VPN.isConnected($0) },
         idlePause: TimeInterval = 30) {
        self.ping = ping
        self.vpnConnected = vpnConnected
        self.idlePause = idlePause
    }

    /// The connections to watch from now on. The ones that didn't change keep their state.
    func watch(_ list: [Connection]) {
        var wanted: [String: Connection] = [:]
        for conn in list where conn.directOK && conn.vpn != nil && conn.checkHost != nil && conn.pingEvery != nil {
            if let file = conn.fileURL?.lastPathComponent { wanted[file] = conn }
        }
        var changed = false
        for (file, entry) in entries {
            if let conn = wanted[file], conn.checkHost == entry.conn.checkHost, conn.pingEvery == entry.conn.pingEvery,
               conn.vpn == entry.conn.vpn { continue }
            entry.removed = true
            entry.next?.cancel()
            entries[file] = nil
            changed = true
        }
        for (file, conn) in wanted where entries[file] == nil {
            let entry = Entry(conn)
            entries[file] = entry
            check(entry)
        }
        if entries.isEmpty, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        } else if !entries.isEmpty, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Checking connections")
        }
        if changed { onChange?() }
    }

    /// The network changed: check everything now.
    func checkNow() {
        for entry in entries.values {
            if entry.working { entry.again = true } else { check(entry) }
        }
    }

    func reach(_ conn: Connection) -> Reach {
        conn.fileURL.flatMap { entries[$0.lastPathComponent]?.reach } ?? .no
    }

    /// Checked, and its host doesn't answer.
    func isDown(_ conn: Connection) -> Bool {
        conn.fileURL.flatMap { entries[$0.lastPathComponent] }.map { $0.checked && $0.reach == .no } ?? false
    }

    /// The first connection that works, for the menu bar icon.
    var working: (conn: Connection, reach: Reach)? {
        entries.values.filter { $0.reach != .no }.min { $0.conn.name < $1.conn.name }.map { ($0.conn, $0.reach) }
    }

    private func check(_ entry: Entry) {
        guard let host = entry.conn.checkHost, let vpn = entry.conn.vpn else { return }
        entry.next?.cancel()
        entry.working = true
        let ping = self.ping, vpnConnected = self.vpnConnected, worked = entry.reach != .no
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Two tries when it worked before: a single lost packet isn't an outage.
            let answers = ping(host) || (worked && ping(host))
            let reach: Reach = !answers ? .no : vpnConnected(vpn) ? .vpn : .direct
            DispatchQueue.main.async {
                guard let self, !entry.removed else { return }
                entry.working = false
                if entry.reach != reach || !entry.checked {
                    entry.reach = reach
                    entry.checked = true
                    self.onChange?()
                }
                let every = TimeInterval(entry.conn.pingEvery ?? 10)
                let file = entry.conn.fileURL?.lastPathComponent ?? ""
                let work = DispatchWorkItem { [weak self] in
                    if let self, let entry = self.entries[file] { self.check(entry) }
                }
                entry.next = work
                let pause = entry.again ? 0 : reach == .no ? max(every, self.idlePause) : every
                entry.again = false
                DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: work)
            }
        }
    }
}
