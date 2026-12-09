#!/usr/bin/env bash
set -euo pipefail

TARGET_USER="${1:-researcher}"

echo "=== 1. Host & OS ==="
hostname
cat /etc/os-release | grep -E '^(NAME|VERSION)=' || true
uname -r

echo "=== 2. Target User ==="
id "$TARGET_USER"
echo "SSH_CONNECTION=${SSH_CONNECTION:-<none>}"

echo "=== 3. Network & Route ==="
ip -brief addr
ip route show default || true

echo "=== 4. Tools & Paths ==="
command -v nft || echo "nft: NOT FOUND"
nft --version 2>/dev/null || true
find /usr/lib/systemd /lib/systemd -maxdepth 2 -name systemd-socket-proxyd 2>/dev/null || echo "systemd-socket-proxyd: NOT FOUND"
command -v systemctl || echo "systemctl: NOT FOUND"
command -v curl || echo "curl: NOT FOUND"
command -v python3 || echo "python3: NOT FOUND"

echo "=== 5. Firewall Managers ==="
for svc in nftables ufw firewalld docker; do
  if systemctl list-unit-files "${svc}.service" >/dev/null 2>&1; then
    printf "%-12s active=%-10s enabled=%s\n" "$svc" \
      "$(systemctl is-active "${svc}.service" 2>/dev/null || true)" \
      "$(systemctl is-enabled "${svc}.service" 2>/dev/null || true)"
  fi
done

echo "=== 6. Port 17897 & Existing Artifacts Check ==="
ss -lnt | grep ':17897' || echo "Port 17897: FREE"
TARGET_UID="$(id -u "$TARGET_USER")"
ls -ld "/run/research-mobile-${TARGET_UID}" 2>/dev/null || echo "/run/research-mobile-${TARGET_UID}: NOT PRESENT"
systemctl list-unit-files 'research-mobile*' 2>/dev/null || true

echo "=== 7. Effective sshd Forwarding Policy (requires sudo) ==="
CLIENT_IP="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $1}')"
if [[ -n "$CLIENT_IP" ]] && command -v sudo >/dev/null 2>&1; then
  sudo -n sshd -T -C "user=${TARGET_USER},host=${CLIENT_IP},addr=${CLIENT_IP}" 2>/dev/null | \
    grep -E '^(allowstreamlocalforwarding|disableforwarding|streamlocalbindmask|streamlocalbindunlink|allowtcpforwarding|gatewayports|permitlisten) ' || \
    echo "(Run with sudo password manually: sudo sshd -T -C user=${TARGET_USER},host=${CLIENT_IP},addr=${CLIENT_IP})"
else
  echo "(Check manually with sudo sshd -T)"
fi
