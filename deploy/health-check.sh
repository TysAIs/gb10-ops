#!/usr/bin/env bash
# Read-only health and drift check for GB10 nodes under this standard.
#
# Nothing here changes a node: every probe is a read. Run it after an
# update cycle (docs/UPDATE-CYCLE.md section 6), on a schedule, or
# whenever a node feels slow: the EC latch checks (RTC advance,
# STA_UNSYNC, fan speed, chrony state) catch the silent 611 MHz
# latch described in docs/UPDATE-CYCLE.md section 5.
#
# Usage:
#   bash deploy/health-check.sh node1 node2 [node3 ...]
#   GB10_HOSTS="node1 node2" bash deploy/health-check.sh
#   SSH_USER=gb10 bash deploy/health-check.sh node1 node2
#
# Hosts are reached as $SSH_USER@<host> (default user: gb10). Example
# hostnames are examples; substitute your own.
#
# Exit codes: 0 all checks pass, 1 findings (drift, warnings, or a
#             latched node), 2 error (a host could not be read).

set -uo pipefail

SSH_USER="${SSH_USER:-gb10}"
HOSTS=()
for arg in "$@"; do
    case "$arg" in
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) HOSTS+=("$arg") ;;
    esac
done
if [ ${#HOSTS[@]} -eq 0 ] && [ -n "${GB10_HOSTS:-}" ]; then
    read -ra HOSTS <<< "$GB10_HOSTS"
fi
if [ ${#HOSTS[@]} -eq 0 ]; then
    echo "Usage: bash $0 <host> [<host> ...]   (or set GB10_HOSTS)" >&2
    exit 2
fi

REMOTE=$(mktemp "${TMPDIR:-/tmp}/gb10-health.XXXXXX.sh")
trap 'rm -f "$REMOTE"' EXIT

cat > "$REMOTE" <<'REMOTE_SCRIPT'
# Runs ON the GB10 node. Read-only. Prints key=value lines.
set -u
kv() { echo "$1=$2"; }

kv kernel "$(uname -r)"
kv pagesize "$(getconf PAGESIZE)"
os="$(. /etc/os-release 2>/dev/null; echo "${VERSION_ID:-unknown}")"
dgx=""
[ -r /etc/dgx-release ] && dgx="$(head -1 /etc/dgx-release 2>/dev/null)"
kv os "$os"
kv dgx "${dgx:-unknown}"
kv driver "$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)"
# EC firmware: best effort via fwupd; the EC device is not always exposed.
ec="$(fwupdmgr get-devices 2>/dev/null | awk '/Embedded Controller/{f=1} f&&/Version:/{print $2; exit}')"
kv ec "${ec:-unknown}"
kv grub_default "$(grep -E '^[[:space:]]*GRUB_DEFAULT=' /etc/default/grub 2>/dev/null | head -1 | cut -d= -f2- | tr -d '"')"
if grep -qw 'kho=off' /proc/cmdline; then kv kho off; else kv kho MISSING; fi
kv userns "$(sysctl -n user.max_user_namespaces 2>/dev/null)"
kv mptcp "$(sysctl -n net.mptcp.enabled 2>/dev/null)"
if sudo -n nft list table inet gb10filter >/dev/null 2>&1; then
    kv nft present
elif nft list table inet gb10filter >/dev/null 2>&1; then
    kv nft present
else
    kv nft unknown-or-absent
fi
kv cap_gpu "$(systemctl is-active gb10-clock-cap 2>/dev/null)"
kv cap_cpu "$(systemctl is-active gb10-cpu-cap 2>/dev/null)"
kv target "$(systemctl get-default 2>/dev/null)"
kv rdma_active "$(rdma link 2>/dev/null | grep -c 'state ACTIVE')"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:8000/health 2>/dev/null)"
kv serving8000 "${code:-no-listener}"

# --- Time sync / EC latch checks (docs/UPDATE-CYCLE.md section 5) ---
kv chrony "$(systemctl is-active chrony 2>/dev/null)"
kv timesyncd "$(systemctl is-active systemd-timesyncd 2>/dev/null)"
leap="$(chronyc tracking 2>/dev/null | awk -F': ' '/Leap status/{print $2}')"
kv leap "${leap:-unknown}"
if [ -r /etc/chrony/chrony.conf ]; then
    if grep -qE '^[[:space:]]*rtcsync' /etc/chrony/chrony.conf; then
        kv rtcsync ARMED
    else
        kv rtcsync clear
    fi
else
    kv rtcsync no-chrony-conf
fi
unsync="$(python3 - <<'PY' 2>/dev/null
import ctypes
class timex(ctypes.Structure):
    _fields_ = [("modes", ctypes.c_uint), ("offset", ctypes.c_long), ("freq", ctypes.c_long),
                ("maxerror", ctypes.c_long), ("esterror", ctypes.c_long), ("status", ctypes.c_int)] + [(f"p{i}", ctypes.c_long) for i in range(21)]
tx = timex()
ctypes.CDLL("libc.so.6").adjtimex(ctypes.byref(tx))
print(bool(tx.status & 0x40))
PY
)"
kv sta_unsync "${unsync:-unknown}"
if [ -r /sys/class/rtc/rtc0/since_epoch ]; then
    a="$(cat /sys/class/rtc/rtc0/since_epoch)"
    sleep 5
    b="$(cat /sys/class/rtc/rtc0/since_epoch)"
    if [ "$b" -gt "$a" ]; then kv rtc advancing; else kv rtc FROZEN; fi
else
    kv rtc absent
fi
kv rtc_devs "$(ls /dev/rtc* 2>/dev/null | wc -l)"
fan=""
for f in /sys/bus/acpi/devices/PNP0C0B:*/fan_speed_rpm; do
    [ -r "$f" ] && fan="$(cat "$f" 2>/dev/null)"
done
kv fan_rpm "${fan:-n/a}"
REMOTE_SCRIPT

FINDINGS=0
ERRORS=0
ANSWERED=0
SEEN_KERNELS=""
SEEN_PAGES=""
SEEN_DRIVERS=""
OUTDIR=$(mktemp -d "${TMPDIR:-/tmp}/gb10-health-out.XXXXXX")
trap 'rm -f "$REMOTE"; rm -rf "$OUTDIR"' EXIT

for host in "${HOSTS[@]}"; do
    out="$OUTDIR/$host.txt"
    if ! ssh -o ConnectTimeout=8 "$SSH_USER@$host" 'bash -s' < "$REMOTE" > "$out" 2>"$OUTDIR/$host.err"; then
        echo "== $host: ERROR (unreachable or probe failed)"
        sed 's/^/   /' "$OUTDIR/$host.err" | head -3
        ERRORS=1
        continue
    fi
    ANSWERED=$((ANSWERED + 1))
    get() { grep -E "^$1=" "$out" | head -1 | cut -d= -f2-; }
    kernel="$(get kernel)"; page="$(get pagesize)"; driver="$(get driver)"
    SEEN_KERNELS="$SEEN_KERNELS $kernel"; SEEN_PAGES="$SEEN_PAGES $page"; SEEN_DRIVERS="$SEEN_DRIVERS $driver"
    echo "== $host"
    echo "   kernel=$kernel pagesize=$page driver=$driver os=$(get os) dgx=$(get dgx) ec=$(get ec)"
    echo "   grub_default=$(get grub_default) kho=$(get kho) caps gpu=$(get cap_gpu) cpu=$(get cap_cpu) target=$(get target)"
    echo "   hardening userns=$(get userns) mptcp=$(get mptcp) nft=$(get nft) rdma_active=$(get rdma_active) serving8000=$(get serving8000)"
    echo "   time chrony=$(get chrony) timesyncd=$(get timesyncd) leap=$(get leap) rtcsync=$(get rtcsync) sta_unsync=$(get sta_unsync) rtc=$(get rtc) rtc_devs=$(get rtc_devs) fan_rpm=$(get fan_rpm)"

    # Per-node verdicts. A wrong value is a finding, never silently passed.
    [ "$(get kho)" = "off" ] || { echo "   FINDING: kho=off missing from /proc/cmdline"; FINDINGS=1; }
    case "$(get grub_default)" in
        *saved*|"") echo "   FINDING: GRUB_DEFAULT is not an explicit entry"; FINDINGS=1 ;;
    esac
    [ "$(get userns)" = "0" ] || { echo "   FINDING: user.max_user_namespaces != 0 (hardening drift)"; FINDINGS=1; }
    [ "$(get mptcp)" = "0" ] || { echo "   FINDING: net.mptcp.enabled != 0 (hardening drift)"; FINDINGS=1; }
    [ "$(get cap_gpu)" = "active" ] || { echo "   FINDING: gb10-clock-cap not active"; FINDINGS=1; }
    [ "$(get cap_cpu)" = "active" ] || { echo "   FINDING: gb10-cpu-cap not active"; FINDINGS=1; }
    [ "$(get target)" = "multi-user.target" ] || { echo "   FINDING: default target is not multi-user.target"; FINDINGS=1; }
    # Latch checks.
    if [ "$(get rtc)" = "FROZEN" ]; then
        echo "   FINDING: HARDWARE CLOCK FROZEN: this node is EC-latched. Recovery: shutdown, AC out 1-5 minutes, power on, then the time-sync fix (docs/UPDATE-CYCLE.md section 5)"
        FINDINGS=1
    fi
    [ "$(get rtcsync)" = "ARMED" ] && { echo "   FINDING: rtcsync armed in chrony.conf: kernel RTC writes are live, the latch trigger"; FINDINGS=1; }
    [ "$(get timesyncd)" = "active" ] && { echo "   FINDING: systemd-timesyncd active: its first-sync report arms kernel RTC writes"; FINDINGS=1; }
    if [ "$(get chrony)" = "active" ] && [ "$(get sta_unsync)" != "True" ]; then
        echo "   FINDING: chrony active but STA_UNSYNC is not set: the kernel believes the clock is synchronised and will write the RTC"
        FINDINGS=1
    fi
    [ "$(get fan_rpm)" = "0" ] && { echo "   FINDING: ACPI fan reads 0 RPM: possible latch symptom (check the RTC line above)"; FINDINGS=1; }
done

# Uniformity across the nodes that answered (only meaningful with 2+).
uniq_count() { echo $1 | tr ' ' '\n' | sort -u | wc -l; }
if [ "$ANSWERED" -gt 1 ]; then
    if [ "$(uniq_count "$SEEN_KERNELS")" -gt 1 ] || [ "$(uniq_count "$SEEN_PAGES")" -gt 1 ] || [ "$(uniq_count "$SEEN_DRIVERS")" -gt 1 ]; then
        echo "FINDING: nodes disagree on kernel, page size, or driver (mixed stack is an error state)"
        FINDINGS=1
    fi
fi

if [ "$ERRORS" -eq 1 ]; then
    echo "verdict ERROR (at least one node could not be read)"
    exit 2
fi
if [ "$FINDINGS" -eq 1 ]; then
    echo "verdict FINDINGS (see above)"
    exit 1
fi
echo "verdict HEALTHY"
exit 0
