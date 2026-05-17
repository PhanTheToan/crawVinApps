#!/usr/bin/env bash
# ==============================================================
#  start-burp-avd.sh  v3.0 (macOS)
#  Android emulator + Burp MITM setup (transparent proxy)
#
#  Ported from start-burp-avd.bat v3.0
#  Requires: macOS 11+, bash 4+ (brew install bash), openssl, curl
#
#  Usage:
#    ./start-burp-avd.sh              Run full flow
#    ./start-burp-avd.sh --check      Preflight only [safe, no changes]
#    ./start-burp-avd.sh --uninstall  Remove cert + iptables rules
#    ./start-burp-avd.sh --no-pause   Skip pause on exit [for CI]
#    ./start-burp-avd.sh --help       Show this help
# ==============================================================

# =============== CONFIG ===============
AVD_NAME=""
SDK_PATH=""
CERT_FILE=""
BURP_HOST="10.0.2.2"
BURP_PORT="8080"
BOOT_TIMEOUT=180
BLOCK_QUIC=1
DEFAULT_API_LEVEL=33
DOWNLOAD_RETRIES=3
ADB_CMD_TIMEOUT=15
MIN_DISK_GB=5
# ======================================

# Require bash 4+ (macOS ships 3.2; install via brew install bash)
if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
    echo "[ERROR] bash 4+ required. macOS ships bash 3.2."
    echo "        Install: brew install bash"
    echo "        Then run with: /usr/local/bin/bash $0  (Intel)"
    echo "                   or: /opt/homebrew/bin/bash $0  (Apple Silicon)"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="$SCRIPT_DIR/start-burp-avd.log"
MODE="run"
ERRMSG=""
NO_PAUSE=0

# Colours (suppressed when not a tty)
if [[ -t 1 ]]; then
    RED='\033[0;31m'; YELLOW='\033[0;33m'; GREEN='\033[0;32m'; NC='\033[0m'
else
    RED=''; YELLOW=''; GREEN=''; NC=''
fi

# ==============================================================
#  HELPERS
# ==============================================================

log()  { echo "[$(date +%T)] $*" >> "$LOG_FILE"; }
info() { echo "$*"; log "$*"; }
warn() { echo -e "${YELLOW}$*${NC}"; log "$*"; }
err()  { echo -e "${RED}$*${NC}"; log "$*"; }

check_disk_space() {
    # Returns FREE_GB (integer)
    FREE_GB=$(df -g "$HOME" 2>/dev/null | awk 'NR==2{print $4}') || FREE_GB=0
    # df -g may not exist on all systems; fall back to -k
    if ! [[ "$FREE_GB" =~ ^[0-9]+$ ]]; then
        local kb
        kb=$(df "$HOME" 2>/dev/null | awk 'NR==2{print $4}') || kb=0
        FREE_GB=$(( kb / 1024 / 1024 ))
    fi
}

check_network() {
    curl -sf --max-time 5 --head "https://dl.google.com" > /dev/null 2>&1
}

# md5 helper (macOS md5 vs Linux md5sum)
file_md5() {
    if command -v md5 &>/dev/null; then
        md5 -q "$1" 2>/dev/null
    else
        md5sum "$1" 2>/dev/null | awk '{print $1}'
    fi
}

# timeout helper (macOS has no timeout by default; gtimeout from brew coreutils is preferred)
has_timeout() { command -v gtimeout &>/dev/null || command -v timeout &>/dev/null; }
run_timeout() {
    local secs=$1; shift
    if   command -v gtimeout &>/dev/null; then gtimeout "$secs" "$@"
    elif command -v timeout  &>/dev/null; then timeout  "$secs" "$@"
    else "$@"   # no timeout binary - run unconstrained
    fi
}

# :wait_boot SECONDS  — polls sys.boot_completed, kills hung adb calls
wait_boot() {
    local limit=$1 elapsed=0
    while (( elapsed < limit )); do
        local tmpout
        tmpout=$(mktemp /tmp/bw.XXXXXX)

        # Start adb in background; kill it if it hangs
        run_timeout "$ADB_CMD_TIMEOUT" "$ADB_EXEC" shell getprop sys.boot_completed \
            > "$tmpout" 2>/dev/null &
        local pid=$!
        # Wait up to ADB_CMD_TIMEOUT seconds
        local waited=0
        while kill -0 "$pid" 2>/dev/null && (( waited < ADB_CMD_TIMEOUT )); do
            sleep 1; (( waited++ ))
        done
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true

        local val
        val=$(tr -d '\r\n ' < "$tmpout" 2>/dev/null || true)
        rm -f "$tmpout"

        if [[ "$val" == "1" ]]; then return 0; fi

        sleep 3; (( elapsed += 3 + ADB_CMD_TIMEOUT ))
        (( elapsed % 30 < 6 )) && echo "  ... still waiting, ${elapsed}s elapsed"
    done
    return 1
}

# :run_download — uses DL_URL DL_OUT DL_SHA256 DL_EXTRACT DL_DESC
# Set DL_EXTRACT="" to skip extraction (e.g. for tar.gz handled separately)
run_download() {
    echo "  Downloading: $DL_DESC"
    if ! curl -L --progress-bar --retry 0 --connect-timeout 15 -o "$DL_OUT" "$DL_URL"; then
        rm -f "$DL_OUT"; return 1
    fi

    if [[ -n "${DL_SHA256:-}" ]]; then
        echo "  Verifying SHA256..."
        local actual
        actual=$(shasum -a 256 "$DL_OUT" | awk '{print $1}')
        if [[ "${actual,,}" != "${DL_SHA256,,}" ]]; then
            echo "  [ERROR] SHA256 mismatch (expected ${DL_SHA256:0:12}… got ${actual:0:12}…)"
            rm -f "$DL_OUT"; return 1
        fi
        echo "  [ OK ] Checksum verified"
    fi

    if [[ -n "${DL_EXTRACT:-}" ]]; then
        echo "  Extracting..."
        mkdir -p "$DL_EXTRACT"
        unzip -q -o "$DL_OUT" -d "$DL_EXTRACT"
        rm -f "$DL_OUT"
    fi
    return 0
}

# :retry_download — wraps run_download with retries + backoff
retry_download() {
    local attempt=0
    while (( attempt < DOWNLOAD_RETRIES )); do
        (( attempt++ ))
        run_download && return 0
        if (( attempt < DOWNLOAD_RETRIES )); then
            local delay=$(( attempt * 10 ))
            echo "[RETRY] Attempt $attempt/$DOWNLOAD_RETRIES failed, waiting ${delay}s..."
            sleep "$delay"
        fi
    done
    return 1
}

diagnostic_dump() {
    echo ""
    echo "=== DIAGNOSTIC DUMP ==="
    echo "Time:          $(date)"
    echo "Mode:          $MODE"
    echo "Script dir:    $SCRIPT_DIR"
    echo "macOS arch:    $(uname -m)"
    [[ -n "${SDK_PATH:-}"    ]] && echo "SDK_PATH:      $SDK_PATH"
    [[ -n "${ADB_VER:-}"     ]] && echo "ADB version:   $ADB_VER"
    [[ -n "${API_LEVEL:-}"   ]] && echo "Emulator API:  $API_LEVEL"
    [[ -n "${ANDROID_VER:-}" ]] && echo "Android:       $ANDROID_VER"
    [[ -n "${CPU_ABI:-}"     ]] && echo "CPU ABI:       $CPU_ABI"
    [[ -n "${JAVA_HOME:-}"   ]] && echo "JAVA_HOME:     $JAVA_HOME"
    [[ -n "${CERT_NAME:-}"   ]] && echo "Cert:          $CERT_NAME"
    [[ -n "${EMU_SERIAL:-}"  ]] && echo "Emulator:      $EMU_SERIAL"
    [[ -n "${FREE_GB:-}"     ]] && echo "Free disk:     ${FREE_GB} GB"
    echo ""
    echo "=== Last 15 log entries ==="
    tail -15 "$LOG_FILE" 2>/dev/null || true
    echo "==========================="
}

fail() {
    echo ""
    err "[ERROR] $ERRMSG"
    log "[ERROR] $ERRMSG"
    diagnostic_dump
    echo ""
    echo "Log file: $LOG_FILE"
    [[ "$NO_PAUSE" == "0" ]] && read -r -p "Press Enter to continue..." || true
    exit 1
}

# ==============================================================
#  UNINSTALL
# ==============================================================
do_uninstall() {
    echo ""
    echo "[Uninstall] Removing cert and iptables rules..."

    if ! "$ADB_EXEC" devices 2>/dev/null | grep -qE "emulator-[0-9]+.*device"; then
        ERRMSG="No running emulator found."
        fail
    fi

    "$ADB_EXEC" root > /dev/null 2>&1 || true
    sleep 2
    "$ADB_EXEC" wait-for-device

    "$ADB_EXEC" shell "iptables -t nat -F OUTPUT"                         > /dev/null 2>&1 || true
    "$ADB_EXEC" shell "iptables -D OUTPUT -p udp --dport 443 -j REJECT"  > /dev/null 2>&1 || true
    "$ADB_EXEC" shell "settings put global http_proxy :0"                 > /dev/null 2>&1 || true
    echo "[OK] iptables flushed, proxy cleared."

    if "$ADB_EXEC" remount 2>&1 | grep -qiE "succeeded|writable"; then
        :
    else
        warn "[WARN] remount may have failed - cert removal may not persist."
    fi

    local FOUND_COUNT=0
    while IFS= read -r cert_file; do
        local cert_name
        cert_name=$(basename "$cert_file")
        if "$ADB_EXEC" shell "ls /system/etc/security/cacerts/$cert_name" > /dev/null 2>&1; then
            (( FOUND_COUNT++ ))
            echo "  Removing: /system/etc/security/cacerts/$cert_name"
            "$ADB_EXEC" shell "rm /system/etc/security/cacerts/$cert_name" > /dev/null 2>&1 || true
        fi
    done < <(find "$SCRIPT_DIR" -maxdepth 1 -name "*.0" 2>/dev/null)

    if [[ "$FOUND_COUNT" -eq 0 ]]; then
        echo "[INFO] No matching certs found. (Check that .0 files are in script dir.)"
    else
        echo "[OK] Removed $FOUND_COUNT cert(s). Reboot emulator for clean state."
    fi
}

# ==============================================================
#  PARSE ARGS
# ==============================================================
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check)     MODE="check";     shift ;;
        --uninstall) MODE="uninstall"; shift ;;
        --no-pause)  NO_PAUSE=1;       shift ;;
        --help|-h)
            echo ""
            echo "Usage: $0 [option]"
            echo ""
            echo "Options:"
            echo "  (no args)      Run full setup flow"
            echo "  --check        Run preflight only [safe, no changes]"
            echo "  --uninstall    Remove cert and iptables rules"
            echo "  --no-pause     Skip pause on exit [for CI]"
            echo "  --help         Show this help"
            echo ""
            echo "Config: edit top of script (BURP_HOST, BURP_PORT, DEFAULT_API_LEVEL)"
            echo "Framework features:"
            echo "  - Hang-safe adb boot polling"
            echo "  - Retry with backoff on downloads"
            echo "  - Pre-flight disk space + network checks"
            echo "  - Diagnostic dump on failure"
            echo "  - Auto-installs JDK, cmdline-tools, emulator, AVD if needed"
            echo "No admin/sudo required."
            exit 0
            ;;
        *) echo "[ERROR] Unknown argument: $1"; exit 1 ;;
    esac
done

[[ -n "${CI:-}"             ]] && NO_PAUSE=1
[[ -n "${GITHUB_ACTIONS:-}" ]] && NO_PAUSE=1

> "$LOG_FILE"
log "=== Session started: $(date)  Mode: $MODE ==="

# ==============================================================
#  PHASE 0: PREFLIGHT
# ==============================================================
echo ""
echo "[Phase 0] Preflight checks"
echo "----------------------------------------"

PREFLIGHT_OK=1
MISSING=""
FREE_GB=0
ADB_VER=""    API_LEVEL=""  ANDROID_VER=""
CPU_ABI=""    CERT_NAME=""  EMU_SERIAL=""
ADB_EXEC=""   EMULATOR_EXEC=""
SDK_FOUND=""  SDK_SOURCE=""
EMULATOR_NEEDS_INSTALL=0
AVD_NEEDS_CREATE=0
SDKMANAGER="" AVDMANAGER=""
JAVA_FOUND=""

# --- openssl ---
if command -v openssl &>/dev/null; then
    info "  [ OK ] openssl $(openssl version 2>/dev/null | awk '{print $2}')"
else
    info "  [MISS] openssl  →  brew install openssl"
    PREFLIGHT_OK=0; MISSING="$MISSING openssl"
fi

# --- curl ---
if command -v curl &>/dev/null; then
    info "  [ OK ] curl"
else
    info "  [MISS] curl  →  xcode-select --install"
    PREFLIGHT_OK=0; MISSING="$MISSING curl"
fi

# --- unzip ---
if command -v unzip &>/dev/null; then
    info "  [ OK ] unzip"
else
    info "  [MISS] unzip  →  brew install unzip"
    PREFLIGHT_OK=0; MISSING="$MISSING unzip"
fi

# --- timeout binary (soft advisory only) ---
if ! has_timeout; then
    warn "  [WARN] No timeout binary - adb hang recovery disabled."
    warn "         Install: brew install coreutils   (provides gtimeout)"
fi

# --- Disk space ---
check_disk_space
if (( FREE_GB < MIN_DISK_GB )); then
    warn "  [WARN] Only ${FREE_GB} GB free, recommend ${MIN_DISK_GB}+ GB"
else
    info "  [ OK ] Disk space: ${FREE_GB} GB free"
fi

# --- Network ---
if [[ "$MODE" != "uninstall" ]]; then
    if check_network; then
        info "  [ OK ] Network reachable"
    else
        warn "  [WARN] Cannot reach dl.google.com - downloads may fail"
    fi
fi

# --- SDK detection ---
_try_sdk() {
    local p=$1 src=$2
    if [[ -x "$p/platform-tools/adb" ]]; then
        SDK_FOUND="$p"; SDK_SOURCE="$src"; return 0
    fi
    return 1
}

[[ -n "${ANDROID_HOME:-}"     ]] && _try_sdk "$ANDROID_HOME"     "ANDROID_HOME"
[[ -z "$SDK_FOUND" ]] && \
[[ -n "${ANDROID_SDK_ROOT:-}" ]] && _try_sdk "$ANDROID_SDK_ROOT" "ANDROID_SDK_ROOT"

if [[ -z "$SDK_FOUND" ]]; then
    for _p in \
        "$HOME/Library/Android/sdk" \
        "$HOME/Android/Sdk" \
        "/opt/android-sdk" \
        "$HOME/android-sdk"
    do
        _try_sdk "$_p" "common path" && break
    done
fi

if [[ -z "$SDK_FOUND" ]]; then
    if _adb=$(command -v adb 2>/dev/null); then
        _try_sdk "$(cd "$(dirname "$_adb")/.." && pwd)" "system PATH"
    fi
fi

# SDK options menu
sdk_options_menu() {
    while true; do
        echo ""
        echo "SDK not found. Options:"
        echo "  1. Enter SDK path manually"
        echo "  2. Download Platform-Tools from Google [~12 MB]"
        echo "  (Press Ctrl+C to exit)"
        read -r -p "Choose [1-2]: " SDK_CHOICE
        case "$SDK_CHOICE" in
            1)
                read -r -p "SDK or platform-tools path: " MANUAL_SDK
                MANUAL_SDK="${MANUAL_SDK//\"/}"
                [[ -z "$MANUAL_SDK" ]] && continue
                if [[ -x "$MANUAL_SDK/adb" ]]; then
                    SDK_FOUND="$(cd "$MANUAL_SDK/.." && pwd)"; SDK_SOURCE="manual input"; return
                elif [[ -x "$MANUAL_SDK/platform-tools/adb" ]]; then
                    SDK_FOUND="$MANUAL_SDK"; SDK_SOURCE="manual input"; return
                else
                    echo "[WARN] adb not found at that path."
                fi
                ;;
            2)
                echo ""
                echo "[INFO] Downloading Platform-Tools [~12 MB]..."
                local _dest="$HOME/Library/Android/sdk"
                DL_URL="https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"
                DL_OUT="/tmp/platform-tools.zip"
                DL_EXTRACT="$_dest"
                DL_SHA256=""
                DL_DESC="Platform-Tools"
                if retry_download && [[ -x "$_dest/platform-tools/adb" ]]; then
                    SDK_FOUND="$_dest"; SDK_SOURCE="auto-download"
                    info "[ OK ] Platform-Tools installed to $_dest"
                    return
                else
                    echo "[ERROR] Download or extraction failed."
                fi
                ;;
            *) echo "Invalid choice." ;;
        esac
    done
}

if [[ -z "$SDK_FOUND" ]]; then
    [[ "$MODE" != "check" ]] && sdk_options_menu
fi

# Set up SDK vars
if [[ -z "$SDK_FOUND" ]]; then
    echo "  [MISS] Android SDK"
    echo "         Install Android Studio: https://developer.android.com/studio"
    echo "         Or Platform-Tools:      https://developer.android.com/tools/releases/platform-tools"
    PREFLIGHT_OK=0; MISSING="$MISSING SDK"
else
    SDK_PATH="$SDK_FOUND"
    ADB_EXEC="$SDK_PATH/platform-tools/adb"
    EMULATOR_EXEC="$SDK_PATH/emulator/emulator"
    info "  [ OK ] SDK at $SDK_PATH  [via $SDK_SOURCE]"

    # adb
    if [[ ! -x "$ADB_EXEC" ]]; then
        info "  [MISS] adb at $SDK_PATH/platform-tools"
        PREFLIGHT_OK=0; MISSING="$MISSING adb"
    else
        ADB_VER=$("$ADB_EXEC" version 2>/dev/null | awk '/Android Debug Bridge/{print $NF}')
        info "  [ OK ] adb $ADB_VER"
    fi

    # emulator
    if [[ ! -x "$EMULATOR_EXEC" ]]; then
        echo "  [MISS] emulator at $SDK_PATH/emulator"
        if [[ "$MODE" != "check" ]]; then
            read -r -p "Auto-install emulator package later? [Y/n]: " _ans
            [[ "${_ans:-Y}" =~ ^[Yy]$ ]] && EMULATOR_NEEDS_INSTALL=1
        fi
        (( EMULATOR_NEEDS_INSTALL == 0 )) && PREFLIGHT_OK=0 && MISSING="$MISSING emulator"
    else
        info "  [ OK ] emulator present"
    fi
fi

# AVDs
AVD_COUNT=0
if [[ -x "${EMULATOR_EXEC:-/dev/null}" ]]; then
    while IFS= read -r _; do (( AVD_COUNT++ )); done \
        < <("$EMULATOR_EXEC" -list-avds 2>/dev/null || true)
fi

if (( AVD_COUNT > 0 )); then
    info "  [ OK ] $AVD_COUNT AVD(s) configured"
elif (( EMULATOR_NEEDS_INSTALL == 1 )); then
    echo "  [ -- ] AVDs: will check after install"
    if [[ "$MODE" != "check" ]]; then
        read -r -p "Also auto-create default AVD (API $DEFAULT_API_LEVEL)? [Y/n]: " _ans
        [[ "${_ans:-Y}" =~ ^[Yy]$ ]] && AVD_NEEDS_CREATE=1
    fi
elif [[ -x "${EMULATOR_EXEC:-/dev/null}" ]]; then
    echo "  [MISS] No AVDs configured"
    if [[ "$MODE" != "check" ]]; then
        read -r -p "Auto-create default AVD (API $DEFAULT_API_LEVEL)? [Y/n]: " _ans
        [[ "${_ans:-Y}" =~ ^[Yy]$ ]] && AVD_NEEDS_CREATE=1
    fi
    (( AVD_NEEDS_CREATE == 0 )) && PREFLIGHT_OK=0 && MISSING="$MISSING AVD"
fi

# ==============================================================
#  INSTALL PLAN
# ==============================================================
if (( EMULATOR_NEEDS_INSTALL == 1 || AVD_NEEDS_CREATE == 1 )); then
    TOTAL_MB=0; NEEDS_JDK=0; NEEDS_CLI=0

    # JDK check
    if [[ -n "${JAVA_HOME:-}" ]] && [[ -x "$JAVA_HOME/bin/javac" ]]; then
        JAVA_FOUND="$JAVA_HOME"
    elif command -v javac &>/dev/null; then
        JAVA_FOUND="$(cd "$(dirname "$(command -v javac)")/.." && pwd)"
    elif JHOME=$(/usr/libexec/java_home 2>/dev/null) && [[ -x "$JHOME/bin/javac" ]]; then
        JAVA_FOUND="$JHOME"
    elif [[ -x "$HOME/Library/Android/jdk-temurin/bin/javac" ]]; then
        JAVA_FOUND="$HOME/Library/Android/jdk-temurin"
    fi
    (( NEEDS_JDK = JAVA_FOUND == "" ? 1 : 0 )) || true
    [[ -z "$JAVA_FOUND" ]] && NEEDS_JDK=1 && (( TOTAL_MB += 180 ))

    # cmdline-tools check
    if [[ -n "${SDK_PATH:-}" ]] && [[ -x "$SDK_PATH/cmdline-tools/latest/bin/sdkmanager" ]]; then
        SDKMANAGER="$SDK_PATH/cmdline-tools/latest/bin/sdkmanager"
        AVDMANAGER="$SDK_PATH/cmdline-tools/latest/bin/avdmanager"
    else
        NEEDS_CLI=1; (( TOTAL_MB += 150 ))
    fi
    (( EMULATOR_NEEDS_INSTALL )) && (( TOTAL_MB += 300 ))
    (( AVD_NEEDS_CREATE       )) && (( TOTAL_MB += 1300 ))

    echo ""
    echo "----------------------------------------"
    echo "Installation plan:"
    (( NEEDS_JDK             )) && echo "  - Temurin JDK 17          ~180 MB"
    (( NEEDS_CLI             )) && echo "  - Android cmdline-tools   ~150 MB"
    (( EMULATOR_NEEDS_INSTALL)) && echo "  - Android emulator pkg    ~300 MB"
    (( AVD_NEEDS_CREATE      )) && echo "  - System image API $DEFAULT_API_LEVEL    ~1300 MB"
    echo "  ----------------------------------------"
    echo "  Total:                    ~${TOTAL_MB} MB"
    echo "  Install location:         $HOME/Library/Android/"
    echo "----------------------------------------"

    NEED_GB=$(( TOTAL_MB / 1024 + 2 ))
    if (( FREE_GB < NEED_GB )); then
        ERRMSG="Insufficient disk space: ${FREE_GB} GB free, need ${NEED_GB} GB."
        fail
    fi

    read -r -p "Proceed with all installs? [Y/n]: " _conf
    [[ "${_conf:-Y}" =~ ^[Nn]$ ]] && ERRMSG="User declined auto-install." && fail

    # ------ JDK (Temurin 17) ------
    if (( NEEDS_JDK )); then
        HOST_ARCH=$(uname -m)
        ADOPT_ARCH="x64"
        [[ "$HOST_ARCH" == "arm64" ]] && ADOPT_ARCH="aarch64"

        echo "[INFO] Fetching Temurin JDK 17 metadata..."
        JDK_META=$(curl -sf \
            "https://api.adoptium.net/v3/assets/latest/17/hotspot?architecture=${ADOPT_ARCH}&image_type=jdk&os=mac&vendor=eclipse" \
            2>/dev/null) || JDK_META=""

        if [[ -z "$JDK_META" ]]; then
            ERRMSG="Adoptium API failed. Install Temurin 17 manually: https://adoptium.net/  then rerun."
            fail
        fi

        JDK_URL=$(python3 -c "import sys,json; m=json.loads(sys.stdin.read()); print(m[0]['binary']['package']['link'])" <<< "$JDK_META" 2>/dev/null)
        JDK_SHA=$(python3 -c "import sys,json; m=json.loads(sys.stdin.read()); print(m[0]['binary']['package']['checksum'])" <<< "$JDK_META" 2>/dev/null)

        if [[ -z "$JDK_URL" ]]; then
            ERRMSG="Could not parse JDK download URL from Adoptium API."
            fail
        fi

        echo "[INFO] Downloading Temurin JDK 17 [~180 MB]..."
        DL_URL="$JDK_URL"; DL_OUT="/tmp/temurin-jdk.tar.gz"
        DL_EXTRACT=""; DL_SHA256="${JDK_SHA:-}"; DL_DESC="Temurin JDK 17"
        if ! retry_download; then
            ERRMSG="JDK download failed after $DOWNLOAD_RETRIES attempts."
            fail
        fi

        TMP_JDK=$(mktemp -d /tmp/jdk-extract.XXXXXX)
        tar -xzf "/tmp/temurin-jdk.tar.gz" -C "$TMP_JDK" 2>/dev/null
        rm -f "/tmp/temurin-jdk.tar.gz"

        # Locate Contents/Home (macOS .jdk bundle) or bare bin/ dir
        JDK_HOME=""
        while IFS= read -r candidate; do
            if [[ -x "$candidate/bin/javac" ]]; then
                JDK_HOME="$candidate"; break
            fi
        done < <(find "$TMP_JDK" -name "Home" -maxdepth 5 2>/dev/null; \
                 find "$TMP_JDK" -name "bin"  -maxdepth 4 2>/dev/null | xargs -I{} dirname {})

        if [[ -z "$JDK_HOME" ]]; then
            ERRMSG="JDK extraction failed - could not locate javac inside archive."
            rm -rf "$TMP_JDK"; fail
        fi

        JDK_TARGET="$HOME/Library/Android/jdk-temurin"
        rm -rf "$JDK_TARGET"
        mkdir -p "$(dirname "$JDK_TARGET")"
        cp -r "$JDK_HOME" "$JDK_TARGET"
        rm -rf "$TMP_JDK"

        JAVA_FOUND="$JDK_TARGET"
        info "  [ OK ] JDK installed to $JAVA_FOUND"
    fi

    # Export JAVA_HOME
    if [[ -n "$JAVA_FOUND" ]]; then
        export JAVA_HOME="$JAVA_FOUND"
        export PATH="$JAVA_HOME/bin:$PATH"
        info "  [ OK ] JAVA_HOME → $JAVA_HOME"
    fi

    # ------ cmdline-tools ------
    if (( NEEDS_CLI )) && [[ -n "${SDK_PATH:-}" ]]; then
        echo "[INFO] Downloading Android cmdline-tools [~150 MB]..."
        TMP_CLI=$(mktemp -d /tmp/cli-extract.XXXXXX)
        DL_URL="https://dl.google.com/android/repository/commandlinetools-mac-latest.zip"
        DL_OUT="/tmp/cmdline-tools.zip"; DL_EXTRACT="$TMP_CLI"
        DL_SHA256=""; DL_DESC="cmdline-tools"
        if ! retry_download; then
            ERRMSG="cmdline-tools download failed."; rm -rf "$TMP_CLI"; fail
        fi

        CLI_TARGET="$SDK_PATH/cmdline-tools/latest"
        rm -rf "$CLI_TARGET"; mkdir -p "$CLI_TARGET"
        # zip extracts to cmdline-tools/ subfolder
        if [[ -d "$TMP_CLI/cmdline-tools" ]]; then
            cp -r "$TMP_CLI/cmdline-tools/." "$CLI_TARGET/"
        else
            cp -r "$TMP_CLI/." "$CLI_TARGET/"
        fi
        rm -rf "$TMP_CLI"
        chmod +x "$CLI_TARGET/bin/sdkmanager" "$CLI_TARGET/bin/avdmanager" 2>/dev/null || true

        SDKMANAGER="$CLI_TARGET/bin/sdkmanager"
        AVDMANAGER="$CLI_TARGET/bin/avdmanager"
        if [[ ! -x "$SDKMANAGER" ]]; then
            ERRMSG="cmdline-tools extracted but sdkmanager not found at $SDKMANAGER"
            fail
        fi
        info "  [ OK ] cmdline-tools installed"
    fi

    # Fallback: set SDKMANAGER/AVDMANAGER if not set yet
    if [[ -z "$SDKMANAGER" ]] && [[ -n "${SDK_PATH:-}" ]]; then
        SDKMANAGER="$SDK_PATH/cmdline-tools/latest/bin/sdkmanager"
        AVDMANAGER="$SDK_PATH/cmdline-tools/latest/bin/avdmanager"
    fi

    # ------ Licenses + sdkmanager installs ------
    if [[ -x "${SDKMANAGER:-/dev/null}" ]]; then
        echo "[INFO] Accepting SDK licenses..."
        yes 2>/dev/null | "$SDKMANAGER" --sdk_root="$SDK_PATH" --licenses >> "$LOG_FILE" 2>&1 || true
        info "  [ OK ] Licenses accepted"

        if (( EMULATOR_NEEDS_INSTALL )); then
            echo "[INFO] Installing emulator package [~300 MB]..."
            "$SDKMANAGER" --sdk_root="$SDK_PATH" "emulator" "platform-tools" >> "$LOG_FILE" 2>&1
            [[ ! -x "$EMULATOR_EXEC" ]] && ERRMSG="Emulator installed but binary missing." && fail
            info "  [ OK ] Emulator installed"
        fi

        if (( AVD_NEEDS_CREATE )); then
            TARGET_ARCH="x86_64"
            [[ "$(uname -m)" == "arm64" ]] && TARGET_ARCH="arm64-v8a"
            SYSIMG="system-images;android-${DEFAULT_API_LEVEL};google_apis;${TARGET_ARCH}"

            echo "[INFO] Installing system image [~1.3 GB]..."
            "$SDKMANAGER" --sdk_root="$SDK_PATH" "$SYSIMG" >> "$LOG_FILE" 2>&1 || \
                { ERRMSG="System image install failed. See log: $LOG_FILE"; fail; }

            # [FIX H3] Skip if AVD already exists
            AVD_EXISTS=0
            while IFS= read -r _avd; do
                [[ "$_avd" == "BurpAVD_API${DEFAULT_API_LEVEL}" ]] && AVD_EXISTS=1
            done < <("$EMULATOR_EXEC" -list-avds 2>/dev/null || true)

            if (( AVD_EXISTS )); then
                info "  [INFO] AVD 'BurpAVD_API${DEFAULT_API_LEVEL}' already exists, keeping it."
            else
                echo "[INFO] Creating AVD: BurpAVD_API${DEFAULT_API_LEVEL}..."
                echo "no" | "$AVDMANAGER" create avd \
                    -n "BurpAVD_API${DEFAULT_API_LEVEL}" -k "$SYSIMG" -d "pixel_5" \
                    >> "$LOG_FILE" 2>&1 || \
                    { ERRMSG="AVD creation failed. See log: $LOG_FILE"; fail; }
                info "  [ OK ] AVD 'BurpAVD_API${DEFAULT_API_LEVEL}' created"
            fi
        fi
    fi

    # Post-install verify
    [[ ! -x "$EMULATOR_EXEC" ]] && PREFLIGHT_OK=0 && MISSING="$MISSING emulator"
    if (( AVD_NEEDS_CREATE )); then
        local _post_avd=0
        while IFS= read -r _; do (( _post_avd++ )); done \
            < <("$EMULATOR_EXEC" -list-avds 2>/dev/null || true)
        (( _post_avd == 0 )) && PREFLIGHT_OK=0 && MISSING="$MISSING AVD"
    fi
fi

# --- Burp reachability ---
BURP_TEST_HOST="$BURP_HOST"
[[ "$BURP_HOST" == "10.0.2.2" ]] && BURP_TEST_HOST="127.0.0.1"

if nc -z -w 2 "$BURP_TEST_HOST" "$BURP_PORT" 2>/dev/null; then
    info "  [ OK ] Burp reachable at $BURP_TEST_HOST:$BURP_PORT"
else
    warn "  [WARN] Burp not reachable at $BURP_TEST_HOST:$BURP_PORT"
    warn "         Start Burp and set listener to 'All interfaces'."
fi

# --- Cert files ---
CERT_DOT_ZERO_COUNT=$(find "$SCRIPT_DIR" -maxdepth 1 -name "*.0" 2>/dev/null | wc -l | tr -d ' ')
RAW_CERT_COUNT=$(find "$SCRIPT_DIR" -maxdepth 1 \( -name "*.der" -o -name "*.cer" -o -name "*.crt" \) 2>/dev/null | wc -l | tr -d ' ')

if (( CERT_DOT_ZERO_COUNT > 0 )); then
    info "  [ OK ] Found $CERT_DOT_ZERO_COUNT .0 cert(s)"
elif (( RAW_CERT_COUNT > 0 )); then
    info "  [ OK ] Found $RAW_CERT_COUNT raw cert(s) [will convert]"
else
    warn "  [WARN] No cert files in $SCRIPT_DIR"
    warn "         Export Burp CA in DER format and save alongside this script."
fi

echo "----------------------------------------"

if (( PREFLIGHT_OK == 0 )); then
    echo "[Preflight] FAILED. Missing:$MISSING"
    log "Preflight failed: missing$MISSING"
    [[ "$NO_PAUSE" == "0" ]] && read -r -p "Press Enter..." || true
    exit 1
fi

info "[Preflight] All prerequisites OK."

[[ "$MODE" == "check"     ]] && exit 0
[[ "$MODE" == "uninstall" ]] && { do_uninstall; exit 0; }

# ==============================================================
#  PHASE 1: CERT RESOLUTION
# ==============================================================
echo ""
log "[Phase 1/5] Certificate setup..."

if [[ -z "$CERT_FILE" ]]; then
    readarray -t CERTS_ZERO < <(find "$SCRIPT_DIR" -maxdepth 1 -name "*.0" 2>/dev/null | sort)
    CERT_COUNT=${#CERTS_ZERO[@]}

    if (( CERT_COUNT == 1 )); then
        CERT_FILE="${CERTS_ZERO[0]}"
        echo "[OK] Using cert: $CERT_FILE"

    elif (( CERT_COUNT >= 2 )); then
        echo "Multiple .0 certs:"
        for i in "${!CERTS_ZERO[@]}"; do echo "  $((i+1)). ${CERTS_ZERO[$i]}"; done
        read -r -p "Choose [1-$CERT_COUNT]: " PICK
        CERT_FILE="${CERTS_ZERO[$((PICK-1))]}"

    else
        readarray -t CERTS_RAW < <(find "$SCRIPT_DIR" -maxdepth 1 \
            \( -name "*.der" -o -name "*.cer" -o -name "*.crt" \) 2>/dev/null | sort)
        RAW_COUNT=${#CERTS_RAW[@]}

        if (( RAW_COUNT == 1 )); then
            DER_PATH="${CERTS_RAW[0]}"
            echo "[INFO] Found Burp cert: $DER_PATH"
        elif (( RAW_COUNT >= 2 )); then
            echo "Multiple cert files:"
            for i in "${!CERTS_RAW[@]}"; do echo "  $((i+1)). ${CERTS_RAW[$i]}"; done
            read -r -p "Choose [1-$RAW_COUNT]: " PICK
            DER_PATH="${CERTS_RAW[$((PICK-1))]}"
        else
            read -r -p "Cert file path: " DER_PATH
            DER_PATH="${DER_PATH//\"/}"
            [[ ! -f "$DER_PATH" ]] && ERRMSG="File not found: $DER_PATH" && fail
        fi

        echo "[INFO] Converting cert..."
        # Auto-detect DER vs PEM
        if openssl x509 -inform DER -in "$DER_PATH" -noout 2>/dev/null; then
            INFORM="DER"
        elif openssl x509 -inform PEM -in "$DER_PATH" -noout 2>/dev/null; then
            INFORM="PEM"
        else
            ERRMSG="Cannot parse cert - not DER or PEM: $DER_PATH"
            fail
        fi

        # Android uses the old (MD5-based) subject hash
        HASH=$(openssl x509 -inform "$INFORM" -in "$DER_PATH" -subject_hash_old -noout 2>/dev/null)
        [[ -z "$HASH" ]] && ERRMSG="Cert conversion failed - could not compute subject hash." && fail

        CERT_FILE="$SCRIPT_DIR/${HASH}.0"
        openssl x509 -inform "$INFORM" -in "$DER_PATH" -out "$CERT_FILE" 2>/dev/null
        echo "[OK] Created: $CERT_FILE"
    fi
fi

CERT_NAME=$(basename "$CERT_FILE")

# ==============================================================
#  PHASE 2: AVD START
# ==============================================================
echo ""
log "[Phase 2/5] AVD startup..."

SKIP_BOOT=0

if "$ADB_EXEC" devices 2>/dev/null | grep -qE "emulator-[0-9]+[[:space:]]+device"; then
    EMU_SERIAL=$("$ADB_EXEC" devices 2>/dev/null | grep -oE "emulator-[0-9]+" | head -1)
    echo "[INFO] Emulator already running: $EMU_SERIAL"
    SKIP_BOOT=1
else
    if [[ -z "$AVD_NAME" ]]; then
        readarray -t AVDS < <("$EMULATOR_EXEC" -list-avds 2>/dev/null || true)
        COUNT=${#AVDS[@]}

        (( COUNT == 0 )) && ERRMSG="No AVDs available. Create one first." && fail

        if (( COUNT == 1 )); then
            AVD_NAME="${AVDS[0]}"
            echo "[INFO] Auto-selected only AVD: $AVD_NAME"
        else
            echo "Available AVDs:"
            for i in "${!AVDS[@]}"; do echo "  $((i+1)). ${AVDS[$i]}"; done
            read -r -p "Choose AVD [1-$COUNT]: " CHOICE
            AVD_NAME="${AVDS[$((CHOICE-1))]}"
        fi
    fi

    echo "[INFO] Starting AVD: $AVD_NAME"
    "$EMULATOR_EXEC" -avd "$AVD_NAME" -writable-system -no-snapshot-load \
        >> "$LOG_FILE" 2>&1 &
    EMU_PID=$!

    echo "[INFO] Waiting for boot (timeout: ${BOOT_TIMEOUT}s, hang-safe)..."
    if ! wait_boot "$BOOT_TIMEOUT"; then
        ERRMSG="Boot timed out after ${BOOT_TIMEOUT}s. Try AVD Manager → Cold Boot Now."
        fail
    fi
    info "[OK] Emulator booted."

    # Resolve serial
    EMU_SERIAL=$("$ADB_EXEC" devices 2>/dev/null | grep -oE "emulator-[0-9]+" | head -1)
fi

ADB_S=("$ADB_EXEC")
[[ -n "$EMU_SERIAL" ]] && ADB_S=("$ADB_EXEC" -s "$EMU_SERIAL")

API_LEVEL=$("${ADB_S[@]}" shell getprop ro.build.version.sdk    2>/dev/null | tr -d '\r')
CPU_ABI=$(  "${ADB_S[@]}" shell getprop ro.product.cpu.abi      2>/dev/null | tr -d '\r')
ANDROID_VER=$("${ADB_S[@]}" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')

log "  API $API_LEVEL  Android $ANDROID_VER  ABI $CPU_ABI"
echo "[INFO] Device: Android $ANDROID_VER (API $API_LEVEL) $CPU_ABI"

HOST_ARCH=$(uname -m)
if [[ "$HOST_ARCH" == "arm64" ]]; then
    echo "$CPU_ABI" | grep -q "x86" && warn "[WARN] x86 image on Apple Silicon - slower (translation via Rosetta)."
else
    echo "$CPU_ABI" | grep -q "arm" && warn "[WARN] ARM image on x86 host - slower (translation)."
fi

echo "[INFO] Acquiring root..."
if "${ADB_S[@]}" root 2>&1 | grep -q "cannot run as root"; then
    ERRMSG="AVD does not support root. Use a 'Google APIs' image, NOT 'Google Play'."
    fail
fi
sleep 2
"${ADB_S[@]}" wait-for-device

if (( SKIP_BOOT )); then
    # [FIX B1] Check remount succeeded with exact phrases
    if ! "${ADB_S[@]}" remount 2>&1 | grep -iE "succeeded|writable" > /dev/null; then
        warn "[WARN] Running emulator may not have -writable-system flag."
        read -r -p "Continue anyway? [y/N]: " _cont
        [[ "${_cont,,}" != "y" ]] && ERRMSG="Aborted - emulator not writable." && fail
    fi
fi

# ==============================================================
#  PHASE 3: CERT INSTALL
# ==============================================================
echo ""
log "[Phase 3/5] Certificate installation..."

if (( API_LEVEL >= 34 )); then
    echo "[ERROR] Android 14+ (API $API_LEVEL) has moved the CA store to"
    echo "        /apex/com.android.conscrypt/cacerts/ which requires zygote"
    echo "        namespace manipulation this script does not implement."
    echo ""
    echo "        Please create an AVD with API 33 (Android 13) or lower."
    ERRMSG="API 34+ unsupported - use API 33 AVD."
    fail
fi

CERT_TARGET_DIR="/system/etc/security/cacerts"

# Skip install if already present with matching MD5
REMOTE_LS=$("${ADB_S[@]}" shell "ls $CERT_TARGET_DIR/$CERT_NAME 2>/dev/null" | tr -d '\r' || true)
INSTALL_CERT=1
if [[ "$REMOTE_LS" == *"$CERT_NAME"* ]]; then
    REMOTE_MD5=$("${ADB_S[@]}" shell "md5sum $CERT_TARGET_DIR/$CERT_NAME 2>/dev/null" \
        | awk '{print $1}' | tr -d '\r' || true)
    LOCAL_MD5=$(file_md5 "$CERT_FILE")
    if [[ "${REMOTE_MD5,,}" == "${LOCAL_MD5,,}" ]]; then
        echo "[OK] Cert already installed and matches."
        INSTALL_CERT=0
    else
        echo "[INFO] Hash differs - reinstalling."
    fi
fi

if (( INSTALL_CERT )); then
    echo "[INFO] Installing cert to /system..."
    "${ADB_S[@]}" shell "avbctl disable-verification" > /dev/null 2>&1 || true

    # [FIX B1] Verify remount with exact phrases
    if ! "${ADB_S[@]}" remount 2>&1 | grep -iE "succeeded|writable" > /dev/null; then
        ERRMSG="adb remount did not succeed. Close emulator and rerun, or check image type."
        fail
    fi

    "${ADB_S[@]}" push "$CERT_FILE" "$CERT_TARGET_DIR/$CERT_NAME" || \
        { ERRMSG="adb push failed after remount succeeded - unexpected."; fail; }

    "${ADB_S[@]}" shell "chmod 644 $CERT_TARGET_DIR/$CERT_NAME"
    "${ADB_S[@]}" shell "chown root:root $CERT_TARGET_DIR/$CERT_NAME"

    echo "[INFO] Rebooting..."
    "${ADB_S[@]}" reboot
    sleep 5
    "${ADB_S[@]}" wait-for-device
    if ! wait_boot "$BOOT_TIMEOUT"; then
        ERRMSG="Reboot timed out."; fail
    fi
    "${ADB_S[@]}" root > /dev/null 2>&1 || true
    sleep 2
    "${ADB_S[@]}" wait-for-device
    echo "[OK] Cert installed."
fi

# ==============================================================
#  PHASE 4: IPTABLES
# ==============================================================
echo ""
log "[Phase 4/5] iptables transparent proxy..."

"${ADB_S[@]}" shell "iptables -t nat -F OUTPUT"          > /dev/null 2>&1 || true
"${ADB_S[@]}" shell "settings put global http_proxy :0"  > /dev/null 2>&1 || true

"${ADB_S[@]}" shell "iptables -t nat -A OUTPUT -p tcp --dport 443 -j DNAT --to-destination $BURP_HOST:$BURP_PORT" || \
    { ERRMSG="iptables TCP 443 rule failed. Image may not support the nat module."; fail; }

"${ADB_S[@]}" shell "iptables -t nat -A OUTPUT -p tcp --dport 80  -j DNAT --to-destination $BURP_HOST:$BURP_PORT"

(( BLOCK_QUIC )) && "${ADB_S[@]}" shell "iptables -A OUTPUT -p udp --dport 443 -j REJECT" > /dev/null 2>&1 || true

echo "[OK] iptables rules applied."

# ==============================================================
#  PHASE 5: SUMMARY
# ==============================================================
echo ""
echo "=================================================="
echo "  READY"
echo "=================================================="
echo "  Cert:      $CERT_TARGET_DIR/$CERT_NAME"
echo "  Redirect:  TCP 443/80  →  $BURP_HOST:$BURP_PORT"
(( BLOCK_QUIC )) && echo "  QUIC:      blocked (UDP 443)"
echo ""
echo "  IMPORTANT: in Burp, enable invisible proxying"
echo "    Proxy → Proxy settings → edit listener $BURP_PORT"
echo "    → Request handling → tick 'Support invisible proxying'"
echo ""
echo "  NOTE: iptables rules do NOT persist across emulator reboots."
echo ""
echo "  Debug:   adb shell iptables -t nat -L OUTPUT -n"
echo "  Revert:  $0 --uninstall"
echo "  Log:     $LOG_FILE"
echo "=================================================="

log "Session ended successfully: $(date)"
[[ "$NO_PAUSE" == "0" ]] && read -r -p "Press Enter to continue..." || true
exit 0
