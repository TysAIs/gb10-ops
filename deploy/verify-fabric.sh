#!/usr/bin/env bash
# Read-only fabric verification for GB10 clusters (docs/QUAD-STACK.md).
#
# Automates the verify list in docs/QUAD-STACK.md: link speed on both
# ConnectX-7 twins, RDMA ACTIVE state, RoCE v2 GID readback (exactly
# one IPv4 RoCE v2 GID per port, with its index, so NCCL_IB_GID_INDEX
# can be pinned and re-checked after link flaps), and a jumbo full
# mesh ping. Nothing here changes a node: every probe is a read or a
# ping. Bandwidth (ib_write_bw) is opt-in (IB_WRITE_BW=1) because it
# starts a short-lived server process on one node.
#
# Usage:
#   FABRIC_IPS="192.0.2.11 192.0.2.12 198.51.100.11 198.51.100.12" \
#     bash deploy/verify-fabric.sh node1 node2
#   GB10_HOSTS="node1 node2" FABRIC_IPS="..." bash deploy/verify-fabric.sh
#
# FABRIC_IPS lists every twin IP of every node (both subnets).
# Example IPs are IETF documentation ranges; substitute your own.
# Hosts are reached as $SSH_USER@<host> (default user: gb10).
#
# Exit codes: 0 all checks pass, 1 findings, 2 error (a host could
# not be read, or FABRIC_IPS unset).

set -uo pipefail

SSH_USER="${SSH_USER:-gb10}"
HOSTS=()
for arg in "$@"; do
    case "$arg" in
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        *) HOSTS+=("$arg") ;;
    esac
done
if [ ${#HOSTS[@]} -eq 0 ] && [ -n "${GB10_HOSTS:-}" ]; then
    read -ra HOSTS <<< "$GB10_HOSTS"
fi
if [ ${#HOSTS[@]} -eq 0 ] || [ -z "${FABRIC_IPS:-}" ]; then
    echo "Usage: FABRIC_IPS=\"<every twin IP>\" bash $0 <host> [<host> ...]" >&2
    exit 2
fi
read -ra IPS <<< "$FABRIC_IPS"

REMOTE=$(mktemp "${TMPDIR:-/tmp}/gb10-fabric.XXXXXX.sh")
trap 'rm -f "$REMOTE"' EXIT

cat > "$REMOTE" <<'REMOTE_SCRIPT'
# Runs ON the GB10 node. Read-only. Prints key=value lines.
set -u
kv() { echo "$1=$2"; }
for nd in enp1s0f1np1 enP2p1s0f1np1; do
    kv "speed_$nd" "$(ethtool "$nd" 2>/dev/null | awk -F': ' '/Speed:/{print $2}' | tr -d ' ')"
done
kv rdma "$(rdma link 2>/dev/null | grep -oE '(rocep1s0f1|roceP2p1s0f1)/1 state [A-Z_]+' | tr '\n' ';')"
# RoCE v2 IPv4 GIDs per port: count and indexes. The kernel GID table
# is the record; a pinned NCCL_IB_GID_INDEX must still point at the
# RoCE v2 IPv4 entry after any link flap (spark-ds41f doctor check).
for dev in rocep1s0f1 roceP2p1s0f1; do
    base="/sys/class/infiniband/$dev/ports/1"
    count=0; idxs=""
    if [ -d "$base/gids" ]; then
        for g in "$base"/gids/*; do
            n="${g##*/}"
            t="$(cat "$base/gid_attrs/types/$n" 2>/dev/null)"
            v="$(cat "$g" 2>/dev/null)"
            case "$t" in
                *"RoCE v2"*)
                    case "$v" in
                        *ffff:*.*.*.*|*:ffff:[0-9a-fA-F]*:[0-9a-fA-F]*) count=$((count+1)); idxs="$idxs $n" ;;
                    esac
                    ;;
            esac
        done
    fi
    kv "gid4_$dev" "$count"
    kv "gididx_$dev" "${idxs:- none}"
done
REMOTE_SCRIPT

FINDINGS=0
ERRORS=0

for host in "${HOSTS[@]}"; do
    out="$(mktemp "${TMPDIR:-/tmp}/gb10-fabric-out.XXXXXX")"
    err="$(mktemp "${TMPDIR:-/tmp}/gb10-fabric-err.XXXXXX")"
    if ! ssh -o ConnectTimeout=8 "$SSH_USER@$host" 'bash -s' < "$REMOTE" > "$out" 2> "$err"; then
        echo "== $host: ERROR (unreachable or probe failed)"
        sed 's/^/   /' "$err" | head -3
        ERRORS=1
        rm -f "$out" "$err"
        continue
    fi
    get() { grep -E "^$1=" "$out" | head -1 | cut -d= -f2-; }
    echo "== $host"
    for nd in enp1s0f1np1 enP2p1s0f1np1; do
        sp="$(get "speed_$nd")"
        echo "   link $nd speed=${sp:-unknown}"
        [ "$sp" = "200000Mb/s" ] || { echo "   FINDING: $nd is not at 200G (see docs/QUAD-STACK.md; check the cx7-hotplug flag before swapping hardware)"; FINDINGS=1; }
    done
    echo "   rdma: $(get rdma)"
    case "$(get rdma)" in
        *"rocep1s0f1/1 state ACTIVE"*"roceP2p1s0f1/1 state ACTIVE"*) ;;
        *) echo "   FINDING: both RDMA twins are not ACTIVE"; FINDINGS=1 ;;
    esac
    for dev in rocep1s0f1 roceP2p1s0f1; do
        c="$(get "gid4_$dev")"
        echo "   gids $dev ipv4-rocev2=$c indexes:$(get "gididx_$dev")"
        [ "$c" = "1" ] || { echo "   FINDING: $dev does not hold exactly one IPv4 RoCE v2 GID (pin NCCL_IB_GID_INDEX to the listed index and re-check after link flaps)"; FINDINGS=1; }
    done
    # Jumbo full mesh: every twin IP, from this node. A node's own IPs
    # answer over loopback and prove nothing about the wire; peer IPs
    # are the test.
    fails=0
    for ip in "${IPS[@]}"; do
        if ! ssh -o ConnectTimeout=8 "$SSH_USER@$host" "ping -c 2 -W 2 -M do -s 8972 $ip" >/dev/null 2>&1; then
            echo "   FINDING: jumbo ping failed: $host -> $ip"
            fails=1
        fi
    done
    [ "$fails" -eq 0 ] && echo "   jumbo mesh: all ${#IPS[@]} twin IPs clean from $host"
    [ "$fails" -eq 1 ] && FINDINGS=1
    rm -f "$out" "$err"
done

if [ "${IB_WRITE_BW:-0}" = "1" ] && [ ${#HOSTS[@]} -ge 2 ]; then
    echo "== ib_write_bw (opt-in): run manually between ${HOSTS[0]} and ${HOSTS[1]} per twin;"
    echo "   healthy reference: about 13.0 GB/s (~104 Gb/s) per twin (docs/QUAD-STACK.md)."
    echo "   Server: ib_write_bw -d <device> ; client: ib_write_bw -d <device> <peer-twin-ip>"
else
    echo "note: bandwidth not measured (set IB_WRITE_BW=1 for the ib_write_bw reference procedure)."
fi

if [ "$ERRORS" -eq 1 ]; then
    echo "verdict ERROR (at least one node could not be read)"
    exit 2
fi
if [ "$FINDINGS" -eq 1 ]; then
    echo "verdict FINDINGS (see above)"
    exit 1
fi
echo "verdict FABRIC OK"
exit 0
