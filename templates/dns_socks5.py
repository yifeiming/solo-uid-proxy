#!/usr/bin/env python3
"""Lightweight UDP/TCP DNS forwarder over SOCKS5 TCP (stdlib only).

- Listens on 127.0.0.1:1053 (UDP + TCP).
- Returns NOERROR/NODATA for AAAA (IPv6) queries so apps use IPv4 via redsocks.
- Forwards all other DNS queries over TCP to 1.1.1.1:53 (fallback 8.8.8.8:53)
  through local SOCKS5 proxy (127.0.0.1:17897).
"""

import os
import socket
import struct
import threading
from concurrent.futures import ThreadPoolExecutor

LISTEN_HOST = os.environ.get("DNS_LISTEN_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("DNS_LISTEN_PORT", "1053"))
SOCKS_HOST = os.environ.get("SOCKS_HOST", "127.0.0.1")
SOCKS_PORT = int(os.environ.get("SOCKS_PORT", "17897"))
SOCKS_USER = os.environ.get("SOCKS_USER", "")
SOCKS_PASS = os.environ.get("SOCKS_PASS", "")
UPSTREAMS = [("1.1.1.1", 53), ("8.8.8.8", 53)]
TIMEOUT = 6.0


def parse_first_qtype(query: bytes) -> int:
    """Return QTYPE of the first DNS question, or 0 on parse error."""
    if len(query) < 12:
        return 0
    qdcount = struct.unpack("!H", query[4:6])[0]
    if qdcount < 1:
        return 0
    idx = 12
    n = len(query)
    while idx < n:
        length = query[idx]
        if length == 0:
            idx += 1
            break
        if (length & 0xC0) == 0xC0:
            idx += 2
            break
        idx += 1 + length
    if idx + 4 > n:
        return 0
    qtype, _ = struct.unpack("!HH", query[idx:idx + 4])
    return qtype


def build_nodata_response(query: bytes) -> bytes:
    """Build a minimal valid NOERROR/NODATA DNS response for AAAA queries."""
    if len(query) < 12:
        return b""
    txid = query[0:2]
    req_flags = struct.unpack("!H", query[2:4])[0]
    rd = req_flags & 0x0100
    resp_flags = 0x8080 | rd  # QR=1, RA=1, RCODE=0 (NOERROR)
    qdcount = struct.unpack("!H", query[4:6])[0]
    # Copy question section only (strip EDNS/additional records for simplicity)
    idx = 12
    n = len(query)
    for _ in range(qdcount):
        while idx < n:
            length = query[idx]
            if length == 0:
                idx += 1
                break
            if (length & 0xC0) == 0xC0:
                idx += 2
                break
            idx += 1 + length
        idx += 4
    question = query[12:min(idx, n)]
    header = struct.pack("!HHHHHH", struct.unpack("!H", txid)[0], resp_flags, qdcount, 0, 0, 0)
    return header + question


def recv_exact(sock: socket.socket, size: int) -> bytes:
    buf = bytearray()
    while len(buf) < size:
        chunk = sock.recv(size - len(buf))
        if not chunk:
            raise EOFError("unexpected EOF")
        buf.extend(chunk)
    return bytes(buf)


def socks5_tcp_dns(query: bytes, dst_ip: str, dst_port: int) -> bytes:
    with socket.create_connection((SOCKS_HOST, SOCKS_PORT), timeout=TIMEOUT) as s:
        s.settimeout(TIMEOUT)
        if SOCKS_USER and SOCKS_PASS:
            s.sendall(b"\x05\x02\x00\x02")
        else:
            s.sendall(b"\x05\x01\x00")
        ver, method = recv_exact(s, 2)
        if ver != 5 or method == 0xFF:
            raise RuntimeError(f"SOCKS5 handshake rejected: ver={ver} method={method}")
        if method == 0x02:
            u = SOCKS_USER.encode("utf-8")
            p = SOCKS_PASS.encode("utf-8")
            s.sendall(bytes([1, len(u)]) + u + bytes([len(p)]) + p)
            aver, status = recv_exact(s, 2)
            if status != 0:
                raise RuntimeError(f"SOCKS5 auth failed: status={status}")

        ip_bytes = socket.inet_aton(dst_ip)
        s.sendall(b"\x05\x01\x00\x01" + ip_bytes + struct.pack("!H", dst_port))
        hdr = recv_exact(s, 4)
        if hdr[1] != 0:
            raise RuntimeError(f"SOCKS5 connect failed: rep={hdr[1]}")
        atyp = hdr[3]
        if atyp == 1:
            recv_exact(s, 6)
        elif atyp == 3:
            alen = recv_exact(s, 1)[0]
            recv_exact(s, alen + 2)
        elif atyp == 4:
            recv_exact(s, 18)

        s.sendall(struct.pack("!H", len(query)) + query)
        rlen = struct.unpack("!H", recv_exact(s, 2))[0]
        return recv_exact(s, rlen)


def resolve_query(query: bytes) -> bytes:
    if parse_first_qtype(query) == 28:  # AAAA -> NODATA so apps use IPv4
        return build_nodata_response(query)
    for ip, port in UPSTREAMS:
        try:
            return socks5_tcp_dns(query, ip, port)
        except Exception:
            continue
    # Return SERVFAIL if all upstreams failed
    if len(query) >= 12:
        txid = struct.unpack("!H", query[0:2])[0]
        rd = struct.unpack("!H", query[2:4])[0] & 0x0100
        return struct.pack("!HHHHHH", txid, 0x8082 | rd, 0, 0, 0, 0)
    return b""


def serve_udp(pool: ThreadPoolExecutor) -> None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((LISTEN_HOST, LISTEN_PORT))

    def handle(data: bytes, addr: tuple) -> None:
        resp = resolve_query(data)
        if resp:
            try:
                sock.sendto(resp, addr)
            except OSError:
                pass

    while True:
        data, addr = sock.recvfrom(4096)
        pool.submit(handle, data, addr)


def serve_tcp(pool: ThreadPoolExecutor) -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((LISTEN_HOST, LISTEN_PORT))
    srv.listen(64)

    def handle(conn: socket.socket) -> None:
        with conn:
            conn.settimeout(TIMEOUT)
            try:
                qlen = struct.unpack("!H", recv_exact(conn, 2))[0]
                query = recv_exact(conn, qlen)
                resp = resolve_query(query)
                if resp:
                    conn.sendall(struct.pack("!H", len(resp)) + resp)
            except Exception:
                pass

    while True:
        conn, _ = srv.accept()
        pool.submit(handle, conn)


def main() -> None:
    pool = ThreadPoolExecutor(max_workers=64)
    t_tcp = threading.Thread(target=serve_tcp, args=(pool,), daemon=True)
    t_tcp.start()
    serve_udp(pool)


if __name__ == "__main__":
    main()
