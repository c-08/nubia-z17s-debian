#!/bin/sh
# =============================================================================
#  Z17S 异常爬升监视器 v2
#
#  v1 的问题：THRESH=4 的绝对阈值。2026-12-05 21:03 那次崩溃 load 只到 1.86，
#  监视器完全没触发，D 状态现场一个都没留下。
#
#  v2 改为「连续爬升」触发：
#    load 连续 3 次采样（约 6s）单调上升，且累计涨幅 > 0.30  → 立即 dump
#  这正好对应两次崩溃前看到的模式（每 10s 涨 0.2~0.7，15~30s 后死）。
#
#  dump 内容：
#    · 所有 D 状态进程的 wchan + 内核栈 + cmdline
#    · /proc/softirqs（NET_RX 暴涨说明网络软中断卡住）
#    · /proc/interrupts 里 ath10k / ufs / glink 的计数（停止增长说明对应控制器挂死）
#  双通道输出：/var/log/z17s-dwatch.log + /dev/console（串口，设备半死也能留证）
# =============================================================================
LOG=/var/log/z17s-dwatch.log
INTERVAL=${INTERVAL:-2}
MAXDUMP=${MAXDUMP:-12}
BASELINE_DELAY=${BASELINE_DELAY:-45}
RISE_STEPS=${RISE_STEPS:-3}
RISE_DELTA=${RISE_DELTA:-30}      # 单位 1/100 load，即 0.30

log()  { printf '%s\n' "$*" >> "$LOG" 2>/dev/null; }
cons() { printf '%s\n' "$*" > /dev/console 2>/dev/null || true; }

count_d() {
    _c=0
    for p in /proc/[0-9]*; do
        s=$(awk '{print $3}' "$p/stat" 2>/dev/null)
        [ "$s" = "D" ] && _c=$((_c+1))
    done
    echo "$_c"
}

dump() {
    reason=$1
    {
        echo "===== Z17SDW DUMP [$reason] uptime=$(cut -d' ' -f1 /proc/uptime)s load=$(cat /proc/loadavg) ====="
        echo "--- D-state ---"
        for p in /proc/[0-9]*; do
            [ -r "$p/stat" ] || continue
            s=$(awk '{print $3}' "$p/stat" 2>/dev/null)
            [ "$s" = "D" ] || continue
            pid=${p#/proc/}
            echo "PID $pid ($(cat "$p/comm" 2>/dev/null)) wchan=$(cat "$p/wchan" 2>/dev/null)"
            tr '\0' ' ' < "$p/cmdline" 2>/dev/null | cut -c1-120 | sed 's/^/  cmd: /'
            sed 's/^/  /' "$p/stack" 2>/dev/null
        done
        echo "--- softirqs (head + NET_RX/BLOCK/SCHED) ---"
        head -1 /proc/softirqs
        grep -E "NET_RX|NET_TX|BLOCK|SCHED|RCU" /proc/softirqs
        echo "--- irq: ath10k/ufs/glink/ipa ---"
        grep -iE "ath10k|wcn|ufs|sdhci|glink|ipa" /proc/interrupts | head -12
        echo "--- meminfo ---"
        grep -E "MemFree|MemAvailable|Dirty|Writeback|Slab|SReclaimable" /proc/meminfo
        echo "===== Z17SDW END ====="
    } 2>&1 | while IFS= read -r line; do
        printf '%s\n' "$line" >> "$LOG"
        printf '%s\n' "$line" > /dev/console 2>/dev/null
    done
}

log "v2 start interval=$INTERVAL rise=${RISE_STEPS}x0.$RISE_DELTA maxdump=$MAXDUMP delay=$BASELINE_DELAY"
cons "Z17SDW v2 start"

# 避开开机负载高峰（开机后 load 会自然爬升到 3~4，属于正常）
sleep "$BASELINE_DELAY"

prev=0
base=0
rise=0
dumped=0

while :; do
    cur=$(awk '{printf "%d", $1*100}' /proc/loadavg 2>/dev/null)
    [ -z "$cur" ] && { sleep "$INTERVAL"; continue; }

    if [ "$cur" -gt "$prev" ]; then
        [ "$rise" -eq 0 ] && base=$prev
        rise=$((rise + 1))
    else
        rise=0
    fi

    if [ "$rise" -ge "$RISE_STEPS" ] && [ $((cur - base)) -ge "$RISE_DELTA" ]; then
        d=$(count_d)
        cons "Z17SDW RISE ${base}c->${cur}c D=$d"
        log  "RISE ${base}c->${cur}c D=$d"
        dump "rise ${base}c->${cur}c d=$d"
        dumped=$((dumped + 1))
        rise=0
        prev=$cur
        if [ "$dumped" -ge "$MAXDUMP" ]; then
            log "maxdump=$MAXDUMP reached, switching to log-only"
            cons "Z17SDW maxdump reached"
        fi
        sleep 10
        continue
    fi

    prev=$cur
    sleep "$INTERVAL"
done
