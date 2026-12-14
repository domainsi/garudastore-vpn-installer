#!/usr/bin/env bash
# GarudaStore VPN Manager — ketik `menu` di terminal untuk membuka panel ini.
if [[ -f /etc/garuda-vpn/config.env ]]; then set -a; . /etc/garuda-vpn/config.env; set +a; fi
# Lokasi manage.py: dari config.env (GARUDA_MANAGE), folder skrip ini, atau
# lokasi paket yang umum — supaya `menu` tetap jalan walau paket diekstrak
# di folder mana pun.
SELF_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" 2>/dev/null && pwd)"
MANAGE="${GARUDA_MANAGE:-}"
if [[ -z $MANAGE || ! -f $MANAGE ]]; then
  MANAGE=""
  for cand in "$SELF_DIR/manage.py" /root/vpn-installer/manage.py /root/garudastore-vpn-installer/manage.py; do
    if [[ -f $cand ]]; then MANAGE="$cand"; break; fi
  done
fi
MANAGE="${MANAGE:-$SELF_DIR/manage.py}"
DOMAIN="${GARUDA_DOMAIN:-vpn.garudastore.my.id}"

green="\e[38;5;82m"
red="\e[38;5;196m"
yellow="\e[38;5;226m"
cyan="\e[38;5;39m"
bold="\e[1m"
reset="\e[0m"

pub_ip() {
  curl -s --max-time 3 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}'
}

account_counts() {
  python3 -c "import json,os; p='/etc/xray/accounts.json'; d=json.load(open(p)) if os.path.exists(p) else {}; f=lambda k: len(d.get(k,{})); print(f\"VLESS {f('vless')} · VMess {f('vmess')} · Trojan {f('trojan')} · SS {f('ss')} · SSH {f('ssh')}\")" 2>/dev/null || echo "VLESS 0 · VMess 0 · Trojan 0 · SS 0 · SSH 0"
}

dot_of() {
  if [[ "$(systemctl is-active "$1" 2>/dev/null)" == "active" ]]; then
    printf "${green}●${reset}"
  else
    printf "${red}●${reset}"
  fi
}

bw_hari_ini() {
  python3 -c "
import json, subprocess
def f(n):
    n = float(n)
    for u in ('B', 'KiB', 'MiB', 'GiB', 'TiB'):
        if n < 1024 or u == 'TiB':
            return f'{n:.0f}{u}' if u == 'B' else f'{n:.1f}{u}'
        n /= 1024
try:
    d = json.loads(subprocess.run(['vnstat', '-i', 'eth0', '--json', 'd'], capture_output=True, text=True, timeout=10).stdout)
    day = d['interfaces'][0]['traffic']['day'][-1]
    print(f\"RX {f(day['rx'])} TX {f(day['tx'])}\")
except Exception:
    print('RX - TX -')
" 2>/dev/null || echo "RX - TX -"
}

tgl_sekarang() {
  local hari_nama=(Senin Selasa Rabu Kamis Jumat Sabtu Minggu)
  local bulan_nama=(Januari Februari Maret April Mei Juni Juli Agustus September Oktober November Desember)
  local hari_idx=$((10#$(TZ=Asia/Jakarta date +%u) - 1))
  local bulan_idx=$((10#$(TZ=Asia/Jakarta date +%m) - 1))
  printf "%s, %s %s %s · %s WIB" "${hari_nama[$hari_idx]}" "$(TZ=Asia/Jakarta date +%-d)" "${bulan_nama[$bulan_idx]}" "$(TZ=Asia/Jakarta date +%Y)" "$(TZ=Asia/Jakarta date +%H:%M:%S)"
}

header() {
  clear 2>/dev/null || true
  local ip ram disk title pad_left pad_right border
  local d_xray d_apache d_ssh d_drop d_badvpn d_bridge
  local jam greeting sub sub_left sub_right
  ip=$(pub_ip)
  ram=$(free -m 2>/dev/null | awk 'NR==2{printf "%sMB / %sMB", $3, $2}')
  disk=$(df -h / 2>/dev/null | awk 'NR==2{print $5}')
  d_xray=$(dot_of xray); d_apache=$(dot_of apache2); d_ssh=$(dot_of ssh)
  d_drop=$(dot_of dropbear); d_badvpn=$(dot_of badvpn-udpgw); d_bridge=$(dot_of garuda-vpn-bridge)
  jam=$((10#$(TZ=Asia/Jakarta date +%H)))
  if (( jam >= 4 && jam < 11 )); then greeting="Selamat pagi"
  elif (( jam >= 11 && jam < 15 )); then greeting="Selamat siang"
  elif (( jam >= 15 && jam < 19 )); then greeting="Selamat sore"
  else greeting="Selamat malam"; fi

  border=$(printf '─%.0s' $(seq 1 58))
  title="‹‹ GARUDASTORE VPN MANAGER ››"
  pad_left=14
  pad_right=15

  sub="~ vpn.garudastore.my.id ~"
  sub_left=$(( (58 - ${#sub}) / 2 ))
  sub_right=$(( 58 - ${#sub} - sub_left ))

  echo -e "${cyan}╭${border}╮${reset}"
  printf "${cyan}│${reset}%*s${yellow}${bold}%s${reset}%*s${cyan}│${reset}\n" "$pad_left" "" "$title" "$pad_right" ""
  printf "${cyan}│${reset}%*s${cyan}%s${reset}%*s${cyan}│${reset}\n" "$sub_left" "" "$sub" "$sub_right" ""
  echo -e "${cyan}├${border}┤${reset}"
  printf "  🌐 ${cyan}DOMAIN    ${reset} : ${green}%s${reset}\n" "$DOMAIN"
  printf "  📡 ${cyan}IP PUBLIK ${reset} : %s\n" "$ip"
  # Label lokasi dibaca dari /etc/garuda-vpn/config.env (GARUDA_LOCATION);
  # fallback di bawah adalah lokasi server utama GarudaStore.
  printf "  📍 ${cyan}LOKASI    ${reset} : %s\n" "${GARUDA_LOCATION:-🇸🇬 Singapura · Tencent Cloud}"
  printf "  💻 ${cyan}RAM       ${reset} : %s\n" "$ram"
  printf "  💾 ${cyan}DISK      ${reset} : %s\n" "$disk terpakai"
  printf "  ⏱️ ${cyan}UPTIME    ${reset} : %s\n" "$(uptime -p 2>/dev/null | sed 's/^up //')"
  printf "  🔌 ${cyan}PORT      ${reset} : %s\n" "443 TLS · 80 plain · 8443 direct"
  echo -e "${cyan}├${border}┤${reset}"
  printf "  ${yellow}STATUS SERVER${reset}\n"
  printf "   %s XRAY       %s APACHE     %s SSH\n" "$d_xray" "$d_apache" "$d_ssh"
  printf "   %s DROPBEAR   %s BADVPN     %s BRIDGE\n" "$d_drop" "$d_badvpn" "$d_bridge"
  echo -e "${cyan}├${border}┤${reset}"
  printf "  👥 ${cyan}TOTAL AKUN${reset} : %s\n" "$(account_counts)"
  echo -e "${cyan}╰${border}╯${reset}"
  echo -e "  ${yellow}👋 ${greeting}, bro!${reset} ${cyan}Semua terpantau — tinggal pilih menu di bawah.${reset}"
  echo ""
}

section_title() {
  local fill
  fill=$((55 - ${#1}))
  [[ $fill -lt 1 ]] && fill=1
  echo ""
  echo -e "${yellow}╭─ $1 $(printf '─%.0s' $(seq 1 $fill))╮${reset}"
  echo ""
}

pause() {
  local prompt
  prompt=$(printf '\e[38;5;82m  Tekan Enter untuk kembali ke menu...\e[0m')
  read -rp "$prompt" _
}

add_flow() {
  local proto="$1" label="$2" user days
  section_title "Tambah Akun $label"
  read -rp "  Username: " user
  read -rp "  Masa aktif (hari) [30]: " days
  days=${days:-30}
  python3 "$MANAGE" "add-$proto" "$user" "$days" || true
}

trial_flow() {
  local proto user pass
  section_title "Trial 1 Hari"
  read -rp "  Protokol (vless/vmess/trojan/ss/ssh): " proto
  read -rp "  Username trial (kosongkan = acak): " user
  user=${user:-trial$RANDOM}
  case "$proto" in
    vless|vmess|trojan|ss) python3 "$MANAGE" "add-$proto" "$user" 1 || true ;;
    ssh)
      read -rp "  Password trial (kosongkan = acak): " pass
      python3 "$MANAGE" add-ssh "$user" 1 "$pass" || true
      ;;
    *) echo -e "${red}Protokol tidak dikenal.${reset}" ;;
  esac
}

package_flow() {
  local user days proto pass
  section_title "Paket Komplit (semua protokol, 1 username)"
  read -rp "  Username: " user
  read -rp "  Password SSH (kosongkan = acak): " pass
  read -rp "  Masa aktif (hari) [30]: " days
  days=${days:-30}
  for proto in vless vmess trojan ss ssh; do
    if [[ "$proto" == "ssh" ]]; then
      python3 "$MANAGE" add-ssh "$user" "$days" "$pass" || true
    else
      python3 "$MANAGE" "add-$proto" "$user" "$days" || true
    fi
    echo ""
  done
}

speedtest_flow() {
  local down up connect_ms
  section_title "Speed Test Server"
  echo "  Menguji ke Cloudflare (10 MB download + 10 MB upload)..."
  echo ""
  down=$(curl -s -o /dev/null -w '%{speed_download}' --max-time 60 "https://speed.cloudflare.com/__down?bytes=10000000" 2>/dev/null || true)
  up=$(head -c 10000000 /dev/zero | curl -s -o /dev/null -w '%{speed_upload}' --max-time 60 --data-binary @- "https://speed.cloudflare.com/__up" 2>/dev/null || true)
  connect_ms=$(curl -s -o /dev/null -w '%{time_connect}' --max-time 15 "https://speed.cloudflare.com/" 2>/dev/null || true)
  if [[ -z $down || -z $up || "$down" == "0" ]]; then
    echo -e "  ${red}Speed test gagal - server referensi tidak terjangkau.${reset}"
    return 0
  fi
  printf "  🌐 ${cyan}DOWNLOAD${reset} : ${green}%s Mbps${reset}\n" "$(awk -v b="$down" 'BEGIN{printf "%.2f", b/125000}')"
  printf "  📡 ${cyan}UPLOAD  ${reset} : ${green}%s Mbps${reset}\n" "$(awk -v b="$up" 'BEGIN{printf "%.2f", b/125000}')"
  if [[ -n $connect_ms ]]; then
    printf "  🕒 ${cyan}CONNECT ${reset} : %s ms (ke Cloudflare)\n" "$(awk -v t="$connect_ms" 'BEGIN{printf "%.1f", t*1000}')"
  fi
  echo ""
  echo "  🇸🇬 Server Singapura (Tencent) — hasil bisa berubah sesuai kepadatan jaringan."
}

# Daftar akun bernomor, dipakai menu Detail & Perpanjang supaya username tidak
# perlu diketik manual. Sukses: PICK_PROTO + PICK_USER terisi, return 0.
# Batal / belum ada akun / EOF: return 1.
pick_account() {
  local title="$1" data count choice idx
  data=$(python3 "$MANAGE" list --json 2>/dev/null || true)
  count=$(printf '%s' "$data" | python3 -c "import json,sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)" 2>/dev/null || echo 0)

  section_title "$title"
  if [[ -z $count || $count == "0" ]]; then
    echo -e "  ${yellow}Belum ada akun sama sekali.${reset}"
    return 1
  fi

  printf '%s' "$data" | python3 -c "
import json, sys
from datetime import datetime
for i, it in enumerate(json.load(sys.stdin), 1):
    exp = datetime.fromtimestamp(it['expiresAt'] / 1000).strftime('%Y-%m-%d') if it.get('expiresAt') else '-'
    st = 'AKTIF' if it['active'] else 'EXPIRED'
    print(f\"  [{i}] {it['proto'].upper():<8} {it['user']:<20} s.d. {exp}  [{st}]\")"
  echo "  [0] Batal"
  echo ""

  while true; do
    read -rp "  ❯ Nomor akun: " choice || return 1
    if [[ -z $choice || $choice == "0" ]]; then
      echo "  Dibatalkan."
      return 1
    fi
    if [[ $choice =~ ^[0-9]+$ ]] && (( 10#$choice >= 1 && 10#$choice <= count )); then
      idx=$((10#$choice - 1))
      PICK_PROTO=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1])]['proto'])" "$idx")
      PICK_USER=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1])]['user'])" "$idx")
      return 0
    fi
    echo -e "  ${red}Nomor tidak valid. Pilih 1-$count, atau 0 untuk batal.${reset}"
  done
}

detail_flow() {
  pick_account "Detail Akun" || return 0
  echo ""
  python3 "$MANAGE" show "$PICK_PROTO" "$PICK_USER" || true
}

renew_flow() {
  local days
  pick_account "Perpanjang Akun" || return 0
  echo ""
  read -rp "  Tambah hari [30]: " days
  days=${days:-30}
  if ! [[ $days =~ ^[0-9]+$ ]] || (( 10#$days < 1 )); then
    echo -e "  ${red}Jumlah hari harus angka lebih dari 0.${reset}"
    return 0
  fi
  python3 "$MANAGE" renew "$PICK_PROTO" "$PICK_USER" "$((10#$days))" || true
}

delete_flow() {
  local data count choice confirm proto user label
  section_title "Hapus Akun"
  data=$(python3 "$MANAGE" list --json 2>/dev/null || true)
  count=$(printf '%s' "$data" | python3 -c "import json,sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)" 2>/dev/null || echo 0)

  if [[ -z $count || $count == "0" ]]; then
    echo -e "  ${yellow}Belum ada akun sama sekali.${reset}"
    return 0
  fi

  echo "  Pilih akun yang akan dihapus:"
  echo ""
  printf '%s' "$data" | python3 -c "
import json, sys
from datetime import datetime
items = json.load(sys.stdin)
for i, it in enumerate(items, 1):
    exp = datetime.fromtimestamp(it['expiresAt'] / 1000).strftime('%Y-%m-%d') if it.get('expiresAt') else '-'
    st = 'AKTIF' if it['active'] else 'EXPIRED'
    print(f\"  [{i}] {it['proto'].upper():<8} {it['user']:<20} s.d. {exp}  [{st}]\")"
  echo "  [0] Batal"
  echo "  Bisa beberapa nomor sekaligus: 1,2,4 atau rentang 1-4"
  echo ""
  read -rp "  ❯ Nomor akun: " choice

  if [[ -z $choice ]] || [[ $choice == "0" ]]; then
    echo "  Dibatalkan."
    return 0
  fi

  # Parser pilihan ganda: token dipisah koma/spasi, rentang a-b didukung,
  # satu token tidak valid = semua batal (tidak ada hapus setengah).
  selected=$(printf '%s' "$data" | python3 -c "
import json, sys
items = json.load(sys.stdin)
raw = sys.argv[1]
maxn = len(items)
picked = []
try:
    for part in raw.replace(',', ' ').split():
        if '-' in part and not part.startswith('-'):
            a, b = part.split('-', 1)
            if not (a.isdigit() and b.isdigit()):
                sys.exit(2)
            lo, hi = min(int(a), int(b)), max(int(a), int(b))
            if lo < 1 or hi > maxn:
                sys.exit(2)
            picked.extend(range(lo, hi + 1))
        elif part.isdigit():
            n = int(part)
            if n < 1 or n > maxn:
                sys.exit(2)
            picked.append(n)
        else:
            sys.exit(2)
except SystemExit:
    raise
except Exception:
    sys.exit(2)
seen = []
for n in picked:
    if n not in seen:
        seen.append(n)
print(' '.join(map(str, seen)))" "$choice" 2>/dev/null) || selected=""

  if [[ -z $selected ]]; then
    echo -e "  ${red}Nomor tidak valid. Gunakan format: 3 / 1,2,4 / 1-4${reset}"
    return 0
  fi

  echo ""
  echo "  Akun terpilih:"
  for n in $selected; do
    proto=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1]) - 1]['proto'])" "$n")
    user=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1]) - 1]['user'])" "$n")
    echo "    - ${proto^^} $user"
  done

  local sel_arr=($selected)
  echo ""
  read -rp "  Hapus ${#sel_arr[@]} akun di atas? [y/N]: " confirm
  case "$confirm" in
    y|Y)
      for n in $selected; do
        proto=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1]) - 1]['proto'])" "$n")
        user=$(printf '%s' "$data" | python3 -c "import json,sys; print(json.load(sys.stdin)[int(sys.argv[1]) - 1]['user'])" "$n")
        python3 "$MANAGE" del "$proto" "$user" || true
      done
      ;;
    *)
      echo "  Dibatalkan - akun tidak dihapus."
      ;;
  esac
}

info_flow() {
  section_title "Info Port & Status"
  echo -e "${yellow}Port yang listen:${reset}"
  ss -tlnp 2>/dev/null | grep -E ':(8443|8444|8445|8388|7100|7200|7300|109|143|447|777|8446|8880|2082|22)\b' | awk '{print "  ", $4}' | head -12
  ss -ulnp 2>/dev/null | grep -E ':8388\b' | awk '{print "  UDP", $4}' | head -4
  echo ""
  echo -e "${yellow}Sertifikat TLS:${reset}"
  certbot certificates -d "$DOMAIN" 2>/dev/null | grep -E 'Certificate Name:|Expiry Date:' | head -4
  if command -v vnstat >/dev/null 2>&1; then
    echo ""
    echo -e "${yellow}Bandwidth (vnstat):${reset}"
    vnstat -d 2>/dev/null | tail -8
  fi
  echo ""
  systemctl status xray --no-pager -l 2>&1 | head -8
}

opt() {
  if [[ "$1" == "0" ]]; then
    printf "  ${cyan}│${reset}  ${red}[%2s]${reset}  %s\n" "$1" "$2"
  else
    printf "  ${cyan}│${reset}  ${yellow}[%2s]${reset}  %s\n" "$1" "$2"
  fi
}

opt_group() {
  printf "  ${cyan}│${reset}  ${yellow}── %s ──────────────────────────────────${reset}\n" "$1"
}

print_menu() {
    echo -e "${cyan}╭─ MENU UTAMA $(printf '─%.0s' $(seq 1 44))╮${reset}"
    opt_group "AKUN BARU"
    opt 1 "Tambah VLESS"
    opt 2 "Tambah VMess"
    opt 3 "Tambah Trojan"
    opt 4 "Tambah Shadowsocks"
    opt 5 "Tambah SSH"
    opt_group "INSTAN"
    opt 6 "Trial 1 hari"
    opt 7 "Paket Komplit (semua protokol)"
    opt_group "KELOLA AKUN"
    opt 8 "List semua akun"
    opt 9 "Detail akun"
    opt 10 "Hapus akun"
    opt 11 "Perpanjang akun"
    opt_group "SISTEM"
    opt 12 "Restart Xray"
    opt 13 "Info port & status"
    opt 14 "Backup config VPN"
    opt 15 "Monitoring akun & bandwidth"
    opt 16 "Speed test server"
    opt 0 "Keluar"
    echo -e "${cyan}╰$(printf '─%.0s' $(seq 1 58))╯${reset}"
}

menu_loop() {
  local choice prompt old_tty ch
  prompt=$(printf '\e[38;5;226m  ❯ Pilih menu: \e[0m')
  while true; do
    header
    print_menu
    printf "  🕒 ${cyan}%s${reset}\n" "$(tgl_sekarang)"
    printf "  📊 Hari ini: %s\n" "$(bw_hari_ini)"
    choice=""
    if [[ -t 0 ]]; then
      # Jam hidup tanpa kedip: baca per karakter (raw), buffer dikelola sendiri,
      # baris jam di atas prompt diperbarui in-place tiap 1 detik.
      old_tty=$(stty -g 2>/dev/null || true)
      trap 'stty "$old_tty" 2>/dev/null || true; exit 130' INT
      stty -icanon -echo 2>/dev/null || true
      printf '%b' "$prompt"
      while true; do
        if ! IFS= read -r -n1 -t 1 ch; then
          printf '\033[2A\r\033[2K  🕒 %b%b\033[1B\r\033[2K  📊 Hari ini: %s\033[1B\r\033[2K%b%s' "${cyan}" "$(tgl_sekarang)${reset}" "$(bw_hari_ini)" "$prompt" "$choice"
          continue
        fi
        case "$ch" in
          $'\n'|$'\r') printf '\n'; break ;;
          $'\x7f'|$'\b')
            if [[ -n $choice ]]; then choice=${choice%?}; printf '\b \b'; fi
            ;;
          $'\x03') stty "$old_tty" 2>/dev/null || true; trap - INT; return 0 ;;
          # read sukses dengan string kosong = Enter (newline adalah delimiter
          # dan tidak masuk variabel) — submit pilihan saat ini.
          '') printf '\n'; break ;;
          *) choice+="$ch"; printf '%s' "$ch" ;;
        esac
      done
      stty "$old_tty" 2>/dev/null || true
      trap - INT
    else
      # Input bukan terminal (pipe/test): perilaku lama, tanpa ticking.
      printf '%b' "$prompt"
      IFS= read -r choice || break
    fi
    case "$choice" in
      1) add_flow vless "VLESS" ;;
      2) add_flow vmess "VMess" ;;
      3) add_flow trojan "Trojan" ;;
      4) add_flow ss "Shadowsocks" ;;
      5)
        section_title "Tambah Akun SSH"
        read -rp "  Username SSH: " user
        read -rp "  Password (kosongkan = acak): " pass
        read -rp "  Masa aktif (hari) [30]: " days
        days=${days:-30}
        python3 "$MANAGE" add-ssh "$user" "$days" "$pass" || true
        ;;
      6) trial_flow ;;
      7) package_flow ;;
      8) section_title "List Semua Akun"; python3 "$MANAGE" list ;;
      9) detail_flow ;;
      10) delete_flow ;;
      11) renew_flow ;;
      12)
        systemctl restart xray && echo -e "${green}✓ Xray berhasil direstart.${reset}"
        ;;
      13) info_flow ;;
      14) section_title "Backup Config VPN"; python3 "$MANAGE" backup || true ;;
      15) section_title "Monitoring Akun & Bandwidth"; python3 "$MANAGE" monitor --watch || true ;;
      16) speedtest_flow ;;
      0) break ;;
      *) echo -e "${red}  Pilihan tidak dikenal.${reset}" ;;
    esac
    pause
  done
  echo ""
  echo -e "${green}Terima kasih sudah menggunakan GarudaStore VPN Manager.${reset}"
}

menu_loop
