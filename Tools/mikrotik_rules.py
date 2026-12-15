#!/usr/bin/env python3
"""Generates MikroTik (RouterOS) firewall rules for port knocking with PortKnocker.

It writes two files:
  <name>.rsc    - RouterOS commands: paste into a terminal or /import them on the router
  <name>.knock  - the matching connection for the PortKnocker apps (macOS / Windows / Bash)

Every rule gets the comment "PortKnocker: <name> - ...", and the address lists are named
pk-<name>-... . The script always starts by removing those, so running a newly generated
file replaces the old setup instead of adding a second copy.

Examples:
  python3 mikrotik_rules.py --name office --host 203.0.113.10 --ports 22,8291
  python3 mikrotik_rules.py --name office --host vpn.example.com --ports 8291 --udp-ports 51820 --install
  python3 mikrotik_rules.py --name office --from-knock office.knock --ports 22    # keep an existing sequence
  python3 mikrotik_rules.py --name office --remove                                # only remove the rules
"""
import argparse
import datetime
import os
import re
import secrets
import shutil
import string
import sys

PROJECT_URL = "https://github.com/marekurbanski/PortKnockingClient"
LETTERS = string.ascii_letters + string.digits
IP_UDP_HEADERS = 28          # IPv4 header (20) + UDP header (8); RouterOS packet-size counts them


def ros_string(text):
    """Quotes a value for RouterOS scripts."""
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("?", "\\?") + '"'


def parse_ports(value, what):
    ports = []
    for part in filter(None, (p.strip() for p in (value or "").split(","))):
        m = re.fullmatch(r"(\d+)(?:-(\d+))?", part)
        if not m or not all(1 <= int(x) <= 65535 for x in m.groups() if x):
            sys.exit("Invalid %s: '%s' (use e.g. 22,8291 or 8000-8010)" % (what, part))
        ports.append(part)
    return ports


def duration(value):
    if not re.fullmatch(r"\d+[smhdw]?", value or ""):
        raise argparse.ArgumentTypeError("use a RouterOS time like 10s, 30m, 1h, 1d")
    return value


def random_sequence(steps, avoid):
    used = set(avoid)
    seq = []
    while len(seq) < steps:
        port = 10000 + secrets.randbelow(50000)
        if port in used:
            continue
        used.add(port)
        seq.append((port, secrets.choice(LETTERS)))
    return seq


def read_knock_file(path):
    """-> (host, delay, [(port, text)]) from a .knock file."""
    host, delay, seq = "", 500, []
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line[0] in "#;":
                continue
            if "=" in line and "," not in line.split("=", 1)[0]:
                key, value = (s.strip() for s in line.split("=", 1))
                if key == "host":
                    host = value
                elif key == "delay":
                    delay = int(value)
                continue
            parts = line.split(",", 2)
            if len(parts) == 3:                      # host,port,text (older format)
                host = host or parts[0].strip()
                parts = parts[1:]
            if len(parts) != 2 or not parts[0].strip().isdigit() or not parts[1]:
                sys.exit("Can't read line in %s: %s" % (path, line))
            seq.append((int(parts[0]), parts[1]))
    if not seq:
        sys.exit("No knocks in %s" % path)
    return host, delay, seq


def removal(name):
    return [
        "# Remove rules and address lists left by an earlier PortKnocker setup for \"%s\"" % name,
        "/ip firewall filter remove [find where comment~%s]" % ros_string("^PortKnocker: %s - " % name),
        "/ip firewall address-list remove [find where list~%s]" % ros_string("^pk-%s-" % name),
    ]


def rules(a, seq):
    name, chain = a.name, "pk-" + a.name
    tag = lambda text: "comment=" + ros_string("PortKnocker: %s - %s" % (name, text))
    knock_ports = ",".join(str(p) for p, _ in seq)
    out = ["", "# Knock rules, in their own chain \"%s\"" % chain, "/ip firewall filter"]

    if a.block_time != "0":
        out.append("add chain=%s action=drop protocol=udp dst-port=%s src-address-list=%s-blocked %s"
                   % (chain, knock_ports, chain, tag("blocked IPs can't knock")))

    for i, (port, text) in enumerate(seq, 1):
        last = i == len(seq)
        target = "%s-allowed" % chain if last else "%s-step%d" % (chain, i)
        timeout = a.open_time if last else a.step_time
        source = "" if i == 1 else " src-address-list=%s-step%d" % (chain, i - 1)
        out.append("add chain=%s action=add-src-to-address-list protocol=udp dst-port=%d packet-size=%d "
                   "content=%s%s address-list=%s address-list-timeout=%s %s"
                   % (chain, port, IP_UDP_HEADERS + len(text.encode()), ros_string(text), source,
                      target, timeout, tag("knock %d/%d" % (i, len(seq)))))

    for proto, ports in (("tcp", a.tcp), ("udp", a.udp)):
        if not ports:
            continue
        p = ",".join(ports)
        out.append("add chain=%s action=accept protocol=%s dst-port=%s connection-state=new "
                   "src-address-list=%s-allowed %s" % (chain, proto, p, chain, tag("open %s %s after knock" % (proto, p))))
        if a.block_time != "0":
            out.append("add chain=%s action=add-src-to-address-list protocol=%s dst-port=%s connection-state=new "
                       "address-list=%s-blocked address-list-timeout=%s log=yes log-prefix=\"PK-%s blocked\" %s"
                       % (chain, proto, p, chain, a.block_time, name, tag("block IPs that skip the knock")))
        out.append("add chain=%s action=drop protocol=%s dst-port=%s connection-state=new %s"
                   % (chain, proto, p, tag("closed without knock")))

    iface = " in-interface-list=%s" % a.interface_list if a.interface_list else ""
    jump = "add chain=input action=jump jump-target=%s%s %s" % (chain, iface, tag("jump"))
    out += [
        "",
        "# Send incoming traffic through the knock chain - placed above your other input rules",
        "{",
        "  :local first [/ip firewall filter find where chain=\"input\" dynamic=no]",
        "  :if ([:len $first] > 0) do={",
        "    /ip firewall filter %s place-before=[:pick $first 0]" % jump,
        "  } else={",
        "    /ip firewall filter %s" % jump,
        "  }",
        "}",
    ]
    return out


def main():
    ap = argparse.ArgumentParser(
        description="Generate MikroTik port knocking rules and the matching PortKnocker connection.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("Examples:", 1)[1].join(["Examples:", ""]))
    ap.add_argument("--name", required=True, help="short name, used in comments and list names (letters, digits, - _)")
    ap.add_argument("--host", default="", help="router's public IP or host name (written to the .knock file)")
    ap.add_argument("--ports", default="", help="TCP ports to protect, e.g. 22,8291 (SSH, Winbox)")
    ap.add_argument("--udp-ports", default="", help="UDP ports to protect, e.g. 51820 (WireGuard)")
    ap.add_argument("--steps", type=int, default=4, help="number of knocks (default 4)")
    ap.add_argument("--from-knock", metavar="FILE", help="use the sequence from an existing .knock file")
    ap.add_argument("--step-time", type=duration, default="10s", help="max time between knocks (default 10s)")
    ap.add_argument("--open-time", type=duration, default="1h",
                    help="how long the ports stay open for your IP after a knock (default 1h)")
    ap.add_argument("--block-time", type=duration, default="10m",
                    help="block IPs that hit the ports without knocking (default 10m, 0 = don't block)")
    ap.add_argument("--interface-list", default="WAN",
                    help="only filter traffic from this interface list (default WAN; \"\" = all interfaces)")
    ap.add_argument("--delay", type=int, default=500, help="client pause between knocks in ms (default 500)")
    ap.add_argument("--out", default=".", help="folder for the generated files (default: current folder)")
    ap.add_argument("--install", action="store_true",
                    help="also copy the .knock file into the .config folders of MacOS/, Windows/ and Bash/")
    ap.add_argument("--remove", action="store_true", help="only generate commands that remove the rules")
    a = ap.parse_args()

    if not re.fullmatch(r"[A-Za-z0-9_-]{1,24}", a.name):
        sys.exit("--name: use 1-24 letters, digits, '-' or '_'")
    a.name = a.name.lower()
    now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
    header = ["# PortKnocker - MikroTik port knocking rules for \"%s\"" % a.name,
              "# Generated %s by Tools/mikrotik_rules.py (%s)" % (now, PROJECT_URL)]
    os.makedirs(a.out, exist_ok=True)
    rsc_path = os.path.join(a.out, a.name + ".rsc")

    if a.remove:
        with open(rsc_path, "w") as fh:
            fh.write("\n".join(header + [""] + removal(a.name)) + "\n")
        print("Wrote %s - run it on the router to remove the \"%s\" knock rules." % (rsc_path, a.name))
        return

    a.tcp = parse_ports(a.ports, "--ports")
    a.udp = parse_ports(a.udp_ports, "--udp-ports")
    if not a.tcp and not a.udp:
        sys.exit("Say which ports to protect: --ports 22,8291 and/or --udp-ports 51820")

    host, delay = a.host, a.delay
    if a.from_knock:
        file_host, delay, seq = read_knock_file(a.from_knock)
        host = host or file_host
    else:
        if not 2 <= a.steps <= 10:
            sys.exit("--steps: use 2-10 knocks")
        protected = {int(p) for p in a.tcp + a.udp if p.isdigit()}
        seq = random_sequence(a.steps, protected)

    protected_desc = ", ".join(["TCP " + ",".join(a.tcp)] * bool(a.tcp) + ["UDP " + ",".join(a.udp)] * bool(a.udp))
    lines = header + [
        "#",
        "# Knock sequence (UDP packets, in this order, at most %s apart):" % a.step_time,
    ] + ["#   %d. port %d, text %s" % (i, p, ros_string(t)) for i, (p, t) in enumerate(seq, 1)] + [
        "# After a correct knock your IP may open new connections to %s for %s." % (protected_desc, a.open_time),
        "# Without it those ports are closed" + (
            "; an IP that tries them without knocking is blocked for %s." % a.block_time
            if a.block_time != "0" else "."),
        "#",
        "# How to use: open a New Terminal in Winbox (or SSH) and paste this whole file,",
        "# or upload it in Files and run:  /import file-name=%s.rsc" % a.name,
        "",
    ] + removal(a.name) + rules(a, seq)

    with open(rsc_path, "w") as fh:
        fh.write("\n".join(lines) + "\n")

    knock_path = os.path.join(a.out, a.name + ".knock")
    knock_text = "\n".join([
        "# PortKnocker connection - generated %s for MikroTik rules \"%s\"" % (now, a.name),
        "name  = %s" % a.name,
        "host  = %s" % (host or "CHANGE-ME-router-address"),
        "delay = %d" % delay,
        "# port,text - one UDP packet per line, sent in this order",
    ] + ["%d,%s" % (p, t) for p, t in seq]) + "\n"
    with open(knock_path, "w") as fh:
        fh.write(knock_text)
    os.chmod(knock_path, 0o600)

    print("Wrote:")
    print("  %s   <- run on the MikroTik" % rsc_path)
    print("  %s <- connection for the PortKnocker apps (keep it private)" % knock_path)
    print()
    print("Knock sequence: " + "  ".join("%d:%s" % (p, t) for p, t in seq))
    if not host:
        print("Note: no --host given - edit 'host =' in %s." % knock_path)

    if a.install:
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        for part in ("MacOS", "Windows", "Bash"):
            folder = os.path.join(root, part, ".config")
            os.makedirs(folder, mode=0o700, exist_ok=True)
            target = os.path.join(folder, a.name + ".knock")
            shutil.copy2(knock_path, target)
            print("Installed: " + target)

if __name__ == "__main__":
    main()
