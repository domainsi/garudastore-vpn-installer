#!/usr/bin/env python3
"""Bridge antrean pembuatan akun VPN dari bot WhatsApp.

Bot (di dalam container panel) menulis file request JSON ke
    <volume>/data/vpn-requests/req-<ORDER>-<item>.json
Daemon ini (di host) mengeksekusinya lewat manage.py, menulis hasilnya ke
    <volume>/data/vpn-requests/results/<file yang sama>
lalu memindahkan request aslinya ke processed/. File hasil dibaca bot
(10 detik sekali) dan detail akunnya diteruskan ke chat pembeli.
"""

import json
import os
import secrets
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
MANAGE = os.path.join(HERE, "manage.py")
def _cfg_value(key):
    try:
        for ln in open("/etc/garuda-vpn/config.env", encoding="utf-8"):
            if ln.startswith(key + "="):
                return ln.strip().split("=", 1)[1].strip().strip('"')
    except Exception:
        pass
    return ""


REQUESTS_DIR = (
    os.environ.get("VPN_REQUESTS_DIR")
    or _cfg_value("GARUDA_BRIDGE_DIR")
    or "/var/lib/garuda-vpn/vpn-requests"
)
RESULTS_DIR = os.path.join(REQUESTS_DIR, "results")
PROCESSED_DIR = os.path.join(REQUESTS_DIR, "processed")
LICENSE_REQUESTS_DIR = os.path.join(os.path.dirname(REQUESTS_DIR.rstrip("/")), "license-requests")
LICENSE_RESULTS_DIR = os.path.join(LICENSE_REQUESTS_DIR, "results")
LICENSE_PROCESSED_DIR = os.path.join(LICENSE_REQUESTS_DIR, "processed")
ADMIN_KEY = "/root/garuda-license-admin/private.pem"
LEDGER = "/root/garuda-license-admin/ledger.tsv"
PROTOCOLS = ("vless", "vmess", "trojan", "ss", "ssh")
POLL_SECONDS = 3


def log(message):
    print(f"[vpn-bridge] {message}", flush=True)


def create_account(protocol, username, days, password=""):
    """Jalankan manage.py add-<proto>. Return (ok, output_teks)."""
    cmd = ["python3", MANAGE, f"add-{protocol}", username, str(days)]
    if protocol == "ssh" and password:
        cmd.append(password)
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        timeout=180,
    )
    output = (proc.stdout or "").strip()
    error = (proc.stderr or "").strip()
    if proc.returncode == 0 and "DIBUAT" in proc.stdout:
        return True, output
    return False, (error or output)


def create_accounts(req):
    """Buat `qty` akun. Return (ok, gabungan output untuk pembeli)."""
    protocol = req["protocol"]
    days = int(req["days"])
    qty = max(1, min(10, int(req.get("qty") or 1)))
    base = str(req["usernameBase"])

    # Password custom pembeli hanya untuk SSH (qty>1: akun ke-2 dst. acak).
    custom_password = str(req.get("password") or "") if protocol == "ssh" else ""
    outputs = []
    for unit in range(qty):
        username = base if qty == 1 else f"{base}_{unit + 1}"
        ok, output = False, ""
        for attempt in range(4):
            ok, output = create_account(
                protocol, username, days, custom_password if unit == 0 else ""
            )
            if ok or "sudah ada" not in output:
                break
            username = f"{base}_{secrets.randbelow(9000) + 1000}"
            log(f"username bentrok, coba lagi: {username}")
        if not ok:
            return False, "\n".join(outputs + [f"Gagal membuat akun: {output}"])
        outputs.append(output)
    return True, "\n\n".join(outputs)


def process_file(path):
    file_name = os.path.basename(path)
    renew_flag = False
    try:
        with open(path, encoding="utf-8") as fh:
            req = json.load(fh)
        code = req.get("code")
        if req.get("renew"):
            renew_flag = True
            assert req["protocol"] in PROTOCOLS, f"protokol tidak dikenal: {req.get('protocol')}"
            username = str(req["username"]).strip()
            assert username, "username kosong"
            days = max(1, min(3650, int(req.get("days") or 30)))
            proc = subprocess.run(
                ["python3", MANAGE, "renew", req["protocol"], username, str(days)],
                capture_output=True,
                text=True,
                timeout=180,
            )
            ok = proc.returncode == 0
            output = (proc.stdout or "").strip() or (proc.stderr or "").strip()
        else:
            assert req["protocol"] in PROTOCOLS, f"protokol tidak dikenal: {req.get('protocol')}"
            assert str(req["usernameBase"]), "usernameBase kosong"
            ok, output = create_accounts(req)
    except Exception as exc:  # request rusak: jangan macet di antrean
        log(f"{file_name}: request tidak valid ({exc})")
        os.replace(path, os.path.join(PROCESSED_DIR, file_name + ".bad"))
        return

    result = {
        "code": code,
        "ok": ok,
        "output": output,
        "renew": renew_flag,
        "processedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    result_path = os.path.join(RESULTS_DIR, file_name)
    tmp_path = result_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(result, fh, ensure_ascii=False, indent=2)
    os.replace(tmp_path, result_path)
    os.replace(path, os.path.join(PROCESSED_DIR, file_name))
    log(f"{file_name}: {'OK' if ok else 'GAGAL'} (order {code})")


def process_license_file(path):
    """Terbitkan lisensi installer (tanda tangan RSA) untuk satu request."""
    import base64
    import hashlib
    import secrets as _secrets

    file_name = os.path.basename(path)
    try:
        with open(path, encoding="utf-8") as fh:
            req = json.load(fh)
        ip = str(req["ip"]).strip()
        parts = ip.split(".")
        assert len(parts) == 4 and all(p.isdigit() and 0 <= int(p) <= 255 for p in parts), "IP tidak valid"
        assert os.path.exists(ADMIN_KEY), "kunci admin tidak tersedia di server ini"
        payload = f"{ip}|{_secrets.token_hex(8)}|GARUDASTORE-VPN-INSTALLER-v1".encode()
        proc = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", ADMIN_KEY],
            input=payload, capture_output=True, timeout=30,
        )
        assert proc.returncode == 0, proc.stderr.decode("utf-8", "replace")
        license_key = (
            base64.b64encode(payload).decode()
            + "."
            + base64.b64encode(proc.stdout).decode()
        )
        # Catat ke ledger admin (sama seperti gen-license.py).
        try:
            digest = hashlib.sha256(license_key.encode()).hexdigest()[:16]
            stamp = time.strftime("%Y-%m-%d %H:%M:%S")
            with open(LEDGER, "a", encoding="utf-8") as fh:
                fh.write(f"{stamp}\t{ip}\t{digest}\tvia bot order {req.get('code')}\n")
        except Exception:
            pass
        result = {"code": req.get("code"), "ip": ip, "ok": True,
                  "licenseKey": license_key,
                  "processedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
    except Exception as exc:
        log(f"lisensi {file_name}: gagal ({exc})")
        try:
            with open(path, encoding="utf-8") as fh:
                code = json.load(fh).get("code")
        except Exception:
            code = None
        result = {"code": code, "ok": False,
                  "output": str(exc),
                  "processedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z")}

    result_path = os.path.join(LICENSE_RESULTS_DIR, file_name)
    tmp_path = result_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(result, fh, ensure_ascii=False, indent=2)
    os.replace(tmp_path, result_path)
    os.replace(path, os.path.join(LICENSE_PROCESSED_DIR, file_name))
    log(f"lisensi {file_name}: {'OK' if result['ok'] else 'GAGAL'} (order {result.get('code')})")


def main():
    for directory in (REQUESTS_DIR, RESULTS_DIR, PROCESSED_DIR,
                      LICENSE_REQUESTS_DIR, LICENSE_RESULTS_DIR, LICENSE_PROCESSED_DIR):
        os.makedirs(directory, exist_ok=True)
    log(f"jalan, memantau {REQUESTS_DIR} + {LICENSE_REQUESTS_DIR}")
    while True:
        try:
            names = sorted(
                n for n in os.listdir(REQUESTS_DIR) if n.startswith("req-") and n.endswith(".json")
            )
        except FileNotFoundError:
            names = []
        for name in names:
            try:
                process_file(os.path.join(REQUESTS_DIR, name))
            except Exception as exc:  # satu file gagal tidak boleh mematikan daemon
                log(f"{name}: error tak terduga: {exc}")
        try:
            license_names = sorted(
                n for n in os.listdir(LICENSE_REQUESTS_DIR)
                if n.startswith("req-") and n.endswith(".json")
            )
        except FileNotFoundError:
            license_names = []
        for name in license_names:
            try:
                process_license_file(os.path.join(LICENSE_REQUESTS_DIR, name))
            except Exception as exc:
                log(f"lisensi {name}: error tak terduga: {exc}")
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
