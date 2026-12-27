import Foundation
import SystemConfiguration

/// VPN connections that are already set up in System Settings > VPN. PortKnocker only starts them:
/// the server, user name, password and shared secret stay in macOS (Keychain).
enum VPN {
    struct Service: Equatable {
        let id: String
        let name: String
        let type: String        // "L2TP", "IPSec", "VPN"...
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// All VPNs of the current network location, sorted by name.
    static func list() -> [Service] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        p.arguments = ["--nc", "list"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Lines look like:  * (Disconnected)   <UUID> PPP --> L2TP   "Office"   [PPP:L2TP]
    static func parse(_ output: String) -> [Service] {
        let regex = try! NSRegularExpression(
            pattern: #"^\*?\s*\([^)]*\)\s+([0-9A-Fa-f-]{36})\s.*?"(.*)"\s+\[([^\]]+)\]\s*$"#, options: .anchorsMatchLines)
        let text = output as NSString
        return regex.matches(in: output, range: NSRange(location: 0, length: text.length)).compactMap { m in
            let kind = text.substring(with: m.range(at: 3)).components(separatedBy: ":")
            // PPP is also used by modems and PPPoE, which aren't VPNs.
            if kind[0] == "PPP", kind.count > 1, !["L2TP", "PPTP"].contains(kind[1]) { return nil }
            return Service(id: text.substring(with: m.range(at: 1)), name: text.substring(with: m.range(at: 2)),
                           type: kind[0] == "PPP" ? kind.last! : kind[0])
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Connects and waits until the VPN is up. Returns false if it was connected already.
    /// Takes up to `timeout` seconds - call it off the main thread.
    @discardableResult
    static func connect(_ name: String, timeout: TimeInterval = 30) throws -> Bool {
        let connection = try open(name)
        if SCNetworkConnectionGetStatus(connection) == .connected { return false }
        // nil = the settings and passwords saved in macOS; true = stays connected when PortKnocker quits.
        guard SCNetworkConnectionStart(connection, nil, true) else {
            throw Failure("macOS couldn't start the VPN \"\(name)\" (\(String(cString: SCErrorString(SCError())))).")
        }

        let started = Date()
        var wasConnecting = false
        while Date().timeIntervalSince(started) < timeout {
            Thread.sleep(forTimeInterval: 0.3)
            switch SCNetworkConnectionGetStatus(connection) {
            case .connected:
                return true
            case .connecting:
                wasConnecting = true
            case .disconnected, .invalid:
                // Right after the start it can still say "disconnected" for a moment.
                if wasConnecting || Date().timeIntervalSince(started) > 5 {
                    throw Failure("The VPN \"\(name)\" didn't connect\(reason(connection)).")
                }
            default:
                break
            }
        }
        throw Failure("The VPN \"\(name)\" hasn't connected within \(Int(timeout)) seconds.")
    }

    static func isConnected(_ name: String) -> Bool {
        guard let connection = try? open(name) else { return false }
        return SCNetworkConnectionGetStatus(connection) == .connected
    }

    static func isConnected(_ service: Service) -> Bool {
        SCNetworkConnectionCreateWithServiceID(nil, service.id as CFString, nil, nil)
            .map { SCNetworkConnectionGetStatus($0) == .connected } ?? false
    }

    /// The connected VPN, other than `name`, that packets to this host go through. nil = none, or it isn't known.
    static func carrying(_ host: String, otherThan name: String) -> String? {
        var interfaces: [String: String] = [:]
        for service in list() where isConnected(service) {
            let state = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(service.id)/IPv4" as CFString) as? [String: Any]
            if let interface = state?["InterfaceName"] as? String { interfaces[interface] = service.name }
        }
        guard interfaces.values.contains(where: { $0 != name }), let route = interface(to: host),
              let vpn = interfaces[route], vpn != name else { return nil }
        return vpn
    }

    /// The network interface macOS would use for this host, e.g. "en0" or "ppp0".
    private static func interface(to host: String) -> String? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", host.contains(":") ? "-inet6" : "-inet", host]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).components(separatedBy: "\n") {
            let parts = line.components(separatedBy: "interface: ")
            if parts.count == 2 { return parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// Disconnects and waits until it is done (up to 8 seconds) - call it off the main thread.
    static func disconnect(_ name: String) {
        guard let connection = try? open(name) else { return }
        let done: Set<SCNetworkConnectionStatus> = [.disconnected, .invalid]
        if done.contains(SCNetworkConnectionGetStatus(connection)) { return }
        // true = also when it was started by someone else (System Settings, the menu bar).
        SCNetworkConnectionStop(connection, true)
        let started = Date()
        while Date().timeIntervalSince(started) < 8, !done.contains(SCNetworkConnectionGetStatus(connection)) {
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    private static func open(_ name: String) throws -> SCNetworkConnection {
        guard let service = list().first(where: { $0.name == name }) else {
            throw Failure("There is no VPN named \"\(name)\" in System Settings > VPN. "
                          + "Edit the connection and pick another one.")
        }
        guard let connection = SCNetworkConnectionCreateWithServiceID(nil, service.id as CFString, nil, nil) else {
            throw Failure("macOS can't open the VPN \"\(name)\" (\(String(cString: SCErrorString(SCError())))).")
        }
        return connection
    }

    /// Why a PPP connection (L2TP) ended: the exit codes from `man pppd`.
    private static func reason(_ connection: SCNetworkConnection) -> String {
        guard let status = SCNetworkConnectionCopyExtendedStatus(connection) as? [String: Any],
              let ppp = status["PPP"] as? [String: Any], let code = ppp["LastCause"] as? Int, code != 0 else { return "" }
        switch code {
        case 8: return ": no connection to the server"
        case 10: return ": the server and the Mac didn't agree on the settings"
        case 15: return ": the server doesn't answer"
        case 19: return ": wrong user name or password"
        default: return " (code \(code))"
        }
    }
}
