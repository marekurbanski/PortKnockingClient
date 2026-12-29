import Foundation
import Security
import SystemConfiguration

/// A range of IPv4 addresses, written as `a.b.c.d`, `a.b.c.d/e` or `a.b.c.d-e.f.g.h`.
struct AddressRange: Equatable {
    let first: UInt32
    let last: UInt32

    struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    init(first: UInt32, last: UInt32) {
        self.first = first
        self.last = last
    }

    init(_ text: String) throws {
        let s = text.trimmingCharacters(in: .whitespaces)
        if let dash = s.firstIndex(of: "-") {
            guard let a = Self.address(s[..<dash]), let b = Self.address(s[s.index(after: dash)...]) else {
                throw Invalid("\"\(s)\" isn't an address range. Example: 10.0.0.10-10.0.0.20")
            }
            guard a <= b else { throw Invalid("\"\(s)\": the first address must be the lower one.") }
            self.init(first: a, last: b)
        } else if let slash = s.firstIndex(of: "/") {
            guard let a = Self.address(s[..<slash]), let bits = Self.number(s[s.index(after: slash)...], 32) else {
                throw Invalid("\"\(s)\" isn't a network. Example: 192.168.88.0/24")
            }
            // 192.168.88.5/24 is fine too: it means the whole network.
            let mask = Self.mask(Int(bits))
            self.init(first: a & mask, last: a | ~mask)
        } else {
            guard let a = Self.address(s[...]) else {
                throw Invalid("\"\(s)\" isn't an IPv4 address. Use a.b.c.d, a.b.c.d/e or a.b.c.d-e.f.g.h")
            }
            self.init(first: a, last: a)
        }
        // 0.x, 127.x (this Mac) and 224.x and above (multicast) can't be sent through a VPN.
        let reserved: [ClosedRange<UInt32>] = [0...0x00FF_FFFF, 0x7F00_0000...0x7FFF_FFFF, 0xE000_0000...UInt32.max]
        if reserved.contains(where: { $0.overlaps(first...last) }) {
            throw Invalid("\"\(s)\" contains addresses that can't be routed (0.x, 127.x or 224.x and above)."
                          + (first == 0 && last == .max ? " To send everything, choose \"Send all traffic\"." : ""))
        }
    }

    func overlaps(_ other: AddressRange) -> Bool { first <= other.last && other.first <= last }

    /// The networks that cover exactly this range (macOS routes are always networks).
    var networks: [AddressRange] {
        var list: [AddressRange] = []
        var from = UInt64(first)
        let end = UInt64(last) + 1
        while from < end {
            var size = from == 0 ? UInt64(1) << 32 : from & (~from + 1)     // the biggest one that can start here
            while from + size > end { size >>= 1 }
            list.append(AddressRange(first: UInt32(from), last: UInt32(from + size - 1)))
            from += size
        }
        return list
    }

    var subnetMask: String { Self.text(~(last - first)) }
    var firstAddress: String { Self.text(first) }

    /// 10.0.0.1, 10.0.0.0/24 or 10.0.0.1-10.0.0.9
    var description: String {
        if first == last { return firstAddress }
        guard networks.count == 1 else { return "\(firstAddress)-\(Self.text(last))" }
        return "\(firstAddress)/\((~(last - first)).nonzeroBitCount)"
    }

    /// Sorted, with the ones that overlap or touch joined together.
    static func merged(_ list: [AddressRange]) -> [AddressRange] {
        var result: [AddressRange] = []
        for range in list.sorted(by: { $0.first < $1.first }) {
            if let previous = result.last, previous.last == .max || range.first <= previous.last + 1 {
                result[result.count - 1] = AddressRange(first: previous.first, last: max(previous.last, range.last))
            } else {
                result.append(range)
            }
        }
        return result
    }

    static func mask(_ bits: Int) -> UInt32 { bits == 0 ? 0 : ~UInt32(0) << (32 - UInt32(bits)) }

    static func text(_ a: UInt32) -> String { "\(a >> 24).\(a >> 16 & 255).\(a >> 8 & 255).\(a & 255)" }

    static func address(_ s: Substring) -> UInt32? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var a: UInt32 = 0
        for part in parts {
            guard let n = number(part, 255) else { return nil }
            a = a << 8 | n
        }
        return a
    }

    private static func number(_ s: Substring, _ limit: UInt32) -> UInt32? {
        guard (1...3).contains(s.count), s.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt32(s) else { return nil }
        return n <= limit ? n : nil
    }
}

/// Which traffic goes through a VPN. The settings are kept by macOS in the VPN itself ("Send all traffic over
/// VPN connection" and its additional routes): macOS adds the routes every time that VPN connects and removes
/// them when it disconnects. Changing them needs an administrator password, so they are written only when they
/// differ from what the connection wants.
enum Routing {
    enum Mode: String {
        case all        // everything
        case list       // only the listed addresses
    }

    struct State: Equatable {
        var all = false
        var routes: [AddressRange] = []     // merged

        init(all: Bool = false, routes: [AddressRange] = []) {
            self.all = all
            self.routes = AddressRange.merged(routes)
        }

        /// From the IPv4 settings of a VPN.
        init(_ ipv4: [String: Any]) {
            self.init(all: (ipv4[Key.all] as? NSNumber)?.boolValue ?? false,
                      routes: (ipv4[Key.routes] as? [[String: Any]] ?? []).compactMap { route in
                guard let to = (route[Key.destination] as? String).flatMap({ AddressRange.address($0[...]) }),
                      let mask = (route[Key.mask] as? String).flatMap({ AddressRange.address($0[...]) }) else { return nil }
                return AddressRange(first: to & mask, last: to | ~mask)
            })
        }

        /// The same IPv4 settings with this routing. Everything else stays.
        func applied(to ipv4: [String: Any]) -> [String: Any] {
            var new = ipv4
            new[Key.all] = all ? 1 : nil
            let list = routes.flatMap(\.networks).map { [Key.destination: $0.firstAddress, Key.mask: $0.subnetMask] }
            new[Key.routes] = list.isEmpty ? nil : list
            return new
        }
    }

    enum Key {
        static let all = "OverridePrimary", routes = "AdditionalRoutes"
        static let destination = "DestinationAddress", mask = "SubnetMask"
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// A connected VPN uses the same addresses.
    struct Conflict: LocalizedError {
        let vpn: String
        let errorDescription: String?
    }

    /// The administrator password wasn't given.
    struct Cancelled: LocalizedError {
        var errorDescription: String? { "The routing wasn't changed: macOS needs an administrator password for that." }
    }

    /// What it does in the outside world (replaced in tests).
    struct System {
        var services: () -> [VPN.Service] = VPN.list
        var isConnected: (VPN.Service) -> Bool = VPN.isConnected
        var disconnect: (String) -> Void = VPN.disconnect
        /// The IPv4 settings of a VPN. nil = a VPN macOS doesn't let other apps configure (IKEv2, VPN apps).
        var read: (_ id: String) -> [String: Any]? = Routing.read
        var write: (_ service: VPN.Service, _ ipv4: [String: Any], _ ask: Bool) throws -> Void = Routing.write
        var defaults = UserDefaults.standard
        /// /etc/ppp/options: "" = no such file, nil = it can't be read.
        var pppOptions: () -> String? = { PPPOptions.read() }
        var addHostNetmask: (_ vpn: String) throws -> Void = PPPOptions.addHostNetmask
    }
    static var system = System()

    /// Before the knock: checks that no connected VPN uses the same addresses, then gives the VPN the routing
    /// this connection wants (and, for a list on L2TP, turns off the route macOS adds by itself - see PPPOptions).
    /// With `ask` macOS may show its password window. Blocking - call it off the main thread.
    static func prepare(_ conn: Connection, ask: Bool) throws {
        guard let name = conn.vpn else { return }
        let services = system.services()
        guard let service = services.first(where: { $0.name == name }) else { return }     // connecting reports it
        let ipv4 = system.read(service.id)
        if conn.routing != nil && ipv4 == nil {
            throw Failure("macOS doesn't let other apps change the routing of the VPN \"\(name)\" (\(service.type)). "
                          + "It works with L2TP and Cisco IPSec VPNs. Edit the connection and turn the routing off.")
        }
        let now = State(ipv4 ?? [:])
        let original = originals[service.id]
        let wanted: State
        switch conn.routing {
        case .all: wanted = State(all: true)
        case .list: wanted = State(routes: try conn.routes.map { try AddressRange($0) })
        case nil: wanted = original.map(State.init) ?? now
        }

        for other in services where other.id != service.id && system.isConnected(other) {
            guard let settings = system.read(other.id) else { continue }
            if let problem = conflict(conn, wanted, State(settings), other.name) {
                throw Conflict(vpn: other.name, errorDescription: problem)
            }
        }

        var changed = false
        if wanted != now, let ipv4 {
            if !ask {
                throw Failure("The routing of the VPN \"\(name)\" isn't set up yet. Click \"\(conn.name)\" in the menu.")
            }
            try system.write(service, wanted.applied(to: ipv4), ask)
            guard State(system.read(service.id) ?? [:]) == wanted else {
                throw Failure("macOS didn't save the routing of the VPN \"\(name)\".")
            }
            Log.write("\(conn.name): routing of the VPN changed")
            if original == nil { originals[service.id] = ipv4.filter { $0.key == Key.all || $0.key == Key.routes } }
            changed = true
        }
        // "Only these addresses": without this macOS also sends e.g. all of 10.x.x.x through an L2TP VPN.
        if conn.routing == .list && service.type == "L2TP",
           let options = system.pppOptions(), !PPPOptions.hasHostNetmask(options) {
            if ask {
                try system.addHostNetmask(name)
                guard PPPOptions.hasHostNetmask(system.pppOptions() ?? "") else {
                    throw Failure("macOS didn't save the setting in \(PPPOptions.path).")
                }
                Log.write("\(conn.name): added \"netmask \(PPPOptions.mask)\" to \(PPPOptions.path)")
                changed = true
            } else {
                // Reconnecting goes on: a wider route is better than no connection.
                Log.write("\(conn.name): \(PPPOptions.path) misses the netmask; click the connection in the menu to add it")
            }
        }
        // A connected VPN would go on with the old settings.
        if changed && system.isConnected(service) { system.disconnect(name) }
        if conn.routing == nil && original != nil { originals[service.id] = nil }
    }

    /// Why both VPNs can't be used at the same time, nil = they can. All traffic through one VPN and a few
    /// addresses through the other is fine: the listed addresses go first.
    static func conflict(_ conn: Connection, _ wanted: State, _ running: State, _ other: String) -> String? {
        if wanted.all && running.all {
            return "The VPN \"\(other)\" is connected and already gets all the traffic. Only one VPN can do that: "
                + "disconnect \"\(other)\" first, or choose addresses for one of them."
        }
        // The lines as they were typed, or what macOS has when the connection doesn't set the routing.
        let typed = conn.routing == .list ? conn.routes.compactMap { line in (try? AddressRange(line)).map { (line, $0) } }
                                          : wanted.routes.map { ($0.description, $0) }
        var lines: [String] = []
        for (line, range) in typed {
            let used = running.routes.filter { $0.overlaps(range) }.map(\.description)
            if !used.isEmpty { lines.append("•  \(line)   (\(other): \(used.prefix(3).joined(separator: ", "))\(used.count > 3 ? "…" : ""))") }
        }
        guard !lines.isEmpty else { return nil }
        let more = lines.count > 10 ? "\n…and \(lines.count - 10) more" : ""
        return "These addresses already go through the connected VPN \"\(other)\":\n\n"
            + lines.prefix(10).joined(separator: "\n") + more
            + "\n\nDisconnect \"\(other)\" first, or change the addresses of one of them."
    }

    /// The settings a VPN had before PortKnocker changed them, by VPN id. They come back when the connection
    /// is used with the routing turned off.
    private static var originals: [String: [String: Any]] {
        get { system.defaults.dictionary(forKey: "routingOriginals") as? [String: [String: Any]] ?? [:] }
        set { system.defaults.set(newValue, forKey: "routingOriginals") }
    }

    // MARK: macOS network settings

    private static func path(_ id: String) -> CFString { "/NetworkServices/\(id)/IPv4" as CFString }

    static func read(_ id: String) -> [String: Any]? {
        guard let prefs = SCPreferencesCreate(nil, "PortKnocker" as CFString, nil) else { return nil }
        return SCPreferencesPathGetValue(prefs, path(id)) as? [String: Any]
    }

    private static func write(_ service: VPN.Service, _ ipv4: [String: Any], _ ask: Bool) throws {
        var auth: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &auth) == errAuthorizationSuccess, let auth else { throw Cancelled() }
        defer { AuthorizationFree(auth, [.destroyRights]) }
        try authorize(auth, "PortKnocker wants to change which traffic goes through the VPN \"\(service.name)\".", ask)

        func fail() -> Failure {
            Failure("macOS couldn't change the routing of the VPN \"\(service.name)\" (\(String(cString: SCErrorString(SCError())))).")
        }
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, "PortKnocker" as CFString, nil, auth),
              SCPreferencesLock(prefs, true) else { throw fail() }
        defer { SCPreferencesUnlock(prefs) }
        guard SCPreferencesPathSetValue(prefs, path(service.id), ipv4 as CFDictionary),
              SCPreferencesCommitChanges(prefs), SCPreferencesApplyChanges(prefs) else { throw fail() }
    }

    /// macOS shows its own password (or Touch ID) window; PortKnocker never sees the password.
    private static func authorize(_ auth: AuthorizationRef, _ prompt: String, _ ask: Bool) throws {
        let status: OSStatus = "system.services.systemconfiguration.network".withCString { right in
            kAuthorizationEnvironmentPrompt.withCString { key in
                prompt.withCString { text in
                    var item = AuthorizationItem(name: right, valueLength: 0, value: nil, flags: 0)
                    var info = AuthorizationItem(name: key, valueLength: strlen(text),
                                                 value: UnsafeMutableRawPointer(mutating: text), flags: 0)
                    return withUnsafeMutablePointer(to: &item) { item in
                        withUnsafeMutablePointer(to: &info) { info in
                            var rights = AuthorizationRights(count: 1, items: item)
                            var environment = AuthorizationEnvironment(count: 1, items: info)
                            let flags: AuthorizationFlags = ask ? [.interactionAllowed, .extendRights, .preAuthorize]
                                                                : [.extendRights, .preAuthorize]
                            return AuthorizationCopyRights(auth, &rights, &environment, flags, nil)
                        }
                    }
                }
            }
        }
        if status != errAuthorizationSuccess { throw Cancelled() }
    }
}
