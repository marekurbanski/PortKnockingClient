# Changelog

## 2.7 - 2026-12-29

### Fixed
- **macOS app: *Send only these addresses through this VPN* now sends only them.** With an L2TP VPN that gives out
  10.x.x.x addresses, macOS by itself also sent all of `10.0.0.0/8` through it, so for example a 10.x network reached
  through your normal router stopped working. PortKnocker now adds `netmask 255.255.255.255` to `/etc/ppp/options`,
  which turns that extra route off. macOS asks for an administrator password once, when you next click a connection
  with a list; a connected VPN is connected again.

The setting is for all L2TP VPNs of the Mac and stays until you delete the line. A VPN with no list and without *Send all
traffic* then reaches only the VPN server's own address. More in the README.

## 2.6 - 2026-12-29

### Changed
- **The menu stays open when you change an option**, so you can change several one after another without clicking the
  menu bar icon every time. The check marks change at once. This applies to *Launch at Login* and
  *Updates ▸ Check Automatically*.
- After a change the menu closes by itself when you don't use the mouse or the keyboard for 10 seconds. A click outside
  the menu or Esc closes it right away, as before. Commands and windows close the menu as before.
- **Windows:** the same in the tray menu, for *Start with Windows* and *Updates ▸ Check Automatically*.

## 2.5 - 2026-12-27

### Added
- **macOS app: choose what goes through each VPN**, so several VPNs can be used at the same time:
  - *Send all traffic through this VPN* - only one connected VPN can have it;
  - *Send only these addresses through this VPN* - a list, one per line: `a.b.c.d`, `a.b.c.d/e` or `a.b.c.d-e.f.g.h`.
- **Conflicts are found before connecting.** When a connected VPN already gets all the traffic, or some of the same
  addresses, PortKnocker doesn't knock or connect, and tells you which addresses overlap and with which VPN.
- With both options off the VPN keeps its settings from System Settings, as before.
- **macOS app: looks after several connections at once.** Every connection with *Keep connected* that you click is pinged
  and connected again on its own; before, it was only the last one. The menu shows the state of each, with its own
  *Disconnect*, and *Disconnect All*. The icon is green when all of them work and yellow when only some do.
- When the ping to the *Host to check* would go through another VPN, the menu tells you, and the VPN isn't
  disconnected because of it.

The routes are saved in the VPN's own settings in macOS, so macOS asks for an administrator password when they change
(not every time you connect). Works with L2TP and Cisco IPSec VPNs.

Connection files with these settings can't be read by version 2.4 and older. The Windows and Bash clients accept them
and leave them unchanged.

## 2.4 - 2026-12-23

### Added
- **macOS app: yellow icon when only some connections work.** When several connections have *Mark as working when the
  ping works without the VPN* and only some of them answer, the menu bar icon is yellow instead of green. Point at it to
  see which ones work and which don't. In the menu nothing changes: the ones that work are green.

## 2.3 - 2026-12-23

### Updates (macOS and Windows)
- **Checked every hour.** With *Updates ▸ Check Automatically* (on by default) PortKnocker asks GitHub for a new
  version shortly after it starts and then every hour. Before it was once a day.
- **A window shows what's new.** It opens by itself, with the version you have, the new version and the list of
  changes. It doesn't take the keyboard focus, so it never catches what you type.
- **Red until you choose.** While a new version is waiting, the menu bar / tray icon blinks red, and so does *Updates* in
  its menu. Closing the window without choosing doesn't stop it. On macOS, with *Reduce motion* on in System Settings it
  stays red instead of blinking.
- **Three choices.** *Update* installs the new version and restarts PortKnocker. *Later* is quiet for a day.
  *Don't Notify Me About This Version* ends the windows and the blinking for that version; the next one is
  announced as usual.
- **Check Now always answers** and also shows a version you didn't want to be notified about.
- **Update to …** is now inside the *Updates* menu, and the list of changes is easier to read.

### New since 2.1, if you skipped 2.2 (macOS)
- **VPN after the knock.** A connection can start one of the VPNs from System Settings by itself, 1 second after
  the knock or after the time you set. Passwords stay in macOS.
- **Keeps the VPN connected.** Pings a *Host to check* every few seconds. When it stops answering, PortKnocker
  disconnects the dead VPN, knocks again and connects it again - also after you change Wi-Fi or internet provider.
- **Green when it works.** The connection in the menu and the menu bar icon are green while the VPN is connected
  and the host answers.
- **Green without the VPN too.** With *Mark as working when the ping works without the VPN* you can see that you're
  in a network where the VPN isn't needed.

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
