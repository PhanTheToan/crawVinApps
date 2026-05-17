# 📦 Android Split APK Audit Tool

Công cụ Python CLI hỗ trợ tự động hóa quy trình thu thập, phân tích và đóng gói artifact cho ứng dụng Android dạng APK/split APK trên thiết bị Android hoặc emulator đã root.

Tool nhận đầu vào là **tên app hiển thị trên thiết bị/CH Play** hoặc **`package_name`**, sau đó tự động:

- Chụp baseline trước khi bật app.
- Bật app và chờ runtime data/component được tạo.
- Pull APK/split APK gốc từ thiết bị.
- Pull dữ liệu runtime trong `/data/data/<package_name>`.
- Decompile và merge APK best-effort.
- Xuất bundle phân tích theo cấu trúc chuẩn để phục vụ static/dynamic analysis.

> APK merge là bản rebuild/debug-signed để hỗ trợ phân tích. Không coi APK merge là bản tương đương production/Google Play.

---

## 🧰 Toolchain Tổng Quan

| Icon | Tool | Bắt buộc | Vai trò |
| --- | --- | --- | --- |
| 🐍 | Python `>=3.9` | Có | Chạy CLI automation |
| 🤖 | `adb` / Android SDK Platform-Tools | Có | Kết nối device, bật app, pull APK/data |
| ☕ | Java/JDK | Có khi merge | Runtime cho `apktool` và `jadx` |
| 🧩 | `apktool` | Có khi merge | Decode/build APK và resource table |
| 🔎 | `jadx` | Rất nên có | Fallback decode resource split, hỗ trợ đọc code |
| 🏗️ | Android SDK Build-Tools | Rất nên có | Cung cấp `aapt`, `zipalign`, `apksigner` |
| ✍️ | `apksigner` | Nên có | Ký APK merge bằng debug keystore |
| 📐 | `zipalign` | Nên có | Align APK trước khi ký |
| 🗃️ | `sqlite3` | Optional | Đọc nhanh database runtime |
| 🧪 | `split-apks-merger` | Optional | Tool tham khảo/alternative khi merge split APK |

---

## 📚 Mục Lục

- [1. Cấu Trúc Project](#1-cấu-trúc-project)
- [2. Yêu Cầu Môi Trường](#2-yêu-cầu-môi-trường)
- [3. Official References](#3-official-references)
- [4. Cài Đặt Tools](#4-cài-đặt-tools)
- [5. Kiểm Tra Tools Với Doctor](#5-kiểm-tra-tools-với-doctor)
- [6. Giao Diện Chọn Tool Paths](#6-giao-diện-chọn-tool-paths)
- [7. Cách Chạy Cơ Bản](#7-cách-chạy-cơ-bản)
- [8. Crawl Nhiều App](#8-crawl-nhiều-app)
- [9. Cấu Trúc Output Bundle](#9-cấu-trúc-output-bundle)
- [10. Test APK Merge](#10-test-apk-merge)
- [11. Các Option Chính](#11-các-option-chính)
- [12. Troubleshooting](#12-troubleshooting)
- [13. Lưu Ý Bảo Mật](#13-lưu-ý-bảo-mật)
- [14. So Sánh Kết Quả](#14-so-sánh-kết-quả)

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

Ý nghĩa chính:

- `android_audit/cli.py` — mã nguồn CLI chính.
- `android_audit/__main__.py` — cho phép chạy bằng `python3 -m android_audit`.
- `android_audit.py` — wrapper tương thích với cách chạy script trực tiếp.
- `run_audit.sh` — wrapper shell cho macOS/Linux.
- `requirements.txt` — dependency Python runtime.
- `requirements-dev.txt` — dependency tùy chọn cho dev/lint.
- `pyproject.toml` — metadata project Python.
- `SKILLS.md` — mô tả quy trình nghiệp vụ chi tiết.
- `SUMMARY.md` — tóm tắt trạng thái/phát triển project.

---

## 2. Yêu Cầu Môi Trường

### 2.1 Python

- Python `>= 3.9`
- Runtime hiện dùng Python standard library, nên `requirements.txt` không cần package ngoài.

Cài dependency Python:

```bash
python3 -m pip install -r requirements.txt
```

Nếu muốn cài dev tools:

```bash
python3 -m pip install -r requirements-dev.txt
```

### 2.2 Android Device / Emulator

Thiết bị cần:

- Android device hoặc AVD emulator đã bật.
- Đã cài app cần phân tích.
- Đã root nếu muốn pull `/data/data/<package_name>`.
- Máy tính chạy được `adb`.

Kiểm tra device:

```bash
adb devices
```

Kiểm tra root:

```bash
adb shell su -c id
```

Kỳ vọng:

```text
uid=0(root)
```

---

## 3. Official References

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

## 4. Cài Đặt Tools

### 4.1 macOS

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

### 4.2 Ubuntu/Debian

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

### 4.3 Windows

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

## 5. Kiểm Tra Tools Với Doctor

Chạy:

```bash
python3 -m android_audit --doctor
```

Hoặc wrapper:

```bash
python3 android_audit.py --doctor
```

Doctor sẽ in:

- Tool nào tìm thấy.
- Tool nào thiếu.
- `adb devices`.
- Root check bằng `adb shell su -c id`.
- Hướng dẫn cài đặt theo OS.

---

## 6. Giao Diện Chọn Tool Paths

Nếu tools chưa nằm trong `PATH` hoặc muốn chọn thủ công:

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

Config lưu tại:

```text
~/.android-audit/config.json
```

Những lần chạy sau tool sẽ tự đọc config này. Có thể override bằng CLI option như `--adb`, `--apktool`, `--jadx`.

---

## 7. Cách Chạy Cơ Bản

### 7.1 Chạy Theo Tên App

Có thể nhập tên trên CH Play hoặc label hiển thị trên thiết bị. Tool dùng fuzzy matching/token scoring tổng quát, không hardcode app cụ thể.

```bash
python3 -m android_audit "<app_display_name>" --wait 30 --clean --clear-data
```

Ví dụ generic:

```bash
python3 -m android_audit "Example Office App" --wait 30 --clean --clear-data
```

### 7.2 Chạy Theo Package Name

Đây là cách chắc chắn nhất:

```bash
python3 -m android_audit <package_name> --wait 30 --clean --clear-data
```

Ví dụ generic:

```bash
python3 -m android_audit com.example.app --wait 30 --clean --clear-data
```

### 7.3 Không Xóa Data App

Bỏ `--clear-data` nếu không muốn mất login/cache hiện tại:

```bash
python3 -m android_audit <package_name> --wait 30 --clean
```

### 7.4 Chỉ Pull APK/Runtime Data, Không Merge

```bash
python3 -m android_audit <package_name> --no-merge --wait 30
```

### 7.5 Không Bật App, Chỉ Collect Trạng Thái Hiện Tại

```bash
python3 -m android_audit <package_name> --no-launch --no-merge
```

### 7.6 Chỉ Định Output Folder

```bash
python3 -m android_audit <package_name> --output ./android-security-monthly-review --month 2026-05
```

---

## 8. Crawl Nhiều App

Hiện CLI xử lý 1 app mỗi lần. Để crawl nhiều app, chạy loop.

### 8.1 macOS/Linux Theo Package

```bash
for APP in com.example.app1 com.example.app2; do
  python3 -m android_audit "$APP" --wait 30 --clean --clear-data
done
```

### 8.2 macOS/Linux Theo Tên App

```bash
for APP in "Example App 1" "Example App 2"; do
  python3 -m android_audit "$APP" --wait 30 --clean --clear-data
done
```

### 8.3 Windows PowerShell

```powershell
$apps = @("com.example.app1", "com.example.app2")

foreach ($app in $apps) {
  python -m android_audit $app --wait 30 --clean --clear-data
}
```

---

## 9. Cấu Trúc Output Bundle

Mặc định output nằm tại:

```text
android-security-monthly-review/apps/<package_name>/<YYYY-MM>/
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

### 9.1 `original/`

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

### 9.2 `runtime-data/`

Chứa dữ liệu runtime từ `/data/data/<package_name>`:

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

Nếu app tự tải plugin/module `.apk`, `.dex`, `.jar`, `.so`, `.js`, `.json` vào app data, script sẽ pull về trong `runtime-data/`. Các plugin này chưa được tự động merge vào APK chính.

### 9.3 `merged/`

Chứa APK merge best-effort:

```text
app_merge.apk
<app>_merge.apk
<app>_merge-unsigned.apk
merge_notes.txt
sha256.txt
```

APK merge được rebuild và ký debug bằng `apksigner`. Không nên coi là tương đương bản Google Play/production.

### 9.4 `static-analysis/`

Chứa output decode/decompile:

```text
apktool-base/
apktool-splits/
jadx-splits/
```

### 9.5 `logs/`

Chứa log từ:

```text
apktool decode/build
jadx fallback
apksigner verify
resolve activity
top activity
```

---

## 10. Test APK Merge

Nếu muốn thử cài APK merge:

```bash
adb uninstall <package_name>
adb install android-security-monthly-review/apps/<package_name>/<YYYY-MM>/merged/app_merge.apk
adb shell monkey -p <package_name> -c android.intent.category.LAUNCHER 1
```

Nếu crash, lấy log:

```bash
adb logcat -c
adb shell monkey -p <package_name> -c android.intent.category.LAUNCHER 1
adb logcat -d | grep -i -E "<package_name>|AndroidRuntime|FATAL EXCEPTION|UnsatisfiedLinkError|Integrity|signature"
```

Lưu ý:

- APK merge đã repack/debug-signed.
- Có thể fail nếu app check signature, Play Integrity, anti-tamper, installer source hoặc server-side validation.
- Dynamic testing chính thức nên dùng app gốc từ Google Play hoặc bộ split APK gốc.

---

## 11. Các Option Chính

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

## 12. Troubleshooting

### 12.1 Không Tìm Thấy App Theo Tên

Tên trên CH Play có thể khác label sau khi cài trên thiết bị. Hãy thử tên ngắn hơn hoặc dùng package trực tiếp.

Liệt kê package bên thứ ba:

```bash
adb shell pm list packages -3 | sort
```

Chạy bằng package trực tiếp:

```bash
python3 -m android_audit <package_name> --wait 30 --clean
```

### 12.2 Thiếu Tool

```bash
python3 -m android_audit --doctor
python3 -m android_audit --setup
```

### 12.3 Root Không Hoạt Động

```bash
adb shell su -c id
```

Kỳ vọng:

```text
uid=0(root)
```

### 12.4 `apktool` Lỗi Density Split

Script sẽ fallback bằng `jadx --no-src`. Ngoài ra tool sẽ tự patch một số lỗi rebuild phổ biến như manifest reference có prefix package khác:

```text
@com.example.feature:string/name -> @string/name
```

Nếu thiếu resource đơn giản, tool tạo placeholder an toàn để APK rebuild được cho mục đích phân tích.

Xem log:

```text
logs/apktool_decode_*.log
logs/jadx_*.log
logs/apktool_build_*.log
```

### 12.5 Cài APK Merge Lỗi Native Libraries

Tool tự patch:

```text
android:extractNativeLibs="true"
```

Nếu vẫn lỗi, xem:

```text
logs/apktool_build_*.log
logs/apksigner_verify.log
```

### 12.6 App Merge Install Được Nhưng Crash

Có thể do:

- Signature check
- Play Integrity
- Anti-tamper
- Root/debug/hook detection
- Server-side validation
- Resource merge chưa hoàn hảo

Dùng `logcat` để xác định nguyên nhân.

---

## 13. Lưu Ý Bảo Mật

- Chỉ phân tích app trong phạm vi được phép kiểm thử.
- Không công khai token, session, PII hoặc dữ liệu người dùng.
- APK merge/repack chỉ dùng cho phân tích nội bộ.
- Kết luận runtime chính thức nên dựa trên app gốc hoặc bộ split APK gốc.

---

## 14. So Sánh Kết Quả

Sau khi tự chạy tool, có thể gửi lại các thông tin này để so sánh:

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
ROOT=android-security-monthly-review/apps/<package_name>/<YYYY-MM>
cat "$ROOT/original/sha256.txt"
cat "$ROOT/merged/sha256.txt"
cat "$ROOT/merged/merge_notes.txt"
wc -l "$ROOT/runtime-data/file_manifest.txt"
find "$ROOT" -maxdepth 2 -mindepth 1 | sort | sed "s#$ROOT/##"
```

Windows PowerShell:

```powershell
$ROOT="android-security-monthly-review\apps\<package_name>\<YYYY-MM>"
Get-Content "$ROOT\original\sha256.txt"
Get-Content "$ROOT\merged\sha256.txt"
Get-Content "$ROOT\merged\merge_notes.txt"
(Get-Content "$ROOT\runtime-data\file_manifest.txt").Count
Get-ChildItem $ROOT -Depth 2 | Select-Object FullName
```
