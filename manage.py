#!/usr/bin/env python3
"""Manajemen akun VPN GarudaStore: VLESS, VMess, Trojan, Shadowsocks, SSH.

State tersimpan di /etc/xray/accounts.json (chmod 600).
Config Xray dibangkitkan ulang dari state setiap ada perubahan,
divalidasi dengan `xray run -test` SEBELUM diterapkan.
"""

import argparse
import base64
import json
import os
import pwd
import re
import secrets
import subprocess
import sys
import time
import uuid
from datetime import datetime

CONFIG_DIR = "/etc/xray"
CONFIG_FILE = os.path.join(CONFIG_DIR, "config.json")
STATE_FILE = os.path.join(CONFIG_DIR, "accounts.json")
XRAY_BIN = "/usr/local/bin/xray"
def _load_garuda_config():
    cfg = {}
    try:
        for ln in open("/etc/garuda-vpn/config.env", encoding="utf-8"):
            ln = ln.strip()
            if "=" in ln and not ln.startswith("#"):
                k, v = ln.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    except Exception:
        pass
    return cfg


_GARUDA_CFG = _load_garuda_config()
HOST = os.environ.get("GARUDA_DOMAIN") or _GARUDA_CFG.get("GARUDA_DOMAIN") or "vpn.garudastore.my.id"
CERT_FILE = f"/etc/letsencrypt/live/{HOST}/fullchain.pem"
KEY_FILE = f"/etc/letsencrypt/live/{HOST}/privkey.pem"
SS_METHOD = "chacha20-ietf-poly1305"
PROTOS = ("vless", "vmess", "trojan", "ss", "ssh")


def now_ms():
    return int(datetime.now().timestamp() * 1000)


def fmt_date(ms):
    if not ms:
        return "-"
    return datetime.fromtimestamp(ms / 1000).astimezone().strftime("%Y-%m-%d")


def load_state():
    state = {proto: {} for proto in PROTOS}
    try:
        if os.path.exists(STATE_FILE):
            parsed = json.load(open(STATE_FILE, encoding="utf-8"))
            if isinstance(parsed, dict):
                for proto in PROTOS:
                    if isinstance(parsed.get(proto), dict):
                        state[proto] = parsed[proto]
    except Exception:
        pass
    return state


def save_state(state):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(state, fh, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, STATE_FILE)


def active_clients(state, proto):
    now = now_ms()
    return {
        user: rec
        for user, rec in (state.get(proto) or {}).items()
        if not rec.get("expiresAt") or rec["expiresAt"] > now
    }


def tls_settings():
    return {
        "certificates": [
            {"certificateFile": CERT_FILE, "keyFile": KEY_FILE}
        ]
    }


# Port publik lama (direct-TLS) dipertahankan sebagai jalur cadangan.
FRONT_PORTS = {"vless": 8443, "vmess": 8444, "trojan": 8445}
# Inbound loopback di belakang Apache: 443 (TLS diterminasi Apache) & 80 (plain).
LOOP_TLS_PORTS = {"vless": 10001, "vmess": 10002, "trojan": 10003}
LOOP_PLAIN_PORTS = {"vless": 10011, "vmess": 10012, "trojan": 10013}
WS_PATHS = {"vless": "/vless", "vmess": "/vmess", "trojan": "/trojan"}
# XHTTP di belakang Apache 443 (plain HTTP/1.1 proxy) & gRPC direct-TLS.
LOOP_XHTTP_PORTS = {"vless": 10031, "vmess": 10032, "trojan": 10033}
XHTTP_PATHS = {"vless": "/x-vless", "vmess": "/x-vmess", "trojan": "/x-trojan"}
GRPC_PORTS = {"vless": 9443, "vmess": 9444, "trojan": 9445}
GRPC_SERVICES = {"vless": "garuda-vless", "vmess": "garuda-vmess", "trojan": "garuda-trojan"}


def _proto_clients(state, proto):
    active = active_clients(state, proto)
    if proto == "vless":
        return [{"id": rec["uuid"], "email": f"{user}@garuda"} for user, rec in active.items()]
    if proto == "vmess":
        return [
            {"id": rec["uuid"], "alterId": 0, "email": f"{user}@garuda"}
            for user, rec in active.items()
        ]
    return [{"password": rec["password"], "email": f"{user}@garuda"} for user, rec in active.items()]


def _ws_inbound(tag, listen, port, proto, clients, front_tls=False, network="ws"):
    settings = {"clients": clients}
    if proto == "vless":
        settings["decryption"] = "none"
    stream = {
        "network": network,
        "security": "tls" if front_tls else "none",
    }
    if network == "ws":
        stream["wsSettings"] = {"path": WS_PATHS[proto]}
    elif network == "xhttp":
        stream["xhttpSettings"] = {"path": XHTTP_PATHS[proto]}
    elif network == "grpc":
        stream["grpcSettings"] = {"serviceName": GRPC_SERVICES[proto]}
    if front_tls:
        stream["tlsSettings"] = tls_settings()
    return {
        "tag": tag,
        "listen": listen,
        "port": port,
        "protocol": proto,
        "settings": settings,
        "streamSettings": stream,
        "sniffing": {"enabled": True, "destOverride": ["http", "tls"]},
    }


def build_config(state):
    inbounds = []

    for proto in ("vless", "vmess", "trojan"):
        clients = _proto_clients(state, proto)
        if not clients:
            continue
        # Direct-TLS lama (tetap hidup agar link lama tidak mati).
        inbounds.append(_ws_inbound(
            f"{proto}-ws", "0.0.0.0", FRONT_PORTS[proto], proto, clients, front_tls=True,
        ))
        # Loopback di belakang Apache port 443 (TLS diterminasi Apache).
        inbounds.append(_ws_inbound(
            f"{proto}-apache443", "127.0.0.1", LOOP_TLS_PORTS[proto], proto, clients,
        ))
        # Loopback di belakang Apache port 80 (non-TLS).
        inbounds.append(_ws_inbound(
            f"{proto}-apache80", "127.0.0.1", LOOP_PLAIN_PORTS[proto], proto, clients,
        ))
        # XHTTP di belakang Apache 443 (TLS diterminasi Apache).
        inbounds.append(_ws_inbound(
            f"{proto}-xhttp443", "127.0.0.1", LOOP_XHTTP_PORTS[proto], proto, clients,
            network="xhttp",
        ))
        # gRPC direct-TLS (port publik sendiri; lewat Apache butuh HTTP/2 proxy).
        inbounds.append(_ws_inbound(
            f"{proto}-grpc", "0.0.0.0", GRPC_PORTS[proto], proto, clients,
            front_tls=True, network="grpc",
        ))

    ss = [
        {"password": rec["password"], "method": SS_METHOD, "email": f"{user}@garuda"}
        for user, rec in active_clients(state, "ss").items()
    ]
    if ss:
        inbounds.append({
            "tag": "shadowsocks",
            "listen": "0.0.0.0",
            "port": 8388,
            "protocol": "shadowsocks",
            "settings": {"clients": ss, "network": "tcp,udp"},
        })

    return {
        "log": {"loglevel": "warning", "access": "/var/log/xray/access.log"},
        "stats": {},
        "api": {"tag": "api", "services": ["StatsService"]},
        "policy": {
            "levels": {"0": {"statsUserUplink": True, "statsUserDownlink": True, "statsUserOnline": True}},
            "system": {"statsInboundUplink": True, "statsInboundDownlink": True,
                       "statsOutboundUplink": True, "statsOutboundDownlink": True},
        },
        "routing": {"rules": [{"type": "field", "inboundTag": ["api"], "outboundTag": "api"}]},
        "inbounds": [
            {
                "tag": "api",
                "listen": "127.0.0.1",
                "port": 10085,
                "protocol": "dokodemo-door",
                "settings": {"address": "127.0.0.1"},
                "streamSettings": {"network": "tcp", "security": "none"},
            },
            *inbounds,
        ],
        "outbounds": [
            {"protocol": "freedom", "tag": "direct"},
            {"protocol": "blackhole", "tag": "block"},
            {"protocol": "blackhole", "tag": "api"},
        ],
    }


def regenerate(state, restart=True):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    try:
        os.makedirs("/var/log/xray", exist_ok=True)
        import grp
        xray_gid = grp.getgrnam("xray").gr_gid
        os.chown("/var/log/xray", -1, xray_gid)
        # File log lama bisa saja milik user lain (mis. www-data) — xray
        # tidak akan bisa menulis bila kepemilikannya bukan miliknya.
        xray_uid = pwd.getpwnam("xray").pw_uid
        for log_name in ("access.log", "error.log"):
            log_path = os.path.join("/var/log/xray", log_name)
            if os.path.exists(log_path):
                os.chown(log_path, xray_uid, xray_gid)
    except Exception:
        pass
    config = build_config(state)
    tmp = CONFIG_FILE + ".tmp.json"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(config, fh, indent=2)
    try:
        import grp
        os.chown(tmp, -1, grp.getgrnam("xray").gr_gid)
        os.chmod(tmp, 0o640)
    except Exception:
        os.chmod(tmp, 0o644)

    test = subprocess.run(
        [XRAY_BIN, "run", "-test", "-config", tmp],
        capture_output=True, text=True, timeout=30,
    )
    if test.returncode != 0:
        raise SystemExit(
            "Config Xray TIDAK valid, tidak diterapkan:\n" + test.stdout + test.stderr
        )
    os.replace(tmp, CONFIG_FILE)

    if restart:
        res = subprocess.run(
            ["systemctl", "restart", "xray"], capture_output=True, text=True, timeout=30
        )
        if res.returncode != 0:
            subprocess.run(["systemctl", "reset-failed", "xray"], capture_output=True)
            res = subprocess.run(
                ["systemctl", "restart", "xray"], capture_output=True, text=True, timeout=30
            )
            if res.returncode != 0:
                print(f"PERINGATAN: restart xray gagal:\n{res.stderr}", file=sys.stderr)


def share_link(proto, user, rec, variant="tls443"):
    # variant: "tls443" (WS via Apache), "plain80" (WS non-TLS), "direct" (port lama),
    # "xhttp" (XHTTP via Apache 443), "grpc" (gRPC direct-TLS)
    ports = {
        "tls443": {"vless": 443, "vmess": 443, "trojan": 443},
        "plain80": {"vless": 80, "vmess": 80, "trojan": 80},
        "direct": FRONT_PORTS,
        "xhttp": {"vless": 443, "vmess": 443, "trojan": 443},
        "grpc": GRPC_PORTS,
    }
    transport = {"xhttp": "xhttp", "grpc": "grpc"}.get(variant, "ws")
    tls_flag = "tls" if variant != "plain80" else "none"
    port = ports[variant].get(proto, 8388)
    path = XHTTP_PATHS.get(proto, "") if transport == "xhttp" else WS_PATHS.get(proto, "")
    if proto == "vless":
        if transport == "grpc":
            return (
                f"vless://{rec['uuid']}@{HOST}:{port}?encryption=none&security=tls"
                f"&type=grpc&serviceName={GRPC_SERVICES[proto]}#{user}"
            )
        return (
            f"vless://{rec['uuid']}@{HOST}:{port}?encryption=none&security={tls_flag}"
            f"&type={transport}&host={HOST}&path={path}#{user}"
        )
    if proto == "vmess":
        payload = {
            "v": "2", "ps": user, "add": HOST, "port": str(port),
            "id": rec["uuid"], "aid": "0", "scy": "auto",
            "net": transport, "type": "none", "host": HOST,
            "path": path, "tls": "tls" if variant != "plain80" else "",
        }
        if transport == "grpc":
            payload["serviceName"] = GRPC_SERVICES[proto]
        encoded = base64.b64encode(json.dumps(payload).encode()).decode()
        return f"vmess://{encoded}"
    if proto == "trojan":
        if transport == "grpc":
            return (
                f"trojan://{rec['password']}@{HOST}:{port}?security=tls"
                f"&type=grpc&serviceName={GRPC_SERVICES[proto]}#{user}"
            )
        return (
            f"trojan://{rec['password']}@{HOST}:{port}?security={tls_flag}"
            f"&type={transport}&host={HOST}&path={path}#{user}"
        )
    if proto == "ss":
        basic = base64.b64encode(
            f"{SS_METHOD}:{rec['password']}".encode()
        ).decode()
        return f"ss://{basic}@{HOST}:8388#{user}"
    return ""


def print_account(proto, user, rec):
    print("=" * 48)
    print(f"AKUN {proto.upper()} DIBUAT")
    print("=" * 48)
    print(f"Username       : {user}")
    if proto == "ssh":
        print(f"Password       : {rec['password']}")
        print(f"Host           : {HOST}")
        print(f"Port           : 22 (OpenSSH) · 143/109 (Dropbear) · 8446/777 (SSH+TLS) · 447 (Dropbear+TLS)")
        print(f"UDP Game       : {HOST}:7300 (UDPGW 7100-7300, lewat tunnel SSH/SOCKS kamu)")
        print(f"SSH WebSocket  : wss://{HOST}:443/ssh (standar 443, bisa lewat Cloudflare) · ws://{HOST}:2082/ssh (direct)")
        print("Payload HTTP (proxy):")
        print(f"  Proxy : {HOST}:8880")
        print(f"  Payload: CONNECT 127.0.0.1:22 HTTP/1.1[crlf]Host: {HOST}[crlf][crlf]")
        print("Payload WebSocket:")
        print(f"  GET / HTTP/1.1[crlf]Host: {HOST}[crlf]Upgrade: websocket[crlf]Connection: Upgrade[crlf][crlf]")
        print(f"  GET /ssh HTTP/1.1[crlf]Host: {HOST}[crlf]Upgrade: websocket[crlf]Connection: Upgrade[crlf][crlf]")
    elif proto == "ss":
        print(f"Method         : {SS_METHOD}")
        print(f"Password       : {rec['password']}")
        print(f"Port           : 8388")
    elif proto == "trojan":
        print(f"Password       : {rec['password']}")
    else:
        print(f"UUID           : {rec['uuid']}")
    print(f"Berlaku sampai  : {fmt_date(rec.get('expiresAt'))}")
    link = share_link(proto, user, rec)
    if link:
        print(f"Link (443 TLS) : {link}")
    if proto in FRONT_PORTS:
        print(f"Link (80 plain): {share_link(proto, user, rec, 'plain80')}")
        print(f"Link (direct {FRONT_PORTS[proto]}): {share_link(proto, user, rec, 'direct')}")
        print(f"Link (XHTTP 443): {share_link(proto, user, rec, 'xhttp')}")
        print(f"Link (gRPC {GRPC_PORTS[proto]}): {share_link(proto, user, rec, 'grpc')}")
    print("=" * 48)


def validate_username(user, pattern):
    if not pattern.match(user):
        raise SystemExit(
            "Username tidak valid (3-20 karakter huruf kecil/angka/underscore/tanda hubung, "
            "diawali huruf)."
        )


def new_expiry(days):
    return now_ms() + int(days) * 86400000


def add_xray_account(proto, user, days):
    import re
    validate_username(user, re.compile(r"^[a-z][a-z0-9_-]{2,19}$"))
    state = load_state()
    bucket = state.setdefault(proto, {})
    if user in bucket and (not bucket[user].get("expiresAt") or bucket[user]["expiresAt"] > now_ms()):
        raise SystemExit(f"Akun {proto} '{user}' sudah ada & aktif. Pakai renew untuk perpanjang.")
    rec = {"createdAt": now_ms(), "expiresAt": new_expiry(days)}
    if proto in ("vless", "vmess"):
        rec["uuid"] = str(uuid.uuid4())
    else:
        rec["password"] = secrets.token_urlsafe(12)
    bucket[user] = rec
    save_state(state)
    regenerate(state)
    print_account(proto, user, rec)


def add_ssh_account(user, days, password=""):
    import re
    validate_username(user, re.compile(r"^[a-z_][a-z0-9_-]{2,19}$"))
    if password:
        password = password.strip()
        if len(password) < 6 or any(ch in password for ch in "\r\n"):
            raise SystemExit("Password custom minimal 6 karakter dan tanpa baris baru.")
    try:
        pwd.getpwnam(user)
        raise SystemExit(f"User sistem '{user}' sudah ada.")
    except KeyError:
        pass

    password = password or secrets.token_urlsafe(10)
    expiry_ms = new_expiry(days)
    expiry_date = datetime.fromtimestamp(expiry_ms / 1000).astimezone().strftime("%Y-%m-%d")

    subprocess.run(
        ["useradd", "-m", "-s", "/usr/sbin/nologin", user],
        check=True, capture_output=True, text=True,
    )
    proc = subprocess.run(
        ["chpasswd"], input=f"{user}:{password}\n",
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        subprocess.run(["userdel", "-r", user], capture_output=True)
        raise SystemExit(f"Gagal set password SSH: {proc.stderr.strip()}")
    subprocess.run(["chage", "-E", expiry_date, user], capture_output=True)

    state = load_state()
    state.setdefault("ssh", {})[user] = {
        "password": password,
        "createdAt": now_ms(),
        "expiresAt": expiry_ms,
    }
    save_state(state)
    print_account("ssh", user, state["ssh"][user])


def _remove_system_user(user):
    subprocess.run(["pkill", "-KILL", "-u", user], capture_output=True)
    res = subprocess.run(["userdel", "-r", user], capture_output=True, text=True)
    if res.returncode != 0:
        subprocess.run(["pkill", "-KILL", "-u", user], capture_output=True)
        subprocess.run(["userdel", "-r", user], capture_output=True)


def delete_account(proto, user):
    state = load_state()
    bucket = state.get(proto) or {}
    if user not in bucket:
        raise SystemExit(f"Akun {proto} '{user}' tidak ditemukan.")
    del bucket[user]
    save_state(state)
    if proto == "ssh":
        _remove_system_user(user)
    else:
        regenerate(state)
    print(f"Akun {proto} '{user}' dihapus.")


def renew_account(proto, user, days):
    state = load_state()
    bucket = state.get(proto) or {}
    if user not in bucket:
        raise SystemExit(f"Akun {proto} '{user}' tidak ditemukan.")
    current = bucket[user].get("expiresAt") or now_ms()
    bucket[user]["expiresAt"] = max(now_ms(), current) + int(days) * 86400000
    save_state(state)
    if proto == "ssh":
        expiry_date = datetime.fromtimestamp(bucket[user]["expiresAt"] / 1000).astimezone().strftime("%Y-%m-%d")
        subprocess.run(["chage", "-E", expiry_date, user], capture_output=True)
    else:
        regenerate(state)
    print(f"Akun {proto} '{user}' diperpanjang s.d. {fmt_date(bucket[user]['expiresAt'])}.")


def list_accounts(as_json=False):
    state = load_state()
    now = now_ms()
    if as_json:
        items = []
        for proto in PROTOS:
            for user in sorted(state.get(proto) or {}):
                rec = state[proto][user]
                items.append({
                    "proto": proto,
                    "user": user,
                    "expiresAt": rec.get("expiresAt"),
                    "active": not rec.get("expiresAt") or rec["expiresAt"] > now,
                })
        print(json.dumps(items))
        return
    any_found = False
    for proto in PROTOS:
        bucket = state.get(proto) or {}
        if not bucket:
            continue
        any_found = True
        print(f"--- {proto.upper()} ({len(bucket)} akun) ---")
        for user in sorted(bucket):
            rec = bucket[user]
            active = not rec.get("expiresAt") or rec["expiresAt"] > now
            status = "AKTIF" if active else "EXPIRED"
            if sys.stdout.isatty():
                color = "\033[38;5;82m" if active else "\033[38;5;196m"
                status = f"{color}● {status}\033[0m"
            else:
                status = f"● {status}"
            left = ""
            if rec.get("expiresAt") and rec["expiresAt"] > now:
                left = f" ({(rec['expiresAt'] - now + 86399999) // 86400000} hari lagi)"
            print(f"  {user:<22} sampai {fmt_date(rec.get('expiresAt'))}{left}  [{status}]")
    if not any_found:
        print("Belum ada akun sama sekali.")


def cleanup_expired():
    state = load_state()
    now = now_ms()
    changed = False
    xray_changed = False
    for proto in PROTOS:
        bucket = state.get(proto) or {}
        expired = [u for u, r in bucket.items() if r.get("expiresAt") and r["expiresAt"] <= now]
        for user in expired:
            del bucket[user]
            changed = True
            if proto == "ssh":
                _remove_system_user(user)
            else:
                xray_changed = True
            print(f"expired dihapus: {proto}/{user}")
    if changed:
        save_state(state)
        if xray_changed:
            regenerate(state)
    print("cleanup selesai.")


def show_account(proto, user):
    state = load_state()
    rec = (state.get(proto) or {}).get(user)
    if not rec:
        raise SystemExit(f"Akun {proto} '{user}' tidak ditemukan.")
    print_account(proto, user, rec)
    if rec.get("expiresAt") and rec["expiresAt"] <= now_ms():
        print("(status: EXPIRED)")


def fmt_bytes(n):
    n = float(n)
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if n < 1024 or unit == "TiB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024


def xray_user_stats(email):
    """Counter traffic satu user dari Xray Stats API (loopback)."""
    result = {"uplink": 0, "downlink": 0}
    try:
        proc = subprocess.run(
            [XRAY_BIN, "api", "statsquery", "-server=127.0.0.1:10085",
             "-pattern", f"user>>>{email}>>>traffic>>>"],
            capture_output=True, text=True, timeout=15,
        )
        data = json.loads(proc.stdout or "{}")
        for stat in data.get("stat") or []:
            name = stat.get("name", "")
            if name.endswith("uplink"):
                result["uplink"] = int(stat.get("value") or 0)
            elif name.endswith("downlink"):
                result["downlink"] = int(stat.get("value") or 0)
    except Exception:
        pass
    return result


def ssh_has_session(user):
    try:
        proc = subprocess.run(
            ["ps", "-u", user, "-o", "pid="], capture_output=True, text=True, timeout=10,
        )
        return bool((proc.stdout or "").strip())
    except Exception:
        return False


def server_bandwidth():
    """(rx, tx) total & hari ini dari vnstat eth0; fallback /proc/net/dev."""
    try:
        proc = subprocess.run(
            ["vnstat", "-i", "eth0", "--json", "d"], capture_output=True, text=True, timeout=15,
        )
        iface = (json.loads(proc.stdout or "{}").get("interfaces") or [{}])[0]
        traffic = iface.get("traffic") or {}
        total = traffic.get("total") or {}
        days = traffic.get("day") or []
        today = days[-1] if days else {}
        month_rx = sum(d.get("rx", 0) for d in days)
        month_tx = sum(d.get("tx", 0) for d in days)
        return {
            "today_rx": int(today.get("rx") or 0), "today_tx": int(today.get("tx") or 0),
            "month_rx": month_rx, "month_tx": month_tx,
            "total_rx": int(total.get("rx") or 0), "total_tx": int(total.get("tx") or 0),
        }
    except Exception:
        pass
    try:
        for line in open("/proc/net/dev", encoding="utf-8"):
            if line.strip().startswith("eth0:"):
                parts = line.split(":")[1].split()
                return {"today_rx": 0, "today_tx": 0, "month_rx": 0, "month_tx": 0,
                        "total_rx": int(parts[0]), "total_tx": int(parts[8])}
    except Exception:
        pass
    return {"today_rx": 0, "today_tx": 0, "month_rx": 0, "month_tx": 0, "total_rx": 0, "total_tx": 0}


def _ss_established():
    """Daftar koneksi TCP established: (peer_ip, peer_port, pid, nama_proses)."""
    rows = []
    try:
        out = subprocess.run(
            ["ss", "-tnp", "state", "established"], capture_output=True, text=True, timeout=15,
        ).stdout
    except Exception:
        return rows
    addr_re = re.compile(r"(\[[^\]]+\]:\d+|\d{1,3}(?:\.\d{1,3}){3}:\d+)")
    for line in out.splitlines()[1:]:
        addrs = addr_re.findall(line.split("users:")[0])
        if len(addrs) < 2:
            continue
        peer = addrs[1]
        ip, _, port = peer.rpartition(":")
        ip = ip.strip("[]")
        if ip.startswith("::ffff:"):
            ip = ip[len("::ffff:"):]
        match = re.search(r'\(\("([^"]+)",pid=(\d+)', line)
        if not match:
            continue
        rows.append((ip, port, int(match.group(2)), match.group(1)))
    return rows


def xray_online_map():
    """user -> {ips, via_apache} dari access log yang masih established di ss."""
    peers = {(ip, port) for ip, port, _pid, name in _ss_established() if name == "xray"}
    result = {}
    if not peers:
        return result
    try:
        with open("/var/log/xray/access.log", "rb") as fh:
            fh.seek(0, os.SEEK_END)
            fh.seek(max(0, fh.tell() - 512 * 1024))
            lines = fh.read().decode("utf-8", "replace").splitlines()
    except Exception:
        return result
    pattern = re.compile(r"from (\S+):(\d+) accepted .*\[([^\] ]+) >> .*email: (\S+)@garuda")
    for line in lines:
        match = pattern.search(line)
        if not match:
            continue
        src_ip, src_port, tag, user = match.groups()
        if (src_ip, src_port) in peers:
            entry = result.setdefault(user, {"ips": set(), "via_apache": False})
            entry["ips"].add(src_ip)
            if "apache" in tag:
                entry["via_apache"] = True
    return result


def ssh_online_map():
    """user SSH -> {ip terhubung} dari proses sesi sshd/dropbear yang established."""
    result = {}
    for ip, _port, pid, name in _ss_established():
        if not (name.startswith("sshd") or name == "dropbear"):
            continue
        try:
            user = subprocess.run(
                ["ps", "-o", "user=", "-p", str(pid)], capture_output=True, text=True, timeout=5,
            ).stdout.strip()
        except Exception:
            continue
        if user:
            result.setdefault(user, set()).add(ip)
    return result


def eth0_counters():
    try:
        for line in open("/proc/net/dev", encoding="utf-8"):
            if line.strip().startswith("eth0:"):
                parts = line.split(":")[1].split()
                return int(parts[0]), int(parts[8])
    except Exception:
        pass
    return 0, 0


def collect_monitor():
    state = load_state()
    now = now_ms()
    online_xray = xray_online_map()
    online_ssh = ssh_online_map()
    data = {"bw": server_bandwidth(), "eth0": eth0_counters(),
            "protos": {}, "grand_up": 0, "grand_down": 0}
    for proto in PROTOS:
        bucket = state.get(proto) or {}
        if not bucket:
            continue
        rows = []
        for user in sorted(bucket):
            rec = bucket[user]
            is_active = not rec.get("expiresAt") or rec["expiresAt"] > now
            row = {"rec": rec, "active": is_active, "ips": [], "via_apache": False,
                   "uplink": 0, "downlink": 0, "online": False}
            if proto == "ssh":
                ips = sorted(online_ssh.get(user, set()))
                row["ips"] = ips
                row["online"] = bool(ips) and is_active
            elif is_active:
                stats = xray_user_stats(f"{user}@garuda")
                row.update(stats)
                data["grand_up"] += stats["uplink"]
                data["grand_down"] += stats["downlink"]
                info = online_xray.get(user)
                if info:
                    row["ips"] = sorted(info["ips"])
                    row["via_apache"] = info["via_apache"]
                    row["online"] = True
            rows.append((user, row))
        data["protos"][proto] = rows
    return data


def render_monitor(data, live=False, rate=None):
    now = now_ms()
    tty = sys.stdout.isatty()

    def dot(ok, label):
        if tty:
            color = "\033[38;5;82m" if ok else "\033[38;5;244m"
            return f"{color}● {label}\033[0m"
        return f"● {label}" if ok else f"○ {label}"

    def left_text(rec):
        if rec.get("expiresAt") and rec["expiresAt"] > now:
            days = (rec["expiresAt"] - now + 86399999) // 86400000
            return f"s.d. {fmt_date(rec['expiresAt'])} ({days} hari lagi)"
        return f"s.d. {fmt_date(rec.get('expiresAt'))}"

    bw = data["bw"]
    lines = [
        "=" * 48,
        "  MONITORING AKUN & BANDWIDTH" + ("  [LIVE]" if live else ""),
        "=" * 48,
        "  Server (eth0/vnstat):",
        f"    Hari ini  : RX {fmt_bytes(bw['today_rx'])} · TX {fmt_bytes(bw['today_tx'])} · Total {fmt_bytes(bw['today_rx'] + bw['today_tx'])}",
        f"    Bulan ini : RX {fmt_bytes(bw['month_rx'])} · TX {fmt_bytes(bw['month_tx'])} · Total {fmt_bytes(bw['month_rx'] + bw['month_tx'])}",
        f"    Sejak awal: RX {fmt_bytes(bw['total_rx'])} · TX {fmt_bytes(bw['total_tx'])} · Total {fmt_bytes(bw['total_rx'] + bw['total_tx'])}",
    ]
    if rate:
        lines.append(f"    Rate kini : ↓{fmt_bytes(rate[0])}/dtk ↑{fmt_bytes(rate[1])}/dtk (eth0)")
    lines.append("  Traffic Xray dihitung sejak Xray terakhir restart.")
    if live:
        lines.append(f"  Diperbarui {datetime.now().strftime('%H:%M:%S')} - tekan Enter/q untuk kembali")
    lines.append("")

    for proto, rows in data["protos"].items():
        active_count = sum(1 for _u, r in rows if r["active"])
        lines.append(f"--- {proto.upper()} ({active_count} aktif dari {len(rows)} akun) ---")
        for user, row in rows:
            ip_text = ", ".join(row["ips"]) if row["ips"] else "-"
            if proto == "ssh":
                status = dot(row["online"], "ONLINE" if row["online"] else "OFFLINE")
                lines.append(f"  {status}  {user:<20} {left_text(row['rec'])} | IP: {ip_text}")
            else:
                if row["online"]:
                    status = dot(True, "ONLINE")
                elif row["active"]:
                    status = dot(True, "AKTIF")
                else:
                    status = dot(False, "EXPIRED")
                total = row["uplink"] + row["downlink"]
                via = " (via Apache)" if row["via_apache"] else ""
                lines.append(f"  {status}  {user:<20} {left_text(row['rec'])} | "
                             f"↑{fmt_bytes(row['uplink'])} ↓{fmt_bytes(row['downlink'])} Σ{fmt_bytes(total)} | IP: {ip_text}{via}")
        lines.append("")
    lines.append(f"  TOTAL traffic Xray (semua protokol): ↑{fmt_bytes(data['grand_up'])} "
                 f"↓{fmt_bytes(data['grand_down'])} Σ{fmt_bytes(data['grand_up'] + data['grand_down'])}")
    return "\n".join(lines)


def monitor_watch():
    import select
    import termios
    import time
    import tty as tty_mod

    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    prev_eth0 = eth0_counters()
    prev_t = time.time()
    first = True
    try:
        tty_mod.setcbreak(fd)
        while True:
            data = collect_monitor()
            now_t = time.time()
            rate = None
            if not first:
                dt = max(0.1, now_t - prev_t)
                rate = ((data["eth0"][0] - prev_eth0[0]) / dt,
                        (data["eth0"][1] - prev_eth0[1]) / dt)
            prev_eth0, prev_t = data["eth0"], now_t
            block = render_monitor(data, live=True, rate=rate)
            sys.stdout.write("\033[H\033[J" + block + "\n")
            sys.stdout.flush()
            first = False
            ready, _, _ = select.select([fd], [], [], 2)
            if ready:
                key = os.read(fd, 32)
                if not key or key in (b"\r", b"\n", b"q", b"Q", b"\x1b", b"\x03"):
                    break
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
        print()


def monitor_accounts(watch=False):
    if watch and sys.stdin.isatty() and sys.stdout.isatty():
        monitor_watch()
    else:
        print(render_monitor(collect_monitor()))

def backup_config():
    import tarfile

    backup_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "backups")
    os.makedirs(backup_dir, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    out = os.path.join(backup_dir, f"vpn-backup-{stamp}.tar.gz")
    with tarfile.open(out, "w:gz") as tar:
        for src, arc in (
            (CONFIG_FILE, "xray/config.json"),
            (STATE_FILE, "xray/accounts.json"),
            ("/etc/systemd/system/xray.service", "systemd/xray.service"),
        ):
            if os.path.exists(src):
                tar.add(src, arcname=arc)
    print(f"Backup dibuat: {out}")


def main():
    parser = argparse.ArgumentParser(description="Manajemen akun VPN GarudaStore")
    sub = parser.add_subparsers(dest="cmd", required=True)

    for name in ("add-vless", "add-vmess", "add-trojan", "add-ss"):
        p = sub.add_parser(name)
        p.add_argument("user")
        p.add_argument("days", type=int)

    p = sub.add_parser("add-ssh")
    p.add_argument("user")
    p.add_argument("days", type=int)
    p.add_argument("password", nargs="?", default="")

    p = sub.add_parser("del")
    p.add_argument("proto", choices=list(PROTOS))
    p.add_argument("user")

    p = sub.add_parser("renew")
    p.add_argument("proto", choices=list(PROTOS))
    p.add_argument("user")
    p.add_argument("days", type=int)

    p = sub.add_parser("list")
    p.add_argument("--json", action="store_true")
    p = sub.add_parser("monitor")
    p.add_argument("--watch", action="store_true")
    sub.add_parser("cleanup")
    sub.add_parser("init")

    p = sub.add_parser("show")
    p.add_argument("proto", choices=list(PROTOS))
    p.add_argument("user")

    sub.add_parser("backup")

    args = parser.parse_args()

    if args.cmd == "init":
        state = load_state()
        save_state(state)
        regenerate(state)
        print("Config awal Xray dibuat di", CONFIG_FILE)
    elif args.cmd.startswith("add-"):
        proto = args.cmd[4:]
        if proto == "ssh":
            add_ssh_account(args.user, args.days, args.password)
        else:
            add_xray_account(proto, args.user, args.days)
    elif args.cmd == "del":
        delete_account(args.proto, args.user)
    elif args.cmd == "renew":
        renew_account(args.proto, args.user, args.days)
    elif args.cmd == "list":
        list_accounts(args.json)
    elif args.cmd == "monitor":
        monitor_accounts(args.watch)
    elif args.cmd == "show":
        show_account(args.proto, args.user)
    elif args.cmd == "backup":
        backup_config()
    elif args.cmd == "cleanup":
        cleanup_expired()


if __name__ == "__main__":
    main()
