# Rust WebSocket Gateway (`ws-gateway`) — Zero-Downtime Migration & Rollback Guide

Service `apps/ws-gateway` menggantikan beban koneksi WebSocket (`/ws/chat` dan `/ws/calls`) dari NestJS ke Rust (`tokio` + `axum` + `redis` + `sqlx`) secara **100% kompatibel dengan aplikasi mobile yang sudah rilis** dan **tanpa mengubah kode NestJS yang sedang berjalan**.

---

## 1. Arsitektur & Kompatibilitas

| Aspek | Detail |
|---|---|
| Endpoint yang ditangani | `/ws/chat` (dan `/chat`), `/ws/calls` (dan `/calls`), `/health` |
| Autentikasi | Header `Authorization: Bearer <jwt>` + fallback `?token=<jwt>`, HS256 `JWT_SECRET`, cache Redis `auth:ok:{userId}:{deviceId}`, verifikasi sesi PostgreSQL |
| Chat Server → Client | Multiplexed single Redis Pub/Sub (`user:{userId}`), presence `user:{userId}:online` (TTL 120s, refresh throttle 30s) |
| Chat Client → Server | `ping` → `PONG` (langsung di Rust), `typing` → publish Redis (langsung di Rust), `send_message` & `recall_message` → forward HTTP internal ke `http://api:3000` |
| Calls Signaling | Subscribe `call:user:{userId}`, `call:{callId}` (dari NestJS REST `CallsService`), serta `ws:call:room:{callId}` & `ws:call:user:{userId}` (siap multi-replica!) |
| Memori & Limit | Max `256 KB`/frame, max `8` socket/user (evict tertua dengan close code `4008`), heartbeat 30 detik, bounded channel per socket (`256` pesan) |

---

## 2. Langkah Deploy Bertahap Tanpa Ganggu Layanan Running

### Langkah 1 — Build & Nyalakan `ws-gateway` berdampingan dengan `api`
Pada tahap ini trafik produksi **belum dialihkan**, sehingga tidak memengaruhi user sama sekali:
```bash
docker compose build ws-gateway
docker compose up -d ws-gateway
```
Verifikasi status sehat dari internal container:
```bash
docker compose exec ws-gateway curl -s http://127.0.0.1:3005/health
```
Pastikan respons menunjukkan `"status": "ok"`, `"database": "up"`, `"redis": "up"`, dan `"redisPubSub": "up"`.

---

### Langkah 2 — Alihkan Routing `/ws/*` di Reverse Proxy (Mobile Tidak Perlu Update)

#### Opsi A: Coolify UI (Paling Mudah)
Di Coolify Dashboard → Docker Compose Resource `laju`:
1. Biarkan kolom **Domains** untuk `api` tetap:
   `https://api.laju.chat:3000`
2. Isi kolom **Domains** untuk service `ws-gateway` menjadi:
   `https://api.laju.chat/ws:3005`
   *(Catatan: `ws-gateway` menerima baik `/ws/chat` maupun `/chat` serta `/ws/calls` maupun `/calls`, sehingga tetap bekerja walaupun Traefik/Coolify melakukan StripPrefix `/ws` atau meneruskannya utuh).*
3. Klik **Deploy / Apply**.

#### Opsi B: Nginx (jika menggunakan Nginx di depan Docker)
Tambahkan blok `location` berikut di server block `api.laju.chat` (sebelum `location /`):
```nginx
location ~ ^/ws/(chat|calls)$ {
    proxy_pass http://ws-gateway:3005;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
}
```

#### Opsi C: Rollout Bertahap (`/ws/chat` dulu, baru `/ws/calls`)
Jika ingin menguji `/ws/chat` terlebih dahulu di produksi:
- Di Coolify UI, set Domains `ws-gateway` ke `https://api.laju.chat/ws/chat:3005` (atau di Nginx gunakan `location = /ws/chat`).
- Setelah stabil, perluas menjadi `https://api.laju.chat/ws:3005`.

---

## 3. Verifikasi Pasca-Cutover

Cek metrik realtime di container `ws-gateway`:
```bash
docker compose exec ws-gateway curl -s http://127.0.0.1:3005/health
```
Perhatikan field:
- `metrics.chatConnections` dan `metrics.callConnections` naik sesuai user aktif.
- `activeRedisChannels` sinkron dengan jumlah user online + room panggilan aktif.
- Penggunaan RAM kontainer:
```bash
docker stats --no-stream $(docker compose ps -q api ws-gateway)
```

---

## 4. Instant Rollback (< 5 Detik)

Karena kode `ChatGateway` dan `CallSignalingGateway` di NestJS (`apps/api`) **tidak diubah atau dihapus**:
1. Di Coolify UI: kosongkan kolom **Domains** pada service `ws-gateway` lalu klik **Apply** (atau hapus blok `location /ws/` di Nginx dan reload).
2. Semua koneksi WebSocket mobile akan otomatis reconnect kembali ke NestJS (`api:3000`) dalam 2–4 detik.
