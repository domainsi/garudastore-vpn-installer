#!/usr/bin/env bash
# Uninstall GarudaStore VPN: hapus Xray, akun VPN, service, cron, dan menu.
# Sertifikat LetsEncrypt dibiarkan (bisa dihapus manual: certbot delete --cert-name <domain-anda>)
set -uo pipefail

DOM="$(grep '^GARUDA_DOMAIN=' /etc/garuda-vpn/config.env 2>/dev/null | cut -d'"' -f2)"

read -rp "Yakin uninstall Xray + semua akun VPN? (y/N): " ans
[[ "$ans" =~ ^[Yy]$ ]] || { echo "Dibatalkan."; exit 0; }

systemctl disable --now xray 2>/dev/null || true

# Hapus user SSH yang tercatat di state.
python3 - <<'PY'
import json, subprocess, os
state_file = "/etc/xray/accounts.json"
try:
    state = json.load(open(state_file, encoding="utf-8"))
    for user in (state.get("ssh") or {}):
        subprocess.run(["pkill", "-KILL", "-u", user], capture_output=True)
        subprocess.run(["userdel", "-r", user], capture_output=True)
        print(f"user ssh dihapus: {user}")
except Exception as exc:
    print(f"melewati penghapusan user ssh: {exc}")
PY

(crontab -l 2>/dev/null | grep -v 'vpn-expire-cleanup' || true) | crontab - 2>/dev/null || true

echo "Menghapus service pendukung GarudaStore VPN..."
for unit in garuda-vpn-bridge ssh-ws vpn-connect-proxy stunnel-garuda badvpn-udpgw badvpn-udpgw-7100 badvpn-udpgw-7200; do
  systemctl disable --now "$unit" 2>/dev/null || true
  rm -f "/etc/systemd/system/$unit.service"
done
rm -f /etc/cron.d/garuda-vpn-cleanup /etc/cron.d/garuda-service-alert

rm -rf /etc/xray /etc/garuda-vpn
rm -f /usr/local/bin/xray /etc/systemd/system/xray.service /usr/local/bin/menu /usr/local/bin/xray-cert-hook.sh
systemctl daemon-reload

echo "Uninstall selesai. Binary xray, config, akun, cron cleanup, dan menu sudah dihapus."
echo "Sertifikat di /etc/letsencrypt/live/${DOM:-<domain-anda>} dibiarkan (hapus manual bila perlu)."
