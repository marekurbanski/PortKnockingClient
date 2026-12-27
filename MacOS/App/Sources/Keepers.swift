import Foundation
import Network

/// Looks after all the connections you started, each with its own Keeper. Reconnects them one at a time: a knock
/// or a VPN that is just being changed could spoil the other one. Main thread only.
final class Keepers {
    /// In the order they were started.
    private(set) var list: [Keeper] = []
    var onChange: (() -> Void)?
    /// Another Wi-Fi, cable or router; called also when nothing is kept.
    var onNetworkChange: (() -> Void)?
    /// After every try to reconnect: nil = it worked.
    var onReconnect: ((Connection, Error?) -> Void)?
    /// True while the user knocks on something by hand: no reconnecting at the same time.
    var isBlocked: () -> Bool = { false }

    /// Knocking and connecting, by hand or by a keeper, happens only here, one after another.
    let queue = DispatchQueue(label: "portknocker.connect", qos: .userInitiated)

    private let actions: Keeper.Actions
    private let minimumPause: TimeInterval
    private var online = true
    private var link = ""
    private let network = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])     // without VPNs

    init(actions: Keeper.Actions = Keeper.Actions(), minimumPause: TimeInterval = 10) {
        self.actions = actions
        self.minimumPause = minimumPause
        network.pathUpdateHandler = { [weak self] path in
            // macOS also reports changes that don't matter here, so compare what does.
            let link = "\(path.status) \(path.availableInterfaces.map(\.name)) \(path.gateways)"
            self?.networkChanged(path.status == .satisfied, link)
        }
        network.start(queue: .main)
    }

    deinit { network.cancel() }

    var connections: [Connection] { list.map(\.connection) }
    var reconnecting: Connection? { list.first { $0.state == .reconnecting }?.connection }

    func keeper(of conn: Connection) -> Keeper? {
        guard let file = conn.fileURL?.lastPathComponent else { return nil }
        return list.first { $0.connection.fileURL?.lastPathComponent == file }
    }

    /// Starts looking after this connection too. Without "ping every" there is nothing to do.
    func start(_ conn: Connection) {
        guard conn.pingEvery != nil, conn.checkHost != nil else { return }
        // The same connection again, or another one with the same VPN: two keepers would fight over it.
        for old in list where conn.vpn != nil && old.connection.vpn == conn.vpn { stop(old.connection) }
        stop(conn)
        let keeper = Keeper(conn, actions: actions, minimumPause: minimumPause, queue: queue, online: online)
        keeper.onChange = { [weak self] in self?.onChange?() }
        keeper.onReconnect = { [weak self] conn, error in self?.onReconnect?(conn, error) }
        keeper.isBlocked = { [weak self] in self.map { $0.isBlocked() || $0.reconnecting != nil } ?? true }
        list.append(keeper)
        keeper.start()
        onChange?()
    }

    /// Stops looking after it. The VPN isn't disconnected.
    func stop(_ conn: Connection) {
        guard let keeper = keeper(of: conn) else { return }
        keeper.stop()
        list.removeAll { $0 === keeper }
        onChange?()
    }

    private func networkChanged(_ online: Bool, _ link: String) {
        self.online = online
        let changed = link != self.link
        self.link = link
        if changed { onNetworkChange?() }
        for keeper in list { keeper.networkChanged(online: online, changed: changed) }
    }
}
