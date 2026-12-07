# UpAnh — Cloud Lưu Trữ Ảnh & Video Cá Nhân (IIS + Tailscale + Android)

Hệ thống gồm 3 phần gọn nhẹ chạy lifetime trên Windows PC:
- **Backend (`D:\upanh\publish`)**: ASP.NET Core 10 chạy In-Process trong IIS (~40–80MB RAM, tự sleep giải phóng RAM khi rảnh), database SQLite WAL.
- **Web Gallery**: Tích hợp sẵn tại địa chỉ IIS (`http://localhost:8095`), xem ảnh/video, quản lý dung lượng, tạo mã QR.
- **App Android (`D:\upanh\deploy\UpAnh.apk`)**: Quét mã QR ghép nối 1 chạm, chọn album, tự động chạy ngầm hoặc bấm đồng bộ tay, upload chia mảnh 8MB (resume được khi rớt mạng), chống trùng SHA-256.

---

## Bước 1: Cố định ký tự ổ cứng lưu trữ (khuyên dùng)
1. Cắm ổ cứng lưu ảnh cố định vào máy tính (ví dụ ổ `E:\`).
2. Mở **Disk Management** (`Win + X` -> *Disk Management*).
3. Chuột phải vào phân vùng ổ cứng -> **Change Drive Letter and Paths...** -> gán cố định một chữ cái ít thay đổi (ví dụ `E:` hoặc `V:`).
4. Trong thư mục gốc Vault (ví dụ `E:\UpAnhVault`), file `.upanh-vault` đóng vai trò **chốt an toàn**: nếu ổ cứng bị rút hoặc chưa kịp nhận khi khởi động lại, server sẽ báo `503 Offline` chứ không ghi nhầm làm đầy ổ `C:\`.

---

## Bước 2: Deploy lên IIS (chỉ chạy 1 lần)
Mở **PowerShell bằng quyền Administrator** (`Run as Administrator`) và chạy:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
D:\upanh\deploy\deploy-iis.ps1 -VaultPath "E:\UpAnhVault" -Port 8095
```

> **Tham số tùy chọn**:
> - `-VaultPath`: Thư mục chứa ảnh/video trên ổ cứng cố định (mặc định `E:\UpAnhVault`).
> - `-Port`: Port IIS lắng nghe (mặc định `8095`).
> - `-IdleTimeoutMinutes`: Số phút rảnh trước khi IIS tự ngủ về ~0MB RAM (mặc định `20`, đặt `0` nếu muốn luôn giữ thức).

Sau khi chạy xong, mở trình duyệt vào `http://localhost:8095`:
- Mật khẩu mặc định: `upanh123` (nên đổi ngay trong tab **Quản trị & QR**).

---

## Bước 3: Kết nối từ xa qua Tailscale (Không giới hạn dung lượng video)
1. **Trên máy tính Windows**: Cài [Tailscale](https://tailscale.com/download/windows) và đăng nhập tài khoản Google/Microsoft của bạn. Xem địa chỉ IP Tailscale của máy (dạng `100.x.y.z`).
2. **Trên điện thoại Android**: Cài app **Tailscale** từ Google Play và đăng nhập **cùng tài khoản** đó, bật VPN lên.
3. Quay lại Web trên PC (`http://localhost:8095`) -> tab **Quản trị & QR**:
   - Nhập ô **Địa chỉ Server** thành `http://100.x.y.z:8095` (thay `100.x.y.z` bằng IP Tailscale của PC).
   - Bấm **Tạo mã QR ghép nối**.

---

## Bước 4: Cài App Android & Đồng bộ
1. Copy file `D:\upanh\deploy\UpAnh.apk` vào điện thoại và cài đặt (hoặc cắm cáp USB chạy `adb install D:\upanh\deploy\UpAnh.apk`).
2. Mở app **UpAnh** -> tab **Cài đặt** -> bấm **Quét mã QR từ PC** -> quét mã vừa tạo.
3. Bấm **Kiểm tra kết nối** để xác nhận thấy dung lượng ổ cứng PC.
4. Vào tab **Album** chọn các thư mục muốn sao lưu (mặc định là `Camera`).
5. Trong tab **Cài đặt**:
   - Bật **Tự động đồng bộ ngầm** (chọn *Chỉ khi có Wi-Fi* nếu muốn tiết kiệm 4G).
   - Bấm **Tắt tối ưu pin (khuyên dùng)** để Xiaomi / Samsung / Oppo không tắt tiến trình nền.
6. Vào tab **Đồng bộ** -> bấm **Đồng bộ ngay** cho lần sao lưu đầu tiên!

---

## Cấu trúc file trên ổ cứng (Files First)
```text
E:\UpAnhVault\
├── .upanh-vault          # File chốt an toàn ổ cứng
├── originals\YYYY\MM\    # Ảnh & video gốc (mở xem trực tiếp bằng Windows Explorer)
├── thumbs\YYYY\MM\       # Thumbnail WebP 400px nhẹ cho Web Gallery
├── staging\              # File tạm đang upload dở (tự dọn sau 24h)
└── db\upanh.db           # Cơ sở dữ liệu SQLite (WAL)
```
