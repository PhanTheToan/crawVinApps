# SKILLS.md — Quy trình pull, kiểm tra, merge và đóng gói APK/split APK Android

Tài liệu này mô tả lại quy trình đã thực hiện để phân tích app Android dạng split APK trên emulator đã root. Mục tiêu là tạo một bundle phân tích có cấu trúc rõ ràng, gồm APK gốc, APK merge, dữ liệu runtime trong `/data/data`, log công cụ và metadata.

Ví dụ app đã thực hiện: V-app — package `vn.vsf.app.prod`.

---

## 1. Điều kiện chuẩn bị

### Thiết bị

- Android Emulator/AVD đã bật.
- Thiết bị đã root, có thể dùng `adb shell su -c ...`.
- App đã được cài từ Google Play hoặc nguồn chính thức.

### Công cụ cần có

- `adb`
- `apktool`
- `jadx`
- Android build-tools:
  - `aapt`
  - `aapt2`
  - `zipalign`
  - `apksigner`
- Python 3 nếu dùng script merge phụ trợ.
- Optional:
  - `split-apks-merger`
  - `APKEditor`
  - `AntiSplit-M`
  - `sqlite3`

### Kiểm tra nhanh công cụ

```bash
adb devices
apktool --version
command -v jadx || true
command -v aapt || true
command -v zipalign || true
command -v apksigner || true
```

---

## 2. Xác định package app

Nếu chưa biết package name, liệt kê app bên thứ ba:

```bash
adb shell pm list packages -3 | sort
```

Có thể lọc theo keyword:

```bash
adb shell pm list packages -3 | grep -i -E 'vin|vapp|pearl|vingroup|vsf'
```

Ví dụ package tìm được:

```text
vn.vsf.app.prod
```

Gán biến dùng lại:

```bash
PACKAGE=vn.vsf.app.prod
```

---

## 3. Kiểm tra thông tin package trước khi chạy app

### Xem APK/split APK đang cài

```bash
adb shell pm path "$PACKAGE"
```

Ví dụ kết quả:

```text
package:/data/app/.../base.apk
package:/data/app/.../split_config.arm64_v8a.apk
package:/data/app/.../split_config.xxhdpi.apk
```

### Xem metadata package

```bash
adb shell dumpsys package "$PACKAGE" | grep -E 'Package \[|versionCode|versionName|firstInstallTime|lastUpdateTime|installerPackageName|signatures|pkgFlags|privateFlags|targetSdk' | head -120
```

Các trường cần ghi nhận:

- `packageName`
- `versionName`
- `versionCode`
- `targetSdk`
- `installerPackageName`
- `firstInstallTime`
- `lastUpdateTime`
- signature summary

---

## 4. Chụp baseline trước khi bật app

Mục tiêu là biết app có file gì trước runtime.

```bash
OUT=before_snapshot
mkdir -p "$OUT"

adb shell pm path "$PACKAGE" > "$OUT/pm_path.txt"
adb shell dumpsys package "$PACKAGE" > "$OUT/package_dumpsys.txt"

adb shell su -c "find /data/data/$PACKAGE -type f -printf '%T@ %s %p\n' 2>/dev/null | sort" > "$OUT/data_files.txt"
adb shell su -c "find /sdcard/Android/data/$PACKAGE -type f -printf '%T@ %s %p\n' 2>/dev/null | sort" > "$OUT/external_files.txt"
```

Nếu app chưa từng bật, `/data/data/<package>` có thể trống hoặc gần như trống.

---

## 5. Bật app lần đầu và chờ khởi tạo

### Xác định launcher activity

```bash
adb shell cmd package resolve-activity --brief "$PACKAGE"
```

### Bật app

```bash
adb shell monkey -p "$PACKAGE" -c android.intent.category.LAUNCHER 1
sleep 8
```

### Kiểm tra activity đang foreground

```bash
adb shell dumpsys activity activities | grep -E 'topResumedActivity|mResumedActivity' | head
```

---

## 6. Chụp snapshot sau khi chạy app

```bash
OUT=after_snapshot
mkdir -p "$OUT"

adb shell pm path "$PACKAGE" > "$OUT/pm_path.txt"
adb shell su -c "find /data/data/$PACKAGE -type f 2>/dev/null | sort" > "$OUT/data_file_paths.txt"
adb shell su -c "find /sdcard/Android/data/$PACKAGE -type f 2>/dev/null | sort" > "$OUT/external_file_paths.txt"
adb shell su -c "du -a /data/data/$PACKAGE 2>/dev/null | sort -n | tail -120" > "$OUT/data_sizes.txt"
```

Tìm các file runtime đáng chú ý:

```bash
adb shell su -c "find /data/data/$PACKAGE /sdcard/Android/data/$PACKAGE -type f \( \
  -name '*.dex' -o -name '*.jar' -o -name '*.so' -o -name '*.apk' -o \
  -name '*.js' -o -name '*.json' -o -name '*.html' -o -name '*.css' -o \
  -name '*.db' -o -name '*.sqlite' -o -name '*.xml' \
\) 2>/dev/null | sort" > "$OUT/special_files.txt"
```

So sánh trước/sau:

```bash
diff -u before_snapshot/pm_path.txt after_snapshot/pm_path.txt || true
comm -13 before_snapshot/data_files.txt after_snapshot/data_file_paths.txt || true
```

Ghi nhận:

- Có thêm `split_feature_*.apk` không.
- Có dynamic `.dex`, `.jar`, `.so`, `.apk`, `.js`, `.json` không.
- Có database/prefs/runtime cache mới không.

---

## 7. Pull APK/split APK gốc

Tạo thư mục làm việc:

```bash
WORK=vapp_merge_work
ORIG=$WORK/original
mkdir -p "$ORIG"
```

Pull đúng các path từ `pm path`:

```bash
adb shell pm path "$PACKAGE" | sed 's/package://' > "$WORK/device_apk_paths.txt"

while IFS= read -r path; do
  name=$(basename "$path")
  adb pull "$path" "$ORIG/$name"
done < "$WORK/device_apk_paths.txt"
```

Tính hash:

```bash
shasum -a 256 "$ORIG"/*.apk > "$WORK/original_sha256.txt"
```

---

## 8. Kiểm tra nội dung split APK

Liệt kê nhanh từng APK:

```bash
unzip -Z1 "$ORIG/base.apk" | head
unzip -Z1 "$ORIG/split_config.arm64_v8a.apk" | head
unzip -Z1 "$ORIG/split_config.xxhdpi.apk" | head
```

Tổng hợp theo loại file:

```bash
APK="$ORIG/split_config.xxhdpi.apk"
unzip -Z1 "$APK" | awk -F/ '{print $1}' | sort | uniq -c
unzip -Z1 "$APK" | awk 'BEGIN{FS="."} /\./{print tolower($NF)} !/\./{print "[noext]"}' | sort | uniq -c | sort -nr
```

Nhận định thường gặp:

- `base.apk`: DEX, manifest, resource chính, asset chính.
- `split_config.arm64_v8a.apk`: native `.so` cho ARM64.
- `split_config.xxhdpi.apk`: resource density, ảnh/XML UI; thường không chứa code.

---

## 9. Merge APK bằng apktool + jadx fallback

### 9.1 Decompile base và ABI split

```bash
DEC=$WORK/decompiled
mkdir -p "$DEC"

apktool d -f "$ORIG/base.apk" -o "$DEC/base"
apktool d -f "$ORIG/split_config.arm64_v8a.apk" -o "$DEC/split_config.arm64_v8a"
```

### 9.2 Decode density split

Thử apktool trước:

```bash
apktool d -f "$ORIG/split_config.xxhdpi.apk" -o "$DEC/split_config.xxhdpi"
```

Nếu lỗi kiểu sau:

```text
UndefinedResObjectException: type spec: pkgId=0x7f, typeId=0x04
```

Dùng `jadx` fallback:

```bash
JADX_OUT=$WORK/jadx_xxhdpi
rm -rf "$JADX_OUT"
sh /Applications/Tools/jadx-1.5.5/bin/jadx -d "$JADX_OUT" --show-bad-code --no-src "$ORIG/split_config.xxhdpi.apk"
```

Resource sẽ nằm ở:

```text
$JADX_OUT/resources/res/
```

### 9.3 Copy native libs từ ABI split vào base

```bash
cp -R "$DEC/split_config.arm64_v8a/lib" "$DEC/base/"
```

Hoặc copy thủ công từng file nếu cần kiểm soát overwrite.

### 9.4 Copy resource từ density split vào base

Nếu dùng output của `jadx`:

```bash
JRES=$JADX_OUT/resources/res
cd "$JRES"
find . -type f | while IFS= read -r f; do
  case "$f" in
    './values/public.xml') continue ;;
  esac
  mkdir -p "$DEC/base/res/$(dirname "$f")"
  cp -f "$JRES/$f" "$DEC/base/res/$f"
done
```

### 9.5 Xử lý lỗi build resource thường gặp

#### Lỗi private Android style

Ví dụ:

```text
resource android:style/TextAppearance.Material.Notification.Reply is private
```

Patch sang style public:

```bash
perl -0pi -e 's/@android:style\/TextAppearance\.Material\.Notification\.Reply/@android:style\/TextAppearance.Material.Notification/g' \
  "$DEC/base/res/layout/number_picker_material.xml"
```

#### Lỗi `.9.png`

Nếu `aapt2` báo:

```text
top-left corner pixel must be either opaque white or transparent
file failed to compile
```

Với resource lấy từ `jadx`, có thể đổi `.9.png` thành `.png` cho bản merge phục vụ phân tích:

```bash
cd "$DEC/base/res"
find . -name '*.9.png' | while IFS= read -r f; do
  nf="${f%.9.png}.png"
  if [ ! -e "$nf" ]; then
    mv "$f" "$nf"
  else
    rm "$f"
  fi
done
```

#### Lỗi dummy/unknown resource

Một số file có thể cần bỏ qua theo blacklist:

```bash
rm -f "$DEC/base/res/values-hdpi/styles.xml"
rm -f "$DEC/base/res/values-xhdpi/drawables.xml"
```

### 9.6 Patch manifest để APK merge bớt phụ thuộc split

```bash
cp "$DEC/base/AndroidManifest.xml" "$DEC/base/AndroidManifest.xml.before_merge_patch"

perl -0pi -e 's/ android:requiredSplitTypes="[^"]*"//g; s/ android:splitTypes="[^"]*"//g; s/<meta-data android:name="com\.android\.vending\.splits\.required" android:value="true"\/>/<meta-data android:name="com.android.vending.splits.required" android:value="false"\/>/g' \
  "$DEC/base/AndroidManifest.xml"
```

### 9.7 Build APK merge

```bash
apktool b "$DEC/base" -o "$WORK/v-app_merge-unsigned.apk"
```

### 9.8 Zipalign và ký debug

```bash
BUILD_TOOLS=$HOME/Library/Android/sdk/build-tools/36.1.0
UNSIGNED=$WORK/v-app_merge-unsigned.apk
ALIGNED=$WORK/v-app_merge-aligned.apk
SIGNED=$WORK/v-app_merge.apk

"$BUILD_TOOLS/zipalign" -p -f 4 "$UNSIGNED" "$ALIGNED"

"$BUILD_TOOLS/apksigner" sign \
  --ks "$HOME/.android/debug.keystore" \
  --ks-key-alias androiddebugkey \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$SIGNED" \
  "$ALIGNED"

"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$SIGNED"
```

Lưu ý: APK merge đã bị ký lại bằng debug key, không tương đương chữ ký Google Play.

---

## 10. Đọc nhanh database runtime

Nếu thiết bị không có `sqlite3`, pull DB về máy host.

### Copy DB từ app data ra `/data/local/tmp`

```bash
adb shell 'su -c "rm -rf /data/local/tmp/app_dbs && mkdir -p /data/local/tmp/app_dbs && cp /data/data/vn.vsf.app.prod/databases/* /data/local/tmp/app_dbs/ && chmod -R 777 /data/local/tmp/app_dbs"'
adb pull /data/local/tmp/app_dbs ./runtime_dbs
```

### Xem bảng và số dòng

```bash
DBROOT=runtime_dbs/app_dbs
for db in "$DBROOT"/*; do
  case "$(basename "$db")" in
    *-wal|*-shm|*-journal) continue ;;
  esac
  echo "===== $(basename "$db") ====="
  sqlite3 "$db" ".tables" 2>&1 || true
  sqlite3 "$db" "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;" 2>&1 || true
done
```

Không dump token/PII thô nếu không cần thiết. Ưu tiên schema, bảng, số dòng và sample đã redact.

---

## 11. Đóng gói cấu trúc audit chuẩn

Cấu trúc đề xuất:

```text
android-security-monthly-review/
└── apps/
    └── <package>/
        └── <YYYY-MM>/
            ├── README.md
            ├── metadata.json
            ├── package_info.txt
            ├── original/
            │   ├── base.apk
            │   ├── split_config.arm64_v8a.apk
            │   ├── split_config.xxhdpi.apk
            │   ├── pm_path.txt
            │   ├── device_apk_paths.txt
            │   └── sha256.txt
            ├── merged/
            │   ├── v-app_merge.apk
            │   ├── v-app_merge-unsigned.apk
            │   └── sha256.txt
            ├── runtime-data/
            │   ├── databases/
            │   ├── shared_prefs/
            │   ├── files/
            │   ├── cache/
            │   ├── code_cache/
            │   ├── no_backup/
            │   ├── app_google_tagmanager/
            │   ├── oat/
            │   ├── external/
            │   ├── file_manifest.txt
            │   └── sha256.txt
            ├── static-analysis/
            │   ├── apktool-base/
            │   ├── apktool-arm64/
            │   └── jadx-xxhdpi/
            ├── logs/
            └── report/
```

### Tạo thư mục

```bash
ROOT=android-security-monthly-review/apps/$PACKAGE/2026-05
mkdir -p "$ROOT"/{original,merged,runtime-data/{databases,shared_prefs,files,cache,code_cache,no_backup,app_google_tagmanager,oat,external},static-analysis/{apktool-base,apktool-arm64,jadx-xxhdpi},logs,report}
```

### Copy APK và hash

```bash
cp "$ORIG"/*.apk "$ROOT/original/"
cp "$WORK/device_apk_paths.txt" "$ROOT/original/device_apk_paths.txt"
adb shell pm path "$PACKAGE" > "$ROOT/original/pm_path.txt"
cp "$WORK/v-app_merge.apk" "$ROOT/merged/"

(cd "$ROOT" && shasum -a 256 original/*.apk > original/sha256.txt)
(cd "$ROOT" && shasum -a 256 merged/*.apk > merged/sha256.txt)
```

### Export runtime data

```bash
adb shell 'su -c "rm -rf /data/local/tmp/app_runtime_export && mkdir -p /data/local/tmp/app_runtime_export && \
cp -a /data/data/vn.vsf.app.prod/databases /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/shared_prefs /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/files /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/cache /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/code_cache /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/no_backup /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/app_google_tagmanager /data/local/tmp/app_runtime_export/ 2>/dev/null; \
cp -a /data/data/vn.vsf.app.prod/oat /data/local/tmp/app_runtime_export/ 2>/dev/null; \
chmod -R 777 /data/local/tmp/app_runtime_export"'

adb pull /data/local/tmp/app_runtime_export "$ROOT/runtime-data/_pulled"
```

Sau đó di chuyển các thư mục con vào `runtime-data/` và tạo manifest:

```bash
find "$ROOT/runtime-data" -type f | sed "s#$ROOT/runtime-data/##" | sort > "$ROOT/runtime-data/file_manifest.txt"
(cd "$ROOT" && find runtime-data -type f ! -name sha256.txt -print0 | xargs -0 shasum -a 256 > runtime-data/sha256.txt)
```

---

## 12. Metadata và README

### `metadata.json` mẫu

```json
{
  "packageName": "vn.vsf.app.prod",
  "appName": "V-app",
  "versionName": "2.1.1",
  "versionCode": "301633",
  "targetSdk": 36,
  "source": "Google Play / emulator pull",
  "installerPackageName": "com.android.vending",
  "collectionDate": "2026-05-17",
  "environment": {
    "device": "emulator-5554",
    "rooted": true,
    "timezone": "Asia/Ho_Chi_Minh"
  },
  "originalApks": [
    "original/base.apk",
    "original/split_config.arm64_v8a.apk",
    "original/split_config.xxhdpi.apk"
  ],
  "mergedApk": "merged/v-app_merge.apk",
  "runtimeData": "runtime-data/",
  "staticAnalysis": "static-analysis/"
}
```

### Nội dung README nên có

- Package/version/source.
- Mô tả từng thư mục.
- Danh sách APK gốc.
- Đường dẫn APK merge.
- Lưu ý APK merge đã repack/debug-signed.
- Hash files.
- Runtime data đã pull sau bước nào.

---

## 13. Kiểm tra cuối

```bash
ROOT=android-security-monthly-review/apps/$PACKAGE/2026-05

find "$ROOT" -maxdepth 2 -mindepth 1 -print | sort
du -sh "$ROOT"/* | sort -h

cat "$ROOT/original/sha256.txt"
cat "$ROOT/merged/sha256.txt"
find "$ROOT/runtime-data" -type f | wc -l
```

Checklist:

- Có đủ APK gốc trong `original/`.
- Có APK merge trong `merged/`.
- Có runtime data sau khi chạy app.
- Có `metadata.json`, `README.md`, `package_info.txt`.
- Có hash tương đối, không trỏ nhầm path workspace cũ.
- Có logs công cụ để truy vết lỗi merge/decode.

---

## 14. Nguyên tắc phân tích

- Dùng APK/split gốc để làm nguồn sự thật.
- Dùng APK merge để tiện phân tích tĩnh hoặc thử nghiệm phụ trợ.
- Không coi APK merge là bản runtime chuẩn vì đã thay đổi cấu trúc và chữ ký.
- Nếu app có signature check, Play Integrity, anti-tamper hoặc server-side validation, APK merge có thể crash hoặc bị từ chối.
- Khi đọc runtime data, tránh dump token/PII thô; ưu tiên schema, hash, số dòng, tên bảng và sample đã redact.

---

## 15. Kết quả kỳ vọng

Sau quy trình này sẽ có một bundle audit có thể tái sử dụng cho phân tích định kỳ:

```text
original APK/split APK
merged APK
runtime data sau khi chạy
static-analysis output
logs công cụ
metadata/hash
report folder
```

Bundle này giúp so sánh phiên bản theo tháng, phân tích mã nguồn, phân tích resource, kiểm tra runtime behavior và lưu bằng chứng có hệ thống.
