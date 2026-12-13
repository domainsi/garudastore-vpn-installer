#!/usr/bin/env bash
# GarudaStore VPN Auto Installer
# SSH (OpenSSH) + VLESS/VMess/Trojan (WebSocket+TLS) + Shadowsocks.
# Binary Xray diambil dari release resmi XTLS/Xray-core di GitHub.
# Tanpa backdoor, tanpa token telegram pihak ketiga.
set -euo pipefail

GARUDA_CONFIG="/etc/garuda-vpn/config.env"
if [[ -f $GARUDA_CONFIG ]]; then set -a; . "$GARUDA_CONFIG"; set +a; fi
DOMAIN="${GARUDA_DOMAIN:-vpn.garudastore.my.id}"
CONFIG_DIR="/etc/xray"
XRAY_BIN="/usr/local/bin/xray"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MANAGE="$SCRIPT_DIR/manage.py"

green="\e[38;5;82m"; red="\e[38;5;196m"; yellow="\e[38;5;226m"; reset="\e[0m"

# Public key lisensi GarudaStore (verifikasi offline; private key hanya di admin).
PUBKEY_PEM='-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAuRNirSQA3KCfqk+7p4kE
IsrvWfQ/9bNb9vZzqIrbvgyqQtucOn005fJ06LPp1Qjtb1JvMGzXzV+2uzoSYPW/
Sj0QIK3MI7BaaeRrcBVzHe05f5Kx0NYt2nCHkIWeU1zUNnaZbCZyoumnj5XSB/W+
jSdjtDtEKUxGdiIVSBQq9xNCw1FjY31ijFpOoLHpIxB5mjzOKP4rbMzQVwDXnHLS
r7D6mtc9Ith1sGuDiaIwpYP0HEszjFMb+Dn+yahGZ+yb8LZhqyvKRZ3k7bXGtSto
XJRhH4aLwMs+pZHxs2dcxCn9c82/lfVSyiBR0jnaxmX/iUAEUl6rQbZBKKpTcaRf
IX37OTUH7Mm0YOZJBvDYBK5JzbNmTBIcHybW+gRsnKvQ0YOttDqa7A63NPZkxi5U
vWcaM5KnSmQoY3lGOY14unZ0ltb3GarYcITJ+PQY+bDYR4cPT7OISjR2dbyE0Icf
ujvKKgI++0NL4hIaS4Ydz83P0B0tbeO2oBN5QKfBd1xbAgMBAAE=
-----END PUBLIC KEY-----'

require_root() {
  if [[ $EUID -ne 0 ]]; then
    echo -e "${red}Jalankan sebagai root: sudo bash install.sh${reset}"
    exit 1
  fi
}

public_ip() {
  curl -s --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}'
}

detect_location_label() {
  local cc flag name
  cc=$(curl -s --max-time 5 https://ipinfo.io/country 2>/dev/null | tr -d '\r\n ')
  case "$cc" in
    ID) flag="🇮🇩"; name="Indonesia" ;;
    SG) flag="🇸🇬"; name="Singapura" ;;
    MY) flag="🇲🇾"; name="Malaysia" ;;
    NL) flag="🇳🇱"; name="Belanda" ;;
    JP) flag="🇯🇵"; name="Jepang" ;;
    US) flag="🇺🇸"; name="Amerika" ;;
    *) flag="🌍"; name="Server" ;;
  esac
  echo "$flag $name"
}

verify_license() {
  local key="$1" ip="$2"
  [[ $key == *.* ]] || return 1
  local payload_b64="${key%%.*}" sig_b64="${key#*.}"
  local payload data_file sig_file pub_file rc
  payload=$(printf '%s' "$payload_b64" | base64 -d 2>/dev/null) || return 1
  [[ ${payload%%|*} == "$ip" ]] || return 1
  [[ $payload == *"|GARUDASTORE-VPN-INSTALLER-v1" ]] || return 1
  data_file=$(mktemp); sig_file=$(mktemp); pub_file=$(mktemp)
  printf '%s\n' "$PUBKEY_PEM" > "$pub_file"
  printf '%s' "$payload" > "$data_file"
  if ! printf '%s' "$sig_b64" | base64 -d > "$sig_file" 2>/dev/null; then
    rm -f "$data_file" "$sig_file" "$pub_file"
    return 1
  fi
  openssl dgst -sha256 -verify "$pub_file" -signature "$sig_file" "$data_file" >/dev/null 2>&1
  rc=$?
  rm -f "$data_file" "$sig_file" "$pub_file"
  return $rc
}

setup_config() {
  echo -e "${green}[0/6] Lisensi & konfigurasi...${reset}"
  mkdir -p /etc/garuda-vpn
  local ip lic d_in root_domain
  ip=$(public_ip)
  lic="${GARUDA_LICENSE_KEY:-}"
  if [[ -z $lic && -f /etc/garuda-vpn/license.key ]]; then
    lic=$(cat /etc/garuda-vpn/license.key)
  fi
  if [[ -n $lic ]] && verify_license "$lic" "$ip"; then
    echo "  Lisensi terverifikasi untuk IP $ip"
  elif [[ -t 0 && -z ${GARUDA_NONINTERACTIVE:-} ]]; then
    echo -e "${yellow}Masukkan lisensi GarudaStore VPN Installer (1 lisensi = 1 IP server).${reset}"
    read -rp "Lisensi: " lic
    if ! verify_license "$lic" "$ip"; then
      echo -e "${red}Lisensi TIDAK valid untuk IP $ip. Instalasi berhenti.${reset}"
      exit 1
    fi
    echo "  Lisensi terverifikasi untuk IP $ip"
  else
    echo -e "${red}Lisensi tidak ada/tidak valid untuk IP $ip.${reset}"
    echo "Jalankan interaktif (bash install.sh), atau set GARUDA_LICENSE_KEY."
    exit 1
  fi
  printf '%s' "$lic" > /etc/garuda-vpn/license.key
  chmod 600 /etc/garuda-vpn/license.key

  if [[ -z ${GARUDA_DOMAIN:-} && -t 0 && -z ${GARUDA_NONINTERACTIVE:-} ]]; then
    read -rp "Domain VPN (A record sudah pointing ke $ip) [$DOMAIN]: " d_in
    [[ -n $d_in ]] && DOMAIN="$d_in"
  fi
  GARUDA_LOCATION="${GARUDA_LOCATION:-$(detect_location_label)}"
  root_domain=$(printf '%s' "$DOMAIN" | cut -d. -f2-)
  GARUDA_WEBSITE="${GARUDA_WEBSITE:-$root_domain}"
  cat > /etc/garuda-vpn/config.env <<EOF
GARUDA_DOMAIN="$DOMAIN"
GARUDA_LOCATION="$GARUDA_LOCATION"
GARUDA_WEBSITE="$GARUDA_WEBSITE"
GARUDA_PUBLIC_IP="$ip"
EOF
  chmod 644 /etc/garuda-vpn/config.env
  echo "  Domain: $DOMAIN | Lokasi: $GARUDA_LOCATION"
}

check_ports() {
  local port
  for port in 8443 8444 8445 8388 109 143 8446 8880 2082 10085; do
    if ss -tlnp 2>/dev/null | grep -q ":$port "; then
      if ss -tlnp 2>/dev/null | grep ":$port " | grep -qE 'xray|dropbear|stunnel|node'; then
        continue
      fi
      echo -e "${red}Port $port sudah dipakai proses lain. Berhenti dulu.${reset}"
      exit 1
    fi
  done
  if ss -ulnp 2>/dev/null | grep -q ":7300 "; then
    if ! ss -ulnp 2>/dev/null | grep ":7300 " | grep -q badvpn; then
      echo -e "${red}Port UDP 7300 sudah dipakai proses lain. Berhenti dulu.${reset}"
      exit 1
    fi
  fi
}

install_packages() {
  echo -e "${green}[1/6] Install paket dasar...${reset}"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get -o Dpkg::Options::="--force-confold" install -y -qq curl unzip python3 certbot ssl-cert cron openssh-server vnstat dropbear-bin stunnel4 >/dev/null
  echo "  paket OK"
}

install_xray() {
  echo -e "${green}[2/6] Install Xray-core resmi...${reset}"
  mkdir -p "$CONFIG_DIR"
  if [[ -x $XRAY_BIN ]]; then
    echo "  Xray sudah terpasang: $($XRAY_BIN version | head -1)"
    return
  fi
  local url tmp
  url=$(curl -fsSL https://api.github.com/repos/XTLS/Xray-core/releases/latest | python3 -c "import sys,json; d=json.load(sys.stdin); print(next(a['browser_download_url'] for a in d['assets'] if a['name']=='Xray-linux-64.zip'))")
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/xray.zip" "$url"
  if command -v unzip >/dev/null 2>&1; then
    unzip -o -q "$tmp/xray.zip" -d "$tmp/out"
  else
    python3 -m zipfile -e "$tmp/xray.zip" "$tmp/out"
  fi
  install -m 755 "$tmp/out/xray" "$XRAY_BIN"
  for f in geoip.dat geosite.dat; do
    [[ -f "$tmp/out/$f" ]] && cp "$tmp/out/$f" "$CONFIG_DIR/"
  done
  rm -rf "$tmp"
  echo "  Xray terpasang: $($XRAY_BIN version | head -1)"
}

ensure_user_and_unit() {
  echo -e "${green}[3/6] User xray + systemd service...${reset}"
  id xray >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin xray
  usermod -aG ssl-cert xray || true
  chgrp xray "$CONFIG_DIR" || true
  chmod 750 "$CONFIG_DIR" || true

  cat > /etc/systemd/system/xray.service <<'EOF'
[Unit]
Description=Xray Service (GarudaStore VPN)
After=network-online.target nss-lookup.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=20
StartLimitIntervalSec=120
StartLimitBurst=20

[Service]
User=xray
SupplementaryGroups=ssl-cert
Environment=XRAY_LOCATION_ASSET=/etc/xray
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

  cat > /usr/local/bin/xray-cert-hook.sh <<'EOF'
#!/usr/bin/env bash
DOMAIN="vpn.garudastore.my.id"
LIVE="/etc/letsencrypt/live/$DOMAIN"
ARCH="/etc/letsencrypt/archive/$DOMAIN"
for d in /etc/letsencrypt/live /etc/letsencrypt/archive "$LIVE" "$ARCH"; do
  [ -d "$d" ] && chgrp ssl-cert "$d" && chmod 750 "$d"
done
[ -f "$LIVE/privkey.pem" ] && chgrp ssl-cert "$LIVE/privkey.pem" && chmod 640 "$LIVE/privkey.pem"
for f in "$ARCH"/privkey*.pem "$ARCH"/fullchain*.pem "$ARCH"/chain*.pem "$ARCH"/cert*.pem; do
  [ -f "$f" ] && chgrp ssl-cert "$f" && chmod 640 "$f"
done
systemctl restart xray || true
EOF
  chmod +x /usr/local/bin/xray-cert-hook.sh
  systemctl daemon-reload
  echo "  service siap"
}

ensure_cert() {
  echo -e "${green}[4/6] Sertifikat TLS untuk $DOMAIN...${reset}"
  if [[ ! -f /etc/letsencrypt/live/$DOMAIN/fullchain.pem ]]; then
    certbot certonly --webroot -w /var/www/html -d "$DOMAIN" \
      --non-interactive --agree-tos --register-unsafely-without-email \
      --deploy-hook "/usr/local/bin/xray-cert-hook.sh"
  fi
  /usr/local/bin/xray-cert-hook.sh || true
  echo "  sertifikat OK"
}

init_config() {
  echo -e "${green}[5/6] Inisialisasi config + akun...${reset}"
  mkdir -p "$CONFIG_DIR"
  python3 "$MANAGE" init
  chgrp xray "$CONFIG_DIR" || true
  chmod 750 "$CONFIG_DIR" || true
}

install_cron() {
  echo -e "${green}[6/6] Cron pembersih akun expired...${reset}"
  # File di /etc/cron.d memakai kolom user; JANGAN tulis format ini ke user crontab.
  cat > /etc/cron.d/garuda-vpn-cleanup <<EOF
# GarudaStore: bersihkan akun VPN expired tiap jam (menit 17).
17 * * * * root /usr/bin/python3 $MANAGE cleanup >>/var/log/vpn-cleanup.log 2>&1 # vpn-expire-cleanup
EOF
  chmod 644 /etc/cron.d/garuda-vpn-cleanup
  # Bersihkan baris lama yang salah format dari user crontab root bila ada.
  crontab -l 2>/dev/null | grep -v 'vpn-expire-cleanup' | crontab - 2>/dev/null || true
  # Pasang perintah global `menu` agar bisa dibuka dari terminal mana saja:
  install -m 755 "$SCRIPT_DIR/menu.sh" /usr/local/bin/menu
  echo "  perintah 'menu' terpasang di /usr/local/bin/menu"
}

install_dropbear() {
  echo -e "${green}[+] Dropbear (SSH port 109/143)...${reset}"
  DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Options::="--force-confold" install -y -qq dropbear >/dev/null 2>&1 || true
  if ! command -v dropbear >/dev/null 2>&1 && ! command -v dropbear-bin >/dev/null 2>&1 && [[ ! -x /usr/sbin/dropbear ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dropbear-bin >/dev/null
  fi
  cat > /etc/default/dropbear <<'EOF'
NO_START=0
DROPBEAR_PORT=143
DROPBEAR_EXTRA_ARGS="-p 109 -b /etc/issue.net"
DROPBEAR_RSAKEY="/etc/dropbear/dropbear_rsa_host_key"
DROPBEAR_DSSKEY="/etc/dropbear/dropbear_dss_host_key"
DROPBEAR_ECDSAKEY="/etc/dropbear/dropbear_ecdsa_host_key"
DROPBEAR_BANNER="/etc/issue.net"
EOF
  DEBIAN_FRONTEND=noninteractive dpkg --force-confold --configure -a >/dev/null 2>&1 || true
  mkdir -p /etc/dropbear
  [ -f /etc/dropbear/dropbear_rsa_host_key ] || dropbearkey -t rsa -f /etc/dropbear/dropbear_rsa_host_key >/dev/null 2>&1 || true
  [ -f /etc/dropbear/dropbear_ecdsa_host_key ] || dropbearkey -t ecdsa -f /etc/dropbear/dropbear_ecdsa_host_key >/dev/null 2>&1 || true
  [ -f /etc/dropbear/dropbear_ed25519_host_key ] || dropbearkey -t ed25519 -f /etc/dropbear/dropbear_ed25519_host_key >/dev/null 2>&1 || true
  grep -qx '/usr/sbin/nologin' /etc/shells 2>/dev/null || echo '/usr/sbin/nologin' >> /etc/shells
  [ -f /etc/dropbear/dropbear_dss_host_key ] || dropbearkey -t dss -f /etc/dropbear/dropbear_dss_host_key >/dev/null 2>&1 || true
  systemctl enable dropbear >/dev/null 2>&1 || true
  systemctl restart dropbear 2>/dev/null || systemctl start dropbear 2>/dev/null || true
}

install_stunnel_ssh() {
  echo -e "${green}[+] SSH over TLS (stunnel 8446)...${reset}"
  if ! command -v stunnel4 >/dev/null 2>&1 && ! command -v stunnel >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq stunnel4 >/dev/null
  fi
  local stunnel_bin
  stunnel_bin=$(command -v stunnel4 || command -v stunnel)
  mkdir -p /etc/stunnel
  cat > /etc/stunnel/vpn-ssh.conf <<EOF
pid = /var/run/stunnel-vpn-ssh.pid
cert = /etc/letsencrypt/live/$DOMAIN/fullchain.pem
key = /etc/letsencrypt/live/$DOMAIN/privkey.pem
options = NO_SSLv2
options = NO_SSLv3
options = NO_TLSv1
foreground = yes

[ssh-tls]
accept = 8446
connect = 127.0.0.1:22

[dropbear-tls]
accept = 447
connect = 127.0.0.1:109

[openssh-tls]
accept = 777
connect = 127.0.0.1:22
EOF
  cat > /etc/systemd/system/stunnel-garuda.service <<EOF
[Unit]
Description=Stunnel SSH TLS (GarudaStore VPN)
After=network.target ssh.service

[Service]
Type=simple
User=root
ExecStart=$stunnel_bin /etc/stunnel/vpn-ssh.conf
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now stunnel-garuda 2>/dev/null || systemctl restart stunnel-garuda 2>/dev/null || true
}

install_connect_proxy() {
  echo -e "${green}[+] HTTP CONNECT proxy payload (8880)...${reset}"
  local node_bin
  node_bin=$(command -v node || command -v nodejs || true)
  if [[ -z $node_bin ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs >/dev/null
    node_bin=$(command -v node || command -v nodejs)
  fi
  cat > /etc/systemd/system/vpn-connect-proxy.service <<EOF
[Unit]
Description=HTTP CONNECT proxy ke SSH lokal (payload GarudaStore)
After=network.target

[Service]
Type=simple
ExecStart=$node_bin $SCRIPT_DIR/connect-proxy.js
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now vpn-connect-proxy 2>/dev/null || systemctl restart vpn-connect-proxy 2>/dev/null || true
}

install_udpgw() {
  echo -e "${green}[+] UDPGW badvpn (7300, buat game)...${reset}"
  if ! command -v badvpn-udpgw >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get install -y -qq badvpn >/dev/null 2>&1 && command -v badvpn-udpgw >/dev/null 2>&1; then
      echo "  badvpn terpasang dari repo Ubuntu"
    else
      echo "  paket badvpn tidak ada di repo, compile dari source..."
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential cmake git >/dev/null
      local tmp
      tmp=$(mktemp -d)
      git clone -q --depth 1 https://github.com/ambrop72/badvpn.git "$tmp/badvpn"
      mkdir -p "$tmp/build"
      (
        cd "$tmp/build"
        cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_NOTHING=ON -DBUILD_UDPGW=ON "$tmp/badvpn" >/dev/null
        make -j"$(nproc)" badvpn-udpgw >/dev/null
        install -m 755 udpgw/badvpn-udpgw /usr/local/bin/badvpn-udpgw
      )
      rm -rf "$tmp"
    fi
  fi
  local udpgw_bin
  udpgw_bin=$(command -v badvpn-udpgw)
  cat > /etc/systemd/system/badvpn-udpgw.service <<EOF
[Unit]
Description=BadVPN UDP Gateway (GarudaStore)
After=network.target

[Service]
Type=simple
ExecStart=$udpgw_bin --listen-addr 0.0.0.0:7300 --max-clients 1000 --max-connections-for-client 8 --client-socket-sndbuf 1000000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now badvpn-udpgw 2>/dev/null || systemctl restart badvpn-udpgw 2>/dev/null || true
  # Instans tambahan 7100/7200 (preset UDP Custom umumnya memakai rentang ini).
  local gw_port
  for gw_port in 7100 7200; do
    cat > "/etc/systemd/system/badvpn-udpgw-$gw_port.service" <<EOF
[Unit]
Description=BadVPN UDP Gateway $gw_port (GarudaStore)
After=network.target

[Service]
Type=simple
ExecStart=$udpgw_bin --listen-addr 0.0.0.0:$gw_port --max-clients 1000 --max-connections-for-client 8 --client-socket-sndbuf 1000000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  done
  systemctl daemon-reload
  systemctl enable --now badvpn-udpgw-7100 badvpn-udpgw-7200 2>/dev/null || true
}

install_ssh_ws() {
  echo -e "${green}[+] SSH WebSocket forwarder (2082)...${reset}"
  if [[ ! -d $SCRIPT_DIR/node_modules/ws ]]; then
    npm --prefix "$SCRIPT_DIR" install --no-audit --no-fund ws >/dev/null 2>&1 || npm --prefix "$SCRIPT_DIR" install ws
  fi
  local node_bin
  node_bin=$(command -v node || command -v nodejs)
  cat > /etc/systemd/system/ssh-ws.service <<EOF
[Unit]
Description=SSH WebSocket Forwarder (GarudaStore)
After=network.target ssh.service

[Service]
Type=simple
WorkingDirectory=$SCRIPT_DIR
Environment=SSH_WS_PORT=2082
ExecStart=$node_bin $SCRIPT_DIR/ssh-ws-proxy.js
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now ssh-ws 2>/dev/null || systemctl restart ssh-ws 2>/dev/null || true
}

install_service_alert() {
  echo -e "${green}[+] Alert WA service mati (cron tiap menit)...${reset}"
  cat > /etc/cron.d/garuda-service-alert <<EOF
# GarudaStore: pantau service inti, alert ke bot WA bila mati/pulih.
* * * * * root /usr/bin/python3 $SCRIPT_DIR/service-alert.py >>/var/log/garuda-alerts.log 2>&1
EOF
  chmod 644 /etc/cron.d/garuda-service-alert
  cat > /etc/logrotate.d/garuda-xray <<'EOF'
/var/log/xray/access.log /var/log/xray/error.log {
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    su xray xray
}
EOF
  chmod 644 /etc/logrotate.d/garuda-xray
  systemctl enable cron >/dev/null 2>&1 || true
  systemctl start cron 2>/dev/null || true
}

install_apache_front() {
  echo -e "${green}[+] Apache front door 443/80 untuk domain VPN...${reset}"
  command -v apache2ctl >/dev/null 2>&1 || return 0
  a2enmod proxy_wstunnel proxy >/dev/null 2>&1 || true
  # HTTP/2 (untuk XHTTP) butuh MPM threaded; mod_php tidak kompatibel event.
  a2enmod mpm_event http2 >/dev/null 2>&1 || true
  a2dismod mpm_prefork >/dev/null 2>&1 || true
  a2dismod php8.5 php8.4 php8.3 php8.2 >/dev/null 2>&1 || true
  mkdir -p /var/www/vpn
  if [[ -f $SCRIPT_DIR/vpn-site/index.html ]]; then
    cp "$SCRIPT_DIR/vpn-site/index.html" /var/www/vpn/index.html
  else
    cat > /var/www/vpn/index.html <<'EOF'
<!doctype html>
<html lang="id"><head><meta charset="utf-8"><title>GarudaStore VPN</title></head>
<body style="font-family:system-ui,sans-serif;text-align:center;margin-top:18vh">
<h1>🔐 GarudaStore VPN</h1>
<p>Server VPN GarudaStore. Pesan akun lewat bot WhatsApp GarudaStore.</p>
</body></html>
EOF
  fi
  cat > /etc/apache2/sites-available/garuda-vpn.conf <<'EOF'
<VirtualHost *:80>
    ServerName vpn.garudastore.my.id
    ServerAlias *
    DocumentRoot /var/www/vpn
    ProxyRequests Off
    ProxyPreserveHost On
    ProxyTimeout 3600
    ProxyPass "/vless" "ws://127.0.0.1:10011/vless"
    ProxyPassReverse "/vless" "ws://127.0.0.1:10011/vless"
    ProxyPass "/vmess" "ws://127.0.0.1:10012/vmess"
    ProxyPassReverse "/vmess" "ws://127.0.0.1:10012/vmess"
    ProxyPass "/trojan" "ws://127.0.0.1:10013/trojan"
    ProxyPassReverse "/trojan" "ws://127.0.0.1:10013/trojan"
    ProxyPass "/ssh" "ws://127.0.0.1:2082/ssh"
    ProxyPassReverse "/ssh" "ws://127.0.0.1:2082/ssh"
    RewriteEngine On
    RewriteCond %{HTTP:Upgrade} ^[Ww]eb[Ss]ocket$
    RewriteRule ^/$ ws://127.0.0.1:2082/ [P,L]
    RequestHeader set Upgrade "websocket"
    RequestHeader set Connection "Upgrade"
    ProxyPassMatch "^/$" "ws://127.0.0.1:2082/"
    ErrorLog ${APACHE_LOG_DIR}/garuda-vpn80-error.log
    CustomLog ${APACHE_LOG_DIR}/garuda-vpn80-access.log combined
</VirtualHost>
EOF
  cat > /etc/apache2/sites-available/garuda-vpn-le-ssl.conf <<EOF
<VirtualHost *:443>
    ServerName vpn.garudastore.my.id
    ServerAlias *
    DocumentRoot /var/www/vpn
    Protocols h2 http/1.1
    SSLEngine on
    SSLCertificateFile /etc/letsencrypt/live/$DOMAIN/fullchain.pem
    SSLCertificateKeyFile /etc/letsencrypt/live/$DOMAIN/privkey.pem
    ProxyRequests Off
    ProxyPreserveHost On
    ProxyTimeout 3600
    ProxyPass "/vless" "ws://127.0.0.1:10001/vless"
    ProxyPassReverse "/vless" "ws://127.0.0.1:10001/vless"
    ProxyPass "/vmess" "ws://127.0.0.1:10002/vmess"
    ProxyPassReverse "/vmess" "ws://127.0.0.1:10002/vmess"
    ProxyPass "/trojan" "ws://127.0.0.1:10003/trojan"
    ProxyPassReverse "/trojan" "ws://127.0.0.1:10003/trojan"
    ProxyPass "/x-vless" "http://127.0.0.1:10031/x-vless" flushpackets=on
    ProxyPass "/x-vmess" "http://127.0.0.1:10032/x-vmess" flushpackets=on
    ProxyPass "/x-trojan" "http://127.0.0.1:10033/x-trojan" flushpackets=on
    ProxyPass "/ssh" "ws://127.0.0.1:2082/ssh"
    ProxyPassReverse "/ssh" "ws://127.0.0.1:2082/ssh"
    RewriteEngine On
    RewriteCond %{HTTP:Upgrade} ^[Ww]eb[Ss]ocket$
    RewriteRule ^/$ ws://127.0.0.1:2082/ [P,L]
    ErrorLog \${APACHE_LOG_DIR}/garuda-vpn443-error.log
    CustomLog \${APACHE_LOG_DIR}/garuda-vpn443-access.log combined
</VirtualHost>
EOF
  # Symlink zz- paling akhir: ServerAlias * hanya menangkap Host/SNI tak dikenal
  # (bug host), nama eksak vhost lain tetap menang duluan.
  rm -f /etc/apache2/sites-enabled/garuda-vpn.conf /etc/apache2/sites-enabled/garuda-vpn-le-ssl.conf
  ln -sf ../sites-available/garuda-vpn.conf /etc/apache2/sites-enabled/zz-garuda-vpn.conf
  ln -sf ../sites-available/garuda-vpn-le-ssl.conf /etc/apache2/sites-enabled/zz-garuda-vpn-le-ssl.conf
  if apache2ctl configtest >/dev/null 2>&1; then
    systemctl restart apache2 2>/dev/null || systemctl reload apache2 2>/dev/null || true
  fi
}

install_vpn_bridge() {
  echo -e "${green}[+] VPN Bridge (antrean akun VPN dari bot WA)...${reset}"
  cat > /etc/systemd/system/garuda-vpn-bridge.service <<EOF
[Unit]
Description=VPN Bridge - antrean pembuatan akun VPN dari bot WhatsApp (GarudaStore)
After=network.target xray.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 $SCRIPT_DIR/vpn-bridge.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now garuda-vpn-bridge 2>/dev/null || systemctl restart garuda-vpn-bridge 2>/dev/null || true
}

install_ssh_banner() {
  echo -e "${green}[+] SSH banner ciri khas GarudaStore...${reset}"
  if [[ -f $SCRIPT_DIR/ssh-banner.txt ]]; then
    cp "$SCRIPT_DIR/ssh-banner.txt" /etc/issue.net
  else
    printf '%s\n' '==================================================' '         \\   GARUDASTORE VPN   //' '          \\   S S H   P R E M I U M   //' '==================================================' '  Server   : vpn.garudastore.my.id' '==================================================' > /etc/issue.net
  fi
  GARUDA_LOCATION="${GARUDA_LOCATION:-}" GARUDA_WEBSITE="${GARUDA_WEBSITE:-$DOMAIN}" DOMAIN="$DOMAIN" python3 -c "
import os
p = '/etc/issue.net'
try:
    s = open(p, encoding='utf-8').read()
    s = s.replace('{{DOMAIN}}', os.environ.get('DOMAIN', ''))
    s = s.replace('{{LOCATION}}', os.environ.get('GARUDA_LOCATION', ''))
    s = s.replace('{{WEBSITE}}', os.environ.get('GARUDA_WEBSITE', ''))
    open(p, 'w', encoding='utf-8').write(s)
except Exception:
    pass
" 2>/dev/null || true
  chmod 644 /etc/issue.net
  if grep -qE '^#?Banner' /etc/ssh/sshd_config 2>/dev/null; then
    sed -i -E 's|^#?Banner.*|Banner /etc/issue.net|' /etc/ssh/sshd_config
  else
    echo 'Banner /etc/issue.net' >> /etc/ssh/sshd_config
  fi
  # Root hanya boleh login pakai kunci (password root ditolak).
  mkdir -p /root/.ssh && chmod 700 /root/.ssh
  if [[ ! -f /root/.ssh/id_ed25519 ]]; then
    ssh-keygen -t ed25519 -f /root/.ssh/id_ed25519 -N "" -C "root@$(hostname)" >/dev/null 2>&1 || true
  fi
  if [[ -f /root/.ssh/id_ed25519.pub ]]; then
    touch /root/.ssh/authorized_keys
    grep -qxF "$(cat /root/.ssh/id_ed25519.pub)" /root/.ssh/authorized_keys || cat /root/.ssh/id_ed25519.pub >> /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/id_ed25519 /root/.ssh/authorized_keys
  fi
  for cfg in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/00-enable-root.conf; do
    [[ -f $cfg ]] || continue
    if grep -qE '^#?PermitRootLogin' "$cfg"; then
      sed -i -E 's|^#?PermitRootLogin.*|PermitRootLogin prohibit-password|' "$cfg"
    else
      echo 'PermitRootLogin prohibit-password' >> "$cfg"
    fi
  done
  # Dropbear sudah mengarah ke /etc/issue.net via DROPBEAR_BANNER.
  if sshd -t 2>/dev/null; then
    systemctl reload ssh 2>/dev/null || systemctl restart ssh 2>/dev/null || true
  fi
  systemctl restart dropbear 2>/dev/null || true
}

install_all() {
  require_root
  setup_config
  check_ports
  install_packages
  install_ssh_banner
  install_xray
  ensure_user_and_unit
  ensure_cert
  init_config
  install_cron
  install_dropbear
  install_stunnel_ssh
  install_connect_proxy
  install_udpgw
  install_ssh_ws
  if [[ "${GARUDA_BOT_BRIDGE:-0}" == "1" ]]; then
    install_vpn_bridge
  fi
  install_apache_front
  install_service_alert
  systemctl enable xray >/dev/null 2>&1 || true
  systemctl restart xray
  echo ""
  echo -e "${green}=== INSTALASI SELESAI ===${reset}"
  echo "  VLESS   ws+tls : $DOMAIN:443/vless (direct lama :8443, plain :80)"
  echo "  VMess   ws+tls : $DOMAIN:443/vmess (direct lama :8444, plain :80)"
  echo "  Trojan  ws+tls : $DOMAIN:443/trojan (direct lama :8445, plain :80)"
  echo "  Shadowsocks    : $DOMAIN:8388"
  echo "  SSH            : $DOMAIN:22 (Dropbear 109/143, SSH+TLS 8446/777, Dropbear+TLS 447)"
  echo "  Payload proxy  : $DOMAIN:8880 (HTTP CONNECT) · UDPGW game: $DOMAIN:7100-7300"
  echo "  SSH WebSocket  : wss://$DOMAIN:443/ssh (juga ws://$DOMAIN:2082/ssh direct)"
  echo "  VPN Bridge     : akun VPN dari order bot WA dibuat otomatis setelah lunas"
  echo "Kelola akun: ./install.sh (menu) atau ./install.sh list"
}

pause() { read -rp "Tekan Enter untuk lanjut..." _; }

menu() {
  while true; do
    clear
    echo -e "${green}====== GARUDASTORE VPN MANAGER ======${reset}"
    echo "1) Tambah akun VLESS"
    echo "2) Tambah akun VMess"
    echo "3) Tambah akun Trojan"
    echo "4) Tambah akun Shadowsocks"
    echo "5) Tambah akun SSH"
    echo "6) Hapus akun"
    echo "7) Perpanjang akun"
    echo "8) List semua akun"
    echo "9) Restart service Xray"
    echo "0) Keluar"
    read -rp "Pilih menu: " choice
    case "$choice" in
      1|2|3|4)
        proto="${choice/#1/vless}"; proto="${proto/#2/vmess}"; proto="${proto/#3/trojan}"; proto="${proto/#4/ss}"
        read -rp "Username: " user
        read -rp "Masa aktif (hari): " days
        python3 "$MANAGE" "add-$proto" "$user" "$days" || true
        ;;
      5)
        read -rp "Username SSH: " user
        read -rp "Masa aktif (hari): " days
        python3 "$MANAGE" add-ssh "$user" "$days" || true
        ;;
      6)
        read -rp "Protokol (vless/vmess/trojan/ss/ssh): " proto
        read -rp "Username: " user
        python3 "$MANAGE" del "$proto" "$user" || true
        ;;
      7)
        read -rp "Protokol (vless/vmess/trojan/ss/ssh): " proto
        read -rp "Username: " user
        read -rp "Tambah hari: " days
        python3 "$MANAGE" renew "$proto" "$user" "$days" || true
        ;;
      8) python3 "$MANAGE" list ;;
      9) systemctl restart xray && echo "Xray direstart." ;;
      0) break ;;
      *) echo -e "${red}Pilihan tidak dikenal.${reset}" ;;
    esac
    pause
  done
}

# Bila installer dijalankan sendirian (mis. curl satu baris tanpa mengextract
# paket), unduh sisa file paket dari GitHub dulu.
ensure_sibling_files() {
  [[ -f $SCRIPT_DIR/manage.py ]] && return 0
  echo "File paket tidak lengkap di folder ini."
  echo "Mengunduh paket GarudaStore VPN Installer dari GitHub..."
  local tmp
  tmp=$(mktemp -d)
  if ! curl -fsSL "https://codeload.github.com/domainsi/garudastore-vpn-installer/tar.gz/refs/heads/main" | tar -xz -C "$tmp"; then
    echo -e "${red}Gagal mengunduh paket. Cek koneksi internet, atau unduh zip rilis v1.0.0 dari GitHub dan ekstrak manual.${reset}"
    rm -rf "$tmp"
    exit 1
  fi
  # Jangan timpa install.sh yang sedang berjalan (bash membaca script per offset).
  rm -f "$tmp"/*/install.sh
  cp -r "$tmp"/*/. "$SCRIPT_DIR/" 2>/dev/null || cp -r "$tmp"/* "$SCRIPT_DIR/"
  rm -rf "$tmp"
  if [[ ! -f $SCRIPT_DIR/manage.py ]]; then
    echo -e "${red}manage.py tetap tidak ditemukan setelah unduhan.${reset}"
    exit 1
  fi
}
ensure_sibling_files

# Passthrough perintah manajemen (untuk bot/integrasi nanti):
#   ./install.sh add-vless <user> <hari> | add-ssh <user> <hari> [pass] | list | del ... | cleanup
if [[ "${1:-}" =~ ^(add-vless|add-vmess|add-trojan|add-ss|add-ssh|del|renew|list|cleanup)$ ]]; then
  exec python3 "$MANAGE" "$@"
fi

if [[ "${1:-}" == "--yes" ]]; then
  GARUDA_NONINTERACTIVE=1 install_all
  exit 0
fi

require_root
if [[ ! -x $XRAY_BIN || ! -f $CONFIG_DIR/config.json ]]; then
  install_all
fi
menu
