# Changelog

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
