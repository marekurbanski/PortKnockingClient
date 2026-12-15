import AppKit

// Command line mode (handy for testing and scripts):
//   PortKnocker --list                 list saved connections
//   PortKnocker --knock <name|file>    knock and exit
let args = CommandLine.arguments
if args.count >= 2, args[1] == "--list" || args[1] == "--knock" {
    let (connections, broken) = ConnectionStore.load()
    if args[1] == "--list" {
        print("Connections in \(ConnectionStore.folder.path):")
        for c in connections { print("  \(c.name)  (\(c.host), \(c.knocks.count) packets)") }
        for (url, err) in broken { print("  ! \(url.lastPathComponent): \(err)") }
        exit(0)
    }
    guard args.count >= 3 else { print("usage: PortKnocker --knock <name|file>"); exit(2) }
    let target = args[2]
    var conn = connections.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
    if conn == nil, FileManager.default.fileExists(atPath: target) {
        do {
            let text = try String(contentsOfFile: target, encoding: .utf8)
            let name = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
            conn = try Connection.parse(text, defaultName: name)
        } catch {
            print("Error: \(error.localizedDescription)"); exit(1)
        }
    }
    guard let conn else { print("No connection named '\(target)'."); exit(1) }
    do {
        try Knocker.knock(conn) { i, n in print("  \(i)/\(n) sent") }
        print("Knocked on \(conn.name) (\(conn.host)).")
        exit(0)
    } catch {
        print("Error: \(error.localizedDescription)"); exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
