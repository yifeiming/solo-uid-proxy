#!/usr/bin/env bash
set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Please run with sudo: sudo bash $0" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${1:-researcher}"
OTHER_USER="${2:-}"
TARGET_UID="$(id -u "$TARGET_USER")"
PROXY_ENV="/home/${TARGET_USER}/.config/research-mobile/proxy.env"

echo "=== 1. Installing redsocks (if not already installed) ==="
if ! command -v redsocks >/dev/null 2>&1; then
  # Temporarily allow root on 17897 during apt-get only (restored in step 5)
  nft flush chain inet research_mobile_acl output_guard 2>/dev/null || true
  PROXY_URL="$(grep -m1 '^export http_proxy=' "$PROXY_ENV" | sed "s/^export http_proxy='//; s/'$//")"
  apt-get -o DPkg::Lock::Timeout=60 \
          -o Acquire::http::Proxy="$PROXY_URL" \
          -o Acquire::https::Proxy="$PROXY_URL" \
          install -y -qq redsocks
fi

# Stop/disable default distro redsocks service so we manage our own clean unit
systemctl disable --now redsocks.service 2>/dev/null || true

if ! id redsocks >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin redsocks
fi
REDSOCKS_UID="$(id -u redsocks)"
REDSOCKS_GID="$(id -g redsocks)"
echo "redsocks user: uid=${REDSOCKS_UID} gid=${REDSOCKS_GID}"

echo ""
echo "=== 2. Extracting S1 proxy credentials (without printing) ==="
PROXY_URL="$(grep -m1 '^export http_proxy=' "$PROXY_ENV" | sed "s/^export http_proxy='//; s/'$//")"
# Parse http://USER:PASS@127.0.0.1:17897
CRED_PART="${PROXY_URL#http://}"
CRED_PART="${CRED_PART%@*}"
SOCKS_USER="${CRED_PART%%:*}"
SOCKS_PASS="${CRED_PART#*:}"

install -d -m 0755 /etc/research-mobile
chmod 0755 /etc/research-mobile
install -d -m 0755 /usr/local/lib/research-mobile
install -m 0755 "${SCRIPT_DIR}/dns_socks5.py" /usr/local/lib/research-mobile/dns_socks5.py

umask 077
cat > /etc/research-mobile/redsocks.conf <<EOF
base {
    log_debug = off;
    log_info = off;
    log = "stderr";
    daemon = off;
    redirector = iptables;
}

redsocks {
    local_ip = 127.0.0.1;
    local_port = 12345;
    ip = 127.0.0.1;
    port = 17897;
    type = socks5;
    login = "${SOCKS_USER}";
    password = "${SOCKS_PASS}";
}
EOF
chown "${REDSOCKS_UID}:${REDSOCKS_GID}" /etc/research-mobile/redsocks.conf
chmod 0600 /etc/research-mobile/redsocks.conf

cat > /etc/research-mobile/dns.env <<EOF
DNS_LISTEN_HOST=127.0.0.1
DNS_LISTEN_PORT=1053
SOCKS_HOST=127.0.0.1
SOCKS_PORT=17897
SOCKS_USER=${SOCKS_USER}
SOCKS_PASS=${SOCKS_PASS}
EOF
chown "${REDSOCKS_UID}:${REDSOCKS_GID}" /etc/research-mobile/dns.env
chmod 0600 /etc/research-mobile/dns.env
umask 022

echo ""
echo "=== 3. Installing systemd units for redsocks and DNS-over-SOCKS5 ==="
cat > /etc/systemd/system/research-mobile-redsocks.service <<EOF
[Unit]
Description=Research Mobile Transparent TCP Proxy (redsocks for ${TARGET_USER})
Requires=research-mobile.socket
After=research-mobile.socket

[Service]
User=redsocks
Group=redsocks
ExecStart=/usr/sbin/redsocks -c /etc/research-mobile/redsocks.conf
Restart=on-failure
RestartSec=2
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/research-mobile-dns.service <<EOF
[Unit]
Description=Research Mobile DNS-over-SOCKS5 Forwarder (for ${TARGET_USER})
Requires=research-mobile.socket
After=research-mobile.socket

[Service]
User=redsocks
Group=redsocks
EnvironmentFile=/etc/research-mobile/dns.env
ExecStart=/usr/bin/python3 /usr/local/lib/research-mobile/dns_socks5.py
Restart=on-failure
RestartSec=2
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

echo ""
echo "=== 4. Updating /etc/research-mobile/acl.nft with per-UID transparent NAT ==="
cat > /etc/research-mobile/acl.nft <<EOF
table inet research_mobile_acl {
    chain output_guard {
        type filter hook output priority filter; policy accept;
        oifname "lo" tcp dport 17897 meta skuid != { ${TARGET_UID}, ${REDSOCKS_UID} } counter reject with tcp reset
        oifname "lo" tcp dport 12345 meta skuid != ${TARGET_UID} counter reject with tcp reset
        oifname "lo" udp dport 1053 meta skuid != ${TARGET_UID} counter reject with icmp port-unreachable
        oifname "lo" tcp dport 1053 meta skuid != ${TARGET_UID} counter reject with tcp reset
        meta skuid ${TARGET_UID} oifname != "lo" udp dport 443 counter reject with icmp port-unreachable
        meta skuid ${TARGET_UID} oifname != "lo" ip6 daddr != { ::1, fe80::/10 } counter reject with icmpv6 admin-prohibited
    }

    chain input_guard {
        type filter hook input priority filter; policy accept;
        iifname != "lo" tcp dport { 17897, 12345, 1053 } counter drop
        iifname != "lo" udp dport 1053 counter drop
    }
}

table ip research_mobile_tproxy {
    chain output_nat {
        type nat hook output priority -100; policy accept;
        meta skuid != ${TARGET_UID} return
        udp dport 53 counter redirect to :1053
        tcp dport 53 counter redirect to :1053
        ip daddr { 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 240.0.0.0/4 } return
        ip protocol tcp counter redirect to :12345
    }
}
EOF
chmod 0640 /etc/research-mobile/acl.nft

# Update ACL service so ExecStop cleans up both tables cleanly
cat > /etc/systemd/system/research-mobile-acl.service <<EOF
[Unit]
Description=Research Mobile Proxy nftables UID ACL & Transparent NAT (${TARGET_USER})
DefaultDependencies=no
Before=research-mobile.socket
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/research-mobile/acl.nft
ExecStop=-/usr/sbin/nft delete table inet research_mobile_acl
ExecStop=-/usr/sbin/nft delete table ip research_mobile_tproxy

[Install]
WantedBy=multi-user.target
EOF

nft -c -f /etc/research-mobile/acl.nft
echo "Updated acl.nft syntax OK."

echo ""
echo "=== 5. Reloading nftables tables and starting transparent proxy services ==="
nft delete table inet research_mobile_acl 2>/dev/null || true
nft delete table ip research_mobile_tproxy 2>/dev/null || true
systemctl daemon-reload
systemctl restart research-mobile-acl.service
systemctl start research-mobile.socket
systemctl restart research-mobile-redsocks.service research-mobile-dns.service
sleep 1

systemctl is-active research-mobile-acl.service research-mobile.socket research-mobile-redsocks.service research-mobile-dns.service
ss -lntup | grep -E ':(17897|12345|1053)\b'

echo ""
echo "=== 6. Instant Verification (NO proxy env vars!) ==="
echo "--- ${TARGET_USER} DNS lookup for chatgpt.com (expect real IPv4, no fake IPv6) ---"
sudo -u "$TARGET_USER" env -i PATH=/usr/bin:/bin getent hosts chatgpt.com || true

echo "--- ${TARGET_USER} curl WITHOUT any proxy env vars ---"
sudo -u "$TARGET_USER" env -i PATH=/usr/bin:/bin curl --max-time 15 -sS -o /dev/null -w "target_example=%{http_code}\n" https://example.com || true
sudo -u "$TARGET_USER" env -i PATH=/usr/bin:/bin curl --max-time 15 -sS -o /dev/null -w "target_openai=%{http_code}\n" https://api.openai.com/v1/models || true

if [[ -n "$OTHER_USER" ]] && id "$OTHER_USER" >/dev/null 2>&1; then
  echo "--- Other user (${OTHER_USER}) isolation check ---"
  sudo -u "$OTHER_USER" env -i PATH=/usr/bin:/bin curl --max-time 5 -sS -o /dev/null -w "other_direct_openai=%{http_code}\n" https://api.openai.com/v1/models 2>&1 || true
fi

echo ""
echo "S1 per-UID transparent proxy upgrade complete!"
