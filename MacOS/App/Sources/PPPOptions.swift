import Foundation

/// macOS's L2TP client adds a route for the whole "class" of the address the VPN gets: with 10.x.x.x that is all of
/// 10.0.0.0/8, so also the 10.x networks that aren't on the list would go through the VPN. A netmask of
/// 255.255.255.255 in /etc/ppp/options turns that route off. It's a setting for all L2TP VPNs of this Mac, and it
/// stays until the line is removed from the file.
enum PPPOptions {
    static let path = "/etc/ppp/options"
    static let mask = "255.255.255.255"
    static let line = "netmask \(mask)   # added by PortKnocker: only the listed addresses go through a VPN"

    /// True when the options already have the setting. The last "netmask" counts, comments don't.
    static func hasHostNetmask(_ text: String) -> Bool {
        var last: Substring?
        for line in text.split(whereSeparator: \.isNewline) {
            let words = Array(line.split(whereSeparator: \.isWhitespace).prefix { !$0.hasPrefix("#") })
            for i in words.indices.dropLast() where words[i] == "netmask" { last = words[i + 1] }
        }
        return last.map { $0 == mask } ?? false
    }

    /// The file's text: "" = there is no file, nil = it can't be read (then it's left alone).
    static func read(_ file: String = path) -> String? {
        guard FileManager.default.fileExists(atPath: file) else { return "" }
        return try? String(contentsOfFile: file, encoding: .isoLatin1)
    }

    /// Adds the line at the end; what is in the file already stays.
    static func command(_ file: String = path) -> String {
        let folder = (file as NSString).deletingLastPathComponent
        let f = "'\(file)'"
        return "umask 022; mkdir -p '\(folder)' && { [ ! -s \(f) ] || [ -z \"$(tail -c 1 \(f))\" ] || echo >> \(f); }"
            + " && echo '\(line)' >> \(f)"
    }

    static func script(_ command: String, prompt: String?) -> String {
        func quoted(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "do shell script " + quoted(command)
            + (prompt.map { " with prompt \(quoted($0)) with administrator privileges" } ?? "")
    }

    /// Writes the setting as administrator. macOS shows its own password window; PortKnocker never sees the
    /// password. Blocking - call it off the main thread.
    static func addHostNetmask(_ vpn: String) throws {
        let p = Process(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script(command(), prompt:
            "PortKnocker wants to send only the listed addresses through the VPN \"\(vpn)\". "
            + "It adds one line to \(path), used by all L2TP VPNs.")]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        try p.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus == 0 { return }
        if message.contains("(-128)") { throw Routing.Cancelled() }       // the window was closed
        throw Routing.Failure("macOS couldn't change \(path): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}
