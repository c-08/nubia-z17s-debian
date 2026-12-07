#!/bin/sh
# =============================================================================
#  Z17S —— UFS 深度静默 v3
#
#  2026-12-05 串口 + journal 联合取证（第二次崩溃，新内核 cpuidle 已修后）：
#    uptime 60~141   load 1.03 → 3.75 线性爬升（真实 IO 队列堆积）
#    uptime 146.424  ufshcd-qcom: pwr ctrl cmd 0x18 with mode 0x0 completion timeout
#                    ufshcd-qcom: UFS Host state=1
#    之后 32s 整机静默，USB gadget 消失，journal 停在 20:08:04（磁盘就是 UFS，写不进去）
#    /sys/fs/pstore 为空 → 不是 panic，是 MMIO 硬挂，panic=10 救不了
#
#  0x18 = UIC_CMD_DME_LINK_STARTUP（ufshcd.c:4030）。
#    出现它 = 链路已经 OFF，正在被重建：
#      IO/UIC 出错 → ufshcd_err_handler → ufshcd_reset_and_restore
#                 → vops_suspend(link off) → ufshcd_link_startup(0x18) 超时
#                 → ufshcd_dump_regs 读 UFS 寄存器，控制器总线不应答
#                 → CPU 卡在 MMIO load，中断全停，printk 出不来
#
#  为什么链路会 OFF —— 本平台 caps（ufs-qcom.c:922-927）里有两个坑：
#    UFSHCD_CAP_HIBERN8_WITH_CLK_GATING : clock gating 时自动进 hibern8
#    UFSHCD_CAP_CLK_SCALING             : 按负载切 gear，切时改 vcc 负载
#  两者都会在恢复路径上请求 regulator_set_load(vccq, 560000)，
#  走 PMIC→RPM(SMD) 通道；历史多次 -ETIMEDOUT（§13）。
#
#  本脚本把运行时可关的全部关掉（改内核之前的最后一道防线）：
#    ① clkgate_enable=0        —— 时钟常开，不进 hibern8（最关键，v3 新增）
#    ② rpm_lvl=0 / spm_lvl=0   —— 链路永远 ACTIVE/ACTIVE
#    ③ clkscale_enable=0       —— 不切 gear
#    ④ devfreq min=max=50MHz   —— simple_ondemand 无档可切（本内核无 performance governor）
#    ⑤ auto_hibern8=0          —— caps 未开，写了也无害
#    ⑥ 块队列                   —— 压低并发深度
#
#  ⚠️ 代价：功耗上升，UFS 固定在 HS-G1（~300MB/s 级别），docker build 够用。
#  ⚠️ 若仍崩 → 必须改内核摘 caps 重编，见 docs/修复记录.md。
#
#  手动： /usr/local/sbin/z17s-ufs-quiet.sh
#  回滚： systemctl disable --now z17s-ufs-quiet.service
# =============================================================================
set -u

U=/sys/bus/platform/devices/1da4000.ufshc
[ -d "$U" ] || U=/sys/devices/platform/soc/1da4000.ufshc
D=/sys/class/devfreq/1da4000.ufshc

say() { echo "z17s-ufs-quiet: $*"; }
wr() { [ -w "$1" ] && echo "$2" > "$1" 2>/dev/null; }

# --- ① 时钟门控：关（v3 关键。配合 HIBERN8_WITH_CLK_GATING 就是崩溃链起点） --
if [ -e "$U/clkgate_enable" ]; then
    wr "$U/clkgate_enable" 0
    say "clkgate_enable = $(cat "$U/clkgate_enable" 2>/dev/null)  (0 = 时钟常开，不进 hibern8)"
else
    say "clkgate_enable 不存在"
fi

# --- ② 电源/链路级别：全部钉在 ACTIVE ----------------------------------------
wr "$U/power/control" on
wr "$U/rpm_lvl" 0
wr "$U/spm_lvl" 0
say "rpm_lvl=$(cat "$U/rpm_lvl" 2>/dev/null) spm_lvl=$(cat "$U/spm_lvl" 2>/dev/null) runtime_status=$(cat "$U/power/runtime_status" 2>/dev/null)"
say "rpm_target=$(cat "$U/rpm_target_dev_state" 2>/dev/null)/$(cat "$U/rpm_target_link_state" 2>/dev/null)  spm_target=$(cat "$U/spm_target_dev_state" 2>/dev/null)/$(cat "$U/spm_target_link_state" 2>/dev/null)"

# --- ③ 时钟缩放：关 ----------------------------------------------------------
if [ -e "$U/clkscale_enable" ]; then
    wr "$U/clkscale_enable" 0
    say "clkscale_enable = $(cat "$U/clkscale_enable" 2>/dev/null)"
fi

# --- ④ devfreq：放开全速 ------------------------------------------------------
#  2026-12-06 更新：崩溃真凶已确认为 DTS 漏掉 hyp/xbl/tz 三个保留区
#  （见 msm8998-nubia-nx595j.dts），与 UFS 频率无关。
#  原先锁 50MHz 只是第 1 轮的猜测，纯性能损失（180MB/s → 45MB/s），故放开。
if [ -d "$D" ]; then
    freqs=$(cat "$D/available_frequencies" 2>/dev/null)
    low=$(echo "$freqs" | awk '{print $1}')
    high=$(echo "$freqs" | awk '{print $NF}')
    if [ -n "$high" ]; then
        wr "$D/min_freq" "$low"
        wr "$D/max_freq" "$high"
        say "devfreq 放开 ${low}~${high}Hz  gov=$(cat "$D/governor" 2>/dev/null) cur=$(cat "$D/cur_freq" 2>/dev/null)"
    fi
fi

# --- ⑤ auto-hibern8：关 ------------------------------------------------------
for f in $(find /sys/devices/platform -maxdepth 4 -name auto_hibern8 2>/dev/null); do
    wr "$f" 0
    say "auto_hibern8 $f = $(cat "$f" 2>/dev/null)"
done

# --- ⑥ 块队列：压低并发深度 --------------------------------------------------
for q in /sys/block/sd*/queue; do
    [ -d "$q" ] || continue
    wr "$q/nr_requests" 32
    wr "$q/scheduler" none
    wr "$q/wbt_lat_usec" 0
    wr "$q/io_poll" 0
done
say "队列已应用（nr_requests=32, scheduler=none, wbt=0）"

say "完成"
