# Android Split APK Audit Tool

Công cụ Python CLI hỗ trợ tự động hóa quy trình thu thập và phân tích app Android dạng APK/split APK trên thiết bị Android/emulator đã root.

Công cụ này được xây dựng từ flow đã thực hiện thủ công với các app như `V-App` và `Vinpearl E-Learning`:

1. Nhận tên app trên thiết bị hoặc package name.
2. Resolve package từ tên app nếu cần.
3. Chụp baseline trước khi bật app.
4. Bật app, chờ app tải component/runtime data.
5. Chụp snapshot sau khi bật app.
6. Pull APK/split APK gốc.
7. Pull dữ liệu runtime trong `/data/data/<package>`.
8. Decompile và merge APK best-effort.
9. Xuất bundle phân tích theo cấu trúc chuẩn.

---

## 1. Cấu Trúc Project

```text
.
├── android_audit/
│   ├── __init__.py
│   ├── __main__.py
│   └── cli.py
├── android_audit.py
├── run_audit.sh
├── requirements.txt
├── requirements-dev.txt
├── pyproject.toml
├── README.md
├── SKILLS.md
└── SUMMARY.md
```

Ý nghĩa:

- `android_audit/cli.py` — mã nguồn CLI chính.
- `android_audit.py` — wrapper tương thích, vẫn có thể chạy `python3 android_audit.py ...`.
- `run_audit.sh` — wrapper shell cho macOS/Linux.
- `requirements.txt` — dependency Python runtime.
- `requirements-dev.txt` — dependency tùy chọn cho dev/lint.
- `pyproject.toml` — metadata project Python.
- `SKILLS.md` — quy trình nghiệp vụ chi tiết.
- `SUMMARY.md` — tóm tắt phiên phân tích mẫu.

---

## 2. Yêu Cầu Môi Trường

### Python

- Python `>= 3.9`
- Script hiện dùng Python standard library, nên `requirements.txt` hiện không cần package ngoài.

Cài dependency Python:

```bash
python3 -m pip install -r requirements.txt
```

Nếu muốn cài dev tools:

```bash
python3 -m pip install -r requirements-dev.txt
```

### Android Device / Emulator

- Thiết bị Android hoặc AVD emulator đã bật.
- Thiết bị đã root.
- Máy tính có thể chạy `adb shell su -c id` và nhận `uid=0(root)`.

Kiểm tra:

```bash
adb devices
adb shell su -c id
```

---

## 3. Tools Cần Cài

Trên máy mới, các tool sau thường **không có sẵn**:

| Tool | Mức độ | Vai trò |
| --- | --- | --- |
| `adb` / Android SDK Platform-Tools | Bắt buộc | Kết nối device, bật app, pull APK/data |
| Java/JDK | Bắt buộc cho merge | Runtime cho `apktool` và `jadx` |
| Android SDK Build-Tools | Rất nên có | Cung cấp `aapt`, `zipalign`, `apksigner` |
| `apktool` | Cần cho merge | Decode/build APK bằng resource table |
| `jadx` | Rất nên có | Fallback decode resource split, đọc code bằng GUI/CLI |
| `sqlite3` | Optional | Đọc nhanh database runtime |
| `split-apks-merger` | Optional | Tool tham khảo/alternative cho merge split APK |

Nếu chỉ muốn pull APK/runtime data và chưa cần merge, có thể chạy với `--no-merge` khi chưa cài `apktool/jadx`.

---

## 4. Official References

- Android Studio / Command-line tools: `https://developer.android.com/studio`
- Android SDK Platform-Tools: `https://developer.android.com/tools/releases/platform-tools`
- Android SDK Build-Tools: `https://developer.android.com/tools/releases/build-tools`
- `sdkmanager`: `https://developer.android.com/tools/sdkmanager`
- Apktool homepage: `https://apktool.org/`
- Apktool install docs: `https://apktool.org/docs/install`
- JADX GitHub: `https://github.com/skylot/jadx`
- JADX releases: `https://github.com/skylot/jadx/releases`
- split-apks-merger GitHub: `https://github.com/DieHertz/split-apks-merger`
- SQLite CLI: `https://www.sqlite.org/cli.html`

---

## 5. Cài Tools Theo Hệ Điều Hành

### 5.1 macOS

Cài nhanh bằng Homebrew:

```bash
brew install android-platform-tools apktool jadx openjdk sqlite
```

Cài Android Studio hoặc Android command-line tools từ trang chính thức, sau đó cài SDK Build-Tools bằng SDK Manager hoặc `sdkmanager`:

```bash
sdkmanager --install "platform-tools" "build-tools;37.0.0" "cmdline-tools;latest"
```

Kiểm tra:

```bash
adb version
apktool --version
jadx --version
aapt version
apksigner version
```

### 5.2 Ubuntu/Debian

```bash
sudo apt update
sudo apt install android-tools-adb apktool default-jdk unzip python3 python3-venv sqlite3
```

Nếu `jadx` không có hoặc bản quá cũ, tải từ:

```text
https://github.com/skylot/jadx/releases
```

Cài Android command-line tools/build-tools từ trang Android Studio, sau đó:

```bash
sdkmanager --install "platform-tools" "build-tools;37.0.0" "cmdline-tools;latest"
```

### 5.3 Windows

1. Cài Android Studio hoặc Android command-line tools:

```text
https://developer.android.com/studio
```

2. Trong SDK Manager, cài:

```text
Android SDK Platform-Tools
Android SDK Build-Tools
Android SDK Command-line Tools
```

3. Thêm vào `PATH`, ví dụ:

```text
C:\Users\<you>\AppData\Local\Android\Sdk\platform-tools
C:\Users\<you>\AppData\Local\Android\Sdk\build-tools\37.0.0
C:\Users\<you>\AppData\Local\Android\Sdk\cmdline-tools\latest\bin
```

4. Cài Java/JDK nếu chưa có.

5. Tải `apktool.bat` và `apktool.jar` từ:

```text
https://apktool.org/docs/install
```

Đặt cùng thư mục, ví dụ:

```text
C:\Tools\apktool\
```

Sau đó thêm thư mục đó vào `PATH`.

6. Tải `jadx` từ:

```text
https://github.com/skylot/jadx/releases
```

Giải nén và thêm thư mục `jadx\bin` vào `PATH`.

7. Kiểm tra trong PowerShell:

```powershell
adb version
apktool --version
jadx --version
aapt version
apksigner version
```

---

## 6. Kiểm Tra Tool Bằng Doctor

Chạy:

```bash
python3 -m android_audit --doctor
```

Hoặc dùng wrapper:

```bash
python3 android_audit.py --doctor
```

Doctor sẽ in ra:

- Tool nào tìm thấy.
- Tool nào thiếu.
- `adb devices`.
- Root check bằng `adb shell su -c id`.
- Hướng dẫn cài đặt theo OS.

---

## 7. Giao Diện Chọn Tool Paths

Nếu tools chưa nằm trong `PATH` hoặc muốn chọn thủ công, chạy:

```bash
python3 -m android_audit --setup
```

Setup sẽ hỏi lần lượt:

```text
adb
apktool
jadx
aapt
zipalign
apksigner
```

Với mỗi tool:

- Nhấn `Enter` để dùng path auto-detected.
- Nhập path đầy đủ tới executable.
- Gõ `skip` để bỏ qua.

Config được lưu tại:

```text
~/.android-audit/config.json
```

Những lần chạy sau tool sẽ tự đọc config này. Có thể override bằng CLI option như `--adb`, `--apktool`, `--jadx`.

---

## 8. Cách Chạy Cơ Bản

### 8.1 Chạy theo tên app

Có thể nhập tên trên CH Play hoặc label hiển thị trên thiết bị. Ví dụ app trên CH Play là `Vinpearl E-Learning`, nhưng label cài trên thiết bị là `E-Learning`; tool sẽ cố match theo token để resolve đúng package.

```bash
python3 -m android_audit "V-App" --wait 30 --clean --clear-data
```

```bash
python3 -m android_audit "Vinpearl E-Learning" --wait 30 --clean --clear-data
```

```bash
python3 -m android_audit "E-Learning" --wait 30 --clean --clear-data
```

### 8.2 Chạy theo package name

```bash
python3 -m android_audit vn.vsf.app.prod --wait 30 --clean --clear-data
```

### 8.3 Không xóa data app

Bỏ `--clear-data` nếu không muốn mất login/cache hiện tại:

```bash
python3 -m android_audit vn.vsf.app.prod --wait 30 --clean
```

### 8.4 Chỉ pull APK/runtime data, không merge

```bash
python3 -m android_audit "V-App" --no-merge --wait 30
```

### 8.5 Không bật app, chỉ collect trạng thái hiện tại

```bash
python3 -m android_audit vn.vsf.app.prod --no-launch --no-merge
```

### 8.6 Chỉ định output folder

```bash
python3 -m android_audit "V-App" --output ./android-security-monthly-review --month 2026-05
```

---

## 9. Crawl Nhiều App

Hiện CLI xử lý 1 app mỗi lần. Để crawl nhiều app, chạy loop.

### macOS/Linux theo package

```bash
for APP in vn.vsf.app.prod vn.vingroup.lmsvinpearl; do
  python3 -m android_audit "$APP" --wait 30 --clean --clear-data
done
```

### macOS/Linux theo tên app

```bash
for APP in "V-App" "Vinpearl E-Learning"; do
  python3 -m android_audit "$APP" --wait 30 --clean --clear-data
done
```

### Windows PowerShell

```powershell
$apps = @("vn.vsf.app.prod", "vn.vingroup.lmsvinpearl")

foreach ($app in $apps) {
  python -m android_audit $app --wait 30 --clean --clear-data
}
```

---

## 10. Output Bundle

Mặc định output nằm tại:

```text
android-security-monthly-review/apps/<package>/<YYYY-MM>/
```

Ví dụ:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/
```

Cấu trúc:

```text
README.md
metadata.json
package_info.txt
before_snapshot/
after_snapshot/
original/
merged/
runtime-data/
static-analysis/
logs/
report/
work/
```

### 10.1 `original/`

Chứa APK/split APK gốc pull từ thiết bị:

```text
base.apk
split_config.*.apk
split_feature_*.apk nếu có
pm_path.txt
device_apk_paths.txt
sha256.txt
```

Nếu app tải thêm dynamic feature được Package Manager quản lý, sau khi bật app `pm path` có thêm split thì script sẽ tự pull vào `original/`.

### 10.2 `runtime-data/`

Chứa dữ liệu runtime từ `/data/data/<package>`:

```text
databases/
shared_prefs/
files/
cache/
code_cache/
no_backup/
app_google_tagmanager/
oat/
external/
file_manifest.txt
sha256.txt
```

Nếu app tự tải plugin/module `.apk`, `.dex`, `.jar`, `.so`, `.js`, `.json` vào app data, script sẽ pull về trong `runtime-data/`. Tuy nhiên các plugin này chưa được tự động merge vào APK chính.

### 10.3 `merged/`

Chứa APK merge best-effort:

```text
app_merge.apk
<app>_merge.apk
<app>_merge-unsigned.apk
merge_notes.txt
sha256.txt
```

APK merge được rebuild và ký debug. Không nên coi là tương đương bản Google Play.

### 10.4 `static-analysis/`

Chứa output decode/decompile:

```text
apktool-base/
apktool-splits/
jadx-splits/
```

### 10.5 `logs/`

Chứa log từ:

```text
apktool decode/build
jadx fallback
apksigner verify
resolve activity
top activity
```

---

## 11. Test APK Merge

Nếu muốn thử cài APK merge:

```bash
adb uninstall <package>
adb install android-security-monthly-review/apps/<package>/<YYYY-MM>/merged/app_merge.apk
adb shell monkey -p <package> -c android.intent.category.LAUNCHER 1
```

Ví dụ:

```bash
adb uninstall vn.vsf.app.prod
adb install android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/merged/app_merge.apk
adb shell monkey -p vn.vsf.app.prod -c android.intent.category.LAUNCHER 1
```

Nếu crash, lấy log:

```bash
adb logcat -c
adb shell monkey -p vn.vsf.app.prod -c android.intent.category.LAUNCHER 1
adb logcat -d | grep -i -E "vn.vsf.app.prod|AndroidRuntime|FATAL EXCEPTION|UnsatisfiedLinkError|Integrity|signature"
```

Lưu ý:

- APK merge đã repack/debug-signed.
- Có thể fail nếu app check signature, Play Integrity, anti-tamper, installer source hoặc server-side validation.
- Dynamic testing chính thức nên dùng app gốc từ Google Play hoặc bộ split APK gốc.

---

## 12. Các Option Chính

```text
app                 Tên app hoặc package name
--doctor            Kiểm tra tools và in hướng dẫn cài đặt
--setup             Giao diện chọn tool paths
--package           Chỉ định package nếu tên app bị trùng
--output            Thư mục output root
--month             Folder tháng, ví dụ 2026-05
--wait              Số giây chờ sau khi bật app
--clear-data        Xóa app data trước baseline để mô phỏng first-run
--no-launch         Không bật app
--no-merge          Không decompile/merge
--clean             Xóa bundle cũ trước khi chạy
--adb               Path tới adb
--apktool           Path tới apktool
--jadx              Path tới jadx
--aapt              Path tới aapt
--zipalign          Path tới zipalign
--apksigner         Path tới apksigner
```

Xem help:

```bash
python3 -m android_audit --help
```

---

## 13. Troubleshooting

### Không tìm thấy app theo tên

Tên trên CH Play có thể khác label sau khi cài trên thiết bị. Ví dụ `Vinpearl E-Learning` có thể hiển thị là `E-Learning`. Hãy thử tên ngắn hơn hoặc dùng package trực tiếp.

Liệt kê package bên thứ ba:

```bash
adb shell pm list packages -3 | sort
```

Chạy bằng package trực tiếp:

```bash
python3 -m android_audit vn.vsf.app.prod --wait 30 --clean
python3 -m android_audit vn.vingroup.lmsvinpearl --wait 30 --clean
```

### Thiếu tool

Chạy:

```bash
python3 -m android_audit --doctor
python3 -m android_audit --setup
```

### Root không hoạt động

Kiểm tra:

```bash
adb shell su -c id
```

Kỳ vọng:

```text
uid=0(root)
```

### `apktool` lỗi density split

Script sẽ fallback bằng `jadx --no-src`. Xem log:

```text
logs/apktool_decode_*.log
logs/jadx_*.log
```

### Cài APK merge lỗi native libraries

Script đã patch `extractNativeLibs=true` khi rebuild. Nếu vẫn lỗi, xem:

```text
logs/apktool_build_*.log
logs/apksigner_verify.log
```

### App merge install được nhưng crash

Có thể do:

- Signature check
- Play Integrity
- Anti-tamper
- Root/debug/hook detection
- Server-side validation
- Resource merge chưa hoàn hảo

Dùng logcat để xác định nguyên nhân.

---

## 14. Lưu Ý Bảo Mật

- Chỉ phân tích app trong phạm vi được phép kiểm thử.
- Không công khai token, session, PII hoặc dữ liệu người dùng.
- APK merge/repack chỉ dùng cho phân tích nội bộ.
- Kết luận runtime chính thức nên dựa trên app gốc hoặc bộ split APK gốc.

---

## 15. Quy Trình So Sánh Kết Quả

Sau khi tự chạy tool, gửi lại các thông tin này để so sánh:

```text
Dòng summary cuối script
original/sha256.txt
merged/sha256.txt
merged/merge_notes.txt
Số dòng runtime-data/file_manifest.txt
Cây thư mục top-level của bundle
```

macOS/Linux:

```bash
ROOT=android-security-monthly-review/apps/vn.vsf.app.prod/2026-05
cat "$ROOT/original/sha256.txt"
cat "$ROOT/merged/sha256.txt"
cat "$ROOT/merged/merge_notes.txt"
wc -l "$ROOT/runtime-data/file_manifest.txt"
find "$ROOT" -maxdepth 2 -mindepth 1 | sort | sed "s#$ROOT/##"
```

Windows PowerShell:

```powershell
$ROOT="android-security-monthly-review\apps\vn.vsf.app.prod\2026-05"
Get-Content "$ROOT\original\sha256.txt"
Get-Content "$ROOT\merged\sha256.txt"
Get-Content "$ROOT\merged\merge_notes.txt"
(Get-Content "$ROOT\runtime-data\file_manifest.txt").Count
Get-ChildItem $ROOT -Depth 2 | Select-Object FullName
```
