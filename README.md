# Linux 共享服务器单用户透明移动网络代理方案（Windows 双网卡 + SSH StreamLocal + nftables UID 隔离）

本项目提供一套完整的自动化脚本与配置模板，用于在 **Windows 双网卡（未登录外网认证的校园有线网 + 个人手机热点）** 环境下，将 Windows 上的个人移动网络代理安全转发给校园内网 Linux 共享服务器上的**指定单个用户**，实现该用户的**全透明外网访问（无需在终端或浏览器中手动配置代理）**，同时确保服务器上的**其他所有普通用户 100% 保持原校园网不变且无法借用手机流量**。

> **合规与使用边界**：本方案中 Linux 外网请求经校园内网 SSH 隧道转发至 Windows 后再由个人手机热点出公网。部署前请确认实验室、服务器管理员及所在机构的网络管理规定允许该接入方式。

---

## 核心特性

- **Windows 零外网登录校园网**：有线口禁用默认路由，仅保留目标服务器的 `/32` 静态主机路由；外网全部走手机热点 Wi-Fi + Clash Verge，防火墙禁止代理内核经有线口出站。
- **Linux 指定用户全透明代理**：通过 `nftables` 按 `meta skuid` 精准分流 + `redsocks` 透明 TCP 转发 + 本地 `dns_socks5.py` 纯净 DNS 转发，目标用户的 `Firefox`、`Codex CLI`、`curl`、`pip`、`git` 等工具开箱即用，无需配置 `http_proxy`。
- **其他用户零影响 + 多层权限隔离**：
  1. `nftables` `output_nat` 第一行即对非目标 UID 执行 `return`，其他用户流量完全不受影响；
  2. `nftables` `output_guard` / `input_guard` 内核级拒绝其他 UID 访问代理与转发端口（`17897`、`12345`、`1053`）；
  3. OpenSSH StreamLocal 远端 Unix Socket 置于 `0700` 私有目录 `/run/research-mobile-<UID>/proxy.sock`，`systemd-socket-proxyd` 占位本地回环端口防止断线抢占；
  4. Windows 端 Clash Verge 为每台服务器分配独立 `127.0.0.1` 监听器与高强度随机凭据，严禁开启 Allow LAN。
- **可审计、可一键回滚**：Windows 路由与 Linux 透明代理层均提供自动备份与一键回滚脚本。

---

## 流量架构总览

```text
[Linux 共享服务器]
  ├─ 其他所有用户 (UID ≠ 目标UID) ──→ nftables 直接 return ──→ 原校园网网卡（零影响）
  │
  └─ 指定用户 (如 researcher, UID = 1001)
       ├─ 访问本机 / 校园内网 (127.0.0.0/8, 172.16.0.0/12 等) ──→ 直连放行（SSH 不断）
       ├─ DNS 查询 (UDP/TCP 53) ──→ nftables 重定向到 127.0.0.1:1053 (dns_socks5.py) ─┐
       └─ 其他外网 TCP 流量 ──────→ nftables 重定向到 127.0.0.1:12345 (redsocks) ─────┤
                                                                                      ↓
                                                            127.0.0.1:17897 (systemd-socket-proxyd)
                                                                                      ↓
                                                         /run/research-mobile-<UID>/proxy.sock (0700)
                                                                                      ↓
                                                         ══════ 校园网内 OpenSSH 反向隧道 ══════
                                                                                      ↓
[Windows]  127.0.0.1:17898 (S1) / 17899 (S2) ──→ Clash Verge ──→ WLAN 2 (手机热点) ──→ 公网
           （Windows 防火墙禁止 verge-mihomo 经校园有线口出站）
```

详细架构与安全边界说明见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 目录结构

```text
.
├── README.md                              # 项目总览与使用手册
├── start_ui.bat                           # Windows 双击一键启动本地 Web 控制台
├── ui/
│   ├── server.py                          # 零依赖 Python 标准库本地后端（仅监听 127.0.0.1:18080）
│   └── index.html                         # 现代深色单页控制台（状态监控、一键测通、自启管理、部署向导）
├── docs/
│   ├── ARCHITECTURE.md                    # 深度架构原理、各层职责与安全边界
│   └── S2_DEPLOY_GUIDE.md                 # 第二台（及更多）Linux 服务器部署指南
├── audit/
│   └── preflight_linux.sh                 # Linux 只读环境审计脚本（UID、sshd、nft、防火墙等）
├── templates/
│   ├── render_linux.py                    # 按真实参数生成 systemd / tmpfiles / nftables 候选配置
│   ├── dns_socks5.py                      # 轻量级纯标准库 UDP/TCP DNS-over-SOCKS5 转发器
│   └── mihomo-listeners.example.yaml      # Clash Verge / Mihomo 独立认证监听器覆写示例
└── scripts/
    ├── windows_step2_routing.ps1          # Windows 备份网络基线、加主机路由并禁用校园口默认路由
    ├── windows_rollback_routing.ps1       # Windows 路由一键回滚
    ├── windows_step4_merge_clash.ps1      # 自动生成随机密码并合并监听器到 Clash Verge Merge.yaml
    ├── windows_step4_firewall.ps1         # 校验仅回环监听并创建防火墙规则阻断内核走校园网
    ├── tunnel_keeper.ps1                  # 防多开、断网自动重连的 SSH 反向隧道后台守护脚本
    ├── windows_register_autostart.ps1     # 注册/卸载 Windows 开机登录静默自启计划任务
    ├── push_s1_proxy_env.ps1              # 安全写入 0600 权限的 proxy.env 到目标服务器（不打印密码）
    ├── start_tunnel_s1.ps1                # 手动前台启动 OpenSSH StreamLocal 反向隧道
    ├── deploy_s1.sh                       # Linux 部署基础隔离入口（systemd-socket-proxyd + nft ACL）
    ├── upgrade_s1_tproxy.sh               # Linux 升级为按 UID 全透明代理（redsocks + DNS + output_nat）
    ├── test_s1_isolation.sh               # Linux 非授权用户隔离验收测试脚本
    └── rollback_s1_tproxy.sh              # Linux 透明代理层一键回滚
```

---

## 本地 Web 控制台（推荐日常使用）

直接双击项目根目录的 `start_ui.bat`（或运行 `python ui/server.py`），浏览器会自动打开 `http://127.0.0.1:18080`：
- **零第三方依赖**（仅需 Python 3 标准库），严格只监听本机回环 `127.0.0.1` 并内置随机 CSRF Token 保护。
- **个人配置隔离**：你的服务器 IP、用户名、网卡名仅保存在本机 `~/.research-mobile/ui-config.json`，不会写入项目仓库。
- **核心功能**：Windows 双网卡/Clash/防火墙实时绿灯监控、一键测通 OpenAI 透明代理、一键启停隧道与开关开机自启计划任务、查看隧道实时日志、新增服务器自动只读审计与部署包上传向导。

---

## 快速部署流程（以 S1 为例）

### 1. Windows 双网卡路由分流（管理员 PowerShell）
```powershell
powershell -ExecutionPolicy Bypass -File ".\scripts\windows_step2_routing.ps1" `
  -Campus "以太网" -CampusGW "192.0.2.1" -Server1 "192.0.2.10"
```

### 2. 配置 Clash Verge 独立监听器与出站防火墙
```powershell
# 自动生成 28 位随机密码并追加 17898/17899 监听器到 Merge.yaml（凭据仅存本机 ~/.research-mobile/credentials.env）
powershell -ExecutionPolicy Bypass -File ".\scripts\windows_step4_merge_clash.ps1"
```
在 Clash Verge 界面**重启/重载配置**后，以管理员身份运行防火墙阻断与监听校验：
```powershell
powershell -ExecutionPolicy Bypass -File ".\scripts\windows_step4_firewall.ps1" -Campus "以太网 3"
```

### 3. Linux 只读审计与生成配置
```bash
# 在 Linux 上运行只读审计，确认真实 UID / GID / sshd 策略 / 工具路径
bash audit/preflight_linux.sh researcher

# 用实测参数生成候选单元与 ACL（切勿跨机器照抄 UID）
python3 templates/render_linux.py \
  --user researcher --uid 1001 --group researcher --port 17897 \
  --nft /usr/sbin/nft --proxyd /usr/lib/systemd/systemd-socket-proxyd \
  --out ./candidate-s1
```

### 4. 部署基础隔离层与全透明代理层
1. 在 Linux 上执行 `sudo bash deploy_s1.sh` 部署 `systemd-socket-proxyd` 与 `nftables` UID 白名单。
2. 在 Windows 运行 `.\scripts\push_s1_proxy_env.ps1` 与 `.\scripts\start_tunnel_s1.ps1` 建立反向隧道。
3. 在 Linux 上执行 `sudo bash upgrade_s1_tproxy.sh` 安装 `redsocks`、部署 `dns_socks5.py` 并启用按 UID 透明分流。
4. 执行 `sudo bash test_s1_isolation.sh` 验证其他普通用户被内核拒绝且原校园网不受影响。

部署第二台服务器（S2）请直接参考 [docs/S2_DEPLOY_GUIDE.md](docs/S2_DEPLOY_GUIDE.md)。

---

## 日常使用与排错清单

- **日常开启**：手机开热点 → Windows 连热点并开 Clash Verge → 在 PowerShell 常驻运行 `.\scripts\start_tunnel_s1.ps1`。
- **Linux 终端 / Agent（如 Codex CLI）**：无需配置 `http_proxy` 环境变量，直接运行即可。如果系统 `/etc/environment` 存在历史残留的死代理（如 `127.0.0.1:7897`），请在目标用户的 `~/.bashrc` 与 `~/.profile` 末尾 `unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY NODE_USE_ENV_PROXY`。
- **Firefox 浏览器**：在 **设置 → 网络设置** 中选择 **“不使用代理服务器”**（避免读取系统环境变量中的旧代理端口）。
- **Clash Verge TUN 模式共存**：确保 `Merge.yaml` 的 `tun.route-exclude-address` 已排除校园内网网段（如 `172.16.0.0/12`、`10.0.0.0/8`、`192.168.0.0/16`），防止 SSH 反向隧道穿过 gVisor 栈导致僵死。
- **OpenSSH 隧道冲突**：如 `~/.ssh/config` 中已有其他 `RemoteForward`，隧道脚本已使用 `-F NUL` 隔离配置，避免端口冲突（注意不要与 `-o ClearAllForwardings=yes` 混用，否则会同时清掉命令行的 `-R`）。

---

## 一键回滚

- **Linux 撤销透明代理层**：
  ```bash
  sudo bash ~/research-mobile-deploy/rollback_s1_tproxy.sh
  ```
- **Windows 恢复默认路由（管理员 PowerShell）**：
  ```powershell
  powershell -ExecutionPolicy Bypass -File ".\scripts\windows_rollback_routing.ps1"
  ```
