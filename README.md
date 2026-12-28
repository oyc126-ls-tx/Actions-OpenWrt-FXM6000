# FXM6000 Hyfy 固件构建（ZWRT 开源基线，SPI-NAND 版）

面向 **中国移动 CMCC FXM6000（SPI-NAND 版，VID 0x01080281，ZX279133）** 的 `immortalwrt-Hyfy` 定制固件。

> 注意：FXM6000 有两个硬件版本。ZWRT 上游的 `cmcc_fxm6000` 是 **并行 Denali NAND 版（VID 0x01080481）**，本仓库是 **SPI-NAND 版（VID 0x01080281）**，两者驱动/分区/启动方式完全不同，不可互刷。

## 基线

- ZWRT（`fxfall/ZWRT@next`，固定 commit `770b9f0c`），Linux 7.3.10。
- 在 ZWRT 基础上新增 `cmcc_fxm6000_spinand` 设备：SPI-NAND（复旦微 FM25S01A）DTS + BootWeb 统一 UBI 落盘。
- 复用 ZWRT 现成的 SPI 控制器（`zte,zx279133-sfc`）、companion（ZX279201）/FTTR（`zte-fttrd`）/zmesh 驱动，无需跨内核移植。
- FTTR 光组件型号尚未实测确认（DTS 沿用并行版 UX3326 声明），`fttr0`/`mini-olt` 链路需接从设备后验证。

## 分区（与设备 `/proc/mtd` 一致）

| 分区 | 偏移 | 大小 | 属性 |
| --- | --- | --- | --- |
| boot | 0x00000000 | 2 MiB | 只读 |
| kernel0 | 0x00200000 | 32 MiB | 只读 |
| kernel1 | 0x02200000 | 32 MiB | 只读 |
| others | 0x04200000 | 6 MiB | 只读 |
| parameter tags | 0x04800000 | 4 MiB | 只读 |
| usercfg | 0x04c00000 | 8 MiB | 只读 |
| middleware | 0x05400000 | 4 MiB | 只读 |
| wlan | 0x05800000 | 4 MiB | 只读 |
| **kernel2** | 0x05c00000 | 153.375 MiB | **可写 UBI**（kernel/rootfs/rootfs_data） |
| GN25L95_datas | 0x0f560000 | 640 KiB | 只读 |
| **bootweb** | 0x0f600000 | 2 MiB | BootWeb 恢复台（原厂保留） |

## 功能

- `immortalwrt-Hyfy` 命名、主机名、时区/NTP、zram。
- MaoFan 主题/仪表盘、PassWall（Xray + SingBox）、Samba 4.22.7 + USB 共享、Diskman、ttyd、htop/nano/tcpdump/bash/curl。
- ZMesh 组网（含 802.11k/v 条件写入修复 + 冷启动 L2 自恢复 + 25s br-lan 等待）。
- FTTR 全光下行：ZX279201 companion + FTTR BoB（`zte-fttrd` + `luci-app-zte-fttr` + `prplmesh`；实际光组件兼容性待实机验证）。
- IPTV / 组播（备用）：`luci-app-zte-iptv`（桥接 / 混合 / 纯路由模式，中文界面）、`zte-iptv-omcproxy`（IGMPv2/v3 + MLD 代理）、`zte-iptv-msd`（组播/FCC/RTSP 转 HTTP 单播）。**默认全部关闭**（`enabled=0`），不改动现有网络；需要时在「网络 → IPTV」里配置运营商参数后启用。
- 硬件信息页：`luci-app-zx279133-hw`（移植自原 PonWrt），「状态 → Hardware Status」查看 CPU/NP/WOE/温度/光模块/网口实时数据。
- 首启随机 WPA2 密钥（`Hyfy` / `Hyfy_5G`），写在 `/etc/hyfy-wifi-psk`。

## 构建

```bash
bash build-fxm6000.sh /path/to/empty-linux-build-dir
```

GitHub Actions：手动运行 `FXM6000 Hyfy Builder`，产物 `immortalwrt-Hyfy-FXM6000-<run>`。

## 首次刷机（BootWeb 网页）

> **不要**在任何现有系统里直接 `sysupgrade`。首次必须走 BootWeb 网页恢复台。

1. 备份：`cat /proc/mtd`，逐分区 `dd if=/dev/mtdN of=/tmp/mtdN.bin`，尤其保留 `boot`/`kernel0`/`kernel1`/`others`/`parameter tags`/`GN25L95_datas`（MAC/SN 与光口校准）。
2. 电脑设静态 IP `192.168.1.100/24`，网线插 LAN 口。
3. 断电重上电，**3 秒内**按住 Reset（或 WiFi/LED 键）进入 BootWeb；按键无效则用 TTL 串口。
4. 浏览器 `http://192.168.1.1/`，上传 `immortalwrt-Hyfy-*-cmcc_fxm6000_spinand-squashfs-sysupgrade.bin`。
5. BootWeb 合成统一 UBI 写入 `kernel2` 后自动重启。

## 在线升级（sysupgrade）

- 从本版起支持 LuCI「系统 → 备份/升级」直接上传 sysupgrade.tar：校验会核对 tar 目录名（`sysupgrade-cmcc_fxm6000_spinand/`）与 `kernel2` UBI 分区偏移/大小，拒绝其它机型镜像；BootWeb 分区不参与写入。
- 跨大版本或异常时仍可用 BootWeb 恢复台兜底。

## 首启后

- 默认 Wi-Fi：`Hyfy` / `Hyfy_5G`，密钥见 `/etc/hyfy-wifi-psk` 或 SSH banner。
- 管理员 `root`，首次登录请立即改密码。
