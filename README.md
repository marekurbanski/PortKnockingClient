<p align="center"><img src="docs/icon.png" width="128" alt="PortKnocker icon"></p>

# PortKnocker

Port knocking client for **macOS, Windows and Linux**, plus a generator of **MikroTik** firewall rules.

Your router keeps SSH, Winbox, VPN or any other port **completely closed**. To get in, you send it
a secret sequence of small UDP packets ("knocks"), each one with a letter inside. Only when the router
sees the right packets, on the right ports, with the right letters, in the right order, it opens the
ports for **your IP address only**, for a limited time. For everyone else the ports simply don't exist.

<p align="center">
  <img src="screenshots/main_menu.png" width="320" alt="PortKnocker menu (macOS)">
  &nbsp;
  <img src="screenshots/settings.png" width="400" alt="PortKnocker connection window (macOS)">
</p>

## Why it's so effective

- **Nothing to attack.** Port scanners see closed ports. Bots that brute-force SSH and Winbox all day
  never even get to the login prompt.
- **The router doesn't answer knocks.** A wrong knock looks exactly like a right one from the outside -
  no reply, no hint.
- **A huge number of combinations.** 4 knocks, each on one of ~50,000 ports with one of 62 letters, gives
  about 10^25 combinations, and the knocks must come in order, within seconds.
- **Bad guys get blocked.** An IP that tries a protected port without knocking lands on a block list
  and can't even knock for a while.
- **Opens for you only.** After the knock, only your current IP address is let in, and only for new
  connections within the time you choose.
- **No extra software on the router.** It's plain MikroTik firewall rules.

Port knocking is an extra lock on the door: keep strong passwords and up-to-date firmware too.

## What's in here

| Folder | What it is |
|---|---|
| [`MacOS/`](MacOS) | Menu bar app for macOS. All your connections in one menu - click one to knock. |
| [`Windows/`](Windows) | Windows app with a tray icon. Ready-to-run exe in `Windows/Compiled/`. |
| [`Bash/`](Bash) | `knock.sh` - command line client for macOS and Linux. |
| [`Tools/`](Tools) | `mikrotik_rules.py` - generates the MikroTik rules and the matching connection file. |
| [`examples/`](examples) | Example connection file. |

All three clients use the same connection files (`.knock`), so you can copy them between computers.
Each client keeps its own connections in a `.config` folder inside its part of the project -
`MacOS/.config`, `Windows/.config`, `Bash/.config`. These folders are in `.gitignore`, so your
secret sequences never end up in git.

## Quick start

1. **Generate rules and a connection** (any computer with Python 3):

   ```bash
   python3 Tools/mikrotik_rules.py --name office --host 203.0.113.10 --ports 22,8291 --install
   ```

   `--host` is your router's public IP or DNS name, `--ports` are the TCP ports to hide
   (22 = SSH, 8291 = Winbox; add `--udp-ports 51820` for WireGuard). This writes:
   - `office.rsc` - commands for the router,
   - `office.knock` - your connection; `--install` also copies it into `MacOS/.config`, `Windows/.config` and `Bash/.config`.

2. **Load the rules on the MikroTik.** Open Winbox > New Terminal (or SSH) and paste the whole
   `office.rsc`, or upload it in Files and run `/import file-name=office.rsc`.
   Do this while you're connected from your LAN, so you don't lock yourself out.

3. **Knock and connect.** Click the connection in PortKnocker (or run `./Bash/knock.sh office`),
   then connect with SSH / Winbox as usual.

## macOS app

<p><img src="docs/icon.png" width="20"> A padlock icon in the menu bar with all your connections.</p>

- **Click a connection** to knock. When it's done, a short message under the menu bar tells you how many
  packets went out, and you can connect.
- **New Connection…**, **Edit**, **Delete** - manage connections without touching files.
- **VPN** - connect a VPN right after the knock, keep it connected and see in the menu bar that it works
  (see [VPN: connect it, keep it, see it](#vpn-connect-it-keep-it-see-it)).
- **Open Connections Folder** - the `.knock` files, in `MacOS/.config` of this project
  (`build.sh` stores that path in the app; macOS may ask once to allow access to the Documents folder).
- **Updates** - check for a new version and install it (see [Updates](#updates)).
- **Launch at Login**, **About**, **Quit**.

The menu stays open when you change an option in it, and closes by itself after 10 seconds without the mouse or keyboard.

Install (needs the Xcode Command Line Tools: `xcode-select --install`):

```bash
./MacOS/build.sh
```

It builds the app, signs it with a local certificate (created once), puts it in `/Applications` and starts
it. If your router is in the local network, macOS asks once for "Local Network" access - allow it.

You can also knock from the terminal: `/Applications/PortKnocker.app/Contents/MacOS/PortKnocker --knock office`
(`--list` shows the connections). It connects the VPN too, if the connection has one.

### VPN: connect it, keep it, see it

Everything is optional and set for each connection in its window (**New Connection…** or **Edit**).

**1. Connect a VPN after the knock.** In *Then connect VPN* pick one of the VPNs already set up in System Settings >
VPN. After the knock PortKnocker waits (1 second, or the time you enter) and connects it, then tells you whether it
worked. The server, user name and passwords stay in macOS; PortKnocker only starts the VPN.

**2. Keep it connected.** Enter a *Host to check*: an address that answers pings only when you're connected, e.g.
the router's address inside the VPN. Then turn on:

- *Keep connected: ping every … seconds* - regular traffic, so an idle VPN isn't dropped;
- *Reconnect when there is no answer for … seconds* - PortKnocker disconnects the dead VPN, knocks again and
  connects the VPN again. This is what you need when you move to another Wi-Fi or internet provider: the router
  doesn't know your new IP address yet, so the VPN alone couldn't come back.

**3. Choose what goes through the VPN.** This lets you use several VPNs at the same time:

- *Send all traffic through this VPN* - everything, also the internet. Only one connected VPN can have it.
- *Send only these addresses through this VPN* - the rest goes as usual. One entry per line:

  | Format | Example |
  |---|---|
  | One address | `10.20.0.5` |
  | A network | `192.168.88.0/24` |
  | From - to | `10.30.0.10-10.30.0.40` |

- Both off - PortKnocker leaves the VPN's settings from System Settings alone.

With an L2TP VPN, macOS by itself also sends the whole "class" of the VPN's own address through it: when the VPN gives
you a 10.x.x.x address, that is all of `10.0.0.0/8`, so other 10.x networks (at home, or in another VPN) stop working.
To send really only the listed addresses, PortKnocker adds `netmask 255.255.255.255` to `/etc/ppp/options`, the first
time you use a list; macOS asks for an administrator password for that. Two things to know:

- the setting is for all L2TP VPNs of the Mac: a VPN with neither option reaches only the VPN server's own address,
  so give it a list too, or *Send all traffic*;
- it stays when you turn the list off. To undo it, delete that line (or the file, if it has nothing else):
  `sudo nano /etc/ppp/options`. It takes effect the next time the VPN connects.

Before it knocks, PortKnocker checks the VPNs that are already connected. If one of them already gets all the traffic,
or some of the same addresses, it doesn't connect the second one and tells you which addresses overlap and with which
VPN. All traffic through one VPN and a list for another is fine: the listed addresses go first.

macOS asks for an administrator password the first time you use a connection with new routing (the very first list on
an L2TP VPN shows the window twice: for the routes and for the file above), because the routes are
saved in the VPN's own settings. Later it connects without asking. When you turn both options off, the VPN gets its
previous settings back the next time you click the connection. Put the *Host to check* on the list too, otherwise the
ping doesn't go through the VPN. Works with L2TP and Cisco IPSec VPNs (macOS doesn't let other apps change IKEv2
ones), and with IPv4 addresses.

**4. Know when you don't need the VPN.** In some networks, e.g. in the office, you reach the same host directly. With
*Mark as working when the ping works without the VPN* PortKnocker checks such a connection all the time, also before
you click it, and shows it in green with *works without the VPN*. This option never knocks or connects by itself. Use
it only with an address that is unique to that network: in another network a different device may have the same
address, e.g. 192.168.1.1.

**What the menu bar icon means:**

| Icon | Meaning |
|---|---|
| Outlined shield | Nothing is being checked |
| Radio waves | Knocking or reconnecting |
| Open padlock | The knock was sent (for a few seconds) |
| **Green shield** | The host answers: the VPN works, or you don't need it here |
| **Yellow shield** | Only some of your connections work (the ones you clicked and the ones with *Mark as working…*). Point at the icon to see which |
| Shield with an exclamation mark | No answer, or there is no network |
| Blinking red | A new version of PortKnocker is waiting (see [Updates](#updates)) |

The working connection is green in the menu too.

**Good to know:**

- PortKnocker looks after every connection with *Keep connected* that you clicked, each one separately. The top of the
  menu shows their state. When several stop answering, they are connected again one after another.
- To end a connection, use **Disconnect** (or **Disconnect All**) in PortKnocker's menu. A VPN disconnected in macOS
  settings would be connected again.
- With several VPNs give each one its own list of addresses, with its *Host to check* on it. When the ping would go
  through another VPN, the menu says so and PortKnocker leaves the connection alone.
- When the router doesn't answer, the pauses between tries grow up to 5 minutes. Without a network it waits, and
  checks again as soon as the network is back.
- A single lost ping isn't treated as an outage.
- A host that has never answered doesn't break a working VPN; the menu tells you to check the address.
- The log is `~/Library/Logs/PortKnocker.log`. It never contains the knock sequence.

## Windows app

Run [`Windows/Compiled/PortKnocker.exe`](Windows/Compiled) - no installation needed (.NET Framework 4.6+,
built into Windows 10 and 11).

- Window with the list of connections, an editor and a log; **Knock** button (or double-click the connection).
- **Tray icon** next to the clock: right-click it and pick a connection to knock. A notification confirms
  that the knock was sent.
- Closing the window keeps PortKnocker in the tray; **Exit** is in the tray menu.
- **Start with Windows** and **Updates** (see [Updates](#updates)) in the tray menu, which stays open when you change an
  option.
- Connections are saved in `Windows\.config` (run from `Windows\Compiled`) or in `.config` next to
  `PortKnocker.exe` when you copy it elsewhere; if that folder is read-only (e.g. Program Files), in
  `%APPDATA%\PortKnocker`. **File > Import** reads `.knock` files and files from version 1.0.
- Desktop shortcut that knocks right away: `PortKnocker.exe --knock office`.

To build it yourself: open `Windows/PortKnockingClient.sln` in Visual Studio, or on macOS/Linux with Mono run
`./Windows/build.sh`.

## Updates

*Updates ▸ Check Now* in the macOS menu or the Windows tray menu asks GitHub for the newest [release](https://github.com/marekurbanski/PortKnockingClient/releases).
With *Check Automatically* (on by default) PortKnocker also checks by itself shortly after it starts and then every hour.
When there is a new version, a window shows what's new. Until you choose something there, the icon and *Updates* in its
menu blink red:

<p align="center">
  <img src="screenshots/update_menu.png" width="370" alt="PortKnocker: a new version is waiting">
  &nbsp;
  <img src="screenshots/update_window.png" width="430" alt="PortKnocker: what's new">
</p>

- **Update** - installs it and restarts the app. Your connections stay. If something goes wrong, the old version stays.
  - macOS: downloads the source code of that release and builds it on your Mac, signed with the same local
    certificate (the log is `~/Library/Logs/PortKnocker-update.log`). The project folder isn't changed: run
    `git pull` before you build from it again.
  - Windows: downloads the new `PortKnocker.exe` and replaces the one you use;
- **Later** - quiet for a day (or until a restart), then it asks again;
- **Don't Notify Me About This Version** - you won't be told about this version again, only about a newer one.
  *Check Now* still shows it. To never be told about any version, turn off *Check Automatically*.

Just closing the window doesn't stop the blinking: it reminds you until you choose.

The check only reads the public release page on GitHub; nothing about you or your settings is sent.

`Bash/knock.sh` has no updater - use `git pull`.

## Command line (macOS / Linux)

```bash
./Bash/knock.sh                 # list connections
./Bash/knock.sh office          # knock
./Bash/knock.sh --new office    # create a connection and open it in an editor
./Bash/knock.sh some/file.knock # knock using any file
```

Connections live in `Bash/.config/` (next to the script; set `PORTKNOCKER_DIR` to use another folder). No extra tools needed (it uses bash's `/dev/udp`, or `nc`).

## MikroTik rules generator

```bash
python3 Tools/mikrotik_rules.py --name office --host 203.0.113.10 --ports 22,8291
```

| Option | Meaning |
|---|---|
| `--name` | Short name. Rules get the comment `PortKnocker: office - ...`, address lists are `pk-office-...` |
| `--host` | Router address, written to the `.knock` file |
| `--ports` / `--udp-ports` | TCP / UDP ports to hide, e.g. `22,8291` / `51820` |
| `--steps` | Number of knocks (default 4) |
| `--step-time` | Max time between knocks (default `10s`) |
| `--open-time` | How long the ports stay open for your IP (default `1h`) |
| `--block-time` | Block IPs that try the ports without knocking (default `10m`, `0` = off) |
| `--interface-list` | Only filter traffic from this interface list (default `WAN`, so your LAN is never locked out) |
| `--from-knock FILE` | Reuse the sequence from an existing `.knock` file instead of a random one |
| `--install` | Copy the `.knock` file into `MacOS/.config`, `Windows/.config` and `Bash/.config` |
| `--remove` | Only generate commands that remove the rules |

**Re-generating is safe.** Every generated file starts by removing the rules and address lists of an
earlier PortKnocker setup with the same name, so pasting a new file replaces the old setup.

What the rules do:

1. A jump rule at the top of `input` sends traffic from WAN into its own chain, `pk-office`.
2. Knock 1 (UDP, right port, right letter, exact packet size) puts your IP on `pk-office-step1` for 10 s.
   Knock 2 is accepted only from IPs on `step1`, and so on. The last knock puts your IP on `pk-office-allowed`.
3. New connections to the protected ports are accepted from `pk-office-allowed`, everyone else is dropped,
   and added to `pk-office-blocked`.
4. Connections that are already open keep working after the time runs out (only new ones need a knock).

To check it on the router: `/ip firewall address-list print where list~"pk-"` shows who knocked,
and the log shows `PK-office blocked` entries.

## Connection file format

```ini
name  = Office router
host  = 203.0.113.10
delay = 500
# port,text - one UDP packet per line, sent in this order
41234,K
52011,n
33870,7
29044,Q
```

`delay` is the pause between packets in milliseconds. Lines starting with `#` are comments. Also accepted:
`host,port,text` lines (older Bash files) and, in the Windows app, the 1.0 format `host;port;count;delay`.

Optional settings for the VPN and for keeping it connected (macOS app only, the other clients ignore them):

```ini
vpn             = Office VPN
vpn_delay       = 1000
check_host      = 192.168.88.1
ping_every      = 10
reconnect_after = 30
direct_ok       = yes
routing         = list
route           = 192.168.88.0/24
route           = 10.30.0.10-10.30.0.40
```

`vpn` is the name from System Settings > VPN, `vpn_delay` is the pause after the last packet in milliseconds.
`check_host` is pinged every `ping_every` seconds; after `reconnect_after` seconds without an answer the app
knocks and connects again. With `direct_ok = yes` an answer without the VPN counts too.
`routing = all` sends all traffic through the VPN, `routing = list` only the addresses from the `route` lines.
Version 2.1 and older can't read files with these settings (2.4 and older with `routing` or `route`), so update PortKnocker on your other computers first.

**Keep `.knock` and `.rsc` files private** - they contain your secret sequence.

## History - version 1.0 (2021)

The first version was a Windows tool that knocked by **packet count**: the router counted how many packets
came to each port (MikroTik `nth`). Configuration lines were `host;port;count;delay`, e.g. 4 packets to
5555, 3 to 5554, 5 to 4553 and 4 to 1552 opened FTP for 5 minutes:

```
192.168.0.1;5555;4;300
192.168.0.1;5554;3;300
192.168.0.1;4553;5;300
192.168.0.1;1552;4;300
```

Version 2.0 knocks with **letters** inside the packets, which is far harder to guess, and adds the macOS
and command line clients and the rules generator. The Windows app still reads 1.0 files.

## Author

**Marek** - marek@www2.pl - [github.com/marekurbanski](https://github.com/marekurbanski)

Questions or ideas? Write to me.

## License

[MIT](LICENSE) © 2021-2026 Marek
