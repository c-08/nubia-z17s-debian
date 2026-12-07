#!/bin/sh
# ==========================================================================
# Z17S 冷启动验证（裸跑） -- 每次重启后执行一次
#   sh /root/z17s-coldboot.sh        -> 全部输出追加到 /root/coldboot.log
#   不带任何环境变量，模拟重启后 systemd / 手工会执行的那条命令
# ==========================================================================
LOG=/root/coldboot.log
exec >>"$LOG" 2>&1

sep() { echo "------------------------------------------------------------"; }

sep
echo "=== COLD BOOT  $(date '+%Y-%m-%d %H:%M:%S')  uptime=$(cut -d. -f1 /proc/uptime)s ==="
sep

echo "[0] 前置：ipa 必须未加载（干净启动窗口）"
if lsmod | grep -q '^ipa '; then
  echo "  FAIL: ipa 已加载，不是冷启动窗口，中止"
  echo "=== RESULT: ABORT (ipa already loaded) ==="
  exit 2
fi
echo "  OK: ipa 未加载"

M=$(md5sum /root/ipa-1207-r149.ko 2>/dev/null | cut -d' ' -f1)
echo "[0b] ko md5 = $M"
if [ "$M" = "4c2f576d775094391220c512041ea396" ]; then
  echo "  OK: 与 r149 一致"
else
  echo "  WARN: 不符预期 md5"
fi

echo "[0c] 脚本默认值（应由脚本自身提供，不靠调用方传）"
grep -n '^KO=\|^EARLY=\|^PTINY=' /root/z17s-up.sh | sed 's/^/  /'

echo "[1] 裸跑 sh /root/z17s-up.sh（无环境变量）"
T0=$(date +%s)
sh /root/z17s-up.sh
RC=$?
T1=$(date +%s)
echo "  up.sh rc=$RC  耗时=$((T1-T0))s"

sep
echo "[2] 三条判据"

C1=$(journalctl -k -b 0 --no-pager | grep -c 'no aggregation for RX endpoint 16')
if [ "$C1" = "0" ]; then R1=PASS; else R1=FAIL; fi
echo "  判据1 ep16 配置校验错误数=$C1  -> $R1"

EP16=$(journalctl -k -b 0 --no-pager | grep -a 'ep=16 before=' | head -1)
echo "  判据2 ep16 首读: $EP16"
if [ -z "$EP16" ]; then
  R2=UNKNOWN
elif echo "$EP16" | grep -q 'before=0x0 '; then
  R2=FAIL
elif echo "$EP16" | grep -q 'before=0x0$'; then
  R2=FAIL
else
  R2=PASS
fi
echo "  判据2 -> $R2"

PINGOUT=$(ping -I rmnet0 -c 10 -W 2 -q 223.5.5.5 2>&1 | tail -2)
echo "  判据3 ping:"
echo "$PINGOUT" | sed 's/^/    /'
LOSS=$(echo "$PINGOUT" | grep -o '[0-9]*% packet loss' | grep -o '^[0-9]*' | head -1)
[ -z "$LOSS" ] && LOSS=100
if [ "$LOSS" = "0" ]; then R3=PASS; else R3=FAIL; fi
echo "  判据3 丢包率=${LOSS}%  -> $R3"

sep
echo "[3] 附加证据"
echo "  rmnet0 addr: $(ip -4 -o addr show rmnet0 2>/dev/null | awk '{print $4}')"
echo "  rmnet0 计数:"
ip -s link show rmnet0 2>/dev/null | tail -4 | sed 's/^/    /'
echo "  ch8(下行RX): $(journalctl -k -b 0 --no-pager | grep -a 'ch=8 ' | tail -1)"
echo "  ch5(上行TX): $(journalctl -k -b 0 --no-pager | grep -a 'ch=5 ' | tail -1)"
echo "  DNS: $(getent hosts www.baidu.com 2>/dev/null | head -1)"
echo "  HTTP: $(curl -s -o /dev/null -w 'code=%{http_code} time=%{time_total}s' --max-time 12 http://www.baidu.com 2>&1)"

sep
echo "=== RESULT: 判据1=$R1  判据2=$R2  判据3=$R3 ==="
if [ "$R1" = PASS ] && [ "$R2" = PASS ] && [ "$R3" = PASS ]; then
  echo "=== ALL PASS ==="
else
  echo "=== NOT ALL PASS ==="
fi
sep
