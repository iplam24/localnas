# localnas

**UpAnh** — Hệ thống cloud lưu trữ & sao lưu ảnh/video cá nhân chạy nhẹ trên **IIS (ASP.NET Core 10 + SQLite WAL)** kết hợp **Tailscale VPN** và ứng dụng **Android (Flutter)**.

## Cấu trúc dự án
- `server/` — Backend Minimal API (.NET 10, In-Process IIS, chunked upload 8MB + resume, chống trùng SHA-256, thumbnail WebP, Web Gallery & Admin QR).
- `mobile/` — App Android Flutter (Thư viện Cloud, Trình xem ảnh/video, Dọn ảnh kiểu Tinder cho ĐT/PC/Cả 2, Giải phóng dung lượng, Đồng bộ ngầm WorkManager).
- `deploy/` — Script deploy tự động lên IIS (`deploy-iis.ps1`) và hướng dẫn cài đặt chi tiết ([deploy/README.md](deploy/README.md)).
