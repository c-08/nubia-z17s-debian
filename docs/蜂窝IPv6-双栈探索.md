# 蜂窝 IPv6 与双栈探索（全部失败路线 + 三条红线）

> **结论先行**：在这台机器（NX595J / MSM8998 / modem 固件 `NX595J_Z0_CN_VNG1N_V332 [2017-09-14]`）上，
> **"一个 PDP 同时拿 IPv4+IPv6"不可行**，而且**不是配置问题** —— 是 modem 固件没实现。
> `wonet` 是事实上的 **IPv6-only APN**（只下发 `2408::/64`，且**没有 DNS64/NAT64**），
> `3gnet` 是 IPv4 APN。所以 v6 只能当"测试/特定用途通道"，**不能替代 v4 上网**。

本文把 6 条路线、每条的死因、以及 3 条必须记住的红线全部记录下来，避免以后再走一遍。

---

## 环境

| 项 | 值 |
|---|---|
| 设备 | Nubia Z17S / NX595J / MSM8998，Debian 13，内核 6.12.95 |
| modem 固件 | `NX595J_Z0_CN_VNG1N_V332 [Sep 14 2017]`（官方最高版本，modem 分区从首发未更新） |
| 工具链 | libqmi 1.36（GI/Python 绑定）+ 自写 C 程序（libqmi-glib-dev, gcc 14.2） |
| 卡 | 中国联通，ICCID `89860120801573855530`，IMSI 460/01 |
| 数据面 | IPA 加速器（`ipa-1207-r149.ko`），`rmnet0`（mux 0） |

---

## 一、libqmi 的 `WdsIpFamily` 里**没有"双栈"这个值**

`qmicli --wds-*` 与 GI 绑定里，枚举实际只有 4 个：

```
UNKNOWN = 0     IPV4 = 4     IPV6 = 6     UNSPECIFIED = 8
```

网上常见说法里的 `IPV4V6 = 10`（部分 libqmi 版本有）在本机 **不存在/不被 modem 接受**。
早期以为是"枚举没注册 10，需要自拼 TLV"，这个判断后来被证伪。

### 穷举结果（`qmifam-test.c` 绕过 GI 的枚举校验，直接发原始值）

为了排除"libqmi 把非法值拦在前面"的可能，写了一个 C 程序：不经过 Python/GI 的类型检查，
把 `ip_family_preference` 直接填任意 32 位值发给 modem 的 WDS 服务。

| 发送值 | modem 响应 |
|---:|---|
| 0 (`UNKNOWN`) | ACK，但 `get_current_settings` 无地址 |
| 1 / 2 / 7 | `QMI protocol error (64): InvalidIpFamilyPreference` |
| **3** | **`InvalidIpFamilyPreference`** |
| 4 (`IPV4`) | ✅ IPv4 地址 |
| **5** | **`InvalidIpFamilyPreference`** |
| 6 (`IPV6`) | ✅ IPv6 地址 |
| 8 (`UNSPECIFIED`) | ✅ 但按默认→IPv4 处理 |
| 10 (`IPV4V6`) | `InvalidIpFamilyPreference` |

**⇒ 固件只认 `0/4/6/8`。双栈编码在这个 modem 里不存在，任何 ROM/固件都改不了（QC 签名 + QCN 绑定）。**

---

## 二、双 PDP（两个 mux）路线 —— 能建，但会整机卡死

最早的想法：mux0 走 v4、mux1 走 v6，两个 PDP 并存。

| 步骤 | 结果 |
|---|---|
| 建 `rmnet1`（mux_id=1） | ✅ |
| 第二次 `dpm.open_port` | ✅ |
| `bind_mux_data_port(mux_id=1)` | ✅ |
| 第二 PDP 用 `3gnet` | ❌ `call_end_reason=210`（同 APN 禁双 PDP） |
| 第二 PDP 换 `wonet` + `IPV6` | ✅ 拿到 `2408:…/64` |
| **两 PDP 同时存活** | ❌ **整机卡死**（非 `ip link set rmnet_ipa0 up` 引起） |

**根因**：IPA 驱动里 filter/route 规则是**单份**写死的
（`rt_tbl_idx=8` / `flt_ep=3` / `dst_ep=18`），两个 mux 抢同一套规则 → IPA 断言 → rtnl 死锁。

⇒ 这条路线需要把 IPA 的规则表改成 **N 条（按 `ip_type × mux_id` 循环）+ N 个路由槽**，
属于内核级重写，风险极高（之前已三次因 IPA 断言整机卡死）。**未采用。**

---

## 三、标准双 WDS（同 mux，v4 先）—— 第二条被"折叠"进已有的 v4

Android 的 `CMobileManagerQmi`、ofono 2024-07 补丁、ModemManager 的做法都是：

```
DPM open_port（一次）
 ├─ WDS client A: set_ip_family(4) → bind_mux(0) → start_network → 拿 v4
 └─ WDS client B: set_ip_family(6) → bind_mux(0) → start_network → 拿 v6
```

在本机实测（v4 呼叫正常运行时，从新进程开第二个 client，不动原 v4 进程）：

| 步骤 | 结果 |
|---|---|
| 新 client `set_ip_family(6)` | ✅ ACK |
| `bind_mux_data_port(mux=0)` | ✅ ACK |
| `start_network(3gnet)`，**不带** IP-family TLV | ✅ ACK（不报 210、不崩） |
| `get_current_settings` | ❌ 返回 **IPv4**：`ip_family=IPV4`、`pdp_type=IPV4`、地址 `10.120.149.135`（**与 v4 完全相同**） |
| 加显式 `TLV=6` 重跑 | ❌ 结果一模一样 |

**⇒ 同 mux 上的第二条 `start_network` 没有新建承载，而是直接并入已有的 PDP，并原样返回它的设置。**
client 的 family 与 TLV 全被忽略。

同时发现：profile 7（`modem_def_prof`）配置里明明是 `pdp_type = ipv4-or-ipv6`，
激活后 `get_current_settings` 却报 `pdp_type = IPV4` —— **降级发生在 modem 的 PDP 激活逻辑，
不在 profile**。改 profile 无效。

---

## 四、反向顺序（v6 先）—— 同样被折叠，且方向一致

既然"v4 先"会被折叠，那反过来"v6 先"是否能把 v4 折叠进来？（同一个 mux，两个 client 同进程共存）

| 会话 | client family | 下发 TLV | 结果 |
|---|---|---:|---|
| A（先） | 6 | 6 | ✅ `2408:845d:…/64`、`MTU 1432`、`pdp_type=IPV4_OR_IPV6` |
| B（后） | **4** | **4** | ✅ start ACK，但返回**仍然是 IPv6**（另一个 `2408:845d:…/64`），**零 IPv4** |

**⇒ 反向与正向结论一致**：不存在"对称折叠"，也不存在"只认第一条"。modem 一律按它自己的规则出地址。

---

## 五、真正决定 IP 族的是 **APN / profile**，不是 client family

把所有组合放一起，规律非常干净：

| APN | client fam | TLV | 结果 |
|---|---|---:|---|
| `3gnet` | 6 | 6 | **210**，无地址 |
| `3gnet` | 4 | 4 | ✅ IPv4 `10.x.x.x/28~30` |
| `wonet` | 6 | 6 | ✅ IPv6 `2408:845d:…/64`，MTU 1432 |
| `wonet` | **4** | **4** | ❌ 仍然给 **IPv6**（另一个地址），零 IPv4 |

补充证据：重启后**干净状态**（无任何 live PDP）下，`3gnet + fam6` 仍然 210，
而同一次 boot 里 `wonet + fam6` 立刻成功 —— 说明 **210 是 `3gnet` profile 与 v6 族不兼容**，
不是"APN 被占用"（虽然双 PDP 实验里 210 也是同一现象，但成因不同）。

⇒ **`wonet` 是 IPv6-only APN，`3gnet` 是 IPv4 APN。所谓"双栈"只能是两条 PDP、两个 APN，
而这正是第二节会整机卡死的那条路。**

---

## 六、那"一直用 v6"能不能正常上网？—— 实测：不能

把 `wonet` 的 v6 地址配到 `rmnet0`（地址/网关/DNS 全部来自 `get_current_settings`）：

```
addr  2408:845d:8913:8fad:3933:355a:2121:6a72/64
gw    2408:845d:8913:8fad:ddbc:ff2d:d408:2855
dns   2408:8001:4000:9000:221:7:128:69
route default via <gw> dev rmnet0 metric 200   # 压过 wlan0 的 600
```

| 测试 | 结果 | 判读 |
|---|---|---|
| ping 网关 | 100% 丢 | 运营商网关不回 ICMP，正常 |
| ping `2400:3200::1`（阿里 DNS） | **2/3 通，64~79 ms** | **上行真的通** |
| DNS AAAA `www.qq.com` | `2408:8756:f50:2002::13` | modem 的 v6 DNS 可用 |
| `curl -6 www.qq.com` | **302**，via `2408:8756:…` | v6 站点可达 |
| `curl -6 www.163.com` | **403**，via `2408:8752:…` | 链路通，服务端拒绝 |
| **`dig AAAA ipv4only.arpa`** | **空**（A 记录有 `192.0.0.170/171`） | **没有 DNS64**，不合成 AAAA |
| **`ping 64:ff9b::c000:aa`** | **100% 丢** | **没有 NAT64** |
| `curl -6 ipv4only.arpa` | 000 | 纯 v4 站点确实不可达 |

**⇒ 联通这个 APN 是纯 IPv6、未部署 DNS64/NAT64（464XLAT）。**
能打开自带 AAAA 的站点（QQ、网易、部分阿里系、清华镜像等），
但**只有 A 记录的站点/App 后端全部打不开**（微信、支付、地图、绝大多数 App API）。

**结论：v6 只能当测试/特定用途通道，不能当唯一上网方式。**

---

## 七、三条红线（代价换来的，务必遵守）

### 🔴 红线 1：`--dms-set-operating-mode=offline` 不可逆，禁止使用

实测（12-11）：`offline` 成功后再 `online` / `low-power` **全部返回 `InvalidTransition(60)`**，
modem 永久停在 `offline`。更阴的是 NAS 仍报 `CS: attached` / `PS: attached` / `registered`，
极具误导性；但所有 `start_network` 都变 `GENERIC_NO_SERVICE / CM 2001`。
最终整机失去 WiFi 与 USB 枚举（Windows 报"未知 USB 设备，设备描述符请求失败"），只能物理强制重启。

**只允许 `low-power` ↔ `online`（射频循环），绝不碰 `offline`。**

### 🔴 红线 2：PDP context **不随 WDS client 释放而拆除**

`kill` 掉 QMI 进程（CID 销毁）后，modem 侧 PDP 仍存活：

- `ping` 已 100% 丢包（数据面断），但新 `start_network` 一律 **210**；
- `qmicli --wds-stop-network=<handle>`（handle 取自上一轮 `start_network` 输出）
  → **`InvalidOperation(70)`**，也拆不掉。

**只有整机重启才真正释放 PDP。**

### 🔴 红线 3：v6 数据面必须先设 `rmnet0` MTU = **1432**

modem 侧 MTU 是 1432，而 `z17s-up` 把 `rmnet0` 设为 1496。
一旦在 1496 下发出 >1432 的 v6 包（例如 `ping -6 -s 1404`，1444 字节），
**链路会被直接打挂**：SSH `Connection reset by peer` → WiFi ARP 消失 → 需物理重启。

```bash
# 任何 v6 数据面测试，第一条命令
ip link set dev rmnet0 mtu 1432
```

---

## 八、还有两条既有红线（与本主题相关）

1. **绝不在 `rmnet0` 被删除后执行 `ip link set rmnet_ipa0 up`**
   —— 已三次触发 IPA 断言 → rtnl 死锁 → 整机卡死。
2. **并发双 PDP 会整机卡死** —— IPA 驱动 filter/route 规则单份，不能两个 mux 共用。

---

## 九、最终结论与建议

| 方案 | 可行性 | 说明 |
|---|---|---|
| 单 PDP 双栈（任意枚举值 / TLV / profile） | ❌ | 固件只认 0/4/6/8，双栈编码不存在 |
| 同 mux 双 WDS（Android/ofono/MM 标准做法） | ❌ | 第二条被折叠，返回第一条的族 |
| 双 APN 双 PDP（3gnet v4 + wonet v6） | ❌ | 整机卡死（IPA 规则单份） |
| **v4 常驻（`3gnet`）** | ✅ | 现状，开机 49 s 自动上线 |
| **需要 v6 时手动切 `wonet`** | ✅ | 约 30 s，可逆；注意 MTU 1432；无 NAT64 |
| 换 ROM / 三方 LineageOS | ❌ | LOS vendor 包不含 modem 固件；modem 从首发未更新 |

**推荐姿态**：默认 `3gnet` IPv4 保证日常可用；需要测 v6 时临时切 `wonet`，
用完切回。**不要**为了双栈去改 IPA 规则表。

---

## 附：本次用到的工具

| 文件（设备侧） | 作用 |
|---|---|
| `qmi87.py` | 单进程 libqmi：DPM-open + WDS-bind + WDS-start + hold，支持 `argv[7]=IPFAM` |
| `qmifam-test.c` / `qmifam-test` | **核心探针**：绕过 GI 枚举校验，直接发任意 `ip_family_preference` |
| `qmi-dual-v6.py` | 「新 client + bind 同 mux + start」四阶段探针，不碰现有 v4 呼叫 |
| `qmi-a-reverse.py` | 同进程双 client（先 fam6 后 fam4）对照实验 |
| `qmi-dual-wonet.py` / `qmi-a-rev-wonet.py` | 同上，APN 换成 `wonet` |
| `v6-net-test.sh` | 配 v6 地址/路由/DNS + 连通性/DNS64/NAT64 全套检测 |
