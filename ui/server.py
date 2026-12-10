#!/usr/bin/env python3
"""Local-only web console for solo-uid-proxy (Python 3 stdlib only).

Binds strictly to 127.0.0.1:18080 with per-launch CSRF token protection.
User-specific server IPs/usernames are stored locally in ~/.research-mobile/ui-config.json
outside the git repository.
"""

import json
import os
import re
import secrets
import subprocess
import sys
import threading
import webbrowser
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HOST = "127.0.0.1"
PORT = int(os.environ.get("SOLO_UI_PORT", "18080"))
REPO_ROOT = Path(__file__).resolve().parent.parent
UI_DIR = Path(__file__).resolve().parent
USER_DIR = Path.home() / ".research-mobile"
CONFIG_FILE = USER_DIR / "ui-config.json"
LOG_DIR = USER_DIR / "logs"
CSRF_TOKEN = secrets.token_urlsafe(24)

DEFAULT_CONFIG = {
    "campusAdapter": "以太网",
    "campusGateway": "",
    "servers": [],
}


def load_config() -> dict:
    if CONFIG_FILE.exists():
        try:
            data = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                data.setdefault("campusAdapter", DEFAULT_CONFIG["campusAdapter"])
                data.setdefault("campusGateway", "")
                data.setdefault("servers", [])
                return data
        except Exception:
            pass
    return json.loads(json.dumps(DEFAULT_CONFIG))


def save_config(data: dict) -> None:
    USER_DIR.mkdir(parents=True, exist_ok=True)
    CONFIG_FILE.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def run_ps(command: str, timeout: int = 20) -> tuple[int, str, str]:
    proc = subprocess.run(
        ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", command],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def run_cmd(args: list[str], timeout: int = 20) -> tuple[int, str, str]:
    proc = subprocess.run(
        args,
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def get_windows_status() -> dict:
    ps = r"""
$ErrorActionPreference = 'SilentlyContinue'
$adapters = @(Get-NetAdapter | Where-Object Status -eq 'Up' | ForEach-Object {
    $alias = $_.Name
    $cfg = Get-NetIPConfiguration -InterfaceAlias $alias
    $ipif = Get-NetIPInterface -InterfaceAlias $alias -AddressFamily IPv4 | Select-Object -First 1
    [PSCustomObject]@{
        name = $alias
        index = $_.InterfaceIndex
        desc = $_.InterfaceDescription
        ipv4 = ($cfg.IPv4Address.IPAddress -join ',')
        gateway = ($cfg.IPv4DefaultGateway.NextHop -join ',')
        ignoreDefaultRoutes = [string]$ipif.IgnoreDefaultRoutes
        metric = $ipif.InterfaceMetric
    }
})
$defaultRoutes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -PolicyStore ActiveStore | ForEach-Object {
    [PSCustomObject]@{
        interface = $_.InterfaceAlias
        nextHop = $_.NextHop
        metric = ($_.RouteMetric + $_.InterfaceMetric)
    }
})
$ports = @(Get-NetTCPConnection -State Listen | Where-Object LocalPort -in @(7897, 17898, 17899) | ForEach-Object {
    [PSCustomObject]@{
        address = $_.LocalAddress
        port = $_.LocalPort
        pid = $_.OwningProcess
    }
})
$fw = Get-NetFirewallRule -Name 'ResearchMobile-Block-Core-Campus' | Select-Object -First 1
$fwObj = if ($fw) {
    [PSCustomObject]@{ exists = $true; enabled = [string]$fw.Enabled; action = [string]$fw.Action }
} else {
    [PSCustomObject]@{ exists = $false; enabled = 'False'; action = 'None' }
}
$keepers = @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*tunnel_keeper.ps1*' } | ForEach-Object { $_.CommandLine })
$tasks = @(Get-ScheduledTask -TaskName 'ResearchMobile-Tunnel-*' | ForEach-Object {
    $tname = $_.TaskName
    $tag = $tname -replace '^ResearchMobile-Tunnel-',''
    $alive = ($keepers | Where-Object { $_ -like "*-TaskTag*$tag*" }).Count -gt 0
    [PSCustomObject]@{
        name = $tname
        state = if ($alive) { 'Running' } else { [string]$_.State }
    }
})
[PSCustomObject]@{
    adapters = $adapters
    defaultRoutes = $defaultRoutes
    ports = $ports
    firewall = $fwObj
    tasks = $tasks
} | ConvertTo-Json -Depth 5
"""
    rc, out, err = run_ps(ps, timeout=20)
    if rc != 0 or not out:
        return {"error": err or "Failed to query Windows status"}
    try:
        return json.loads(out)
    except Exception as exc:
        return {"error": f"JSON parse error: {exc}", "raw": out[:500]}


def safe_arg(val: str, pattern: str = r"^[A-Za-z0-9._:/-]+$") -> str:
    if not isinstance(val, str) or not re.match(pattern, val):
        raise ValueError(f"Invalid parameter value: {val!r}")
    return val


def test_server(srv: dict) -> dict:
    host = safe_arg(srv.get("host", ""))
    user = safe_arg(srv.get("user", ""))
    port = int(srv.get("sshPort", 22))
    uid = str(srv.get("uid", "")).strip()
    sock_path = f"/run/research-mobile-{uid}/proxy.sock" if uid.isdigit() else ""

    remote_script = (
        "echo SERVICES=$(systemctl is-active research-mobile-acl.service research-mobile.socket "
        "research-mobile-redsocks.service research-mobile-dns.service 2>/dev/null | tr '\\n' ','); "
        + (f"echo SOCK=$(ss -lx 2>/dev/null | grep -Fq '{sock_path}' && echo YES || echo NO); " if sock_path else "echo SOCK=UNKNOWN; ")
        + "echo EXAMPLE=$(env -i PATH=/usr/bin:/bin curl --max-time 6 -s -o /dev/null -w '%{http_code}' https://example.com 2>/dev/null || true); "
        + "echo OPENAI=$(env -i PATH=/usr/bin:/bin curl --max-time 6 -s -o /dev/null -w '%{http_code}' https://api.openai.com/v1/models 2>/dev/null || true)"
    )
    rc, out, err = run_cmd(
        ["ssh", "-F", "NUL", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-p", str(port), f"{user}@{host}", remote_script],
        timeout=25,
    )
    result = {"sshOk": rc == 0, "raw": out, "stderr": err}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            result[k.lower()] = v.strip().rstrip(",")
    return result


def audit_server(srv: dict) -> dict:
    host = safe_arg(srv.get("host", ""))
    user = safe_arg(srv.get("user", ""))
    port = int(srv.get("sshPort", 22))
    preflight = (REPO_ROOT / "audit" / "preflight_linux.sh").read_text(encoding="utf-8")

    proc = subprocess.run(
        ["ssh", "-F", "NUL", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", "-p", str(port),
         f"{user}@{host}", f"tr -d '\\r' | bash -s -- {user}"],
        input=preflight,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=25,
    )
    out = proc.stdout
    parsed = {}
    m_id = re.search(r"uid=(\d+)\(([^)]+)\)\s+gid=(\d+)\(([^)]+)\)", out)
    if m_id:
        parsed["uid"] = int(m_id.group(1))
        parsed["group"] = m_id.group(4)
    m_nft = re.search(r"^(/\S+/nft)$", out, re.MULTILINE)
    if m_nft:
        parsed["nft"] = m_nft.group(1)
    m_proxyd = re.search(r"^(/\S+/systemd-socket-proxyd)$", out, re.MULTILINE)
    if m_proxyd:
        parsed["proxyd"] = m_proxyd.group(1)
    return {"ok": proc.returncode == 0, "parsed": parsed, "output": out, "stderr": proc.stderr}


def prepare_server(srv: dict) -> dict:
    tag = safe_arg(srv.get("tag", "S1"), r"^[A-Za-z0-9_-]+$")
    host = safe_arg(srv.get("host", ""))
    user = safe_arg(srv.get("user", ""))
    port = int(srv.get("sshPort", 22))
    uid = int(srv.get("uid", 0))
    group = safe_arg(srv.get("group", user))
    slot = safe_arg(srv.get("slot", "S1"), r"^S[12]$")
    nft = safe_arg(srv.get("nft", "/usr/sbin/nft"))
    proxyd = safe_arg(srv.get("proxyd", "/usr/lib/systemd/systemd-socket-proxyd"))
    cand_name = f"candidate-{tag.lower()}"
    cand_dir = REPO_ROOT / cand_name

    logs = []
    rc, out, err = run_cmd([
        sys.executable, str(REPO_ROOT / "templates" / "render_linux.py"),
        "--user", user, "--uid", str(uid), "--group", group,
        "--port", "17897", "--nft", nft, "--proxyd", proxyd, "--out", str(cand_dir),
    ])
    logs.append(out or err)
    if rc != 0:
        return {"ok": False, "logs": "\n".join(logs)}

    rc, out, err = run_ps(
        f"& '{REPO_ROOT / 'scripts' / 'push_s1_proxy_env.ps1'}' -HostIp '{host}' -RemoteUser '{user}' -Slot '{slot}'"
    )
    logs.append(out or err)
    if rc != 0:
        return {"ok": False, "logs": "\n".join(logs)}

    run_cmd(["ssh", "-F", "NUL", "-o", "BatchMode=yes", "-p", str(port), f"{user}@{host}",
             f"mkdir -p ~/research-mobile-deploy/{cand_name}"])

    cand_files = [str(p) for p in cand_dir.iterdir() if p.is_file()]
    rc1, o1, e1 = run_cmd(
        ["scp", "-F", "NUL", "-o", "BatchMode=yes", "-P", str(port), *cand_files,
         f"{user}@{host}:~/research-mobile-deploy/{cand_name}/"]
    )
    logs.append(o1 or e1 or "Uploaded candidate files.")

    script_files = [
        str(REPO_ROOT / "templates" / "dns_socks5.py"),
        str(REPO_ROOT / "scripts" / "deploy_s1.sh"),
        str(REPO_ROOT / "scripts" / "upgrade_s1_tproxy.sh"),
        str(REPO_ROOT / "scripts" / "test_s1_isolation.sh"),
        str(REPO_ROOT / "scripts" / "rollback_s1_tproxy.sh"),
    ]
    rc2, o2, e2 = run_cmd(
        ["scp", "-F", "NUL", "-o", "BatchMode=yes", "-P", str(port), *script_files,
         f"{user}@{host}:~/research-mobile-deploy/"]
    )
    logs.append(o2 or e2 or "Uploaded deployment scripts.")

    run_cmd([
        "ssh", "-F", "NUL", "-o", "BatchMode=yes", "-p", str(port), f"{user}@{host}",
        "cd ~/research-mobile-deploy && for f in dns_socks5.py deploy_s1.sh upgrade_s1_tproxy.sh test_s1_isolation.sh rollback_s1_tproxy.sh; do sed -i 's/\\r$//' $f && chmod +x $f; done"
    ])

    step1_cmd = f'ssh -t -F NUL -p {port} {user}@{host} "sudo bash ~/research-mobile-deploy/deploy_s1.sh {user} <WINDOWS_LAN_IP> /home/{user}/research-mobile-deploy/{cand_name}"'
    step2_cmd = f'ssh -t -F NUL -p {port} {user}@{host} "sudo bash ~/research-mobile-deploy/upgrade_s1_tproxy.sh {user}"'
    enable_cmd = f'ssh -t -F NUL -p {port} {user}@{host} "sudo systemctl enable research-mobile-acl.service research-mobile.socket research-mobile-redsocks.service research-mobile-dns.service"'
    return {
        "ok": rc1 == 0 and rc2 == 0,
        "logs": "\n".join(x for x in logs if x),
        "commands": {
            "deployBase": step1_cmd,
            "upgradeTproxy": step2_cmd,
            "enableAutostart": enable_cmd,
        },
    }


def tunnel_action(payload: dict) -> dict:
    action = payload.get("action", "")
    tag = safe_arg(payload.get("tag", "S1"), r"^[A-Za-z0-9_-]+$")
    task_name = f"ResearchMobile-Tunnel-{tag}"

    if action == "start":
        rc, out, err = run_ps(f"Start-ScheduledTask -TaskName '{task_name}'")
        return {"ok": rc == 0, "output": out or f"Started {task_name}", "stderr": err}
    if action == "stop":
        ps = (
            f"Stop-ScheduledTask -TaskName '{task_name}' -ErrorAction SilentlyContinue; "
            f"Get-CimInstance Win32_Process | Where-Object {{ $_.ProcessId -ne $PID -and $_.CommandLine -like '*tunnel_keeper.ps1*' -and $_.CommandLine -like '*-TaskTag*{tag}*' }} | "
            f"ForEach-Object {{ Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }}"
        )
        rc, out, err = run_ps(ps)
        return {"ok": rc == 0, "output": out or f"Stopped {task_name}", "stderr": err}
    if action == "register":
        host = safe_arg(payload.get("host", ""))
        user = safe_arg(payload.get("user", ""))
        port = int(payload.get("sshPort", 22))
        uid = int(payload.get("uid", 0))
        win_port = int(payload.get("listenerPort", 17898))
        sock = f"/run/research-mobile-{uid}/proxy.sock"
        script = str(REPO_ROOT / "scripts" / "windows_register_autostart.ps1")
        ps = (
            f"Start-Process powershell -Verb RunAs -Wait -ArgumentList "
            f"'-NoProfile','-ExecutionPolicy','Bypass','-File','{script}',"
            f"'-TaskTag','{tag}','-HostIp','{host}','-RemoteUser','{user}',"
            f"'-SshPort','{port}','-RemoteSocket','{sock}','-WindowsListenerPort','{win_port}'"
        )
        rc, out, err = run_ps(ps, timeout=60)
        return {"ok": rc == 0, "output": f"Registered & started {task_name}", "stderr": err}
    if action == "uninstall":
        script = str(REPO_ROOT / "scripts" / "windows_register_autostart.ps1")
        ps = (
            f"Start-Process powershell -Verb RunAs -Wait -ArgumentList "
            f"'-NoProfile','-ExecutionPolicy','Bypass','-File','{script}',"
            f"'-TaskTag','{tag}','-Uninstall'"
        )
        rc, out, err = run_ps(ps, timeout=60)
        return {"ok": rc == 0, "output": f"Uninstalled {task_name}", "stderr": err}
    return {"ok": False, "stderr": f"Unknown action: {action}"}


def windows_action(payload: dict) -> dict:
    action = payload.get("action", "")
    campus = payload.get("campusAdapter", "").replace("'", "")
    gw = payload.get("campusGateway", "").replace("'", "")
    server_ip = payload.get("serverIp", "").replace("'", "")

    if action == "apply_routing":
        script = str(REPO_ROOT / "scripts" / "windows_step2_routing.ps1")
        ps = (
            f"Start-Process powershell -Verb RunAs -ArgumentList "
            f"'-NoExit','-NoProfile','-ExecutionPolicy','Bypass','-File','{script}',"
            f"'-Campus','{campus}','-CampusGW','{gw}','-Server1','{server_ip}'"
        )
        rc, out, err = run_ps(ps)
        return {"ok": rc == 0, "output": "Launched elevated routing setup window.", "stderr": err}
    if action == "apply_firewall":
        script = str(REPO_ROOT / "scripts" / "windows_step4_firewall.ps1")
        ps = (
            f"Start-Process powershell -Verb RunAs -ArgumentList "
            f"'-NoExit','-NoProfile','-ExecutionPolicy','Bypass','-File','{script}',"
            f"'-Campus','{campus}'"
        )
        rc, out, err = run_ps(ps)
        return {"ok": rc == 0, "output": "Launched elevated firewall rule window.", "stderr": err}
    if action == "rollback_routing":
        script = str(REPO_ROOT / "scripts" / "windows_rollback_routing.ps1")
        ps = (
            f"Start-Process powershell -Verb RunAs -ArgumentList "
            f"'-NoExit','-NoProfile','-ExecutionPolicy','Bypass','-File','{script}',"
            f"'-Campus','{campus}','-Server1','{server_ip}'"
        )
        rc, out, err = run_ps(ps)
        return {"ok": rc == 0, "output": "Launched elevated routing rollback window.", "stderr": err}
    return {"ok": False, "stderr": f"Unknown Windows action: {action}"}


class ConsoleHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args) -> None:
        pass  # Keep console clean

    def _send_json(self, data: dict, status: int = 200) -> None:
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _check_csrf(self) -> bool:
        if self.headers.get("X-Solo-Token") != CSRF_TOKEN:
            self._send_json({"ok": False, "stderr": "Invalid CSRF token"}, HTTPStatus.FORBIDDEN)
            return False
        return True

    def _read_json(self) -> dict:
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        return json.loads(raw.decode("utf-8"))

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            html = (UI_DIR / "index.html").read_text(encoding="utf-8")
            html = html.replace("__SOLO_CSRF_TOKEN__", CSRF_TOKEN)
            body = html.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/api/config":
            self._send_json(load_config())
            return
        if parsed.path == "/api/status":
            self._send_json(get_windows_status())
            return
        if parsed.path == "/api/tunnel/log":
            qs = parse_qs(parsed.query)
            tag = qs.get("tag", ["S1"])[0]
            try:
                tag = safe_arg(tag, r"^[A-Za-z0-9_-]+$")
            except ValueError:
                self._send_json({"ok": False, "stderr": "Invalid tag"}, 400)
                return
            lf = LOG_DIR / f"tunnel-{tag}.log"
            if lf.exists():
                lines = lf.read_text(encoding="utf-8", errors="replace").splitlines()[-80:]
                self._send_json({"ok": True, "log": "\n".join(lines)})
            else:
                self._send_json({"ok": True, "log": "(暂无日志，任务启动后会写入 ~/.research-mobile/logs/)"})
            return

        self.send_error(HTTPStatus.NOT_FOUND)

    def do_POST(self) -> None:
        if not self._check_csrf():
            return
        parsed = urlparse(self.path)
        try:
            payload = self._read_json()
            if parsed.path == "/api/config":
                save_config(payload)
                self._send_json({"ok": True})
            elif parsed.path == "/api/server/test":
                self._send_json(test_server(payload))
            elif parsed.path == "/api/server/audit":
                self._send_json(audit_server(payload))
            elif parsed.path == "/api/server/prepare":
                self._send_json(prepare_server(payload))
            elif parsed.path == "/api/tunnel/action":
                self._send_json(tunnel_action(payload))
            elif parsed.path == "/api/windows/action":
                self._send_json(windows_action(payload))
            else:
                self.send_error(HTTPStatus.NOT_FOUND)
        except Exception as exc:
            self._send_json({"ok": False, "stderr": str(exc)}, 500)


def main() -> None:
    server = ThreadingHTTPServer((HOST, PORT), ConsoleHandler)
    url = f"http://{HOST}:{PORT}"
    print(f"solo-uid-proxy Web Console running at {url}")
    print("Press Ctrl+C to stop.")
    if "--no-browser" not in sys.argv:
        threading.Timer(0.6, lambda: webbrowser.open(url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down console...")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
