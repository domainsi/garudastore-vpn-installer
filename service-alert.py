#!/usr/bin/env python3
"""Pemeriksa status service GarudaStore (dipanggil cron tiap menit).

Saat service berubah aktif -> mati: coba restart sekali, lalu tulis file
alert ke <volume bot>/data/alerts/ agar bot WhatsApp meneruskannya ke owner.
Saat pulih kembali: tulis alert 'up'. Transisi dicatat di
service-alert-state.json di folder ini supaya tidak spam tiap menit.
"""

import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
STATE_FILE = os.path.join(HERE, "service-alert-state.json")
def _cfg_value(key):
    try:
        for ln in open("/etc/garuda-vpn/config.env", encoding="utf-8"):
            if ln.startswith(key + "="):
                return ln.strip().split("=", 1)[1].strip().strip('"')
    except Exception:
        pass
    return ""


ALERTS_DIR = (
    os.environ.get("ALERTS_DIR")
    or _cfg_value("GARUDA_ALERTS_DIR")
    or "/var/lib/garuda-vpn/alerts"
)
SERVICES = [
    "xray",
    "apache2",
    "ssh",
    "dropbear",
    "stunnel-garuda",
    "ssh-ws",
    "vpn-connect-proxy",
    "badvpn-udpgw",
    "garuda-vpn-bridge",
]


def is_active(service):
    proc = subprocess.run(
        ["systemctl", "is-active", service], capture_output=True, text=True, timeout=20,
    )
    return (proc.stdout or "").strip() == "active"


def try_restart(service):
    proc = subprocess.run(
        ["systemctl", "restart", service], capture_output=True, text=True, timeout=90,
    )
    time.sleep(3)
    return proc.returncode == 0 and is_active(service)


def write_alert(service, status, action):
    os.makedirs(ALERTS_DIR, exist_ok=True)
    # Bot berjalan sebagai uid 999 (container) dan perlu bisa menghapus file
    # alert setelah terkirim; folder alerts harus miliknya.
    try:
        os.chown(ALERTS_DIR, 999, 981)
    except Exception:
        pass
    stamp = time.strftime("%Y%m%d%H%M%S")
    payload = {
        "service": service,
        "status": status,
        "action": action,
        "time": time.strftime("%d %b %Y %H:%M:%S"),
    }
    path = os.path.join(ALERTS_DIR, f"alert-{stamp}-{service}-{status}.json")
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def main():
    try:
        with open(STATE_FILE, encoding="utf-8") as fh:
            state = json.load(fh)
    except Exception:
        state = {}

    changed = False
    for service in SERVICES:
        active = is_active(service)
        previous = state.get(service, True)
        if active == previous:
            continue

        if not active:
            recovered = try_restart(service)
            if recovered:
                # Pulih dalam percobaan restart yang sama: catat sebagai down
                # singkat lalu up, supaya owner tetap tahu sempat mati.
                write_alert(service, "down", "Restart otomatis berhasil.")
                write_alert(service, "up", "Service pulih setelah restart otomatis.")
                state[service] = True
            else:
                write_alert(service, "down", "Restart otomatis GAGAL. Cek server segera (ketik `menu`).")
                state[service] = False
        else:
            write_alert(service, "up", "Service kembali aktif.")
            state[service] = True
        changed = True

    if changed:
        tmp = STATE_FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(state, fh, indent=2)
        os.replace(tmp, STATE_FILE)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"[service-alert] error: {exc}", file=sys.stderr)
        sys.exit(1)
