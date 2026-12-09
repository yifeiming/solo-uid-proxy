# 第二台（及更多）Linux 服务器（S2）部署指南

Windows 端在运行 `scripts/windows_step4_merge_clash.ps1` 时已自动为 S2 预留了独立的本地监听器 `127.0.0.1:17899` 及随机凭据（保存在本机 `C:\Users\<用户名>\.research-mobile\credentials.env` 中的 `S2_USER` / `S2_PASS`）。

在另一台服务器（S2）上复刻本方案只需以下 5 步。

---

## 第 1 步：在 Windows 添加 S2 主机路由（管理员 PowerShell）

将 `<S2_IP>` 替换为 S2 的真实校园内网 IP：

```powershell
New-NetRoute -DestinationPrefix "<S2_IP>/32" `
  -InterfaceAlias "以太网 3" `
  -NextHop "<CAMPUS_GW>" `
  -RouteMetric 5 `
  -PolicyStore ActiveStore

# 验证通过校园有线口直连 S2 的 22 端口
Test-NetConnection -ComputerName "<S2_IP>" -Port 22 -InformationLevel Detailed
```

---

## 第 2 步：对 S2 进行只读审计

**切勿直接沿用 S1 的 UID 或 GID**，每台服务器的用户 UID 可能不同。先在 Windows 执行只读审计：

```powershell
Get-Content -Raw ".\audit\preflight_linux.sh" | ssh -F NUL <S2_USER>@<S2_IP> "tr -d '\r' | bash -s -- <S2_USER>"
```

记录输出中的：
- 目标用户的真实 `UID` 和主组 `GID`（例如 `uid=1005(alice) gid=1005(alice)`）
- `nft` 与 `systemd-socket-proxyd` 路径
- 端口 `17897` 是否空闲

---

## 第 3 步：生成 S2 专属候选配置并部署基础隔离入口

在 Windows 本地生成 `candidate-s2/`：

```powershell
python templates/render_linux.py `
  --user <S2_USER> `
  --uid <S2_UID> `
  --group <S2_GROUP> `
  --port 17897 `
  --nft /usr/sbin/nft `
  --proxyd /usr/lib/systemd/systemd-socket-proxyd `
  --out candidate-s2
```

参照 `scripts/deploy_s1.sh`（将脚本参数中的用户名、UID、客户端 IP 与目录替换为 S2 的真实值），上传并在 S2 上以 `sudo` 执行安装。

---

## 第 4 步：写入 S2 凭据并启动 S2 独立反向隧道

1. 参照 `scripts/push_s1_proxy_env.ps1`，改读 `credentials.env` 中的 `S2_USER` / `S2_PASS`，推送 `0600` 权限的 `~/.config/research-mobile/proxy.env` 到 S2。
2. 在 Windows 启动指向 `17899` 的独立 OpenSSH StreamLocal 隧道：

```powershell
ssh -NT -F NUL `
  -o ExitOnForwardFailure=yes `
  -o ServerAliveInterval=30 `
  -o ServerAliveCountMax=3 `
  -R "/run/research-mobile-<S2_UID>/proxy.sock:127.0.0.1:17899" `
  "<S2_USER>@<S2_IP>"
```

---

## 第 5 步：升级 S2 为按 UID 全透明代理并验收

1. 上传 `templates/dns_socks5.py` 及修改好 `TARGET_USER=<S2_USER>` 的 `upgrade_s1_tproxy.sh` 到 S2，执行 `sudo bash` 完成 `redsocks` + `dns_socks5.py` + `nftables` 透明分流部署。
2. 若 S2 的 `/etc/environment` 中存在残留的旧代理配置，仅在 `<S2_USER>` 的 `~/.bashrc` 和 `~/.profile` 中添加：
   ```bash
   unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY NODE_USE_ENV_PROXY
   ```
3. 验收要点：
   - `<S2_USER>` 在不设任何代理环境变量下，`getent hosts chatgpt.com` 返回真实 IPv4，`curl https://api.openai.com/v1/models` 返回 `401`；
   - S2 上另一个普通用户访问 `127.0.0.1:17897` 被拒绝、`nft` counter 增长，且其原有校园网直连基线不受影响。
