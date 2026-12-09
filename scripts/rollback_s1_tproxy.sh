#!/usr/bin/env bash
set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Please run with sudo: sudo bash $0" >&2
  exit 1
fi

systemctl disable --now research-mobile-redsocks.service research-mobile-dns.service 2>/dev/null || true
nft delete table ip research_mobile_tproxy 2>/dev/null || true
rm -f /etc/systemd/system/research-mobile-redsocks.service \
      /etc/systemd/system/research-mobile-dns.service \
      /etc/research-mobile/redsocks.conf \
      /etc/research-mobile/dns.env \
      /usr/local/lib/research-mobile/dns_socks5.py
systemctl daemon-reload
echo "Rolled back transparent proxy layer (redsocks + DNS-over-SOCKS5 + output_nat)."
