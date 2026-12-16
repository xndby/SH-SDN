# 友华 Youhua PT1500-H10（RTL9617C · 2.5G）刷机与自编译 ImmortalWrt 实战手册

> 场景：上海电信 10G-EPON 线路，将 **友华 PT1500-H10（2.5G 版，Realtek RTL9617C 四核 Cortex-A55）**
> 从原厂电信定制系统完整迁移至 **通用 Web Failsafe U-Boot + 自编译全中文 ImmortalWrt（Linux 6.18.64）**，
> 并在此基础上实现了本项目的核心创新：**「日常 2.5G 纯桥接光猫 ↔ 应急 All-in-One 主路由」LuCI 一键双模式切换**
>（含单线内网访问光猫 LuCI、应急态双 IP 无感接管网关/DNS、RouterOS 同款 `nftables` 防火墙移植与 PPPoE 凭据防丢失）。
>
> 文中所有设备级标识（MAC、PON SN、设备 SN、LOID、宽带账号密码、个人白名单 IP）均已按
> [../docs/anonymization.md](../docs/anonymization.md) 规范替换为占位符；
> **本仓库不包含任何个人/设备备份文件**，只收录通用文档、脚本、编译配置与通用制成品。

---

## 1. 硬件实测基线

刷机前在原厂系统下通过只读命令核验，确保与目标 U-Boot / 固件 100% 匹配：

| 项目 | 实测值 | 说明 |
|---|---|---|
| SoC | Realtek **RTL9617C**（Taurus，四核 Cortex-A55 `0xd05`） | aarch64 |
| 内存 | **512 MiB RAM**（ImmortalWrt 下可用 ~477 MiB） | 无 swap |
| 闪存 | XTX **XT26G02C** 256 MiB SPI-NAND（`erasesize = 128 KiB`） | 原厂 `mtd0~mtd4` 均 0 坏块 |
| 网口 | `lan1`：**RTL8221B/8226B 2.5G HiSGMII** (`mdio:06`)；`lan2~lan4`：千兆 Quad GPHY | 2.5G 口仅在进入 Linux/ImmortalWrt 后启用 |
| 光模块 / BOSA | BOSA `A2H`（EEPROM 校准），**10G-EPON (`epon-d10g`)** | 支持 `pon0` + `pon-oam0` |
| 语音接口 | **Le9641** FXS SLIC（`/dev/fxs0` + ALSA `hw:0,0`） | 需等待 PON SerDes 49.152 MHz 时钟激活 |
| 原厂分区表 | `mtd0: boot (2 MiB)` / `mtd1: env (256 KiB)` / `mtd2: env2 (256 KiB)` / `mtd3: static_conf (256 KiB)` / `mtd4: ubi_device (~245.75 MiB)` | 刷前务必核对 `mtd0` SHA256 与官方 `stock-mtd0.bin` 一致 |

---

## 2. 刷机总流程（不可跳步）

```
① 原厂 Web 导出配置 → 改配置开启 Telnet → 导入并获取原厂 root shell
② 只读核验硬件（SoC / SPI-NAND / 坏块 / mtd0 校验和）
③ 全量备份：mtd0~mtd4 分区镜像（留在本地，切勿上传）
④ 离线生成并校验本机 64 KiB factory.bin（提取自 mtd1_env + mtd2_env2）
⑤ 用 rtl9617c-migration-tools 刷入带 Web Failsafe 的 U-Boot（仅改 mtd0 并回读校验）
⑥ 断电 → 按住 Reset 通电至流水灯 → 普通千兆口访问 http://192.168.0.1/
⑦ 在 U-Boot 内导出 256 MiB 整片 Flash（nand0）作为终极救砖底牌（留在本地）
⑧ U-Boot 内按顺序执行：env-default → ubi-rebuild → 写入 factory.bin 并回读校验 SHA256
⑨ U-Boot 内写入 ImmortalWrt FIT 镜像（squashfs-sysupgrade.itb）并校验
⑩ 断电重启 → 访问 http://192.168.1.1/ 与 SSH 验收全套硬件与 Factory 身份
```

> ⚠️ **两条保命红线**：
> 1. **U-Boot 恢复模式（`192.168.0.1`）暂不支持 2.5G 口**，进流水灯后网线**必须插在普通千兆 LAN 口**（`lan2/3/4`）。
> 2. **切勿跳过 `factory.bin` 校验与整片备份**：`ubi-rebuild` 会清空原厂系统，但只要手上有 `mtd0~mtd4` 和 `nand0` 整片镜像，随时可在 U-Boot 内无损回滚原厂。

---

## 3. 详细操作步骤

### 3.1 开启原厂 Telnet 与全量备份

1. 原厂 Web 登录后台导出 `backupsettings.conf`（原样留存本地作为配置基线）。
2. 在配置副本中启用 Telnet 后重新导入并重启，使用本机原厂管理员凭据登录 Telnet 并 `su` 提权至 root。
3. 上传官方迁移工具 [`rtl9617c-migration-tools`](https://github.com/crysister/rtl9617c-uboot/releases) 到 `/tmp` 启动 3333 端口 Web 服务，依次导出并校验 `mtd0_boot.bin`、`mtd1_env.bin`、`mtd2_env2.bin`、`mtd3_static_conf.bin`、`mtd4_ubi_device.bin`。
4. 核对本机 `mtd0_boot.bin` 的 SHA256 是否与 `artifacts/uboot/youhua-pt1500-h10-ct-2p5g.manifest.json` 中的 `stock.sha256`（`fe56d8072895becc5111e98560c74e66e8f1b359980282bc2ab4f9aeb37fbd3d`）一致。

### 3.2 生成本机 `factory.bin`

使用官方 [`rtl9617c-factory`](https://github.com/crysister/rtl9617c-factory/releases) 工具从本机 `mtd1` + `mtd2` 离线生成 64 KiB `factory.bin`：

```bash
# 1) 只读预览提取出的设备身份（确认 MAC / PON_SN / EQUIPMENT_ID / HW_VER 均正常）
rtl9617c-factory dump \
  --model youhua-pt1500-h10-ct-2p5g \
  --env mtd1_env.bin \
  --env2 mtd2_env2.bin

# 2) 生成 65,536 字节的本机 factory.bin（仅留在本机，切勿公开）
rtl9617c-factory build \
  --model youhua-pt1500-h10-ct-2p5g \
  --env mtd1_env.bin \
  --env2 mtd2_env2.bin \
  -o pt1500-h10-factory.bin
```

预期 `dump` 输出包含（示例值已脱敏）：
- `BASE_MAC = FC:34:E2:XX:XX:XX`
- `PON_SN = YHTCXXXXXXXX`
- `DEVICE_SN = XXXXXXXXXXXXXXXXX`
- `EQUIPMENT_ID = PT1500-H10`
- `HARDWARE_VERSION = PT1500R_V01`

### 3.3 刷入 U-Boot（v0.8.0 · Web Failsafe）

1. 本仓库 [`artifacts/uboot/youhua-pt1500-h10-ct-2p5g.boot.bin`](artifacts/uboot/youhua-pt1500-h10-ct-2p5g.boot.bin) 收录了已验证的通用 U-Boot 2026.07 镜像（2,097,152 字节，无任何设备私有信息，SHA256 见同目录 `SHA256SUMS.txt`）。
2. 在原厂系统运行 `/tmp/rtl9617c-migration-tools`，通过 `http://192.168.1.1:3333/` 上传 `youhua-pt1500-h10-ct-2p5g.boot.bin`（工具会自动校验 BL2/BL31 签名并先写备用槽位、双槽刷写并回读校验）。
3. 刷完后在光猫端执行 `md5sum /dev/mtd0` 与本地 `boot.bin` 比对一致后，方可断电。

### 3.4 进入 U-Boot Web Failsafe、备份整片并刷入固件

1. **网线接光猫普通千兆口**，断电后**按住 Reset 键不放**再通电，待指示灯出现**流水灯**后松手。
2. 电脑网卡设为 `192.168.0.2/24`（或自动获取），浏览器打开 `http://192.168.0.1/`。
3. 也可直接使用本仓库提供的自动化脚本 [`tools/uboot_flash.py`](tools/uboot_flash.py)（支持整片备份、环境重置、UBI 重建、写入 Factory 并回读校验 SHA256、分片刷写 FIT 固件）：

```bash
# 查看 U-Boot 状态与分区信息
python tools/uboot_flash.py info

# 导出 256 MiB 整片 Flash（强烈建议，仅留在本机）
python tools/uboot_flash.py backup-nand -o ./local_backup/nand0_full_256MB.bin

# 恢复默认环境变量 + 重建 UBI + 写入本机 factory.bin 并回读校验 SHA256
python tools/uboot_flash.py init-ubi --factory ./local_backup/pt1500-h10-factory.bin

# 刷入 ImmortalWrt FIT 固件并回读校验
python tools/uboot_flash.py flash-firmware \
  --firmware artifacts/firmware/immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g-squashfs-sysupgrade.itb
```

4. 固件写入并回读校验通过后，**拔插一次电源**（不要按 Reset），等待约 30~45 秒首次启动完成。

---

## 4. 自编译 ImmortalWrt（可复现构建）

本仓库已提供**可直接刷入的通用成品**（见 [`artifacts/firmware/`](artifacts/firmware/)），同时也提供完整的最小配置与一键编译脚本（见 [`build/`](build/)），方便自行二次定制。

### 4.1 源码与版本基线

- 主仓库：`https://github.com/crysister/rtl9617c-immortalwrt`（`master` 分支，实测 commit `db5d067`，Linux `6.18.64`）
- 目标机型：`CONFIG_TARGET_rtl9617c_generic_DEVICE_youhua_pt1500_h10_2p5g=y`
- 已内置硬件生态与中文界面：
  - `luci`、`luci-ssl`、`luci-i18n-{base,firewall,package-manager}-zh-cn`
  - `luci-app-rtl9617c-pon`（PON 注册 / 光功率 / LOID / EPON OAM）
  - `luci-app-rtl9617c-pe`（双核 Taroko MIPS32 PE 硬件转发加速）
  - `luci-app-rtl9617c-qos-v2`、`luci-app-rtl9617c-iptv-v2`
  - `luci-app-rtl9617c-fxs`（Le9641 电话口）
  - `luci-app-rtl9617c-status-temp`（SoC 温度监控）

### 4.2 编译踩坑记录（非常关键，能省半小时）

在干净的 Debian 12 / Ubuntu 24.04 容器中从源码编译 `rtl9617c-packages` 时，除常规 OpenWrt 依赖外，**必须额外安装两套工具链**，否则会在最后打包阶段报错：

1. **`lld` + `llvm`（`ld.lld`、`llvm-objcopy`、`llvm-objdump`、`clang`）**：
   - 原因：`rtl9617c-pe-offload` 会从源码现场交叉编译 Taroko MIPS32 裸机微码 `pe-offload.bin`，缺少 `ld.lld` 会报 `ld.lld is required to link rtl9617c pe-offload.bin from source`。
2. **Rustup + `aarch64-unknown-linux-musl` 目标**：
   - 原因：`rtl9617c-pon-control` 使用 Rust 编写，缺少 Cargo 或目标库会报 `Rust cargo not found ... install rustup + aarch64-unknown-linux-musl`。

上述依赖已全部集成到 [`build/build-immortalwrt.sh`](build/build-immortalwrt.sh) 中，在 4 核 / 4GB+ RAM / 40GB 磁盘的 Debian/Ubuntu 环境下约 45~65 分钟可完成首次全量编译。

---

## 5. 核心创新：光猫 + 备用 All-in-One 双模式一键切换（LuCI 图形化）

很多家庭 Homelab（如 PVE 跑软路由 RouterOS + 旁路由网关/DNS）都面临一个痛点：**宿主机宕机或停机维护时，全家瞬间断网**。
依托 PT1500-H10 刷入开源 ImmortalWrt 后的完整 Linux 能力，本仓库设计并实机验证了一套 **零侵入官方插件的「双模式一键切换」架构**（完整源码与一键安装脚本见 [`dual-mode/`](dual-mode/)）：

### 5.1 两种模式对比

| 维度 | 日常态：纯桥接光猫 (`bridge`) | 应急态：备用 All-in-One 主路由 (`router`) |
| :--- | :--- | :--- |
| **网口与转发** | `br-wan` 透明桥接 `pon0 ↔ lan1 (2.5G)`（VLAN 0 不打标签，硬件卸载直通给主路由拨 PPPoE）；`lan2~4` 留作本地备用管理 (`192.168.2.1`) | `pon0` 启用 PPPoE 拨号 + IPv6 PD；`lan1~4` 全并入 `br-lan` 接管家庭内网 |
| **内网访问与无缝接管** | **单线访问 LuCI**：`br-wan` 上挂 `192.168.1.1/24`（关 DHCP），后端主路由只需 2 条命令即可单线访问光猫管理页 | **双 IP 无感接管**：`br-lan` 可同时绑定原主路由 IP（如 `.1`）与原旁路由网关/DNS IP（如 `.20`），家庭终端在 DHCP 租约到期前无需重连即可无缝恢复上网 |
| **防火墙** | 仅保护自身，不介入 `pon0↔lan1` 二层桥接流 | 自动启用移植自 RouterOS 的 **`fw4 / nftables` 防火墙**（白名单豁免、Raw 链前置丢弃、IPv4/IPv6 四级暴力破解黑名单 `3m→180d`、TCP/UDP 近似 PSD 端口扫描检测、IPv6 `bad_ipv6` 与 RFC4890 `hop-limit=1`） |
| **凭据与升级持久化** | 切回桥接自动保存 PPPoE 凭据到模板，不丢失 | 所有脚本、模板与 LuCI 文件均写入 `/etc/sysupgrade.conf`，升级固件不丢失 |

### 5.2 LuCI 图形化入口（`admin/onu/mode`）与一键部署

无需修改任何官方 `luci-app-rtl9617c-pon` 源码，通过独立挂载 `menu.d` + `acl.d` + `rpcd/ucode` + `view/h10/mode.js`，直接在 LuCI 左侧 **`ONU → 模式切换`**（`http://192.168.1.1/cgi-bin/luci/admin/onu/mode`）新增全中文管理页：

- 实时展示当前模式、`pon0` / `lan1 (2.5G)` 物理链路状态与各接口 IP；
- 提供 **「切换到日常纯桥接模式 (Bridge)」** 与 **「切换到应急主路由模式 (Router)」** 两个按钮（带二次确认弹窗，后端延迟 1s 异步执行，避免改 IP 瞬间前端超时报错，并直接给出切换后的管理 URL）；
- 内置 **应急主路由 PPPoE 凭据预存表单**（平时即可填好存进模板，紧急切换直接拨号）。

一键部署到光猫：
```bash
scp -r pt1500-h10/dual-mode root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "sh /tmp/dual-mode/install.sh"
```

### 5.3 单线纯桥接下内网访问光猫 LuCI（以 RouterOS 为例）

当光猫仅用一根 2.5G 网线（`lan1`）连接主路由 `WAN` 口（PPPoE 跑在同一物理口上）时，在主路由侧添加 2 条命令即可从局域网任意设备直接访问 `http://192.168.1.1/` 看光功率与切换模式：

```routeros
/ip address add address=192.168.1.2/24 interface=WAN comment="Access H10 ONU"
/ip firewall nat add action=masquerade chain=srcnat out-interface=WAN dst-address=192.168.1.1 comment="NAT to H10 ONU"
```

> 安全建议：日常纯桥接时可将 Dropbear SSH 监听接口限定在 `wan_mgmt` 并设置强密码，这样既能单线 `ssh root@192.168.1.1`，切到应急路由态时也不会向 `pppoe-wan` 监听 22 端口。

---

## 6. 实机验收结果

刷入本仓库 `artifacts/firmware/immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g-squashfs-sysupgrade.itb` 并部署 `dual-mode/` 接通上海电信 10G-EPON 光纤后，实机验收结果：

- **系统与内核**：`ImmortalWrt SNAPSHOT r0-db5d067` / `Linux 6.18.64 #0 SMP aarch64`（内置全套 9 个简体中文语言包）
- **机型识别**：`Youhua PT1500-H10 2.5G`（`youhua,pt1500-h10-2p5g`）
- **存储空间**：UBI 三卷布局完整 —— `factory`（124 KiB）、`fit`（12.8 MiB）、`rootfs_data`（219.5 MiB，`/overlay` 可用 **196.1 MiB**）
- **Factory 身份继承**：`/sys/bus/platform/devices/4f5500000.pon/factory_*` 无损读取 `vendor_id=YHTC`、`equipment_id=PT1500-H10`、`hw=PT1500R_V01`、`sw=V4.0.0`、`onu_mac` 与 `serial_number`
- **10G-EPON 上纤实测**：`epon-d10g` 一次注册（`pcs10g_sync=1`、`rx_los=0`、`nacks=0`）、CTC OAM LOID 认证 `accepted`、**Rx −21.43 dBm / Tx +3.89 dBm**、光模块 `29.9°C`
- **2.5G 透明桥接实测**：`lan1` 与后端 i226-V 协商 **`2500F`**（2.5Gbps 全双工，`hw-tc-offload: true`，0 错包），单线内网访问 `http://192.168.1.1/` 延迟 2 ms，ROS 拨号一次成功
- **硬件加速与外设**：`rtl9617c_pe`（双 Taroko PE 799 MHz）、`rtl9617c_dpi`、`rtl9617c_fxs`（Le9641 SLIC）、SoC 温度约 `49.5°C`、`fw4 check` 180d 超时与 `nftables` 规则校验一次通过

---

## 7. 本目录文件索引

```
pt1500-h10/
├── README.md                                                     ← 本手册（含双模式架构、刷机与编译踩坑）
├── dual-mode/                                                    ← 核心创新：日常桥接 <-> 应急主路由双模式切换套件
│   ├── install.sh                                                ← 一键部署脚本（自动写 sysupgrade.conf 持久化）
│   ├── switch-mode.sh                                            ← CLI 原子切换与 PPPoE 凭据保护脚本
│   ├── modes/{bridge,router}/{network,dhcp,firewall}             ← 脱敏后的两套完整 UCI 模板
│   ├── nftables/90-ros-firewall.nft                              ← 移植自 RouterOS 的 fw4/nftables 防火墙规则
│   └── luci/                                                     ← 零侵入 LuCI admin/onu/mode 图形开关（rpcd/menu/acl/view）
├── build/
│   ├── build-immortalwrt.sh                                      ← 一键编译脚本（含 lld/llvm 与 rustup 依赖）
│   ├── pt1500-h10.config                                         ← 最小 defconfig 种子配置（含 CONFIG_LUCI_LANG_zh_Hans）
│   └── config.buildinfo                                          ← 实机固件完整 diffconfig
├── tools/
│   └── uboot_flash.py                                            ← U-Boot Web Failsafe 自动化工具（备份/UBI/Factory/刷机）
└── artifacts/
    ├── uboot/
    │   ├── youhua-pt1500-h10-ct-2p5g.boot.bin                    ← 通用 U-Boot v0.8.0 (2026.07)
    │   ├── youhua-pt1500-h10-ct-2p5g.manifest.json               ← U-Boot 签名与 stock-mtd0 校验清单
    │   └── SHA256SUMS.txt
    └── firmware/
        ├── immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g-squashfs-sysupgrade.itb
        ├── immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g-initramfs-recovery.itb
        ├── immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g.manifest
        └── sha256sums
```

---

## 8. 参考资料

- [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt) —— RTL9617C ImmortalWrt 主源码仓库
- [crysister/rtl9617c-packages](https://github.com/crysister/rtl9617c-packages) —— RTL9617C PON / PE 硬件加速 / QoS-v2 / IPTV-v2 / FXS 插件包
- [crysister/rtl9617c-uboot](https://github.com/crysister/rtl9617c-uboot) —— RTL9617C 通用 Web Failsafe U-Boot 与 `rtl9617c-migration-tools`
- [crysister/rtl9617c-factory](https://github.com/crysister/rtl9617c-factory) —— 从原厂 `mtd1`/`mtd2` 离线提取并构建 64 KiB `factory.bin`
- [lyq1996/rtl9617c-openwrt](https://github.com/lyq1996/rtl9617c-openwrt) —— RTL9617C OpenWrt 上游分支参考

---

*整理时间：2026-12-16*
