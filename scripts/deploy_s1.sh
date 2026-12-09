#!/usr/bin/env bash
set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Please run with sudo: sudo bash $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${1:-researcher}"
CLIENT_IP="${2:-192.0.2.2}"
CAND_DIR="${3:-${SCRIPT_DIR}/candidate-s1}"
TARGET_UID="$(id -u "$TARGET_USER")"

echo "=== 1. Checking sshd StreamLocal forwarding policy for ${TARGET_USER} ==="
SSHD_POLICY="$(sshd -T -C "user=${TARGET_USER},host=${CLIENT_IP},addr=${CLIENT_IP}" | \
  grep -E '^(allowstreamlocalforwarding|disableforwarding|streamlocalbindmask|streamlocalbindunlink|allowtcpforwarding|gatewayports|permitlisten) ')"
echo "$SSHD_POLICY"

if echo "$SSHD_POLICY" | grep -Eq '^disableforwarding yes$'; then
  echo "ERROR: sshd has disableforwarding=yes for ${TARGET_USER}. Stopping." >&2
  exit 1
fi
if echo "$SSHD_POLICY" | grep -Eq '^allowstreamlocalforwarding no$'; then
  echo "ERROR: sshd has allowstreamlocalforwarding=no for ${TARGET_USER}. Stopping." >&2
  exit 1
fi

echo ""
echo "=== 2. Checking existing nftables tables and port 17897 ==="
nft list tables || true
if nft list tables 2>/dev/null | grep -q 'table inet research_mobile_acl'; then
  echo "ERROR: table inet research_mobile_acl already exists. Stopping to avoid overwrite." >&2
  exit 1
fi
if ss -lnt | grep -q ':17897'; then
  echo "ERROR: port 17897 is already in use. Stopping." >&2
  exit 1
fi

echo ""
echo "=== 3. Validating acl.nft syntax ==="
nft -c -f "${CAND_DIR}/acl.nft"
echo "acl.nft syntax OK."

echo ""
echo "=== 4. Installing systemd units, tmpfiles, and nftables ACL ==="
install -d -m 0750 /etc/research-mobile
install -m 0640 "${CAND_DIR}/acl.nft" /etc/research-mobile/acl.nft
install -m 0644 "${CAND_DIR}/research-mobile.conf" /etc/tmpfiles.d/research-mobile.conf
install -m 0644 "${CAND_DIR}/research-mobile-acl.service" /etc/systemd/system/research-mobile-acl.service
install -m 0644 "${CAND_DIR}/research-mobile.socket" /etc/systemd/system/research-mobile.socket
install -m 0644 "${CAND_DIR}/research-mobile.service" /etc/systemd/system/research-mobile.service

systemd-tmpfiles --create /etc/tmpfiles.d/research-mobile.conf
systemctl daemon-reload
systemd-analyze verify \
  /etc/systemd/system/research-mobile-acl.service \
  /etc/systemd/system/research-mobile.service \
  /etc/systemd/system/research-mobile.socket

echo ""
echo "=== 5. Verifying private directory permissions ==="
stat -c '%A %a %U %G %F %n' "/run/research-mobile-${TARGET_UID}"

echo ""
echo "=== 6. Starting research-mobile.socket (pilot, not enabled at boot yet) ==="
systemctl start research-mobile.socket
systemctl is-active research-mobile-acl.service research-mobile.socket
nft list table inet research_mobile_acl
ss -ltnp | grep ':17897'

echo ""
echo "=== 7. Non-privileged accounts available for isolation test (UID >= 1000) ==="
awk -F: -v u="$TARGET_USER" '$3 >= 1000 && $3 < 65534 && $1 != u {print $1 " (uid=" $3 ")"}' /etc/passwd || true

echo ""
echo "S1 deployment complete!"
