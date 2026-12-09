#!/bin/bash
# EFA RX/TX throughput per device.
# Usage: efa_stats.sh [-v] [interval_sec] [samples]   (default 30 1; samples 0 = until Ctrl-C)
#   -v  also show packet rates, RDMA, health counters and resources
VERBOSE=0
while getopts "vh" opt; do
    case $opt in
        v) VERBOSE=1 ;;
        *) echo "Usage: $0 [-v] [interval_sec] [samples]"; [ "$opt" = h ]; exit ;;
    esac
done
shift $((OPTIND-1))
INTERVAL=${1:-30}
SAMPLES=${2:-1}
IB=${IB_SYSFS:-/sys/class/infiniband}

declare -A prev cur

read_counters() {
    local d f
    cur=()
    for d in "$IB"/*; do
        for f in "$d"/hw_counters/* "$d"/ports/*/hw_counters/*; do
            [ -f "$f" ] && cur["${d##*/}:${f##*/}"]=$(< "$f")
        done
    done
}

rate_line() {   # label dev byte_counter pkt_counter seconds
    local k="$2:$3" pk="$2:$4" b p=0
    [ -n "${cur[$k]}" ] || return 0
    b=$(( ${cur[$k]} - ${prev[$k]:-0} ))
    [ -n "$4" ] && [ -n "${cur[$pk]}" ] && p=$(( ${cur[$pk]} - ${prev[$pk]:-0} ))
    awk -v l="$1" -v b="$b" -v p="$p" -v s="$5" 'BEGIN {
        printf "  %-11s %10.1f MB/s %8.2f Gbit/s", l, b/s/1e6, b*8/s/1e9
        if (p > 0) printf " %10.0f pkt/s %7.0f B/pkt", p/s, b/p
        printf "\n" }'
}

health_line() {  # dev counter
    local k="$1:$2" d flag=""
    [ -n "${cur[$k]}" ] || return 0
    d=$(( ${cur[$k]} - ${prev[$k]:-0} ))
    [ "$d" -gt 0 ] && flag="  <-- increasing"
    printf "  %-28s new %8d   total %12d%s\n" "$2" "$d" "${cur[$k]}" "$flag"
}

read_counters
t0=$(date +%s.%N)
n=0
while :; do
    prev=()
    for k in "${!cur[@]}"; do prev[$k]=${cur[$k]}; done
    sleep "$INTERVAL"
    read_counters
    t1=$(date +%s.%N)
    secs=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.3f", b-a}')
    t0=$t1

    if [ "$VERBOSE" -eq 0 ]; then
        for d in "$IB"/*; do
            dev=${d##*/}
            rx="$dev:rx_bytes"; tx="$dev:tx_bytes"
            awk -v t="$(date +%T)" -v dev="$dev" -v s="$secs" \
                -v r=$(( ${cur[$rx]:-0} - ${prev[$rx]:-0} )) \
                -v x=$(( ${cur[$tx]:-0} - ${prev[$tx]:-0} )) \
                'BEGIN {printf "%s  %-12s RX %10.1f MB/s   TX %10.1f MB/s\n", t, dev, r/s/1e6, x/s/1e6}'
        done
    else
        printf '\n===== %s  %s  (%.1f s average) =====\n' "$(hostname -s)" "$(date '+%F %T')" "$secs"
        res=$(rdma resource show 2>/dev/null)
        for d in "$IB"/*; do
            dev=${d##*/}
            printf '\n[%s]\n Throughput\n' "$dev"
            rate_line RX           "$dev" rx_bytes         rx_pkts "$secs"
            rate_line TX           "$dev" tx_bytes         tx_pkts "$secs"
            rate_line "RDMA read"  "$dev" rdma_read_bytes  ""      "$secs"
            rate_line "RDMA write" "$dev" rdma_write_bytes ""      "$secs"
            echo " Health"
            for c in rx_drops retrans_pkts retrans_timeout_events unresponsive_remote_events \
                     impaired_remote_conn_events rdma_read_wr_err rdma_write_wr_err cmds_err reg_mr_err; do
                health_line "$dev" "$c"
            done
            awk -v dev="$dev:" '$2 == dev {
                for (i = 3; i < NF; i += 2) v[$i] = $(i+1)
                printf " Resources\n  QP %s   CQ %s   PD %s   MR %s\n", v["qp"], v["cq"], v["pd"], v["mr"] }' <<< "$res"
        done
    fi
    n=$((n+1))
    [ "$SAMPLES" -ne 0 ] && [ "$n" -ge "$SAMPLES" ] && break
done
