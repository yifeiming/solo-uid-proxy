# 架构原理与安全边界详解

本文档详细说明本方案各组件的分工、数据流转路径、防环路设计以及权限隔离边界。

---

## 1. Windows 端设计

### 1.1 双网卡路由分流
当 Windows 同时接入校园网有线（未登录外网认证，仅通内网）和手机热点 Wi-Fi（有外网）时，Windows 默认往往给有线口更高的优先级或保留其默认网关 `0.0.0.0/0`，导致外网流量误发往未认证的有线口。

解决方案（见 `scripts/windows_step2_routing.ps1`）：
1. 为每台目标 Linux 服务器添加精确的 `/32` 主机路由，下一跳指向校园有线网关（`PolicyStore ActiveStore` 用于安全试点，确认稳定后再持久化）。
2. 对校园有线接口启用 `IgnoreDefaultRoutes Enabled` 并移除残留的 `0.0.0.0/0` 和 `::/0` 默认路由。
3. 结果：访问目标服务器走校园有线口，访问所有公网地址默认走手机热点 `WLAN`。

### 1.2 Clash Verge 独立监听与防回退防火墙
- 在 Clash Verge 的 `Merge.yaml` 中为每台服务器新增独立 `mixed` 监听器（`17898` 给 S1，`17899` 给 S2），强制 `listen: 127.0.0.1` 且 `allow-lan: false`。
- 通过 `scripts/windows_step4_firewall.ps1` 添加 Windows 出站防火墙规则 `ResearchMobile-Block-Core-Campus`，阻断 `verge-mihomo` 内核经校园有线口出站，确保手机热点断开时代理连接直接失败而不会尝试走校园网。
- 在 `Merge.yaml` 中设置 `tun.route-exclude-address` 排除校园私网段，避免 SSH 长连接隧道经过 TUN 虚拟网卡。

---

## 2. 跨主机隧道层：OpenSSH StreamLocal

相比传统的 `ssh -R 17897:127.0.0.1:17898`（远端 TCP 端口容易被同机其他用户访问，且断线后端口可能被抢占），本方案采用：

1. **私有目录 + Unix 域套接字**：由 `systemd-tmpfiles` 创建 `/run/research-mobile-<UID>`（权限 `0700`，仅目标用户可进入），SSH 将 Windows 监听器反向转发至 `/run/research-mobile-<UID>/proxy.sock`（`StreamLocalBindMask 0177`，权限 `0600`）。
2. **`systemd-socket-proxyd` 占位本地端口**：`research-mobile.socket` 由 PID 1 (`systemd`) 长期持有 `127.0.0.1:17897`，收到连接后按需拉起以目标用户运行的 `systemd-socket-proxyd`，转发至私有 `proxy.sock`。即使 SSH 断线，端口仍由系统持有，不会被其他普通用户抢占。

---

## 3. Linux 透明代理与防环路设计

为了让目标用户在 Linux 上**无需配置任何代理环境变量或浏览器代理**即可透明访问外网，且不影响其他用户，采用以下三组件协作：

### 3.1 独立系统账号防环路
- `redsocks`（TCP 透明代理，监听 `127.0.0.1:12345`）和 `dns_socks5.py`（DNS 转发器，监听 `127.0.0.1:1053`）均运行在独立的系统低权限账号 `redsocks` 下（其 UID ≠ 目标用户 UID）。
- 因此当 `redsocks` 或 `dns_socks5.py` 向上游 `127.0.0.1:17897` 发起 SOCKS5 连接时，`nftables` 的 `output_nat` 链第一条规则 `meta skuid != <TARGET_UID> return` 会直接放行，从根源上杜绝流量死循环。

### 3.2 纯净 DNS-over-SOCKS5（`templates/dns_socks5.py`）
- 校园网 DNS 常对海外域名返回污染结果（如假 IPv6 地址）。
- `nftables` 将目标用户发出的所有 `UDP/TCP 53` 查询（包括发往 `systemd-resolved` `127.0.0.53:53` 的请求）重定向至 `127.0.0.1:1053`。
- `dns_socks5.py` 对 `AAAA`（IPv6）查询直接返回合法的 `NOERROR/NODATA`，迫使应用使用 IPv4 通过 `redsocks` 转发；对其余查询通过 `127.0.0.1:17897`（SOCKS5 TCP）发往 `1.1.1.1:53` / `8.8.8.8:53` 获取纯净解析。

### 3.3 `nftables` 双表结构（与 `ufw` / `docker` 共存）
- **`table inet research_mobile_acl`（filter 过滤表）**：
  - `output_guard`：仅允许 `{ TARGET_UID, REDSOCKS_UID }` 访问 `127.0.0.1:17897`；仅允许 `TARGET_UID` 访问 `12345` 和 `1053`；拒绝 `TARGET_UID` 的外部 QUIC（UDP 443，促使浏览器回退 TCP 走透明代理）与外部 IPv6。
  - `input_guard`：丢弃一切来自非 `lo` 接口、目标为 `17897` / `12345` / `1053` 的入站包。
- **`table ip research_mobile_tproxy`（nat 重定向表）**：
  - `output_nat`：非 `TARGET_UID` 立即 `return`；`TARGET_UID` 的 DNS 重定向至 `:1053`；私网与回环地址（`127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16` 等）直连 `return`；其余所有外网 TCP 重定向至 `:12345`。
- 由于使用了独立的表名，不会覆盖或破坏服务器上原有的 `ufw`、`iptables-nft` 和 `docker` 规则。

---

## 4. 安全边界说明

- **有效防护对象**：同一 Linux 主机上不具备特权、不同 UID 的其他普通账号（即使知道端口号也无法建立 TCP 连接，且无法访问 `0700` 私有目录与 `0600` socket）。
- **不在此边界内**：`root`、可免密/任意 `sudo` 的管理员、共享同一 UID 的进程、以及目标用户主动向外二次分享代理的情况。
- **协议覆盖范围**：覆盖目标用户的全部外网 TCP 流量与标准 DNS 查询；不支持非 DNS 的原生 UDP 与 ICMP（`ping` 不通属正常现象）。
