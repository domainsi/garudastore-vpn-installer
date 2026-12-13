# Add-on Bot Bridge (opsional)

Modul ini adalah **jembatan satu arah** antara bot WhatsApp toko (proses
terpisah, dijual terpisah) dan panel CLI ini: bot menulis file request JSON
ke folder `vpn-requests/`, daemon `vpn-bridge.py` menjalankannya lewat
`manage.py`, lalu menulis file hasil ke `vpn-requests/results/` untuk
dikirim bot ke chat pembeli.

Paket installer utama **tidak** mengaktifkannya secara default. Add-on ini
hanya relevan bila kamu juga menjalankan bot toko berbasis file yang sama
(mis. di volume Pterodactyl) dan mengerti format antreannya:

- Request: `req-<KODE_ORDER>-<id_produk>.json` berisi
  `{code, protocol, days, qty, usernameBase, password? (SSH saja)}`
- Hasil: file bernama sama di `results/` berisi `{code, ok, output}`
- Request selesai dipindah bridge ke `processed/`

Aktifkan dengan `GARUDA_BOT_BRIDGE=1` saat install dan set
`GARUDA_BRIDGE_DIR` di `/etc/garuda-vpn/config.env` ke folder antrean bot kamu.
