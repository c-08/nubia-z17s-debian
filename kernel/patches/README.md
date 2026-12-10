# 内核改动补丁（6.12.95，全量）

本目录只有**一个** patch：`z17s-6.12.95-all.patch`。

它是设备上实际在跑、蜂窝 / Wi-Fi / UFS 全部工作状态下，内核源码的**全部改动**，
以 [huanhuangyun/z17s-debian](https://github.com/huanhuangyun/z17s-debian) 内核树的
**commit `af32c85`** 为基线。

| 项 | 值 |
|---|---|
| 文件数 | 26（含 2 个新增） |
| 增删 | **+10995 / −684** |
| 体积 | 467 KB |
| 基线 | `af32c85 z17s: enable USB composite RNDIS+ACM networking (g_multi), g_serial=m, U_SERIAL_CONSOLE` |
| 校验 | `git apply --check --reverse` 通过 = 与设备工作区逐字节一致 |

## 为什么是一个 patch，而不是推源码树

设备上的源码树只有本地 git、没有远程，`.git` 有 **631 MB**、工作区 **1.7 GB**。
整个推上 GitHub 既超体积也没必要——相对基线的差异只有 467 KB。

## 怎么用

```sh
git clone https://github.com/huanhuangyun/z17s-debian.git
cd z17s-debian
git checkout af32c85                                    # 基线必须对，否则 conflict

git apply --check /path/to/z17s-6.12.95-all.patch        # 先干跑
git apply         /path/to/z17s-6.12.95-all.patch
```

然后按 [`../build-kernel.sh`](../build-kernel.sh) 编译，产物校验见 [`../README.md`](../README.md)。

## 包含什么

| 目录 | 文件 | 新增行 | 内容 |
|---|---:|---:|---|
| `drivers/net/ipa/` | 20 | 10813 | 蜂窝数据面全部魔改 + 2 个新文件 |
| `drivers/soc/qcom/` | 1 | 86 | `qmi_interface.c` |
| `drivers/net/wireless/ath/ath10k/` | 2 | 34 | A-MSDU `-EAGAIN` 修复 |
| `drivers/ufs/core/` | 1 | 20 | `ufshcd.c` bkops 静默 |
| `arch/arm64/boot/dts/qcom/` | 1 | 30 | 保留区 hyp/xbl/tz + gsiloader |
| `arch/arm64/configs/` | 1 | 12 | `z17s_defconfig` |

### IPA 部分（核心，约 8000 行有效逻辑）

`gsi.c` `.h` `gsi_trans.c` `ipa_endpoint.c` `.h` `ipa_gsi.c` `ipa_main.c`
`ipa_modem.c` `ipa_power.c` `ipa_qmi.c` `ipa_qmi_msg.c` `.h`
`ipa_smp2p.c` `.h` `ipa_table.c` `.h` `ipa_uc.c` `data/ipa_data-v3.1.c`
＋ **新增** `ipa_qmi_fltr.c` `ipa_qmi_fltr.h`

新增了一整套 `z17s_*` 运行时参数（`/sys/module/ipa/parameters/`），关键几个：

| 参数 | 作用 |
|---|---|
| `z17s_uc_power_early` | 在 `ipa_uc_config()` 里直接拿 uC 代理电源引用，不等（已错过的）modem power-up notifier。**只在 probe 生效，改完必须断电重启** |
| `z17s_qmi_flt` / `z17s_qmi_ex` | QMI filter / exception 行为开关 |
| `z17s_hdr_len` / `z17s_patch_hdr` | `ENDP_INIT_HDR` 的 hdr_len，后者可运行时改写 |
| `z17s_aggr_reg` | 运行时写 AGGR 寄存器（关聚合走这里，**不是** data 文件） |
| `z17s_prog_status_ep` | 运行时改 `STATUS_ENDP`（默认 `18` = 丢弃状态被 modem 吃掉，AP 看不到原因；改 `15` 才能抓） |
| `z17s_status_ep` / `z17s_holb_show` | 只读探针，触发一次 dmesg dump |

> ⚠️ **`data/ipa_data-v3.1.c` 里 ep16 必须是 `.aggregation = true`。**
> 曾经把它改成 `false` 却留下 `aggr_time_limit = 500` / `aggr_close_eof = true`，
> `ipa_endpoint_data_valid()` 判定整个端点非法 → ep16 从未创建 → **下行 100% 死**，
> 而上行一切正常，极易误判成 modem 侧问题。
> 完整根因与排查过程见 [`docs/修复记录.md` 第 21 节](../../docs/修复记录.md)。

### 与 `scripts/wifi/z17s-ath10k-eagain.patch` 的关系

本 patch **已包含** ath10k 改动（`htt_rx.c` 23 行 + `mac.c` 15 行），且比那份更完整。
单独那份是 10 月做 Wi-Fi 修复时抽出来、只编 `ath10k.ko` 用的，仍然有效。
但**要重编整个内核时只打本 patch，不要再叠加那份**，会 conflict。

## 验证过的状态

- 内核 `6.12.95`，设备 Nubia Z17S / NX595J / MSM8998
- **蜂窝**：开机自启 **49 s** 完成（`up41s` 服务起 → `up90s` 收工），`rmnet0` 拿到 IP，
  ping 零丢包（50/50），下行 2.85–3.0 Mbit/s（该卡套餐限速，已打满），三次冷启动判据全绿
- **Wi-Fi**：5 GHz、硬件加密、15–18.5 MB/s（10-29 复测）
- `../config-6.12.95-running.txt` = 设备实跑内核的完整 `.config`（2026-12-10 更新）

## 编译注意（会踩，别踩第二遍）

必须用树内 `modules` 目标，`M=` 方式会丢全部符号 CRC：

```sh
cd drivers/net/ipa && rm -f *.o data/*.o *.ko *.mod *.mod.c .[!.]*.cmd
make -C <内核树> O=<输出目录> ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- modules -j8
```

产物 `modprobe --dump-modversions` 应为 **170 条**（0 条 = insmod 报 `Invalid module format`）。
