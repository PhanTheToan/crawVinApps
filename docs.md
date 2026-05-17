## 1. Sửa câu của bạn

**Câu tự nhiên hơn:**

“Bạn hãy tổng hợp lại toàn bộ tài liệu từ trước đến nay.”

---

# 2. Tài liệu tổng hợp: Quy trình tải, xử lý và phân tích APK/split APK định kỳ

## 1. Bối cảnh project

Project hiện tại có một số ứng dụng Android đã được build và phát hành lên **CH Play**. Mục tiêu là xây dựng quy trình **hằng tháng** để tải lại các ứng dụng này, sau đó thực hiện:

```text
Phân tích tĩnh
Phân tích động
Phân tích mã nguồn decompile
Phân tích runtime behavior
Kiểm tra khả năng bị hook/tamper/repack
Tạo báo cáo bảo mật định kỳ
```

Khi tải app từ CH Play, file nhận được thường không chỉ là một APK duy nhất mà gồm nhiều file:

```text
base.apk
split_config.arm64_v8a.apk
split_config.xxhdpi.apk
split_config.vi.apk
split_feature_*.apk
```

Đây là cơ chế phân phối phổ biến của Android App Bundle, trong đó Google Play chia app thành nhiều split APK theo thiết bị, ngôn ngữ, DPI, CPU architecture hoặc dynamic feature.

---

# 2. Vấn đề chính cần xử lý

## 2.1. App tải về không phải một APK duy nhất

Thông thường sẽ có:

```text
base.apk
split_config.*.apk
dynamic feature module
asset/module tải thêm sau khi chạy app
```

Điều này gây khó khăn cho:

```text
Decompile source
Phân tích bằng jadx/apktool/MobSF
Cài đặt lại app
Phân tích động
So sánh version giữa các tháng
```

---

## 2.2. APK merge không đảm bảo chạy giống bản gốc

Có thể dùng tool để merge:

```text
base.apk + split_config.*.apk → merged.apk
```

Tuy nhiên, file `merged.apk` **không đảm bảo chạy giống bản gốc từ CH Play**.

Nguyên nhân:

```text
Cấu trúc split APK bị thay đổi
Resource ID có thể thay đổi
Manifest có thể bị sửa
APK thường phải ký lại bằng key khác
Chữ ký không còn giống bản gốc
Dynamic feature có thể lỗi
App có thể có anti-tamper/signature check
Server có thể kiểm tra integrity
```

Kết luận:

```text
APK merge phù hợp cho phân tích tĩnh.
APK merge không nên dùng làm bản chuẩn cho phân tích động.
```

---

## 2.3. App chạy xong có làm APK đầy đủ hơn không?

Thông thường: **không**.

Khi app chạy và tải dữ liệu từ server, dữ liệu đó thường được lưu trong app data, không ghi ngược vào APK.

Ví dụ:

```text
/data/data/<package>/files/
/data/data/<package>/cache/
/data/data/<package>/databases/
/data/data/<package>/shared_prefs/
/data/data/<package>/code_cache/
```

APK gốc như:

```text
base.apk
split_config.*.apk
classes.dex
resources.arsc
AndroidManifest.xml
lib/*.so
```

thường không đổi sau khi app chạy.

---

## 2.4. App chạy xong có giảm obfuscation không?

**Không.**

Nếu code trong APK đã bị obfuscate, ví dụ:

```java
a.b.c.a()
```

thì sau khi chạy app, pull APK lại vẫn là:

```java
a.b.c.a()
```

App chạy không tự làm APK trở thành source code dễ đọc hơn.

---

# 3. Các loại component có thể xuất hiện

## 3.1. Component dạng APK/split APK

```text
base.apk
split_config.arm64_v8a.apk
split_config.xxhdpi.apk
split_config.vi.apk
split_feature_payment.apk
split_feature_chat.apk
```

Vị trí thường nằm ở:

```text
/data/app/<package>/...
```

Kiểm tra bằng:

```bash
adb shell pm path <package_name>
```

---

## 3.2. Component do app tự tải từ server

Có thể gồm:

```text
.dex
.jar
.apk plugin
.so native library
.js bundle
HTML/CSS
JSON config
remote config
feature flag
asset
database
ML model
rule engine
certificate/config
```

Vị trí thường nằm ở:

```text
/data/data/<package>/files/
/data/data/<package>/cache/
/data/data/<package>/code_cache/
/data/data/<package>/databases/
/data/data/<package>/shared_prefs/
```

---

## 3.3. Component WebView / Hybrid app

Nếu app dùng WebView, React Native, Flutter, mini-app hoặc JavaScript runtime, dữ liệu có thể nằm ở:

```text
/data/data/<package>/app_webview/
/data/data/<package>/cache/
/data/data/<package>/files/
/sdcard/Android/data/<package>/
```

Có thể gồm:

```text
HTML
JavaScript
CSS
Cookie
localStorage
IndexedDB
WebView cache
Remote bundle
```

---

## 3.4. Component native

Có thể gồm:

```text
.so library
native plugin
JNI code
packed native payload
```

Vị trí có thể nằm trong:

```text
base.apk!/lib/arm64-v8a/
split_config.arm64_v8a.apk!/lib/arm64-v8a/
/data/data/<package>/files/
/data/data/<package>/code_cache/
```

---

# 4. Các vị trí lưu component quan trọng

```text
/data/app/<package>/...
```

Dùng cho:

```text
base.apk
split_config.*.apk
split_feature_*.apk
dynamic feature module từ Google Play
```

---

```text
/data/data/<package>/files/
```

Dùng cho:

```text
file tải từ server
plugin
config
asset
model
script
dex/jar tự tải
```

---

```text
/data/data/<package>/cache/
```

Dùng cho:

```text
cache API
ảnh
file tạm
asset tạm
response từ server
```

---

```text
/data/data/<package>/code_cache/
```

Dùng cho:

```text
dex tối ưu
dynamic loaded code
compiled artifact
runtime code cache
```

---

```text
/data/data/<package>/databases/
```

Dùng cho:

```text
SQLite
Room database
Realm
dữ liệu user
dữ liệu đồng bộ từ server
```

---

```text
/data/data/<package>/shared_prefs/
```

Dùng cho:

```text
token
config
feature flag
trạng thái login
setting app
```

---

```text
/data/data/<package>/app_webview/
```

Dùng cho:

```text
WebView cache
cookie
localStorage
IndexedDB
JS/CSS/HTML cache
```

---

```text
/sdcard/Android/data/<package>/
```

Dùng cho:

```text
media
downloaded asset
cache ngoài
log
document
ảnh/video tải về
```

---

# 5. Công cụ sử dụng

## 5.1. Công cụ tải APK

### apkeep

Dùng để tải APK từ các nguồn như:

```text
Google Play
APKPure
F-Droid
Huawei AppGallery
```

Phù hợp khi muốn tự động tải app theo package name.

Ví dụ:

```bash
apkeep -a com.example.app -d google-play -e "email@gmail.com" -t "AAS_TOKEN" ./downloads
```

Ưu điểm:

```text
Có thể tự động hóa
Dùng được trong script định kỳ
Hỗ trợ nhiều nguồn
Phù hợp tải APK phục vụ lab/pentest
```

Nhược điểm:

```text
Google Play cần credential/token
Cần quản lý tài khoản cẩn thận
Không nên dùng cho app không có quyền kiểm thử
```

---

### Google Play Developer API

Đây là phương án tốt nhất nếu app thuộc tài khoản Play Console của bạn.

Ưu điểm:

```text
Chính thống
Phù hợp app nội bộ/do team sở hữu
Tự động hóa tốt
Tải đúng artifact từ hệ thống phát hành
```

Khuyến nghị:

```text
Ưu tiên Google Play Developer API cho quy trình chính thức.
Dùng apkeep như phương án phụ hoặc môi trường lab.
```

---

## 5.2. Công cụ cài split APK

### adb install-multiple

Dùng để cài app bằng bộ split APK gốc:

```bash
adb install-multiple base.apk split_config.arm64_v8a.apk split_config.xxhdpi.apk split_config.vi.apk
```

Ưu điểm:

```text
Gần giống cách CH Play cài app
Không cần merge
Không cần ký lại
Phù hợp phân tích động
```

---

### bundletool

Dùng khi có file:

```text
.aab
.apks
```

Ví dụ:

```bash
java -jar bundletool.jar install-apks --apks=app.apks
```

Phù hợp khi làm việc với Android App Bundle hoặc generated APK set.

---

## 5.3. Công cụ merge split APK

### AntiSplit-M

Dùng để merge:

```text
APKS
XAPK
APKM
base.apk + split_config.*.apk
```

Ưu điểm:

```text
Dễ dùng
Có GUI Android
Merge nhanh
Phù hợp thao tác thủ công
```

Nhược điểm:

```text
Không phù hợp automation hàng loạt
File sau merge không đảm bảo chạy đúng
Có thể phải ký lại
Có thể lỗi nếu app check signature/integrity
```

---

### split-apks-merger

Dùng để merge split APK sau khi xử lý bằng apktool.

Ưu điểm:

```text
Kiểm soát sâu
Phù hợp reverse engineering
Hữu ích khi cần phân tích resource/manifest
```

Nhược điểm:

```text
Khó dùng hơn
Có thể cần sửa tay AndroidManifest.xml
Không đảm bảo APK merge chạy giống bản gốc
```

---

## 5.4. Công cụ phân tích tĩnh

```text
jadx-gui
apktool
MobSF
Ghidra
strings
readelf
nm
apksigner
apkid
aapt
```

Mục tiêu:

```text
Đọc mã Java/Kotlin decompile
Xem AndroidManifest.xml
Kiểm tra permission
Kiểm tra exported component
Kiểm tra deeplink
Kiểm tra WebView
Kiểm tra hardcoded secret
Kiểm tra API endpoint
Kiểm tra network security config
Kiểm tra certificate pinning
Kiểm tra native library
Kiểm tra obfuscation
```

---

## 5.5. Công cụ phân tích động

```text
Android Emulator
adb
Burp Suite
Frida
objection
logcat
MobSF Dynamic Analyzer
mitmproxy
Wireshark
```

Mục tiêu:

```text
Quan sát request/response API
Kiểm tra token/session
Kiểm tra TLS/certificate pinning
Kiểm tra local storage
Kiểm tra deeplink
Kiểm tra intent/broadcast/service
Kiểm tra root/debug/frida detection
Kiểm tra logcat có lộ dữ liệu nhạy cảm không
```

---

# 6. Phương thức phân tích đề xuất

## 6.1. Phân tích tĩnh

Có thể dùng:

```text
base.apk
split_config.*.apk
split_feature_*.apk
merged.apk
```

Trong đó:

```text
base.apk + split APK gốc = artifact chuẩn để lưu
merged.apk = artifact phụ để đọc code thuận tiện
```

Quy trình:

```text
1. Pull/tải base.apk và split APK
2. Tính hash SHA256
3. Lưu artifact gốc
4. Merge nếu cần để đọc code dễ hơn
5. Mở bằng jadx/apktool/MobSF
6. Ghi nhận findings
```

Ví dụ:

```bash
jadx-gui merged.apk
apktool d base.apk -o base_src
apktool d split_config.arm64_v8a.apk -o split_abi_src
```

---

## 6.2. Phân tích động

Không nên ưu tiên chạy `merged.apk`.

Nên dùng:

```text
App cài trực tiếp từ CH Play
hoặc bộ split APK gốc cài bằng adb install-multiple
```

Quy trình:

```text
1. Cài app bằng CH Play hoặc adb install-multiple
2. Chạy app và login
3. Mở các chức năng chính
4. Dùng Burp để quan sát traffic
5. Dùng logcat để quan sát runtime log
6. Dùng Frida để hook/observe behavior
7. Pull thêm component nếu app tải dynamic module
```

---

# 7. Kết hợp merged APK và Frida trên app chính

Phương án hợp lý:

```text
Dùng merged.apk để phân tích tĩnh.
Dùng app chính để phân tích động.
Dùng Frida attach trực tiếp vào app chính.
```

Mô hình:

```text
merged.apk
→ đọc code
→ tìm class/method/security check
→ viết Frida script

app chính từ CH Play hoặc install-multiple
→ chạy runtime thật
→ attach Frida
→ kiểm tra hành vi thực tế
```

Không cần cài `merged.apk` để dynamic test.

Lý do:

```text
App chính giữ đúng chữ ký
Giữ đúng split structure
Giữ behavior gần production
Kết quả kiểm thử ít sai lệch hơn
```

---

# 8. Vấn đề signature check và bypass

Một số app có thể kiểm tra:

```text
App signature
Installer source
Play Integrity
Package integrity
Anti-tamper
Root detection
Debugger detection
Frida detection
```

Nếu APK bị merge hoặc ký lại, app có thể:

```text
Không cài được
Crash
Không login được
Mất chức năng
Bị server từ chối
Phát hiện tamper
```

## Khuyến nghị

Không nên sửa production APK để bypass signature check rồi dùng làm kết quả kiểm thử chính thức.

Nên tạo build riêng:

```text
productionRelease
securityTestingRelease
```

Ví dụ:

```text
productionRelease:
- Bật signature check
- Bật anti-tamper
- Bật Play Integrity
- Dùng production API
- Không debug

securityTestingRelease:
- Cho phép proxy
- Cho phép user CA nếu cần
- Dùng staging API
- Có thể giảm anti-debug cho pentest
- Có log kiểm thử phù hợp
- Vẫn giữ logic nghiệp vụ chính
```

---

# 9. Góc nhìn exploit/repack

Ở góc độ exploit, attacker có thể cố:

```text
Thu thập base APK
Thu thập split APK
Thu thập dynamic feature
Thu thập plugin/dex/js/config
Merge/repack APK
Hook runtime bằng Frida
Patch một số check local
```

Tuy nhiên, để tạo ra một app chạy giống bản gốc là khó nếu app có bảo vệ tốt.

Lý do:

```text
Chữ ký thay đổi
Hash thay đổi
Resource/path thay đổi
Installer source thay đổi
Play Integrity fail
Server-side validation fail
Dynamic loading path sai
Anti-tamper phát hiện
```

Biện pháp phòng vệ nên có:

```text
Signature check nhiều lớp
Server-side integrity validation
Play Integrity API
Certificate pinning
Không tin config local
Không lưu secret trong app
Obfuscation/R8/ProGuard
Native hardening
Tamper detection
Runtime hook detection ở mức hợp lý
```

---

# 10. Quy trình kiểm tra component trước/sau khi chạy app

## Bước 1: Kiểm tra APK trước khi chạy

```bash
adb shell pm path com.example.app > before_paths.txt
```

## Bước 2: Chạy app và mở các chức năng chính

Ví dụ:

```text
Login
Home
Profile
Payment
Chat
Map
QR scan
Notification
Settings
```

## Bước 3: Kiểm tra lại APK/split sau khi chạy

```bash
adb shell pm path com.example.app > after_paths.txt
```

## Bước 4: So sánh

```bash
diff before_paths.txt after_paths.txt
```

Nếu có thêm:

```text
split_feature_*.apk
```

nghĩa là app đã tải thêm dynamic feature module.

---

## Bước 5: Kiểm tra app data

Với rooted emulator:

```bash
adb shell su -c "find /data/data/com.example.app -type f" > after_files.txt
```

Tìm file đặc biệt:

```bash
adb shell su -c "find /data/data/com.example.app -type f \( -name '*.dex' -o -name '*.jar' -o -name '*.so' -o -name '*.apk' -o -name '*.js' -o -name '*.json' \)"
```

---

# 11. Pipeline hằng tháng đề xuất

```text
1. Chuẩn bị danh sách package name
2. Tải APK/split APK từ CH Play hoặc Play Developer API
3. Lưu artifact gốc
4. Ghi metadata: package, versionName, versionCode, SHA256
5. Cài app bằng CH Play hoặc adb install-multiple
6. Chạy app và mở các chức năng chính
7. Pull thêm split/dynamic feature nếu có
8. Pull app data nếu cần phân tích runtime
9. Merge APK nếu cần để hỗ trợ static analysis
10. Phân tích tĩnh bằng jadx/apktool/MobSF
11. Phân tích động bằng Burp/Frida/logcat
12. Tổng hợp findings
13. So sánh với tháng trước
14. Xuất báo cáo bảo mật
```

---

# 12. Cấu trúc thư mục lưu trữ đề xuất

```text
android-security-monthly-review/
├── apps/
│   ├── com.example.app1/
│   │   ├── 2026-05/
│   │   │   ├── original/
│   │   │   │   ├── base.apk
│   │   │   │   ├── split_config.arm64_v8a.apk
│   │   │   │   └── split_config.xxhdpi.apk
│   │   │   ├── dynamic-features/
│   │   │   │   └── split_feature_payment.apk
│   │   │   ├── runtime-data/
│   │   │   │   ├── databases/
│   │   │   │   ├── shared_prefs/
│   │   │   │   └── files/
│   │   │   ├── merged/
│   │   │   │   └── merged.apk
│   │   │   ├── static-analysis/
│   │   │   │   ├── jadx/
│   │   │   │   ├── apktool/
│   │   │   │   └── mobsf/
│   │   │   ├── dynamic-analysis/
│   │   │   │   ├── burp/
│   │   │   │   ├── frida/
│   │   │   │   └── logcat/
│   │   │   └── report/
│   │   │       └── security-report.md
├── scripts/
├── tools/
└── reports/
```

---

# 13. Metadata nên lưu mỗi tháng

```json
{
  "packageName": "com.example.app",
  "versionName": "1.2.0",
  "versionCode": "120",
  "downloadDate": "2026-05-17",
  "source": "Google Play",
  "installMethod": "adb install-multiple",
  "files": [
    {
      "name": "base.apk",
      "sha256": "..."
    },
    {
      "name": "split_config.arm64_v8a.apk",
      "sha256": "..."
    },
    {
      "name": "split_config.xxhdpi.apk",
      "sha256": "..."
    }
  ]
}
```

---

# 14. Nội dung báo cáo đầu ra

Mỗi báo cáo tháng nên có:

```text
1. Thông tin app
2. Phiên bản kiểm thử
3. Artifact đã kiểm thử
4. Hash SHA256
5. Môi trường kiểm thử
6. Phương pháp cài đặt
7. Kết quả phân tích tĩnh
8. Kết quả phân tích động
9. Các component phát sinh sau runtime
10. Danh sách lỗ hổng phát hiện
11. Mức độ ảnh hưởng
12. Bằng chứng
13. Nguyên nhân cốt lõi
14. Phương án khắc phục
15. So sánh với tháng trước
```

Mẫu finding:

```text
Tên lỗi:
Mức độ:
Mô tả:
Tác động:
Bằng chứng:
Nguyên nhân cốt lõi:
Phương án khắc phục:
Trạng thái:
```

---

# 15. Kết luận tổng hợp

Phương án phù hợp nhất cho project của bạn là:

```text
Static analysis:
- Dùng base.apk
- Dùng split_config.*.apk
- Dùng split_feature_*.apk nếu có
- Có thể dùng merged.apk để đọc code thuận tiện hơn

Dynamic analysis:
- Không ưu tiên chạy merged.apk
- Chạy app chính từ CH Play
- Hoặc cài bộ split APK gốc bằng adb install-multiple
- Dùng Frida/Burp/logcat trên app chính

Runtime component:
- Kiểm tra /data/app nếu có thêm split APK
- Kiểm tra /data/data nếu app tải thêm config, plugin, dex, js, database, cache

Signature/integrity:
- Không nên sửa production APK để bypass làm kết quả chính thức
- Nên có securityTestingRelease build riêng cho pentest định kỳ
```

Tóm lại:

```text
Merged APK = phục vụ đọc code và phân tích tĩnh.
Original app = phục vụ phân tích động.
Frida = dùng để quan sát/hook runtime trên app thật.
App data = nơi chứa dữ liệu/component tải sau khi chạy.
Split APK = cần lưu nguyên bản để đảm bảo tính chính xác của kiểm thử.
```
