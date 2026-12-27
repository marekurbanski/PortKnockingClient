#!/bin/bash
# PortKnocker for the command line (macOS / Linux).
# Sends the knock sequence of a saved connection: UDP packets with a short text, one by one.
#
#   ./knock.sh                  list saved connections
#   ./knock.sh office           knock using .config/office.knock (next to this script)
#   ./knock.sh path/to/file     knock using any .knock file (old "ip,port,text" files work too)
#   ./knock.sh --new office     create a new connection from a template and open it in an editor
#   ./knock.sh --folder         print the folder with the connections
#
# File format (same as the macOS and Windows apps):
#   name  = Office router
#   host  = 203.0.113.10
#   delay = 500                 # milliseconds between packets
#   41234,K                     # port,text - one UDP packet per line, in this order
#   52011,n

# Connections live in the .config folder next to this script (git ignores it).
# Set PORTKNOCKER_DIR to use another folder.
SELF="$0"
while [ -L "$SELF" ]; do
    link=$(readlink "$SELF")
    case "$link" in /*) SELF="$link" ;; *) SELF="$(dirname "$SELF")/$link" ;; esac
done
SCRIPT_DIR=$(cd "$(dirname "$SELF")" && pwd)
CONF_DIR="${PORTKNOCKER_DIR:-$SCRIPT_DIR/.config}"

usage() {
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
}

list_connections() {
    mkdir -p "$CONF_DIR"
    echo "Connections in $CONF_DIR:"
    local found=0 f name
    for f in "$CONF_DIR"/*.knock; do
        [ -f "$f" ] || continue
        found=1
        name=$(sed -n 's/^[[:space:]]*name[[:space:]]*=[[:space:]]*//p' "$f" | head -n1)
        printf "  %-20s %s\n" "$(basename "$f" .knock)" "${name}"
    done
    [ $found = 1 ] || echo "  (none yet - create one with: $0 --new <name>)"
}

new_connection() {
    local name="$1" file
    [ -n "$name" ] || { echo "Usage: $0 --new <name>"; exit 1; }
    mkdir -p "$CONF_DIR"
    file="$CONF_DIR/$name.knock"
    if [ -e "$file" ]; then
        echo "$file already exists."
    else
        cat > "$file" <<EOF
# PortKnocker connection
name  = $name
host  = 203.0.113.10
delay = 500
# port,text - one UDP packet per line, sent in this order
# (use the sequence printed by Tools/mikrotik_rules.py)
41234,K
52011,n
33870,7
EOF
        echo "Created $file"
    fi
    "${EDITOR:-nano}" "$file"
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# Is this a "key = value" settings line (and not a knock line with '=' in its text)?
is_setting() {
    [[ "$1" == *=* && "${1%%=*}" != *,* ]]
}

# Sends one UDP packet. Uses bash's built-in /dev/udp, or nc if that isn't available.
send_udp() {
    local host="$1" port="$2" text="$3"
    if (printf '%s' "$text" > "/dev/udp/$host/$port") 2>/dev/null; then
        return 0
    fi
    command -v nc >/dev/null 2>&1 || { echo "Error: can't send UDP to $host:$port (no /dev/udp support and no nc)." >&2; return 1; }
    printf '%s' "$text" | nc -u -w1 "$host" "$port"
}

knock() {
    local file="$1" host="" delay=500 name line key value a b c h p t sent=0 n=0 pause
    name=$(basename "$file" .knock)

    # First pass: read the settings and count the packets.
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(trim "${line%$'\r'}")
        case "$line" in ''|\#*|\;*) continue ;; esac
        if is_setting "$line"; then
            key=$(trim "${line%%=*}"); value=$(trim "${line#*=}")
            case "$key" in
                name)  name="$value" ;;
                host)  host="$value" ;;
                delay) delay="$value" ;;
                vpn|vpn_delay|check_host|ping_every|reconnect_after|direct_ok|routing|route) ;;   # used by the macOS app only
                *) echo "Error: unknown setting '$key' in $file" >&2; exit 1 ;;
            esac
        else
            n=$((n + 1))
        fi
    done < "$file"

    [[ "$delay" =~ ^[0-9]+$ ]] || { echo "Error: delay must be a number of milliseconds" >&2; exit 1; }
    [ $n -gt 0 ] || { echo "Error: no knocks in $file" >&2; exit 1; }
    # Seconds with a dot (e.g. 0.500), computed without awk/printf: those use the system locale
    # and would give "0,500" with Polish or German settings, which sleep doesn't accept.
    delay=$((10#$delay))
    pause="$((delay / 1000)).$(printf '%03d' $((delay % 1000)))"

    echo "Knocking on $name..."
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(trim "${line%$'\r'}")
        case "$line" in ''|\#*|\;*) continue ;; esac
        is_setting "$line" && continue

        IFS=',' read -r a b c <<< "$line"
        if [[ "$line" == *,*,* ]]; then
            h=$(trim "$a"); p=$(trim "$b"); t="$c"          # host,port,text (older format)
            [ -n "$h" ] || h="$host"
        else
            h="$host"; p=$(trim "$a"); t="$b"               # port,text
        fi
        [ -n "$h" ] || { echo "Error: no host - add 'host = <router address>' to $file" >&2; exit 1; }
        if ! [[ "$p" =~ ^[0-9]+$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
            echo "Error: '$p' is not a port number in line: $line" >&2; exit 1
        fi
        [ -n "$t" ] || { echo "Error: nothing to send in line: $line" >&2; exit 1; }

        sent=$((sent + 1))
        echo "  $sent/$n  '$t' -> $h:$p"
        send_udp "$h" "$p" "$t" || exit 1
        [ $sent -lt $n ] && LC_ALL=C sleep "$pause"
    done < "$file"
    echo "Done - $sent packets sent. You can connect now."
}

case "${1:-}" in
    "")              list_connections ;;
    -h|--help)       usage ;;
    --folder)        mkdir -p "$CONF_DIR"; echo "$CONF_DIR" ;;
    --new)           new_connection "${2:-}" ;;
    *)
        target="$1"
        if [ -f "$target" ]; then
            knock "$target"
        elif [ -f "$CONF_DIR/$target.knock" ]; then
            knock "$CONF_DIR/$target.knock"
        else
            echo "No connection '$target'." >&2
            list_connections >&2
            exit 1
        fi
        ;;
esac
