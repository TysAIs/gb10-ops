#!/usr/bin/env bash
# GB10 clock-cap sweep: research tool, NOT the standard.
# The standard is 2200 MHz (deploy/apply-2200.sh). This sweep measures
# other caps for comparison and always restores 2200 MHz on exit.
# Uses llama-benchy (the correct tool): pp=2048, tg=128, 3 runs per cap.
# A cap that fails to apply, or a failed llama-benchy run, aborts the sweep:
# the numbers are only meaningful under the cap they are labelled with.
# 2200 MHz is restored on exit either way.
#
# Required environment (use YOUR nodes / endpoint / model):
#   NODES="gb10@node1 gb10@node2"            # every node in the setup, any count
#   VLLM_URL=http://node1:8000/v1            # serving endpoint
#   MODEL=<served model name>
# Optional:
#   CAPS="2000 2100 2200"                    # caps to test
#
# NODES takes any number of hosts. The old two-variable form (NODE1/NODE2)
# still works if NODES is unset.

set -uo pipefail

if [ -z "${NODES:-}" ]; then
    if [ -n "${NODE1:-}" ] && [ -n "${NODE2:-}" ]; then
        NODES="$NODE1 $NODE2"
    fi
fi
: "${NODES:?set NODES, e.g. NODES=\"gb10@node1 gb10@node2\"}"
: "${VLLM_URL:?set VLLM_URL, e.g. http://node1:8000/v1}"
: "${MODEL:?set MODEL to the served model name}"
CAPS="${CAPS:-2000 2100 2200}"
RESULTS_DIR="/tmp/sweep-results-$(date +%Y%m%d-%H%M%S)"

read -ra HOSTS <<< "$NODES"
if [ ${#HOSTS[@]} -lt 1 ]; then
    echo "ERROR: NODES is empty" >&2
    exit 1
fi
NODE_COUNT=${#HOSTS[@]}

mkdir -p "$RESULTS_DIR"
log() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$RESULTS_DIR/sweep.log"; }

set_cap() {
    local mhz=$1 host failed=0
    log "Setting cap to ${mhz} MHz on ${NODE_COUNT} node(s)..."
    for host in "${HOSTS[@]}"; do
        if ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=no "$host" "sudo nvidia-smi -lgc 0,$mhz" 2>&1 | grep -q "All done"; then
            log "  $host: OK"
        else
            log "  $host: FAILED"
            failed=1
        fi
    done
    # A cap that did not apply makes every number that follows wrong, so the
    # sweep aborts instead of reporting a label it never held.
    return $failed
}

restore() {
    local host
    log "Restoring 2200 MHz..."
    for host in "${HOSTS[@]}"; do
        ssh -o StrictHostKeyChecking=no "$host" "sudo nvidia-smi -lgc 0,2200" 2>/dev/null || true
    done
    log "Done."
}
trap restore EXIT INT TERM

log "GB10 Clock-Cap Sweep starting"
log "Nodes: ${NODES}"
log "Results: $RESULTS_DIR"
log ""

for MHZ in $CAPS; do
    log "===== ${MHZ} MHz ====="
    set_cap "$MHZ" || { log "Aborting: cap not applied on every node"; exit 2; }
    sleep 10

    # Background power/temp sampling on the first node
    log "Starting metrics sampling..."
    ssh -o StrictHostKeyChecking=no "${HOSTS[0]}" \
        "for i in \$(seq 1 120); do nvidia-smi --query-gpu=timestamp,power.draw,temperature.gpu,clocks.gr --format=csv,noheader; sleep 2; done" \
        > "$RESULTS_DIR/metrics-${MHZ}.csv" 2>/dev/null &
    METRICS_PID=$!

    log "Running llama-benchy (pp=2048, tg=128, 3 runs)..."
    if ! uvx llama-benchy \
        --base-url "$VLLM_URL" \
        --model "$MODEL" \
        --served-model-name "$MODEL" \
        --pp 2048 \
        --tg 128 \
        --exact-tg \
        --runs 3 \
        --latency-mode generation \
        --format json \
        2>&1 | tee "$RESULTS_DIR/benchy-${MHZ}.json" | tail -20
    then
        kill $METRICS_PID 2>/dev/null || true
        log "ERROR: llama-benchy failed at ${MHZ} MHz; aborting (2200 MHz restored on exit)"
        exit 2
    fi

    kill $METRICS_PID 2>/dev/null || true
    wait $METRICS_PID 2>/dev/null || true

    log "Completed ${MHZ} MHz"
    log ""
    sleep 30  # cooldown
done

log "Sweep complete! Results in $RESULTS_DIR"
