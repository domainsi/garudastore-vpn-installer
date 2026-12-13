# GarudaStore VPN Installer

Auto installer **SSH + VLESS + VMess + Trojan + Shadowsocks** dengan panel menu terminal,
situs monitoring realtime, dan pembuatan akun otomatis — dibangun dari binary resmi
[Xray-core](https://github.com/XTLS/Xray-core/releases). Tanpa backdoor, tanpa token pihak ketiga.

> Lisensi per server (1 lisensi = 1 IP VPS). Harga & pembelian: WhatsApp **+62 877-1105-4229**.
> Migrasi IP 1× gratis — hubungi admin dengan key lama kamu.

## Fitur

- **Panel terminal `menu`** — tambah/list/detail/hapus/perpanjang akun, restart, backup, speed test, dan **monitoring live** (akun online + IP terhubung + traffic per akun + bandwidth server)
- **Transport Xray lengkap** — WebSocket, XHTTP, gRPC untuk VLESS/VMess/Trojan
- **SSH semua jalur** — OpenSSH, Dropbear, SSH-over-TLS (stunnel), SSH WebSocket, payload HTTP CONNECT untuk HTTP Injector/Custom, SSH banner khas toko
- **UDPGW game** — badvpn di port 7100/7200/7300 untuk UDP Custom
- **Sertifikat TLS otomatis** dari Let's Encrypt untuk domain kamu
- **Alert service** — cron pemeriksa kesehatan service (notifikasi Telegram opsional via webhook di config)

## Syarat

| Kebutuhan | Minimum |
|---|---|
| OS | Ubuntu 22.04/24.04 atau Debian 12 (fresh install disarankan) |
| RAM | 1 GB |
| Arsitektur | x86_64 |
| Domain | A record subdomain VPN kamu sudah pointing ke IP VPS ini |
| Akses | root |

## Install

1. Pastikan DNS domain VPN kamu (mis. `vpn.contohnya.id`) sudah `A` ke IP VPS ini.
2. Unduh paket installer GarudaStore VPN terbaru (GitHub Releases), unzip, masuk foldernya.
3. Jalankan:

```bash
sudo bash install.sh
```

4. Masukkan **lisensi** (1 baris dari admin, terikat IP VPS ini) dan **domain VPN** kamu saat diminta.
5. Setelah selesai, ketik **`menu`** di terminal untuk mengelola akun.

> ⚠️ Installer membuat keypair SSH root di `/root/.ssh/id_ed25519` dan menonaktifkan
> login root via password (hanya kunci). **Simpan file private key itu baik-baik** —
> itu jalan masuk admin kamu. Lisensi juga tersimpan di `/etc/garuda-vpn/license.key`.

Tanpa interaksi (otomasi):

```bash
GARUDA_LICENSE_KEY="<lisensi-kamu>" GARUDA_DOMAIN="vpn.contohnya.id" sudo -E bash install.sh --yes
```

## Port yang dipakai

| Layanan | Port |
|---|---|
| VLESS/VMess/Trojan WS+TLS (Apache 443) | 443 |
| VLESS/VMess/Trojan WS plain (Apache 80) | 80 |
| SSH WebSocket (TLS) | 443 (`/ssh`) |
| XHTTP (Apache 443) | 443 (`/x-vless`, `/x-vmess`, `/x-trojan`) |
| gRPC direct TLS | 9443 / 9444 / 9445 |
| WS direct lama | 8443 / 8444 / 8445 |
| Shadowsocks | 8388 |
| SSH | 22 (OpenSSH), 109/143 (Dropbear), 447 (Dropbear+TLS), 777/8446 (SSH+TLS) |
| HTTP CONNECT proxy payload | 8880 |
| UDPGW game | 7100 / 7200 / 7300 |
| SSH WebSocket direct | 2082 |

## Lisensi

- 1 lisensi berlaku untuk **1 IP VPS**. Key diverifikasi offline (tanda tangan digital) saat install — tidak butuh koneksi ke server lisensi.
- Pindah server/IP: hubungi admin untuk penerbitan ulang (migrasi pertama gratis).
- Dilarang membagikan key atau menyebarluaskan file installer.

## Troubleshooting singkat

- **Sertifikat gagal terbit**: pastikan DNS A record domain sudah ke IP server ini dan port 80 bebas dari firewall/provider.
- **Port sudah dipakai**: installer berhenti dengan pesan port yang konflik — bebaskan dulu prosesnya.
- **Tidak bisa login root**: gunakan key `/root/.ssh/id_ed25519` dari server (salin lewat console provider), atau user `ubuntu` + sudo.

## Dukungan

WhatsApp admin: **+62 877-1105-4229** — sertakan IP server dan error yang tampil di terminal.

> Gunakan untuk keperluan pribadi/pembelajaran dan patuhi hukum setempat.
