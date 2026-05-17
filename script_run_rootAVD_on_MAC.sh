#!/usr/bin/env bash
set -euo pipefail

ROOTAVD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTAVD_SH="$ROOTAVD_DIR/rootAVD.sh"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
info() { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
err() { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }

print_guide() {
  cat <<'GUIDE'
========================================
HƯỚNG DẪN SỬ DỤNG rootAVD HELPER
========================================

1) Chuẩn bị trước khi chạy
   - Mở sẵn Android Studio AVD/emulator cần root.
   - Bật Developer options và USB debugging trong emulator.
   - Đảm bảo adb nhận thiết bị ở trạng thái "device".

2) Khi script hỏi thông tin
   - Nếu có nhiều thiết bị, chọn đúng emulator/AVD cần root.
   - Nếu có nhiều ramdisk.img, chọn image khớp với AVD đang chạy:
     đúng Android API, đúng ABI và đúng loại image.
   - Ví dụ: android-34 / arm64-v8a / google_apis_playstore.

3) Khi Magisk hiện popup trong emulator
   - Nếu hỏi quyền notification: bấm Allow.
   - Nếu hiện "Requires Additional Setup": bấm OK và chờ reboot.
   - Nếu root chưa được cấp, mở Magisk > Superuser và bật quyền cho:
     [SharedUID] Shell hoặc com.android.shell.

4) Lưu ý quan trọng
   - Script này chỉ dùng cho Android Studio AVD/emulator, không root điện thoại thật.
   - rootAVD sẽ patch ramdisk.img và tạo file .backup.
   - Sau khi patch, emulator sẽ tắt; script sẽ cố gắng cold boot lại.
   - Nếu emulator không tự mở lại, hãy mở thủ công bằng Cold Boot Now.

5) Kiểm tra thành công
   adb shell su -c id
   Nếu thấy uid=0(root) là đã root thành công.

========================================

GUIDE
}

ask() {
  local prompt="$1" default="${2:-}" answer
  if [[ -n "$default" ]]; then
    read -r -p "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
  else
    read -r -p "$prompt: " answer
    printf '%s' "$answer"
  fi
}

ask_yes_no() {
  local prompt="$1" default="${2:-y}" answer suffix
  [[ "$default" == "y" ]] && suffix="Y/n" || suffix="y/N"
  while true; do
    read -r -p "$prompt [$suffix]: " answer
    answer="${answer:-$default}"
    case "${answer,,}" in
      y|yes) return 0 ;;
      n|no) return 1 ;;
      *) warn "Vui lòng nhập y hoặc n." ;;
    esac
  done
}

need_file() {
  if [[ ! -f "$1" ]]; then
    err "Không tìm thấy: $1"
    exit 1
  fi
}

find_android_home() {
  local candidates=()
  [[ -n "${ANDROID_HOME:-}" ]] && candidates+=("$ANDROID_HOME")
  [[ -n "${ANDROID_SDK_ROOT:-}" ]] && candidates+=("$ANDROID_SDK_ROOT")
  candidates+=("$HOME/Library/Android/sdk" "$HOME/Android/Sdk" "$HOME/Android/sdk")

  local dir
  for dir in "${candidates[@]}"; do
    if [[ -x "$dir/platform-tools/adb" ]]; then
      printf '%s' "$dir"
      return 0
    fi
  done
  return 1
}

select_from_list() {
  local title="$1"
  shift
  local items=("$@") idx
  bold "$title"
  for idx in "${!items[@]}"; do
    printf '  %d) %s\n' "$((idx + 1))" "${items[$idx]}"
  done
  while true; do
    read -r -p "Chọn số: " idx
    if [[ "$idx" =~ ^[0-9]+$ ]] && (( idx >= 1 && idx <= ${#items[@]} )); then
      printf '%s' "${items[$((idx - 1))]}"
      return 0
    fi
    warn "Lựa chọn không hợp lệ."
  done
}

wait_for_boot() {
  local adb="$1" serial_arg=()
  [[ -n "${2:-}" ]] && serial_arg=(-s "$2")
  info "Đang chờ Android boot hoàn tất..."
  "$adb" "${serial_arg[@]}" wait-for-device
  "$adb" "${serial_arg[@]}" shell 'while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 1; done'
}

open_magisk_and_enable_shell() {
  local adb="$1" serial="$2" serial_arg=()
  [[ -n "$serial" ]] && serial_arg=(-s "$serial")

  info "Mở Magisk để hoàn tất setup nếu cần..."
  "$adb" "${serial_arg[@]}" shell monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 3

  warn "Nếu emulator hiển thị 'Allow notifications', hãy bấm Allow."
  warn "Nếu Magisk hiển thị 'Requires Additional Setup', hãy bấm OK và chờ reboot."
  if ask_yes_no "Bạn đã xử lý xong các popup Magisk chưa?" "y"; then
    :
  fi

  wait_for_boot "$adb" "$serial"
  "$adb" "${serial_arg[@]}" shell monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
  sleep 2

  if "$adb" "${serial_arg[@]}" shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
    info "Root đã hoạt động."
    return 0
  fi

  warn "Magisk có thể đang chặn quyền shell. Script sẽ mở tab Superuser để bạn bật quyền."
  warn "Trong Magisk: vào Superuser, bật switch cho '[SharedUID] Shell / com.android.shell'."
  if ask_yes_no "Bạn muốn script thử tự bấm vào tab Superuser và bật switch Shell không?" "y"; then
    "$adb" "${serial_arg[@]}" shell input tap 405 2260 || true
    sleep 1
    "$adb" "${serial_arg[@]}" shell input tap 930 410 || true
    sleep 1
  fi
}

main() {
  bold "rootAVD helper script"
  print_guide
  ask_yes_no "Bạn đã đọc hướng dẫn và muốn tiếp tục?" "y" || exit 0
  need_file "$ROOTAVD_SH"
  chmod +x "$ROOTAVD_SH"

  local android_home
  if android_home="$(find_android_home)"; then
    info "Android SDK: $android_home"
  else
    android_home="$(ask "Nhập đường dẫn Android SDK, ví dụ $HOME/Library/Android/sdk")"
    if [[ ! -x "$android_home/platform-tools/adb" ]]; then
      err "Không tìm thấy adb tại: $android_home/platform-tools/adb"
      exit 1
    fi
  fi

  export ANDROID_HOME="$android_home"
  export PATH="$android_home/platform-tools:$android_home/emulator:$PATH"
  local adb="$android_home/platform-tools/adb"
  local emulator="$android_home/emulator/emulator"

  info "Kiểm tra thiết bị/emulator qua adb..."
  "$adb" start-server >/dev/null
  mapfile -t devices < <("$adb" devices | awk 'NR>1 && $2=="device" {print $1}')
  if (( ${#devices[@]} == 0 )); then
    err "Không có thiết bị adb nào đang online. Hãy mở AVD, bật Developer mode và USB debugging rồi chạy lại."
    exit 1
  fi

  local serial
  if (( ${#devices[@]} == 1 )); then
    serial="${devices[0]}"
    info "Thiết bị được chọn: $serial"
  else
    serial="$(select_from_list "Chọn thiết bị adb" "${devices[@]}")"
  fi

  local avd_name=""
  if [[ "$serial" == emulator-* ]]; then
    avd_name="$($adb -s "$serial" emu avd name 2>/dev/null | awk 'NF && $0 != "OK" {print; exit}' || true)"
    [[ -n "$avd_name" ]] && info "AVD đang chạy: $avd_name"
  else
    warn "Thiết bị được chọn không phải Android Studio emulator ($serial). rootAVD chỉ hỗ trợ AVD/emulator, không phải điện thoại thật."
    exit 1
  fi

  local api abi image_kind ramdisk default_ramdisk
  api="$($adb -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')"
  abi="$($adb -s "$serial" shell getprop ro.product.cpu.abi | tr -d '\r')"
  info "Android API: $api | ABI: $abi"

  mapfile -t ramdisks < <(find "$android_home/system-images" -path "*/android-$api/*/$abi/ramdisk.img" -type f 2>/dev/null | sort)
  if (( ${#ramdisks[@]} == 0 )); then
    mapfile -t ramdisks < <(find "$android_home/system-images" -name ramdisk.img -type f 2>/dev/null | sort)
  fi

  if (( ${#ramdisks[@]} == 0 )); then
    default_ramdisk="$(ask "Không tự tìm được ramdisk.img. Nhập đường dẫn ramdisk.img")"
  elif (( ${#ramdisks[@]} == 1 )); then
    default_ramdisk="${ramdisks[0]}"
    info "ramdisk.img: $default_ramdisk"
  else
    default_ramdisk="$(select_from_list "Chọn ramdisk.img đúng với AVD đang chạy" "${ramdisks[@]}")"
  fi

  if [[ ! -f "$default_ramdisk" ]]; then
    err "ramdisk.img không tồn tại: $default_ramdisk"
    exit 1
  fi

  local rel_ramdisk="$default_ramdisk"
  if [[ "$default_ramdisk" == "$android_home/"* ]]; then
    rel_ramdisk="${default_ramdisk#"$android_home/"}"
  fi

  warn "rootAVD sẽ patch ramdisk của system image và tạo file .backup."
  warn "Sau khi patch, emulator sẽ tắt; script sẽ cold boot lại AVD."
  ask_yes_no "Tiếp tục root AVD '$avd_name' với '$rel_ramdisk'?" "y" || exit 0

  info "Chạy rootAVD..."
  (cd "$ROOTAVD_DIR" && "$ROOTAVD_SH" "$rel_ramdisk")

  if [[ -n "$avd_name" && -x "$emulator" ]]; then
    info "Cold boot lại AVD: $avd_name"
    nohup "$emulator" -avd "$avd_name" -no-snapshot-load >/tmp/rootavd-emulator.log 2>&1 &
  else
    warn "Không tự cold boot được. Hãy mở lại AVD thủ công bằng Cold Boot Now."
  fi

  wait_for_boot "$adb" "$serial"
  open_magisk_and_enable_shell "$adb" "$serial"

  info "Xác minh root lần cuối..."
  if "$adb" -s "$serial" shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
    bold "THÀNH CÔNG: AVD đã có root qua Magisk."
    "$adb" -s "$serial" shell 'su -c id'
  else
    err "Chưa lấy được root tự động. Mở Magisk > Superuser > bật quyền cho [SharedUID] Shell/com.android.shell, rồi chạy: adb shell su -c id"
    exit 2
  fi
}

main "$@"
