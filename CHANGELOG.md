# Changelog

## 2.2 - 2026-12-23

### Added
- **macOS app: connect a VPN after the knock.** Pick one of the VPNs from System Settings in the connection's
  window; it is connected 1 second after the knock (the delay can be changed).
- **macOS app: keep the connection alive.** Pings a host every few seconds and, when it stops answering, knocks
  again and connects the VPN again - also after a change of Wi-Fi or internet provider. The connection and
  the menu bar icon are green while the VPN works. State and *Disconnect* in the menu, log in
  `~/Library/Logs/PortKnocker.log`.
- **macOS app: networks where the VPN isn't needed.** A connection can also be marked as working (green) when its
  host answers without the VPN.
- New optional settings in `.knock` files: `vpn`, `vpn_delay`, `check_host`, `ping_every`, `reconnect_after`,
  `direct_ok`. The Windows app and `knock.sh` accept them and the Windows app keeps them when you edit a
  connection. Older versions can't read files with them.

## 2.1 - 2026-12-20

### Added
- **Updates** in the macOS and Windows apps: *Check Now* and *Check Automatically*. A new version can be
  installed with one click, skipped or left for later.

### Fixed
- `knock.sh`: the delay works on systems that use a comma as the decimal separator.

## 2.0 - 2026-12-15

Knocking with letters, and PortKnocker on every system.

### Added
- **macOS menu bar app**: all connections in one menu, knock with a click, confirmation when it's done,
  New / Edit / Delete connection, Launch at Login, About.
- **Command line client** `Bash/knock.sh` for macOS and Linux.
- **MikroTik rules generator** `Tools/mikrotik_rules.py`: random knock sequence, rules in their own chain,
  block list for IPs that skip the knock, removes its earlier rules before adding new ones.
- Shared connection file format (`.knock`) for all clients. Each system keeps its connections in its own
  `.config` folder (`MacOS/.config`, `Windows/.config`, `Bash/.config`), ignored by git.

### Changed
- **Windows app**: knocks with letters inside the UDP packets, saved connections list, tray icon with
  notifications, Start with Windows, `--knock` for desktop shortcuts. Files from 1.0 still work.
- Renamed to PortKnocker. New icon.

## 1.0 - 2021-07-10

First version: Windows app for port knocking with UDP packets.
- Knock sequence defined by packet count per port (`host;port;count;delay`), works with MikroTik `nth` rules.
- Save and load configurations, remembers the last one.
- Example MikroTik configuration in the README.
