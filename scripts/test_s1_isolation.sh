#!/usr/bin/env bash
set -euo pipefail

OTHER_USER="${1:-testuser}"
TARGET_UID="${2:-1001}"

echo "=== T08: Unauthorized user (${OTHER_USER}) -> 127.0.0.1:17897 (expect connection refused) ==="
sudo -u "$OTHER_USER" env -i PATH=/usr/bin:/bin \
  curl --noproxy "" --proxy http://127.0.0.1:17897 \
  --max-time 5 -sS -o /dev/null -w "http_code=%{http_code}\n" https://example.com || true

echo ""
echo "=== T08: nftables UID ACL counters (expect packets > 0) ==="
nft list table inet research_mobile_acl

echo ""
echo "=== T09: Unauthorized user (${OTHER_USER}) -> /run/research-mobile-${TARGET_UID}/proxy.sock (expect PermissionError) ==="
sudo -u "$OTHER_USER" python3 -c "import socket; s=socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect('/run/research-mobile-${TARGET_UID}/proxy.sock')" 2>&1 || true

echo ""
echo "=== T11: Unauthorized user (${OTHER_USER}) direct campus baseline ==="
sudo -u "$OTHER_USER" env -i PATH=/usr/bin:/bin \
  curl --noproxy "*" --max-time 10 -sS -o /dev/null -w "direct_baidu_code=%{http_code}\n" https://www.baidu.com || true
