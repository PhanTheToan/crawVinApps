# SUMMARY.md — Tóm tắt phiên phân tích V-app

File này tóm tắt toàn bộ thông tin đã thực hiện để các phiên Codex sau có thể tiếp tục công việc mà không cần đọc lại toàn bộ log hội thoại.

---

## 1. Bối cảnh

Người dùng yêu cầu kiểm tra app Android dạng split APK trên AVD emulator đã root, theo hướng dẫn trong `docs.md`:

- Kiểm tra APK/split APK trước khi bật app.
- Bật app lần đầu rồi kiểm tra file runtime mới sinh trong `/data/data`.
- Pull APK gốc về máy.
- Merge split APK thành APK tiện cho test/phân tích.
- Đóng gói lại artifact theo cấu trúc audit hợp lý.
- Viết lại quy trình thành `SKILLS.md`.

---

## 2. App đã phân tích

App chính trong phiên này:

```text
App: V-app
Package: vn.vsf.app.prod
VersionName: 2.1.1
VersionCode: 301633
Target SDK: 36
Installer: com.android.vending
Device: emulator-5554
Device state: rooted
Collection date: 2026-05-17
Timezone: Asia/Ho_Chi_Minh
```

Package khác đã từng kiểm tra trước đó:

```text
vn.vingroup.lmsvinpearl
```

Nhưng bundle audit chính được tạo cho:

```text
vn.vsf.app.prod
```

---

## 3. APK/split APK gốc của V-app

Khi chưa bật app, `pm path vn.vsf.app.prod` trả về 3 APK:

```text
base.apk
split_config.arm64_v8a.apk
split_config.xxhdpi.apk
```

Không thấy dynamic feature dạng:

```text
split_feature_*.apk
```

APK gốc đã được pull về bundle tại:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/original/
```

Các file chính:

```text
original/base.apk
original/split_config.arm64_v8a.apk
original/split_config.xxhdpi.apk
original/sha256.txt
original/pm_path.txt
original/device_apk_paths.txt
```

Hash APK gốc:

```text
d391cf46e0d552497c31aea864208fb074ec52754d9883667ad7952f19b85fb1  original/base.apk
79d989f4e580deb58cccee3503bb036b16958702629c8a454610da2661f0cb2e  original/split_config.arm64_v8a.apk
1b3bbd81635182a5d27b778dc3f1e7c734ef4780da3373b3d4840bacc647ce20  original/split_config.xxhdpi.apk
```

---

## 4. Runtime data sau khi bật app

Trước khi bật app:

```text
/data/data/vn.vsf.app.prod: 0 file runtime đáng kể
/sdcard/Android/data/vn.vsf.app.prod: 0 file
```

Sau khi bật app bằng launcher:

```bash
adb shell monkey -p vn.vsf.app.prod -c android.intent.category.LAUNCHER 1
```

Foreground activity:

```text
vn.vsf.app.prod/vn.vsf.app.MainActivity
```

Sau lần chạy đầu app sinh khoảng 86 file runtime, hiện bundle có 89 file gồm manifest/hash phụ trợ.

Runtime data đã được pull về:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/runtime-data/
```

Các thư mục quan trọng:

```text
runtime-data/databases/
runtime-data/shared_prefs/
runtime-data/files/
runtime-data/cache/
runtime-data/code_cache/
runtime-data/no_backup/
runtime-data/app_google_tagmanager/
runtime-data/oat/
runtime-data/external/
runtime-data/file_manifest.txt
runtime-data/sha256.txt
```

External data:

```text
/sdcard/Android/data/vn.vsf.app.prod: không có file
```

---

## 5. Database runtime đã đọc thử

Các DB/file DB phát hiện:

```text
databases/chat_agent.db
databases/chat_event_queue.db
databases/clevertap
databases/com.google.android.datatransport.events
databases/dev_console.db
databases/google_app_measurement_local.db
databases/snowplowEvents-sp1.sqlite
files/mbgl-offline.db
files/stash/.../growth_book_flags/data.mdb
```

Kết quả đọc nhanh:

- `clevertap`
  - Có bảng `userEventLogs` với 3 dòng.
  - Event thấy:
    - `App Launched`
    - `ForceUpdateInAppEvent_Android`
    - `deferred_deeplink_received`
- `com.google.android.datatransport.events`
  - Có `transport_contexts`: 1 dòng backend `cct`.
  - Có `global_log_event_state`: 1 dòng.
  - Event/payload chính đang 0 dòng.
- `chat_event_queue.db`
  - Bảng `events`: 0 dòng.
- `dev_console.db`
  - `events`: 0 dòng.
  - `preferences`: 0 dòng.
- `google_app_measurement_local.db`
  - `messages`: 0 dòng.
- `snowplowEvents-sp1.sqlite`
  - `events`: 0 dòng.
- `mbgl-offline.db`
  - Mapbox/MapLibre offline tables: 0 dòng.
- `chat_agent.db`
  - Không đọc được bằng SQLite thường.
  - Header không phải `SQLite format 3`.
  - Khả năng là encrypted/custom storage; app có `libsqlcipher.so` và `libobjectbox-jni.so`, cần phân tích thêm nếu muốn đọc sâu.
- `growth_book_flags/data.mdb`
  - Không phải SQLite, có vẻ LMDB/MDB/ObjectBox-like store.
  - Strings thấy feature flags:
    - `enable_signin_passkey_option = false`
    - `disable_guest_mode = false`
    - `enable_miniapp_v2_runtime = default`

Lưu ý: Không dump token/PII thô trong phiên này.

---

## 6. Nội dung `split_config.xxhdpi.apk`

`split_config.xxhdpi.apk` chủ yếu chứa resource UI/density, không chứa code chính.

Tổng quan:

```text
AndroidManifest.xml
resources.arsc
stamp-cert-sha256
META-INF/*
res/*
```

Thống kê loại file:

```text
119 xml
68 png
6 webp
1 arsc
META-INF signature files
```

Không thấy:

```text
classes.dex
*.so
*.js
```

Resource đáng chú ý:

```text
ExoPlayer/Media3 icons
MapLibre icons/assets
Google Sign-in UI
uCrop/crop image icons
face/eKYC UI assets
React Navigation icons
```

Nhận định:

- Ít hữu ích cho phân tích mã nguồn logic.
- Hữu ích cho phân tích UI/resource, SDK footprint, asset eKYC/MapLibre/Media3.
- Có ích để APK merge đầy đủ hơn về giao diện.

---

## 7. Vấn đề merge `split_config.xxhdpi.apk`

`apktool 3.0.1` decode `split_config.xxhdpi.apk` bị lỗi:

```text
UndefinedResObjectException: type spec: pkgId=0x7f, typeId=0x04
```

Đã thử nhưng vẫn lỗi:

```text
apktool d bình thường
apktool d --keep-broken-res
apktool if base.apk rồi decode split
```

Nguyên nhân khả dĩ:

- Đây là density split phụ thuộc resource table của `base.apk`.
- Split không phải APK độc lập hoàn chỉnh.
- `apktool` không resolve được resource table/type spec của split này.
- App target SDK 36, resource format/split structure có thể mới/phức tạp.

Cách khắc phục đã dùng thành công:

```text
Dùng jadx --no-src để decode resource của split_config.xxhdpi.apk.
Copy resource từ output jadx vào base/res.
Rename các file .9.png thành .png để tránh lỗi compile 9-patch.
Xóa một số file resource lỗi theo blacklist.
Build lại bằng apktool.
```

---

## 8. APK merge đã tạo

APK merge cuối cùng:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/merged/v-app_merge.apk
```

Hash:

```text
13e4c83c40ddc8b41b529dd191e69cd4883b2cb49b3bd7fd5cdbc202f941e95e  merged/v-app_merge.apk
```

APK merge đã gồm:

```text
base.apk
split_config.arm64_v8a.apk native libs
split_config.xxhdpi.apk resources decoded by jadx
```

Đã verify:

```text
apksigner verify: pass
Verified using APK Signature Scheme v3: true
```

Đã copy 40 native libs ARM64, ví dụ:

```text
libflutter.so
libapp.so
libsqlcipher.so
libanti.so
libtoolChecker.so
libreactnative.so
libmaplibre.so
libobjectbox-jni.so
libhermes.so
```

Đã thấy resource `xxhdpi` trong APK merge, ví dụ:

```text
res/drawable-xxhdpi/face_mask.webp
res/drawable-xxhdpi/maplibre_compass_icon.png
res/drawable-xxhdpi/node_modules_reactnavigation_elements_lib_module_assets_searchicon.png
```

Lưu ý quan trọng:

- APK merge đã bị repack và ký bằng debug key.
- Không tương đương Play Store APK về chữ ký/integrity.
- Nếu app có signature check, Play Integrity, anti-tamper, server-side validation thì APK merge có thể crash hoặc bị từ chối.
- Nên dùng APK/split gốc cho dynamic testing chính xác.

---

## 9. Bundle audit cuối cùng

Bundle đã được format tại:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05
```

Cấu trúc top-level:

```text
README.md
metadata.json
package_info.txt
original/
merged/
runtime-data/
static-analysis/
logs/
report/
```

Dung lượng lúc tạo:

```text
original/: ~262M
merged/: ~540M
runtime-data/: ~3.0M
static-analysis/: ~937M
logs/: ~212K
```

Số file:

```text
original: 6
merged: 4
runtime-data: 89
static-analysis: 51599
logs: 5
report: 0
```

File mô tả bundle:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/README.md
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/metadata.json
```

---

## 10. File quy trình đã viết

Đã tạo file quy trình chi tiết:

```text
SKILLS.md
```

Nội dung gồm 15 phần:

```text
1. Điều kiện chuẩn bị
2. Xác định package app
3. Kiểm tra thông tin package trước khi chạy app
4. Chụp baseline trước khi bật app
5. Bật app lần đầu và chờ khởi tạo
6. Chụp snapshot sau khi chạy app
7. Pull APK/split APK gốc
8. Kiểm tra nội dung split APK
9. Merge APK bằng apktool + jadx fallback
10. Đọc nhanh database runtime
11. Đóng gói cấu trúc audit chuẩn
12. Metadata và README
13. Kiểm tra cuối
14. Nguyên tắc phân tích
15. Kết quả kỳ vọng
```

Đường dẫn:

```text
/Applications/VinSOC/temp/SKILLS.md
```

---

## 11. Lệnh/đường dẫn quan trọng

Workspace hiện tại:

```text
/Applications/VinSOC/temp
```

Tool split-apks-merger user đã clone:

```text
/Applications/Tools/split-apks-merger
```

JADX đã dùng:

```text
/Applications/Tools/jadx-1.5.5/bin/jadx
```

Build tools đã dùng:

```text
/Users/mac/Library/Android/sdk/build-tools/36.1.0/zipalign
/Users/mac/Library/Android/sdk/build-tools/36.1.0/apksigner
```

APK merge workdir tạm:

```text
vapp_merge_work/
```

JADX output tạm cho xxhdpi:

```text
vapp_xxhdpi_tool_tests/jadx_out/resources/
```

Bundle chính nên dùng tiếp:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/
```

---

## 12. Khuyến nghị cho phiên tiếp theo

Nếu tiếp tục phân tích, nên bắt đầu từ bundle chính:

```text
android-security-monthly-review/apps/vn.vsf.app.prod/2026-05/
```

Các hướng tiếp theo hợp lý:

1. Mở `static-analysis/apktool-base/AndroidManifest.xml` để phân tích permission, exported component, deeplink.
2. Dùng `jadx`/`jadx-gui` mở `original/base.apk` hoặc `merged/v-app_merge.apk` để đọc code.
3. Phân tích native libs trong `merged/v-app_merge.apk` hoặc `original/split_config.arm64_v8a.apk`.
4. Kiểm tra `runtime-data/shared_prefs/` nhưng cần tránh dump token/PII thô.
5. Phân tích `chat_agent.db` theo hướng SQLCipher/ObjectBox/custom encrypted DB.
6. Dùng app Play Store/split gốc để dynamic test, không ưu tiên APK merge cho kết luận runtime chính thức.
7. Nếu cần cài APK merge, phải gỡ app gốc trước vì chữ ký khác.

---

## 13. Lưu ý bảo mật và pháp lý

- Chỉ phân tích app thuộc phạm vi được phép kiểm thử.
- Không công khai token, session, PII hoặc dữ liệu người dùng.
- APK merge/repack chỉ phục vụ phân tích nội bộ.
- Kết luận runtime chính thức nên dựa trên app gốc cài từ Google Play hoặc bộ split APK gốc cài bằng `adb install-multiple`.
