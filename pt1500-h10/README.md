# 优华 Youhua PT1500-H10（RTL9617C · 2.5G）刷机与自编译 ImmortalWrt 实战手册

> 场景：上海电信 10G-EPON 线路，将 **优华 PT1500-H10（2.5G 版，Realtek RTL9617C 四核 Cortex-A55）**
> 从原厂电信定制系统完整迁移至 **通用 Web Failsafe U-Boot + 自编译 ImmortalWrt（Linux 6.18.64）**，
> 保留完整硬件生态（2.5G PHY、10G-EPON、双核 Taroko PE 硬件加速、QoS-v2、IPTV-v2、FXS 电话口、温度监控）。
>
> 文中所有设备级标识（MAC、PON SN、设备 SN、LOID、Telnet/su 密码）均已按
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

## 5. 实机验收结果

刷入本仓库 `artifacts/firmware/immortalwrt-rtl9617c-generic-youhua_pt1500_h10_2p5g-squashfs-sysupgrade.itb` 后，实机 SSH + Web 验收结果：

- **系统与内核**：`ImmortalWrt SNAPSHOT r0-db5d067` / `Linux 6.18.64 #0 SMP aarch64`
- **机型识别**：`Youhua PT1500-H10 2.5G`（`youhua,pt1500-h10-2p5g`）
- **存储空间**：UBI 三卷布局完整 —— `factory`（124 KiB）、`fit`（12.8 MiB）、`rootfs_data`（219.5 MiB，`/overlay` 可用 **196.1 MiB**）
- **Factory 身份继承**：`/sys/bus/platform/devices/4f5500000.pon/factory_*` 无损读取 `vendor_id=YHTC`、`equipment_id=PT1500-H10`、`hw=PT1500R_V01`、`sw=V4.0.0`、`onu_mac` 与 `serial_number`
- **网口与 2.5G PHY**：`lan1`（`RTL8221B HiSGMII 2.5Gbps PHY`）、`lan2~lan4`（`Realtek RTL9617C Quad GPHY`）、`pon0`/`pon-oam0` 全部正常，MAC 按 `BASE_MAC` 连续递增
- **硬件加速与外设**：
  - `rtl9617c_pe`：双 Taroko MIPS32 PE 就绪（PE 799 MHz / AXI 399 MHz）
  - `rtl9617c_dpi`：L7 DPI / QUIC SNI / POL2 审计引擎加载正常
  - `rtl9617c_fxs`：Le9641 SLIC 就绪（`/dev/fxs0` + ALSA `hw:0,0`）
  - BOSA `A2H` 校准加载正常，`epon-d10g` SerDes 与 MAC/PCS/FEC 就绪，`pon-oamd` 与 `pon-leds.uc` 正常运行
  - LuCI ubus 服务全部注册：`luci.rtl9617c-{pon,pe,qos-v2,iptv-v2,fxs,system}`
  - SoC 温度读取正常（空载约 `52.5°C`）

> 首次登录：`http://192.168.1.1/` 或 `ssh root@192.168.1.1`（默认空密码，**务必第一时间设置 root 密码**）。
> 如接入上海电信 10G-EPON：在 LuCI → RTL9617C PON 页面确认模式为 `epon-d10g` 并填入线路 LOID，纯桥接 VLAN 0 即可交由主路由拨号。

---

## 6. 本目录文件索引

```
pt1500-h10/
├── README.md                                                     ← 本手册
├── build/
│   ├── build-immortalwrt.sh                                      ← 一键编译脚本（含 lld/llvm 与 rustup 依赖）
│   ├── pt1500-h10.config                                         ← 最小 defconfig 种子配置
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

## 7. 参考资料

- [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt) —— RTL9617C ImmortalWrt 主源码仓库
- [crysister/rtl9617c-packages](https://github.com/crysister/rtl9617c-packages) —— RTL9617C PON / PE 硬件加速 / QoS-v2 / IPTV-v2 / FXS 插件包
- [crysister/rtl9617c-uboot](https://github.com/crysister/rtl9617c-uboot) —— RTL9617C 通用 Web Failsafe U-Boot 与 `rtl9617c-migration-tools`
- [crysister/rtl9617c-factory](https://github.com/crysister/rtl9617c-factory) —— 从原厂 `mtd1`/`mtd2` 离线提取并构建 64 KiB `factory.bin`
- [lyq1996/rtl9617c-openwrt](https://github.com/lyq1996/rtl9617c-openwrt) —— RTL9617C OpenWrt 上游分支参考

---

*整理时间：2026-12-15*
