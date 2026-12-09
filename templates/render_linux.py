#!/usr/bin/env python3
"""Render candidate Linux systemd, tmpfiles, and nftables files for per-UID mobile proxy isolation."""

import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate candidate Linux config files without modifying the system.")
    parser.add_argument("--user", required=True, help="Target Linux username (e.g. researcher)")
    parser.add_argument("--uid", required=True, type=int, help="Target Linux numeric UID")
    parser.add_argument("--group", required=True, help="Target Linux primary group name")
    parser.add_argument("--port", type=int, default=17897, help="Local loopback TCP entry port (default: 17897)")
    parser.add_argument("--nft", required=True, help="Absolute path to nft binary (e.g. /usr/sbin/nft)")
    parser.add_argument("--proxyd", required=True, help="Absolute path to systemd-socket-proxyd")
    parser.add_argument("--out", required=True, help="Output directory for candidate files")
    args = parser.parse_args()

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    run_dir = f"/run/research-mobile-{args.uid}"
    sock_path = f"{run_dir}/proxy.sock"

    params_txt = (
        f"USER={args.user}\n"
        f"UID={args.uid}\n"
        f"GROUP={args.group}\n"
        f"PORT={args.port}\n"
        f"RUN_DIR={run_dir}\n"
        f"SOCK_PATH={sock_path}\n"
        f"NFT_BIN={args.nft}\n"
        f"PROXYD_BIN={args.proxyd}\n"
    )

    acl_nft = f"""table inet research_mobile_acl {{
    chain output_guard {{
        type filter hook output priority filter; policy accept;
        oifname "lo" tcp dport {args.port} meta skuid != {args.uid} counter reject with tcp reset
    }}

    chain input_guard {{
        type filter hook input priority filter; policy accept;
        iifname != "lo" tcp dport {args.port} counter drop
    }}
}}
"""

    tmpfiles_conf = f"d {run_dir} 0700 {args.user} {args.group} -\n"

    acl_service = f"""[Unit]
Description=Research Mobile Proxy nftables UID ACL ({args.user})
DefaultDependencies=no
Before=research-mobile.socket
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart={args.nft} -f /etc/research-mobile/acl.nft
ExecStop={args.nft} delete table inet research_mobile_acl

[Install]
WantedBy=multi-user.target
"""

    socket_unit = f"""[Unit]
Description=Research Mobile Proxy Local Loopback Socket ({args.user})
Requires=research-mobile-acl.service
After=research-mobile-acl.service

[Socket]
ListenStream=127.0.0.1:{args.port}
Accept=no
BindIPv6Only=both

[Install]
WantedBy=sockets.target
"""

    service_unit = f"""[Unit]
Description=Research Mobile Proxy Forwarder to Private Unix Socket ({args.user})
Requires=research-mobile.socket research-mobile-acl.service
After=research-mobile.socket research-mobile-acl.service

[Service]
User={args.user}
Group={args.group}
ExecStart={args.proxyd} {sock_path}
PrivateTmp=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
"""

    files = {
        "parameters.txt": params_txt,
        "acl.nft": acl_nft,
        "research-mobile.conf": tmpfiles_conf,
        "research-mobile-acl.service": acl_service,
        "research-mobile.socket": socket_unit,
        "research-mobile.service": service_unit,
    }

    for name, content in files.items():
        (out_dir / name).write_text(content, encoding="utf-8", newline="\n")

    print(f"Generated {len(files)} candidate files in {out_dir}")


if __name__ == "__main__":
    main()
