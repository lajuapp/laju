# LAJU Mobile v1.0.18 (Build 20) — Release Notes

## Ringkasan Rilis (Bahasa Indonesia — Play Store / App Store / Backoffice)

- **Transisi Halaman Jauh Lebih Mulus & Instan:** Menggunakan animasi geser ringan berbasis GPU di Android & iOS sehingga perpindahan antar halaman dan tab terasa cepat, halus, dan tanpa patah-patah.
- **Aplikasi Lebih Ringan & Hemat GPU:** Menghapus efek blur berat real-time di AppBar, dock navigasi, dan kolom input chat sambil mempertahankan tampilan kaca modern yang bersih.
- **Buka Obrolan & Grup Tanpa Loncat/Lag:** Daftar pesan kini langsung tampil dari pesan terbaru secara instan dan sinkronisasi data berjalan rapi setelah transisi selesai.
- **Scroll & Ketik Lebih Responsif:** Mengoptimalkan penyaringan daftar obrolan, caching gambar/media, serta mencegah render ulang layar penuh saat keyboard muncul atau ditutup.

---

## Release Summary (English — Play Store / App Store)

- **Butter-Smooth Page & Tab Transitions:** Upgraded to lightweight GPU-composited slide transitions on Android & iOS plus smooth glide switching across Home tabs.
- **Lighter Rendering & Lower GPU Load:** Replaced expensive per-frame backdrop blurs across AppBars, bottom navigation dock, and chat input bars with sleek low-overhead translucent surfaces.
- **Instant Chat Opening Without Jumps:** Switched 1-on-1 and group chat lists to bottom-anchored (`reverse: true`) rendering and deferred heavy SQLite/API sync until route transitions complete.
- **Snappier Scrolling & Typing:** Eliminated repeated per-item list filtering/sorting on Home, memoized media cache lookups off the UI hot path, and prevented full-app rebuilds when toggling the keyboard.

---

## Technical Changelog (v1.0.18+20)

- Added `LajuSlidePageTransitionsBuilder` and `runAfterRouteTransition()` in `lib/core/theme/laju_page_transitions.dart` and registered `pageTransitionsTheme` in `AppTheme` (Android/desktop slide parallax, iOS/macOS `CupertinoPageTransitionsBuilder`).
- Removed per-frame `BackdropFilter` passes from `LajuGlassAppBar`, `ChatInputBar`, `HomeScreen` floating dock, `SecurityScreen` sheet, and `KeyVerificationScreen` header; simplified `LajuGlassCard` to a single `ClipRRect` and lighter shadow.
- Refactored `HomeScreen` to compute `_filteredConversations` / `_filteredCallLogs` once per build, lazily mount tabs with `TickerMode` gating and a 160ms glide transition, and avoid redundant call-log reloads when popping back from chats.
- Converted `ChatScreen` and `GroupChatScreen` message lists to `reverse: true` (removing triple `jumpTo` delays) and deferred SQLite/HTTP/notification/group-plan syncs until after route transition completes (same for `UserProfileScreen`).
- Updated `FloatingCallOverlay`, `AppLockGate`, and `AppUpdateGate` to use `MediaQuery.sizeOf`/`paddingOf` and static `ListenableBuilder.child` to prevent full-Navigator rebuilds during keyboard animation or call/notification updates.
- Added bounded in-memory URL→File memoization in `LajuMediaCacheManager`, lazy `AnimationController`/`FadeTransition` allocation in `LajuCachedImage`, and static `DateFormat` formatters in `ChatBubble`, `ConversationTile`, and `HomeScreen`.
- Added unit/widget tests in `test/page_transitions_and_perf_test.dart`.
