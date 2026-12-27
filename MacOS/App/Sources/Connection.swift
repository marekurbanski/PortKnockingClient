import Foundation

/// One UDP packet of a knock sequence.
struct Knock: Equatable {
    var host: String?      // nil = use the connection's host
    var port: UInt16
    var text: String       // payload, e.g. a single letter
}

/// A saved connection (one .knock file).
///
/// File format (shared with the Windows and Bash clients):
///
///     name  = Office router
///     host  = 203.0.113.10
///     delay = 500
///     # port,text - one UDP packet per line, sent in this order
///     41234,K
///     52011,n
///
/// Optional: `vpn = <name>` connects that VPN from System Settings after the knock, `vpn_delay` ms later
/// (default 1000). `check_host = <IP>` with `ping_every = <seconds>` pings that host to keep the connection
/// alive, and `reconnect_after = <seconds>` knocks and connects again when it stops answering.
/// `direct_ok = yes`: an answer without the VPN is fine too (e.g. in the office).
/// `routing = all` sends all traffic through the VPN, `routing = list` only the addresses from the `route` lines
/// (one per line: a.b.c.d, a.b.c.d/e or a.b.c.d-e.f.g.h).
/// Only the macOS app uses these settings; the other clients accept them.
///
/// The older Bash format `host,port,text` (one packet per line) is accepted as well.
struct Connection {
    var name: String
    var host: String
    var delayMs: Int = 500
    var vpn: String?            // nil = only knock
    var vpnDelayMs: Int = Connection.defaultVPNDelayMs
    var routing: Routing.Mode?  // nil = as set in System Settings
    var routes: [String] = []   // as typed; kept also when `routing` isn't .list
    var checkHost: String?      // answers pings when the connection works, e.g. the router's LAN address
    var pingEvery: Int?         // seconds, nil = don't ping
    var reconnectAfter: Int?    // seconds without an answer, nil = don't reconnect
    var directOK = false        // works also when the host answers without the VPN
    var knocks: [Knock] = []
    var fileURL: URL?

    static let fileExtension = "knock"
    static let defaultVPNDelayMs = 1000
    static let pingEveryRange = 1...3600
    static let reconnectAfterRange = 5...3600

    /// Host name or IP address: it goes to `ping`, so no spaces and no leading "-".
    static func isValidHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 253 && !host.hasPrefix("-")
            && host.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-:_%".unicodeScalars.contains($0) }
    }

    // MARK: Parsing

    struct ParseError: LocalizedError {
        let line: Int
        let message: String
        var errorDescription: String? { "Line \(line): \(message)" }
    }

    static func parse(_ text: String, defaultName: String) throws -> Connection {
        var conn = Connection(name: defaultName, host: "")
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let lineNo = index + 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

            if let eq = line.firstIndex(of: "="), !line[..<eq].contains(",") {
                let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "name": conn.name = value
                case "host": conn.host = value
                case "delay":
                    guard let ms = Int(value), (0...60_000).contains(ms) else {
                        throw ParseError(line: lineNo, message: "delay must be 0-60000 (milliseconds)")
                    }
                    conn.delayMs = ms
                case "vpn": conn.vpn = value.isEmpty ? nil : value
                case "vpn_delay":
                    guard let ms = Int(value), (0...60_000).contains(ms) else {
                        throw ParseError(line: lineNo, message: "vpn_delay must be 0-60000 (milliseconds)")
                    }
                    conn.vpnDelayMs = ms
                case "routing":
                    guard value.isEmpty || Routing.Mode(rawValue: value.lowercased()) != nil else {
                        throw ParseError(line: lineNo, message: "routing must be all or list")
                    }
                    conn.routing = Routing.Mode(rawValue: value.lowercased())
                case "route":
                    do { _ = try AddressRange(value) } catch {
                        throw ParseError(line: lineNo, message: error.localizedDescription)
                    }
                    conn.routes.append(value)
                case "check_host":
                    guard value.isEmpty || isValidHost(value) else {
                        throw ParseError(line: lineNo, message: "'\(value)' is not an IP address or host name")
                    }
                    conn.checkHost = value.isEmpty ? nil : value
                case "direct_ok":
                    switch value.lowercased() {
                    case "yes", "true", "1": conn.directOK = true
                    case "no", "false", "0": conn.directOK = false
                    default: throw ParseError(line: lineNo, message: "direct_ok must be yes or no")
                    }
                case "ping_every": conn.pingEvery = try seconds(value, pingEveryRange, key, lineNo)
                case "reconnect_after": conn.reconnectAfter = try seconds(value, reconnectAfterRange, key, lineNo)
                default:
                    throw ParseError(line: lineNo, message: "unknown setting '\(key)'")
                }
                continue
            }

            let parts = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false)
                .map { String($0) }
            let knock: Knock
            switch parts.count {
            case 2:   // port,text
                knock = Knock(host: nil, port: try port(parts[0], lineNo), text: parts[1])
            case 3:   // host,port,text (older Bash format)
                let host = parts[0].trimmingCharacters(in: .whitespaces)
                knock = Knock(host: host.isEmpty ? nil : host, port: try port(parts[1], lineNo), text: parts[2])
            default:
                throw ParseError(line: lineNo, message: "expected 'port,text' (e.g. 41234,K)")
            }
            if knock.text.isEmpty {
                throw ParseError(line: lineNo, message: "text to send is empty")
            }
            conn.knocks.append(knock)
        }
        if conn.knocks.isEmpty {
            throw ParseError(line: 0, message: "no knocks - add at least one 'port,text' line")
        }
        if conn.routing == .list, conn.routes.isEmpty {
            throw ParseError(line: 0, message: "routing = list needs at least one 'route = <address>' line")
        }
        if conn.host.isEmpty, conn.knocks.contains(where: { $0.host == nil }) {
            throw ParseError(line: 0, message: "no host - add 'host = <router address>'")
        }
        if conn.host.isEmpty { conn.host = conn.knocks[0].host ?? "" }
        return conn
    }

    private static func seconds(_ s: String, _ range: ClosedRange<Int>, _ key: String, _ line: Int) throws -> Int {
        guard let n = Int(s), range.contains(n) else {
            throw ParseError(line: line, message: "\(key) must be \(range.lowerBound)-\(range.upperBound) (seconds)")
        }
        return n
    }

    private static func port(_ s: String, _ line: Int) throws -> UInt16 {
        guard let p = UInt16(s.trimmingCharacters(in: .whitespaces)), p > 0 else {
            throw ParseError(line: line, message: "'\(s)' is not a port number (1-65535)")
        }
        return p
    }

    // MARK: Saving

    /// Knock lines as shown in the editor (`port,text`, or `host,port,text` for a different host).
    var sequenceText: String {
        knocks.map { k in
            if let h = k.host, h != host { return "\(h),\(k.port),\(k.text)" }
            return "\(k.port),\(k.text)"
        }.joined(separator: "\n")
    }

    private var vpnText: String {
        guard let vpn else { return "" }
        return "# VPN from System Settings, connected vpn_delay ms after the knock\nvpn   = \(vpn)\nvpn_delay = \(vpnDelayMs)\n"
            + routingText
    }

    private var routingText: String {
        if routing == nil && routes.isEmpty { return "" }
        return "# Traffic through the VPN: all, or list = only the route lines\n"
            + (routing.map { "routing = \($0.rawValue)\n" } ?? "") + routes.map { "route = \($0)\n" }.joined()
    }

    private var checkText: String {
        guard let checkHost else { return "" }
        var lines = ["# Keeping the connection alive (seconds)", "check_host = \(checkHost)"]
        if let pingEvery {
            lines.append("ping_every = \(pingEvery)")
            if let reconnectAfter { lines.append("reconnect_after = \(reconnectAfter)") }
            if directOK { lines.append("direct_ok = yes") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    var fileText: String {
        """
        # PortKnocker connection
        name  = \(name)
        host  = \(host)
        delay = \(delayMs)
        \(vpnText)\(checkText)# port,text - one UDP packet per line, sent in this order
        \(sequenceText)

        """
    }

}

/// The folder with the .knock files: the MacOS/.config folder of the project.
/// build.sh writes its path into Info.plist (PKConnectionsFolder). The PORTKNOCKER_DIR
/// environment variable overrides it; without either, ~/Library/Application Support/PortKnocker/Connections.
enum ConnectionStore {
    static let folder: URL = {
        if let dir = ProcessInfo.processInfo.environment["PORTKNOCKER_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let dir = Bundle.main.object(forInfoDictionaryKey: "PKConnectionsFolder") as? String, !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PortKnocker/Connections", isDirectory: true)
    }()

    static func ensureFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// All connections, sorted by name. Files that can't be read are returned as errors.
    static func load() -> (connections: [Connection], broken: [(URL, String)]) {
        ensureFolder()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []   // .skipsHiddenFiles would skip everything: .config itself is hidden
        var list: [Connection] = []
        var broken: [(URL, String)] = []
        for url in files where url.pathExtension.lowercased() == Connection.fileExtension
                            && !url.lastPathComponent.hasPrefix(".") {
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                var c = try Connection.parse(text, defaultName: url.deletingPathExtension().lastPathComponent)
                c.fileURL = url
                list.append(c)
            } catch {
                broken.append((url, error.localizedDescription))
            }
        }
        list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (list, broken)
    }

    /// Saves the connection. A new or renamed connection gets a file named after it.
    @discardableResult
    static func save(_ conn: Connection) throws -> URL {
        ensureFolder()
        let wanted = folder.appendingPathComponent(fileName(for: conn.name))
        var target = conn.fileURL ?? wanted
        if let old = conn.fileURL, old.lastPathComponent != wanted.lastPathComponent {
            target = uniqueURL(wanted)
            try conn.fileText.write(to: target, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: old)
            return target
        }
        if conn.fileURL == nil { target = uniqueURL(wanted) }
        try conn.fileText.write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    static func delete(_ conn: Connection) throws {
        guard let url = conn.fileURL else { return }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    static func fileName(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        var safe = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if safe.isEmpty { safe = "connection" }
        return safe + "." + Connection.fileExtension
    }

    private static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(n).\(Connection.fileExtension)")
            n += 1
        }
        return candidate
    }
}
