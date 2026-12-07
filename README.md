# localnas — UpAnh Personal Cloud & Mobile NAS

**UpAnh (`localnas`)** là hệ thống đám mây lưu trữ ảnh, video và mọi loại tệp tin cá nhân chạy trực tiếp trên máy tính Windows của bạn bằng **IIS (ASP.NET Core 10 In-Process + SQLite WAL)**, kết nối an toàn từ xa qua **Tailscale VPN** và đồng bộ tự động bằng **App Android (Flutter)**.

Thiết kế tập trung vào 3 tiêu chí: **siêu nhẹ RAM (~40–85MB lúc chạy, tự sleep ~0MB RAM khi rảnh)**, **an toàn dữ liệu kiểu Files-First (không khóa chết vào định dạng riêng)**, và **chạy ổn định lifetime 24/7 trên IIS**.

---

## 1. Kiến trúc tổng thể

```text
+-----------------------------------+        Tailscale VPN         +----------------------------------------+
|       Android App (Flutter)       |  (http://100.x.y.z:9800)     |   Windows PC — IIS (In-Process .NET)   |
|-----------------------------------|  =========================>  |----------------------------------------|
| • Thư viện Cloud + Trình xem      |  • Không qua server trung    | • 1 process w3wp.exe (~40–85MB RAM)    |
| • Dọn ảnh Tinder 60fps (ĐT/PC/Cả2)|    gian / không giới hạn     | • Workstation GC + Idle Timeout sleep  |
| • Tự đồng bộ nền (WorkManager)    |    dung lượng video 4K       | • Stream chunk 8MB thẳng ra ổ cứng     |
| • Đẩy bất kỳ file nào (PDF/ZIP..) |                              | • SQLite WAL + Hàng đợi WebP thumbnail |
| • Giải phóng dung lượng máy       |                              | • Web Gallery + Admin QR tự nhận IP    |
+-----------------------------------+                              +-------------------+--------------------+
                                                                                       |
                                                                                       v
                                                                   +----------------------------------------+
                                                                   |     Ổ cứng gắn cố định (Vault Path)    |
                                                                   |----------------------------------------|
                                                                   |  .upanh-vault   (chốt an toàn ổ cứng)  |
                                                                   |  originals/YYYY/MM/...  (ảnh & video)  |
                                                                   |  files/YYYY/MM/...      (mọi file khác)|
                                                                   |  thumbs/YYYY/MM/...     (WebP 400px)   |
                                                                   |  staging/               (file tạm)     |
                                                                   |  db/upanh.db            (SQLite WAL)   |
                                                                   +----------------------------------------+
```

---

## 2. Tính năng nổi bật

### Backend (ASP.NET Core 10 + SQLite WAL)
- **Siêu nhẹ cho máy chạy 24/7**: Chạy **In-Process** trong IIS (`w3wp.exe`), bật Workstation GC (`ServerGarbageCollection = false`). Có thể bật `Idle Time-out` (vd 20 phút) để IIS tự giải phóng RAM về ~0MB khi không ai truy cập và tự thức dậy trong < 1 giây khi có request.
- **Chốt bảo vệ ổ cứng (Storage Guard)**: Yêu cầu phải có file `.upanh-vault` ở thư mục gốc Vault. Nếu ổ cứng bị rút hoặc chưa kịp nhận khi khởi động lại, API trả `503 Storage Offline` chứ tuyệt đối không ghi nhầm làm đầy ổ `C:\`.
- **Chống trùng 100% theo SHA-256**: App kiểm tra danh sách hash theo lô (`POST /api/sync/check`) trước khi đẩy — cài lại app hay đổi thư mục cũng không bao giờ bị upload trùng.
- **Chunked Upload 8MB + Resume**: Video 4K vài GB hoặc file nặng được cắt từng mảnh 8MB stream thẳng ra đĩa (buffer 64KB, RAM phẳng lỳ). Mất Wi-Fi giữa chừng sẽ nối tiếp đúng byte đang dở.
- **Hỗ trợ mọi loại file**: Ảnh, Video, PDF, ZIP, RAR, 7Z, Word, Excel, PowerPoint, APK, MP3, TXT, ISO...
- **Thùng rác an toàn + Yêu thích + Kỷ niệm**: Xóa mềm vào Thùng rác (`deleted_at`), khôi phục hoặc dọn sạch vĩnh viễn giải phóng ổ cứng; đánh dấu Yêu thích; dải ảnh *"Ngày này năm xưa / Khoảnh khắc nổi bật"*.
- **Tự động nhận diện IP Tailscale cho mã QR**: Backend tự quét card mạng Tailscale (`100.64.0.0/10`) và LAN qua `GET /api/admin/network-info`; nếu tạo QR từ `localhost`, server tự đổi sang IP Tailscale của máy tính.

### Web Gallery, Drive Thư mục & Chia sẻ công khai (`http://localhost:9800`)
- Giao diện hiện đại chuẩn Personal Cloud & Drive (có **Dark / Light mode**, thanh Sidebar điều hướng, chỉnh kích thước lưới `S / M / L`, kéo-thả upload toàn trang với SHA-256 pure-JS fallback qua `http://100.x.y.z`).
- **Tích chọn nhiều mục + Thanh thao tác nổi**: chọn hàng loạt hoặc chọn cả ngày để **Chia sẻ link**, **Thêm vào thư mục Drive**, **Yêu thích**, **Tải về ZIP**, hoặc **Xóa / Khôi phục**.
- **Thư mục Drive (`Thư mục (Drive)`)**: tạo thư mục lồng nhiều cấp với màu nhãn tùy chọn, xem ảnh bìa ghép 2x2 tự động, upload/kéo-thả thẳng vào thư mục đang mở, tải toàn bộ thư mục thành `.zip`.
- **Chia sẻ công khai gửi người khác (`/s/{token}`)**:
  - Hỗ trợ chia sẻ **1 ảnh/file**, **nhiều mục đã chọn (bộ sưu tập)** hoặc **cả thư mục Drive** (người nhận duyệt được các thư mục con).
  - Tùy chọn **đặt mật khẩu**, **thời hạn tự hủy** (`24 giờ` / `7 ngày` / `30 ngày` / vĩnh viễn), **bật/tắt quyền tải xuống**, **tải toàn bộ `.zip`**, chip chọn nhanh link Tailscale / LAN và **mã QR mở nhanh**.
  - Trang **Đã chia sẻ** thống kê lượt xem, lượt tải, bật/tắt nhanh hoặc thu hồi link bất kỳ lúc nào.
  - **Chia sẻ Public Internet 1 chạm (không cần Tailscale)**: bật **Cloudflare Quick Tunnel** (`https://*.trycloudflare.com`) trực tiếp từ Web hoặc Mobile để gửi link cho bất kỳ ai qua Zalo/Messenger/4G. Server tự chặn trang Quản trị (`403`) từ Internet và chỉ cho phép truy cập đúng trang chia sẻ `/s/...`.
- Tab **Quản trị & Ổ cứng**: Multi-Drive Pool (tự tràn khi đầy ổ), theo dõi dung lượng & RAM, QR ghép nối Tailscale, token thiết bị, tạo lại thumbnail, đổi mật khẩu.

### App Android (`UpAnh v2.0 VIP`)
- **Tab Thư viện (Realtime & Drive & Chia sẻ)**: Duyệt ảnh/video/file đang nằm trên ổ cứng PC theo ngày; **mỗi khi đồng bộ xong 1 ảnh, ảnh mới tự nhảy lên đầu Thư viện ngay lập tức** không cần kéo tải lại; mở nhanh **Thư mục Drive** & **Link đã chia sẻ** ngay trên thanh tiêu đề; **nhấn giữ hoặc bấm `Chọn`** để tích chọn hàng loạt rồi **Tạo link chia sẻ (`/s/{token}`)** (có mật khẩu, thời hạn, QR code, gửi thẳng qua Zalo/Messenger) hoặc **Thêm vào thư mục Drive**; **Trình xem toàn màn hình mượt mà**: chụm 2 ngón phóng to (`1x–5x`), **chạm đúp để zoom phóng đại**, vuốt trái/phải đổi ảnh mượt (tự khóa vuốt chuyển trang khi đang zoom) và **vuốt xuống để đóng**.
- **Tab Dọn ảnh (Tinder-style 60fps — Load tức thì)**:
  - Mở siêu nhanh nhờ nạp lô đầu 8 ảnh và **stream ngầm liên tục**, giải mã ảnh 2 pha (*micro-thumb tức thì -> ảnh nét 720px*). Hỗ trợ chạm vào thẻ để **mở zoom chi tiết**.
  - Hỗ trợ 3 chế độ: **`Trên máy`**, **`Ổ cứng PC`**, hoặc **`Cả 2 nơi`**.
  - **Vuốt phải**: Giữ lại • **Vuốt trái**: Đưa vào hàng chờ xóa • **Vuốt lên**: Đẩy ngay lên ổ cứng PC (cộng số lượng realtime lên Đồng bộ) • **Hoàn tác (↩️)** bay ngược thẻ về.
- **Tab Đồng bộ (Thống kê Realtime)**: Dashboard dung lượng ổ cứng PC, **bộ đếm Ảnh / Video / File & dung lượng cộng `+1` trực tiếp theo thời gian thực ngay khi đẩy xong từng tệp**, nút **Đồng bộ ảnh & video ngay**, nút **Tải lên file bất kỳ**, và công cụ **Giải phóng dung lượng điện thoại** (stream kết quả theo lô ngay lập tức).
- **Tab Album**: Hiển thị danh sách album tức thì, nạp ảnh bìa và số lượng lười (lazy-load) theo vùng nhìn.
- **Tab Cài đặt**: Quét QR từ PC, kiểm tra kết nối, cấu hình **Tự động đồng bộ ngầm** (`WorkManager`: chỉ Wi-Fi, chỉ khi sạc, chu kỳ 15p / 30p / 1h / 6h) và nút tắt tối ưu pin cho Xiaomi/Samsung/Oppo.

---

## 3. Cấu trúc thư mục mã nguồn

```text
D:\upanh\
├── server\                      # Backend ASP.NET Core 10 + Web Gallery
│   ├── Data\                    # SQLite WAL initialization & models
│   ├── Endpoints\               # Auth, Sync, Media, Admin & Network endpoints
│   ├── Options\                 # UpAnhOptions (VaultPath, ChunkSize, Thumbnail...)
│   ├── Services\                # StorageGuard, AuthService, UploadService, ThumbnailQueue, Cleanup
│   ├── wwwroot\                 # Web Gallery & Admin UI (HTML/CSS/JS thuần)
│   ├── appsettings.json         # Cấu hình Production (VaultPath, AutoCreateVaultMarker=false)
│   └── web.config               # Cấu hình IIS AspNetCoreModuleV2 (InProcess, limit 64MB/chunk)
├── mobile\                      # App Android Flutter
│   ├── android\                 # Gradle config, AndroidManifest permissions, Launcher icons
│   ├── assets\logo.png          # Logo ứng dụng
│   └── lib\
│       ├── models\              # AppConfig, MediaItemModel, CloudFolderModel, ShareLinkModel
│       ├── services\            # ApiClient, ConfigStore, LiveCloudStore, SyncEngine, BackgroundSyncManager
│       ├── screens\             # Gallery, Drive, MediaViewer, SwipeReview, FreeSpace, Home, Albums, Settings, QrScan
│       ├── widgets\             # ZoomableImageWidget, ShareLinkSheet, FolderPickerSheet
│       └── theme\               # Dark Obsidian theme
├── deploy\
│   ├── deploy-iis.ps1           # Script PowerShell tự động deploy lên IIS
│   └── README.md                # Hướng dẫn nhanh triển khai
└── README.md                    # Tài liệu chi tiết (file này)
```

---

## 4. Yêu cầu môi trường & Build từ mã nguồn

### Yêu cầu trên máy tính Windows
- **Windows 10 / 11 / Server** đã bật **IIS** + **ASP.NET Core Hosting Bundle (.NET 10)** (`AspNetCoreModuleV2`).
- **.NET 10 SDK** (để build/publish backend).
- **Flutter SDK** (`>= 3.47`) + **JDK 17/21** + **Android SDK** (nếu tự build lại file `.apk`).

### Build & Publish Server
```powershell
dotnet publish D:\upanh\server\UpAnh.Server.csproj -c Release -o D:\upanh\publish
```

### Build APK Android
> Lưu ý trên Windows: Nếu thư mục mã nguồn nằm ở ổ `D:\` trong khi Pub Cache nằm ở `C:\`, file `mobile\android\gradle.properties` đã đặt sẵn `kotlin.incremental=false` để tránh lỗi biên dịch chéo ổ đĩa.

```powershell
cd D:\upanh\mobile
flutter pub get
flutter analyze
flutter build apk --release
Copy-Item "D:\upanh\mobile\build\app\outputs\flutter-apk\app-release.apk" "D:\upanh\deploy\UpAnh.apk" -Force
```

---

## 5. Hướng dẫn triển khai lên IIS

### Bước chuẩn bị ổ cứng lưu trữ
1. Cắm ổ cứng cố định vào máy tính (ví dụ ổ `E:\`).
2. Mở **Disk Management** (`Win + X` -> *Disk Management*) -> chuột phải phân vùng ổ -> **Change Drive Letter and Paths...** -> gán chữ cái ổ cố định để không bị đổi sau khi khởi động lại.

### Cách 1: Tự động bằng script PowerShell (khuyên dùng)
Mở **PowerShell bằng quyền Administrator** (`Run as Administrator`) và chạy:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
D:\upanh\deploy\deploy-iis.ps1 -VaultPath "E:\UpAnhVault" -Port 9800
```

Tham số hỗ trợ:
- `-SiteName` (mặc định `UpAnh`)
- `-PoolName` (mặc định `UpAnhPool`)
- `-Port` (mặc định `8095`, có thể đổi thành `9800`...)
- `-PublishPath` (mặc định `D:\upanh\publish`)
- `-VaultPath` (mặc định `E:\UpAnhVault`)
- `-IdleTimeoutMinutes` (mặc định `20`; đặt `0` nếu muốn AppPool luôn thức)

### Cách 2: Tạo nhanh trên IIS Manager & Chọn ổ đĩa trực tiếp trên Web
1. Trong **IIS Manager** -> **Add Website**:
   - Site name: `UPANH`, Physical path: `D:\upanh\publish`, Port: `9800` (IP: `All Unassigned`).
2. Vào **Application Pools** -> nháy đúp `UPANH` -> đổi **.NET CLR version** thành **`No Managed Code`**.
3. Mở **PowerShell (Run as Administrator)** cấp quyền đọc cho thư mục publish và mở Firewall (chỉ 2 dòng):
   ```powershell
   icacls "D:\upanh\publish" /grant "IIS AppPool\UPANH:(OI)(CI)RX" /T
   New-NetFirewallRule -DisplayName "UpAnh IIS 9800" -Direction Inbound -Protocol TCP -LocalPort 9800 -Action Allow -Profile Any
   ```
4. Mở trình duyệt vào `http://localhost:9800`, đăng nhập (`upanh123`), sau đó ngay trong tab **Quản trị & QR -> Chọn ổ cứng & Tự động chuyển ổ khi đầy (Multi-Drive Pool)**, bấm chọn **một hoặc nhiều ổ cứng** theo thứ tự ưu tiên (`#1 Chính`, `#2 Tràn`, `#3 Tràn`...) và nhấn **Áp dụng danh sách ổ lưu trữ**. Khi ổ #1 còn trống dưới ngưỡng cấu hình (mặc định `2 GB`), server sẽ **tự động ghi tiếp sang ổ #2, #3...** mà vẫn xem chung 1 thư viện ảnh thống nhất.

---

## 6. Hướng dẫn kết nối Tailscale & Ghép nối 1 chạm

1. **Trên Windows PC**:
   - Cài [Tailscale for Windows](https://tailscale.com/download/windows), đăng nhập tài khoản Google/Microsoft của bạn.
   - Bấm chuột phải biểu tượng Tailscale ở khay hệ thống -> **Preferences** -> bật **Run unattended** để tự kết nối khi mở máy.
2. **Trên điện thoại Android**:
   - Cài ứng dụng **Tailscale** từ Google Play, đăng nhập **cùng tài khoản** với PC và gạt bật VPN.
   - Cài đặt file `D:\upanh\deploy\UpAnh.apk` (hoặc chạy `adb install -r "D:\upanh\deploy\UpAnh.apk"`).
3. **Quét mã QR ghép nối**:
   - Trên PC mở `http://localhost:9800` (mật khẩu mặc định `upanh123` — nên đổi ngay sau khi vào).
   - Sang tab **Quản trị & QR**: Web sẽ **tự động nhận diện IP Tailscale của PC** (dạng `http://100.x.y.z:9800`) và điền sẵn vào ô Địa chỉ Server (kèm các nút chọn nhanh Tailscale / LAN).
   - Bấm **Tạo mã QR ghép nối**.
   - Trên app Android -> tab **Cài đặt** -> **Quét mã QR từ PC** -> **Kiểm tra** -> thấy dung lượng ổ cứng PC là hoàn tất!
4. **Giữ đồng bộ nền ổn định (Xiaomi / Samsung / Oppo)**:
   - Trong tab **Cài đặt** của app UpAnh, bật **Tự động đồng bộ ngầm** và bấm **Tắt tối ưu pin (khuyên dùng)** (với máy Xiaomi/Oppo nên bật thêm *Tự khởi chạy / Autostart* trong Cài đặt ứng dụng của hệ thống).

---

## 7. Danh sách API chính

| Nhóm | Method & Endpoint | Mô tả |
| :--- | :--- | :--- |
| **Health/Auth** | `GET /api/health` | Kiểm tra server & trạng thái ổ cứng (`storageOnline`) |
| | `POST /api/auth/login` | Đăng nhập Web Admin (set cookie `upanh_session`) |
| **Upload & Sync** | `POST /api/sync/check` | Kiểm tra batch SHA-256 trả về `existing` / `missing` |
| | `POST /api/uploads/init` | Khởi tạo hoặc resume upload session theo `(sha256, fileSize)` |
| | `PATCH /api/uploads/{uploadId}` | Upload chunk nhị phân với header `Upload-Offset` |
| | `POST /api/uploads/{uploadId}/complete` | Verify SHA-256 toàn file, phân loại `originals/` hoặc `files/`, lưu DB |
| **Media & Files** | `GET /api/media` | Phân trang cursor (`type=image\|video\|file`, `favorite=1`, `trash=1`, `album`, `search`) |
| | `GET /api/media/memories` | Ảnh kỷ niệm ngày này năm xưa / nổi bật |
| | `GET /api/media/{id}/thumb` | Lấy thumbnail WebP/JPEG (immutable cache) |
| | `GET /api/media/{id}/file` | Stream ảnh/video/file gốc (hỗ trợ `HTTP Range 206`, `?download=1`) |
| | `POST /api/media/{id}/favorite` | Bật/tắt yêu thích |
| | `DELETE /api/media/{id}` | Xóa vào Thùng rác (`?permanent=1` để xóa vĩnh viễn) |
| | `POST /api/media/batch-delete` | Xóa hàng loạt (`permanent: true\|false`) |
| | `POST /api/media/batch-restore` | Khôi phục hàng loạt từ Thùng rác |
| | `POST /api/media/trash/empty` | Dọn sạch Thùng rác giải phóng ổ cứng |
| | `POST /api/media/download-zip` | Nén và tải về `.zip` danh sách file hoặc cả thư mục |
| | `GET /api/stats` | Dung lượng ổ đĩa, số ảnh/video/file/thùng rác, RAM tiến trình |
| **Thư mục Drive** | `GET /api/folders` | Danh sách thư mục con, breadcrumbs & file bên trong (`?parentId=&flat=1`) |
| | `POST / PATCH / DELETE /api/folders` | Tạo, đổi tên/màu, di chuyển hoặc xóa thư mục (giữ nguyên file gốc) |
| | `POST /api/folders/{id}/items` | Thêm / gỡ (`.../items/remove`) file vào thư mục Drive |
| **Chia sẻ (/s)** | `GET / POST / PATCH / DELETE /api/shares` | Tạo, sửa, bật/tắt hoặc xóa liên kết chia sẻ công khai |
| | `GET /api/shares/{id}/qr` | Tạo mã QR dẫn thẳng tới link chia sẻ `/s/{token}` |
| | `GET / POST /api/tunnel/*` | Bật/tắt & cấu hình Cloudflare Quick Tunnel (`status`, `start`, `stop`, `config`) |
| | `GET /s/{token}` | Trang xem chia sẻ công khai (không cần đăng nhập tài khoản) |
| | `GET /api/public/shares/{token}` | API lấy thông tin share, mở khóa mật khẩu (`/unlock`), xem ảnh & tải `/zip` |
| **Admin** | `GET /api/admin/drives` | Liệt kê ổ đĩa sẵn sàng trên PC & trạng thái Multi-Drive Pool |
| | `POST /api/admin/vault-pool` | Cấu hình danh sách nhiều ổ đĩa theo thứ tự ưu tiên & ngưỡng tràn |
| | `POST /api/admin/vault` | Chọn nhanh 1 ổ cứng / thư mục lưu trữ trực tiếp từ Web |
| | `GET /api/admin/network-info` | Tự nhận diện IP Tailscale & LAN của PC |
| | `POST /api/admin/pairing-qr` | Sinh Device Token + QR code (tự đổi `localhost` -> Tailscale IP) |
| | `GET/DELETE /api/admin/tokens` | Quản lý & thu hồi quyền thiết bị |
| | `POST /api/admin/rebuild-thumbs` | Đưa ảnh thiếu thumbnail vào hàng đợi tạo lại |

---

## 8. Xử lý sự cố thường gặp (Troubleshooting)

- **Báo lỗi `503 Storage offline: vault marker missing`**:
  - Kiểm tra ổ cứng đã cắm và đúng ký tự ổ trong `appsettings.json` (`VaultPath`) chưa, và trong thư mục gốc Vault có file `.upanh-vault` chưa.
- **Điện thoại quét QR báo `Connection refused` hoặc `Socket timeout`**:
  - Kiểm tra chắc chắn cả PC và điện thoại đều đang bật **Tailscale** cùng 1 tài khoản.
  - Kiểm tra rule **Windows Firewall** đã cho phép TCP port (ví dụ `9800`) ở mọi Profile (`-Profile Any`) chưa, vì Windows thường xếp card mạng Tailscale vào nhóm Public.
  - Đảm bảo URL trên app là IP Tailscale `http://100.x.y.z:9800` chứ không phải `localhost`.
- **Cập nhật code lên `D:\upanh\publish` bị báo lỗi file đang bị `w3wp.exe` khóa**:
  - Tạo tạm file `D:\upanh\publish\app_offline.htm`, đợi 2 giây để IIS nhả DLL, chạy `dotnet publish ... -o D:\upanh\publish`, rồi xóa file `app_offline.htm` đi.
- **`New-NetFirewallRule` báo `Access is denied`**:
  - Phải mở PowerShell bằng quyền **Run as Administrator**.
