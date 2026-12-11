# 已签名内核镜像（含电池 80% 补丁）

本目录放**可直接刷入 boot 分区**的镜像。文件名里的 `v16` 是本地迭代编号。

| 项 | 值 |
|---|---|
| 文件 | `boot-battery-v16-signed.img` |
| 体积 | 37,324,072 字节（36 MB） |
| SHA-256 | `0955ea1ec5282691efa02e5167bc2b8e90bf91a4aa489ee7f9413af1bce37557` |
| MD5 | `fae21b65cd3e675363ddd98849a618e0` |
| 内核 | 6.12.95 + [`z17s-6.12.95-all.patch`](../patches/z17s-6.12.95-all.patch) + [`z17s-battery-cv-limit.patch`](../patches/z17s-battery-cv-limit.patch) |
| 电池上限 | 驱动默认 `FLOAT_VOLTAGE` = `4395000`，开机由 `z17s-cv-limit.service` 写为 **`4147500`（≈80%）** |
| 签名 | 已按 NX595J 规则签名（未签名会黑屏，见 [docs/boot镜像签名与恢复.md](../../docs/boot镜像签名与恢复.md)） |

## 刷写

**唯一可靠通道是 TWRP**（音量上 + 电源），本机 fastboot 不能刷分区：

```bash
adb push boot-battery-v16-signed.img /tmp/boot.img
adb shell 'dd if=/tmp/boot.img of=/dev/block/bootdevice/by-name/boot bs=4M'
adb shell 'sync'
adb shell 'md5sum /dev/block/bootdevice/by-name/boot'   # 应为 fae21b65cd3e675363ddd98849a618e0
```

刷前务必先备份现有 boot：

```bash
adb shell 'dd if=/dev/block/bootdevice/by-name/boot of=/tmp/boot-before.img bs=4M'
adb pull /tmp/boot-before.img
```

## 刷完确认

```bash
dmesg | grep -i "charge control"        # charge control: behaviour=auto
systemctl is-active z17s-cv-limit       # active
cat /sys/class/power_supply/pmi8998-charger/constant_charge_voltage   # 4147500
```

## 注意

- 镜像**只适用于这台 NX595J**（含本机 DTS：hyp/xbl/tz 保留区、IPA `gsi-loader=self`）。
- 签名是设备特定的，**换机不能用**。
- 电池上限是**电压近似**（4.1475 V ≈ 80%），本机没有 SOC（`VBAT_SNS` 悬空）。
  详见 [docs/电池-80%充电上限.md](../../docs/电池-80%充电上限.md)。
