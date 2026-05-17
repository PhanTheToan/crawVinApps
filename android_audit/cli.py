#!/usr/bin/env python3
"""
Android split-APK audit automation.

Given an app package or Play Store label installed on a rooted Android device,
this script performs the workflow documented in SKILLS.md:

1. Resolve app package.
2. Snapshot APK paths and app data before launch.
3. Launch app and wait for runtime components/data.
4. Snapshot after launch.
5. Pull original APK/split APK files.
6. Pull runtime data from /data/data/<package>.
7. Decompile base APK, merge ABI libs and resource splits best-effort.
8. Build, zipalign and debug-sign a merged APK.
9. Create android-security-monthly-review/apps/<package>/<YYYY-MM>/ bundle.

It is designed to run on macOS, Linux and Windows as long as adb, apktool,
jadx and Android build-tools are available.
"""

from __future__ import annotations

import argparse
import datetime as dt
import difflib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional


RUNTIME_DIRS = [
    "databases",
    "shared_prefs",
    "files",
    "cache",
    "code_cache",
    "no_backup",
    "app_google_tagmanager",
    "oat",
]

SPECIAL_EXTS = [
    "*.dex",
    "*.jar",
    "*.so",
    "*.apk",
    "*.js",
    "*.json",
    "*.html",
    "*.css",
    "*.db",
    "*.sqlite",
    "*.xml",
]

CONFIG_DIR = Path.home() / ".android-audit"
CONFIG_FILE = CONFIG_DIR / "config.json"
TOOL_NAMES = ["adb", "apktool", "jadx", "aapt", "zipalign", "apksigner"]


class AuditError(RuntimeError):
    pass


@dataclass
class CmdResult:
    args: list[str]
    returncode: int
    stdout: str
    stderr: str


@dataclass
class Tools:
    adb: str
    apktool: Optional[str]
    jadx: Optional[str]
    aapt: Optional[str]
    zipalign: Optional[str]
    apksigner: Optional[str]


def load_config() -> dict:
    if not CONFIG_FILE.exists():
        return {}
    try:
        return json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
    except Exception:
        return {}


def save_config(config: dict) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    CONFIG_FILE.write_text(json.dumps(config, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def apply_config_to_args(args: argparse.Namespace) -> None:
    config = load_config()
    tools = config.get("tools", {})
    for name in TOOL_NAMES:
        if getattr(args, name, None) is None and tools.get(name):
            setattr(args, name, tools[name])


@dataclass
class PackageInfo:
    package: str
    label: str = ""
    version_name: str = ""
    version_code: str = ""
    target_sdk: str = ""
    installer: str = ""
    first_install_time: str = ""
    last_update_time: str = ""
    signature_summary: str = ""
    pm_paths: list[str] = field(default_factory=list)


@dataclass
class AuditContext:
    app_query: str
    package: str
    app_name: str
    month: str
    root: Path
    work: Path
    original_dir: Path
    merged_dir: Path
    runtime_dir: Path
    static_dir: Path
    logs_dir: Path
    report_dir: Path
    tools: Tools
    wait_seconds: int
    no_launch: bool
    no_merge: bool
    package_info: PackageInfo


def log(message: str) -> None:
    print(message, flush=True)


def run_cmd(
    args: list[str],
    *,
    check: bool = True,
    cwd: Optional[Path] = None,
    text: bool = True,
    timeout: Optional[int] = None,
) -> CmdResult:
    proc = subprocess.run(
        args,
        cwd=str(cwd) if cwd else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=text,
        timeout=timeout,
    )
    result = CmdResult(args=args, returncode=proc.returncode, stdout=proc.stdout or "", stderr=proc.stderr or "")
    if check and proc.returncode != 0:
        joined = " ".join(args)
        raise AuditError(f"Command failed ({proc.returncode}): {joined}\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}")
    return result


def which_many(names: Iterable[str]) -> Optional[str]:
    for name in names:
        found = shutil.which(name)
        if found:
            return found
    return None


def find_android_build_tool(tool_name: str) -> Optional[str]:
    env_roots = [
        os.environ.get("ANDROID_HOME"),
        os.environ.get("ANDROID_SDK_ROOT"),
    ]
    home = Path.home()
    candidates = [
        home / "Library" / "Android" / "sdk",
        home / "Android" / "Sdk",
        Path(os.environ.get("LOCALAPPDATA", "")) / "Android" / "Sdk" if os.environ.get("LOCALAPPDATA") else None,
    ]
    roots: list[Path] = []
    for root in env_roots:
        if root:
            roots.append(Path(root))
    roots.extend([p for p in candidates if p])

    exe = tool_name + (".exe" if os.name == "nt" else "")
    for root in roots:
        build_tools = root / "build-tools"
        if not build_tools.exists():
            continue
        versions = sorted([p for p in build_tools.iterdir() if p.is_dir()], reverse=True)
        for version in versions:
            candidate = version / exe
            if candidate.exists():
                return str(candidate)
    return which_many([tool_name])


def find_jadx() -> Optional[str]:
    names = ["jadx.bat", "jadx"] if os.name == "nt" else ["jadx"]
    found = which_many(names)
    if found:
        return found

    common = [
        Path("/Applications/Tools/jadx-1.5.5/bin/jadx"),
        Path("/Applications/Tools/jadx/bin/jadx"),
        Path.home() / "Tools" / "jadx" / "bin" / ("jadx.bat" if os.name == "nt" else "jadx"),
    ]
    for candidate in common:
        if candidate.exists():
            return str(candidate)
    return None


def discover_tools(args: argparse.Namespace, *, require_adb: bool = True) -> Tools:
    tools = Tools(
        adb=args.adb or which_many(["adb.exe", "adb"]),
        apktool=args.apktool or which_many(["apktool.bat", "apktool"]),
        jadx=args.jadx or find_jadx(),
        aapt=args.aapt or find_android_build_tool("aapt"),
        zipalign=args.zipalign or find_android_build_tool("zipalign"),
        apksigner=args.apksigner or find_android_build_tool("apksigner"),
    )
    if require_adb and not tools.adb:
        raise AuditError("adb not found. Pass --adb or add it to PATH.")
    return tools


def adb(args: list[str], tools: Tools, *, check: bool = True, timeout: Optional[int] = None) -> CmdResult:
    return run_cmd([tools.adb, *args], check=check, timeout=timeout)


def adb_shell(shell_cmd: str, tools: Tools, *, check: bool = True, timeout: Optional[int] = None) -> CmdResult:
    return adb(["shell", shell_cmd], tools, check=check, timeout=timeout)


def su_shell(shell_cmd: str, tools: Tools, *, check: bool = True, timeout: Optional[int] = None) -> CmdResult:
    quoted = shell_cmd.replace('"', '\\"')
    return adb_shell(f'su -c "{quoted}"', tools, check=check, timeout=timeout)


def safe_name(value: str) -> str:
    value = value.strip().lower()
    value = re.sub(r"[^a-z0-9._-]+", "-", value)
    return value.strip("-") or "app"


def normalize_match_text(value: str) -> str:
    value = value.lower().replace("&", " and ")
    value = re.sub(r"[^a-z0-9]+", " ", value)
    return re.sub(r"\s+", " ", value).strip()


def token_set(value: str) -> set[str]:
    stopwords = {"app", "android", "mobile", "vn", "com", "the", "and", "ios", "office"}
    return {token for token in normalize_match_text(value).split() if len(token) >= 2 and token not in stopwords}


def compact_text(value: str) -> str:
    return normalize_match_text(value).replace(" ", "")


def score_app_match(query: str, package: str, label: str) -> float:
    """Generic fuzzy score for matching Play Store names/device labels/packages.

    This intentionally avoids app-specific hardcoding. It combines normalized
    substring checks, meaningful token overlap, subset checks and fuzzy ratios.
    """
    q_norm = normalize_match_text(query)
    label_norm = normalize_match_text(label)
    package_norm = normalize_match_text(package.replace(".", " "))
    if not q_norm:
        return 0.0

    candidates = [value for value in [label_norm, package_norm, compact_text(package)] if value]
    score = 0.0
    for candidate in candidates:
        if q_norm == candidate:
            score = max(score, 1.0)
        elif q_norm in candidate or candidate in q_norm:
            shorter = min(len(q_norm), len(candidate))
            longer = max(len(q_norm), len(candidate)) or 1
            score = max(score, 0.72 + 0.18 * (shorter / longer))
        score = max(score, 0.60 * difflib.SequenceMatcher(None, q_norm, candidate).ratio())
        score = max(score, 0.55 * difflib.SequenceMatcher(None, compact_text(q_norm), compact_text(candidate)).ratio())

    q_tokens = token_set(query)
    label_tokens = token_set(label)
    package_tokens = token_set(package.replace(".", " "))
    candidate_tokens = label_tokens | package_tokens
    if q_tokens and candidate_tokens:
        overlap = q_tokens & candidate_tokens
        union = q_tokens | candidate_tokens
        score = max(score, len(overlap) / len(union))
        score = max(score, len(overlap) / len(q_tokens) * 0.85)
        if label_tokens and label_tokens.issubset(q_tokens):
            score = max(score, 0.92)
        if q_tokens.issubset(candidate_tokens):
            score = max(score, 0.95)
        if len(overlap) >= 2:
            score = max(score, 0.80)

    return score


def app_query_matches(query: str, package: str, label: str, threshold: float = 0.58) -> bool:
    return score_app_match(query, package, label) >= threshold


def is_probably_package(query: str) -> bool:
    return bool(re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+", query.strip()))


def parse_pm_paths(text: str) -> list[str]:
    paths = []
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("package:"):
            paths.append(line.removeprefix("package:"))
    return paths


def parse_dumpsys(package: str, text: str) -> PackageInfo:
    info = PackageInfo(package=package)
    for line in text.splitlines():
        stripped = line.strip()
        if "versionCode=" in stripped:
            m = re.search(r"versionCode=([^\s]+).*targetSdk=([^\s]+)", stripped)
            if m:
                info.version_code = m.group(1)
                info.target_sdk = m.group(2)
        elif stripped.startswith("versionName="):
            info.version_name = stripped.split("=", 1)[1]
        elif stripped.startswith("installerPackageName="):
            info.installer = stripped.split("=", 1)[1]
        elif stripped.startswith("firstInstallTime="):
            info.first_install_time = stripped.split("=", 1)[1]
        elif stripped.startswith("lastUpdateTime="):
            info.last_update_time = stripped.split("=", 1)[1]
        elif stripped.startswith("signatures="):
            info.signature_summary = stripped
    return info


def get_package_info(package: str, tools: Tools) -> PackageInfo:
    pm = adb(["shell", "pm", "path", package], tools, check=True).stdout
    dumpsys = adb(["shell", "dumpsys", "package", package], tools, check=True).stdout
    info = parse_dumpsys(package, dumpsys)
    info.pm_paths = parse_pm_paths(pm)
    return info


def pull_file(device_path: str, local_path: Path, tools: Tools) -> None:
    local_path.parent.mkdir(parents=True, exist_ok=True)
    adb(["pull", device_path, str(local_path)], tools, check=True)


def get_label_from_apk(apk: Path, tools: Tools) -> str:
    if not tools.aapt:
        return ""
    result = run_cmd([tools.aapt, "dump", "badging", str(apk)], check=False)
    text = result.stdout + result.stderr
    m = re.search(r"application-label(?:-[^:]+)?:'([^']*)'", text)
    if m and m.group(1):
        return m.group(1)
    m = re.search(r"package: name='([^']+)'", text)
    return m.group(1) if m else ""


def list_third_party_packages(tools: Tools) -> list[str]:
    result = adb(["shell", "pm", "list", "packages", "-3"], tools)
    packages = []
    for line in result.stdout.splitlines():
        if line.startswith("package:"):
            packages.append(line.split(":", 1)[1].strip())
    return sorted(packages)


def resolve_package(query: str, tools: Tools, temp_dir: Path) -> tuple[str, str]:
    query = query.strip()
    if is_probably_package(query):
        info = get_package_info(query, tools)
        label = ""
        if info.pm_paths and tools.aapt:
            tmp_apk = temp_dir / f"{safe_name(query)}-base.apk"
            pull_file(info.pm_paths[0], tmp_apk, tools)
            label = get_label_from_apk(tmp_apk, tools)
        return query, label or query

    log(f"[*] Resolving app label: {query}")
    packages = list_third_party_packages(tools)
    matches: list[tuple[float, str, str]] = []

    for package in packages:
        try:
            info = get_package_info(package, tools)
            if not info.pm_paths:
                continue
            label = ""
            if tools.aapt:
                tmp_apk = temp_dir / f"{safe_name(package)}-base.apk"
                pull_file(info.pm_paths[0], tmp_apk, tools)
                label = get_label_from_apk(tmp_apk, tools)
            score = score_app_match(query, package, label)
            if score >= 0.58:
                matches.append((score, package, label or package))
        except Exception as exc:  # continue resolving other packages
            log(f"[!] Skipping {package}: {exc}")

    if not matches:
        # Show installed labels to help users choose quickly without app-specific hardcoding.
        raise AuditError(f"No installed third-party package matched app name: {query}")
    matches.sort(reverse=True, key=lambda item: item[0])
    if len(matches) > 1 and matches[0][0] - matches[1][0] < 0.08:
        formatted = "\n".join(f"- score={score:.2f} {pkg} ({label})" for score, pkg, label in matches[:10])
        raise AuditError(f"Multiple packages matched '{query}'. Re-run with --package.\n{formatted}")
    _, package, label = matches[0]
    return package, label


def write_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def sha256_file(path: Path) -> str:
    import hashlib

    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def write_hash_manifest(base: Path, files: Iterable[Path], output: Path) -> None:
    lines = []
    for file in sorted(files):
        if file.is_file():
            rel = file.relative_to(base).as_posix()
            lines.append(f"{sha256_file(file)}  {rel}")
    write_text(output, "\n".join(lines) + ("\n" if lines else ""))


def mkdirs(ctx: AuditContext) -> None:
    for path in [ctx.root, ctx.work, ctx.original_dir, ctx.merged_dir, ctx.runtime_dir, ctx.static_dir, ctx.logs_dir, ctx.report_dir]:
        path.mkdir(parents=True, exist_ok=True)
    for sub in RUNTIME_DIRS + ["external"]:
        (ctx.runtime_dir / sub).mkdir(parents=True, exist_ok=True)
    for sub in ["apktool-base", "apktool-splits", "jadx-splits"]:
        (ctx.static_dir / sub).mkdir(parents=True, exist_ok=True)


def snapshot(ctx: AuditContext, name: str) -> None:
    out = ctx.root / f"{name}_snapshot"
    out.mkdir(parents=True, exist_ok=True)
    package = ctx.package
    tools = ctx.tools
    write_text(out / "pm_path.txt", adb(["shell", "pm", "path", package], tools, check=False).stdout)
    write_text(out / "package_dumpsys.txt", adb(["shell", "dumpsys", "package", package], tools, check=False).stdout)
    write_text(out / "data_files.txt", su_shell(f"find /data/data/{package} -type f 2>/dev/null | sort", tools, check=False).stdout)
    write_text(out / "external_files.txt", su_shell(f"find /sdcard/Android/data/{package} -type f 2>/dev/null | sort", tools, check=False).stdout)
    write_text(out / "data_sizes.txt", su_shell(f"du -a /data/data/{package} 2>/dev/null | sort -n | tail -200", tools, check=False).stdout)

    find_expr = " -o ".join([f"-name '{ext}'" for ext in SPECIAL_EXTS])
    special_cmd = f"find /data/data/{package} /sdcard/Android/data/{package} -type f \\( {find_expr} \\) 2>/dev/null | sort"
    write_text(out / "special_files.txt", su_shell(special_cmd, tools, check=False).stdout)


def launch_app(ctx: AuditContext) -> None:
    if ctx.no_launch:
        log("[*] --no-launch set; skipping app launch.")
        return
    log(f"[*] Launching {ctx.package}")
    resolve = adb(["shell", "cmd", "package", "resolve-activity", "--brief", ctx.package], ctx.tools, check=False).stdout
    write_text(ctx.logs_dir / "resolve_activity.txt", resolve)
    adb(["shell", "monkey", "-p", ctx.package, "-c", "android.intent.category.LAUNCHER", "1"], ctx.tools, check=False)
    log(f"[*] Waiting {ctx.wait_seconds}s for runtime data/components...")
    time.sleep(ctx.wait_seconds)
    top = adb_shell("dumpsys activity activities | grep -E 'topResumedActivity|mResumedActivity' | head", ctx.tools, check=False).stdout
    write_text(ctx.logs_dir / "top_activity_after_launch.txt", top)


def pull_original_apks(ctx: AuditContext) -> None:
    log("[*] Pulling original APK/split APK files")
    paths = ctx.package_info.pm_paths or parse_pm_paths(adb(["shell", "pm", "path", ctx.package], ctx.tools).stdout)
    write_text(ctx.original_dir / "device_apk_paths.txt", "\n".join(paths) + "\n")
    write_text(ctx.original_dir / "pm_path.txt", adb(["shell", "pm", "path", ctx.package], ctx.tools).stdout)
    for device_path in paths:
        name = Path(device_path).name
        pull_file(device_path, ctx.original_dir / name, ctx.tools)
    write_hash_manifest(ctx.root, ctx.original_dir.glob("*.apk"), ctx.original_dir / "sha256.txt")


def export_runtime_data(ctx: AuditContext) -> None:
    log("[*] Exporting runtime data from /data/data")
    package = ctx.package
    remote = f"/data/local/tmp/audit_runtime_{safe_name(package)}"
    copy_parts = [f"rm -rf {remote}", f"mkdir -p {remote}"]
    for dirname in RUNTIME_DIRS:
        copy_parts.append(f"cp -a /data/data/{package}/{dirname} {remote}/ 2>/dev/null")
    copy_parts.append(f"chmod -R 777 {remote}")
    su_shell("; ".join(copy_parts), ctx.tools, check=False, timeout=120)

    pulled = ctx.runtime_dir / "_pulled"
    if pulled.exists():
        shutil.rmtree(pulled)
    adb(["pull", remote, str(pulled)], ctx.tools, check=False, timeout=240)

    for dirname in RUNTIME_DIRS:
        target = ctx.runtime_dir / dirname
        if target.exists():
            shutil.rmtree(target)
        src = pulled / dirname
        if src.exists():
            shutil.move(str(src), str(target))
        else:
            target.mkdir(parents=True, exist_ok=True)
    if pulled.exists():
        shutil.rmtree(pulled)

    external = su_shell(f"find /sdcard/Android/data/{package} -type f 2>/dev/null | sort", ctx.tools, check=False).stdout
    write_text(ctx.runtime_dir / "external" / "file_list.txt", external)

    manifest_lines = []
    for file in sorted(ctx.runtime_dir.rglob("*")):
        if file.is_file() and file.name not in {"file_manifest.txt", "sha256.txt"}:
            manifest_lines.append(file.relative_to(ctx.runtime_dir).as_posix())
    write_text(ctx.runtime_dir / "file_manifest.txt", "\n".join(manifest_lines) + ("\n" if manifest_lines else ""))
    write_hash_manifest(ctx.root, [p for p in ctx.runtime_dir.rglob("*") if p.is_file() and p.name != "sha256.txt"], ctx.runtime_dir / "sha256.txt")


def apk_files(ctx: AuditContext) -> list[Path]:
    return sorted(ctx.original_dir.glob("*.apk"))


def classify_apks(files: list[Path]) -> tuple[Optional[Path], list[Path], list[Path], list[Path]]:
    base = None
    abi_splits = []
    resource_splits = []
    other_splits = []
    for apk in files:
        name = apk.name
        if name == "base.apk":
            base = apk
        elif any(token in name for token in ["arm64", "armeabi", "x86", "x86_64"]):
            abi_splits.append(apk)
        elif any(token in name for token in ["xxhdpi", "xhdpi", "hdpi", "mdpi", "tvdpi", "xxxhdpi", "config.en", "config.vi"]):
            resource_splits.append(apk)
        else:
            other_splits.append(apk)
    return base, abi_splits, resource_splits, other_splits


def apktool_decode(apktool: str, apk: Path, out: Path, logs_dir: Path, extra: Optional[list[str]] = None) -> bool:
    if out.exists():
        shutil.rmtree(out)
    cmd = [apktool, "d", "-f"]
    if extra:
        cmd.extend(extra)
    cmd.extend([str(apk), "-o", str(out)])
    result = run_cmd(cmd, check=False)
    write_text(logs_dir / f"apktool_decode_{safe_name(apk.name)}.log", result.stdout + result.stderr)
    return result.returncode == 0


def copy_tree_merge(src: Path, dst: Path, *, skip_public_xml: bool = False) -> None:
    if not src.exists():
        return
    for item in src.rglob("*"):
        if not item.is_file():
            continue
        rel = item.relative_to(src)
        if skip_public_xml and rel.as_posix() == "values/public.xml":
            continue
        target = dst / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(item, target)


def extract_libs_from_apk(apk: Path, base_dir: Path) -> int:
    count = 0
    with zipfile.ZipFile(apk) as zf:
        for info in zf.infolist():
            if info.filename.startswith("lib/") and info.filename.endswith(".so"):
                target = base_dir / info.filename
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(info) as src, target.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                count += 1
    return count


def run_jadx_resources(jadx: str, apk: Path, out: Path, logs_dir: Path) -> Optional[Path]:
    if out.exists():
        shutil.rmtree(out)
    cmd = [jadx, "-d", str(out), "--show-bad-code", "--no-src", str(apk)]
    if not os.access(jadx, os.X_OK) and os.name != "nt":
        cmd = ["sh", jadx, "-d", str(out), "--show-bad-code", "--no-src", str(apk)]
    result = run_cmd(cmd, check=False, timeout=240)
    write_text(logs_dir / f"jadx_{safe_name(apk.name)}.log", result.stdout + result.stderr)
    res = out / "resources" / "res"
    return res if result.returncode == 0 and res.exists() else None


def rename_nine_patch_to_png(res_dir: Path) -> int:
    count = 0
    for file in sorted(res_dir.rglob("*.9.png")):
        target = file.with_name(file.name.replace(".9.png", ".png"))
        if target.exists():
            file.unlink()
        else:
            file.rename(target)
        count += 1
    return count


def collect_defined_resources(res_dir: Path) -> set[tuple[str, str]]:
    defined: set[tuple[str, str]] = set()
    values_dir = res_dir / "values"
    if not values_dir.exists():
        return defined
    pattern = re.compile(r'<(string|array|string-array|integer-array|bool|integer|color|dimen|style|plurals|item)\b[^>]*\bname="([A-Za-z0-9_]+)"')
    for xml_file in values_dir.glob("*.xml"):
        text = xml_file.read_text(encoding="utf-8", errors="ignore")
        for res_type, name in pattern.findall(text):
            normalized = "array" if res_type in {"array", "string-array", "integer-array"} else res_type
            defined.add((normalized, name))
    return defined


def placeholder_xml_entry(res_type: str, name: str) -> Optional[str]:
    if res_type == "string":
        return f'    <string name="{name}">{name}</string>'
    if res_type == "array":
        return f'    <array name="{name}" />'
    if res_type == "bool":
        return f'    <bool name="{name}">false</bool>'
    if res_type == "integer":
        return f'    <integer name="{name}">0</integer>'
    if res_type == "color":
        return f'    <color name="{name}">#00000000</color>'
    if res_type == "dimen":
        return f'    <dimen name="{name}">0dp</dimen>'
    if res_type == "style":
        return f'    <style name="{name}" />'
    return None


def add_missing_manifest_resource_placeholders(base_dir: Path, manifest_text: str) -> list[str]:
    res_dir = base_dir / "res"
    values_dir = res_dir / "values"
    values_dir.mkdir(parents=True, exist_ok=True)
    defined = collect_defined_resources(res_dir)
    refs = set(re.findall(r'@(?:[A-Za-z0-9_.]+:)?([A-Za-z0-9_]+)/([A-Za-z0-9_]+)', manifest_text))
    missing: list[tuple[str, str]] = []
    for res_type, name in refs:
        normalized = "array" if res_type in {"array", "string-array", "integer-array"} else res_type
        if (normalized, name) not in defined:
            if placeholder_xml_entry(normalized, name):
                missing.append((normalized, name))
    if not missing:
        return []
    target = values_dir / "audit_placeholders.xml"
    lines = ['<?xml version="1.0" encoding="utf-8"?>', '<resources>']
    notes = []
    for res_type, name in sorted(missing):
        entry = placeholder_xml_entry(res_type, name)
        if entry:
            lines.append(entry)
            notes.append(f"{res_type}/{name}")
    lines.append('</resources>')
    target.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return notes


def patch_manifest_and_known_resources(base_dir: Path) -> None:
    manifest = base_dir / "AndroidManifest.xml"
    if manifest.exists():
        backup = base_dir / "AndroidManifest.xml.before_merge_patch"
        if not backup.exists():
            shutil.copy2(manifest, backup)
        text = manifest.read_text(encoding="utf-8", errors="ignore")
        text = re.sub(r' android:requiredSplitTypes="[^"]*"', "", text)
        text = re.sub(r' android:splitTypes="[^"]*"', "", text)
        text = text.replace(
            '<meta-data android:name="com.android.vending.splits.required" android:value="true"/>',
            '<meta-data android:name="com.android.vending.splits.required" android:value="false"/>',
        )
        # Rebuilt single APKs cannot link manifest refs to sibling package names
        # such as @com.example.feature:string/foo. If the resources are present
        # locally, rewrite them to @string/foo. Missing simple refs get safe
        # placeholders to keep the rebuilt APK installable for analysis.
        text = re.sub(r'@(?:[A-Za-z0-9_]+\.)+[A-Za-z0-9_]+:([A-Za-z0-9_]+)/([A-Za-z0-9_]+)', r'@\1/\2', text)
        add_missing_manifest_resource_placeholders(base_dir, text)
        if 'android:extractNativeLibs="false"' in text:
            text = text.replace('android:extractNativeLibs="false"', 'android:extractNativeLibs="true"')
        elif 'android:extractNativeLibs=' not in text:
            text = text.replace('<application ', '<application android:extractNativeLibs="true" ', 1)
        manifest.write_text(text, encoding="utf-8")

    number_picker = base_dir / "res" / "layout" / "number_picker_material.xml"
    if number_picker.exists():
        text = number_picker.read_text(encoding="utf-8", errors="ignore")
        text = text.replace(
            "@android:style/TextAppearance.Material.Notification.Reply",
            "@android:style/TextAppearance.Material.Notification",
        )
        number_picker.write_text(text, encoding="utf-8")

    for rel in [Path("res/values-hdpi/styles.xml"), Path("res/values-xhdpi/drawables.xml")]:
        path = base_dir / rel
        if path.exists():
            path.unlink()


def build_with_apktool(apktool: str, base_dir: Path, output: Path, logs_dir: Path) -> bool:
    result = run_cmd([apktool, "b", str(base_dir), "-o", str(output)], check=False, timeout=600)
    write_text(logs_dir / f"apktool_build_{safe_name(output.name)}.log", result.stdout + result.stderr)
    return result.returncode == 0


def sign_apk(ctx: AuditContext, unsigned: Path, signed: Path) -> bool:
    if not ctx.tools.zipalign or not ctx.tools.apksigner:
        log("[!] zipalign/apksigner not found; leaving unsigned APK only.")
        return False

    debug_keystore = Path.home() / ".android" / "debug.keystore"
    if not debug_keystore.exists():
        log("[!] Debug keystore not found; create one with Android Studio or keytool. Leaving unsigned APK only.")
        return False

    aligned = signed.with_name(signed.stem + "-aligned.apk")
    run_cmd([ctx.tools.zipalign, "-p", "-f", "4", str(unsigned), str(aligned)], check=True)
    run_cmd([
        ctx.tools.apksigner,
        "sign",
        "--ks", str(debug_keystore),
        "--ks-key-alias", "androiddebugkey",
        "--ks-pass", "pass:android",
        "--key-pass", "pass:android",
        "--v4-signing-enabled", "false",
        "--out", str(signed),
        str(aligned),
    ], check=True)
    verify = run_cmd([ctx.tools.apksigner, "verify", "--verbose", "--print-certs", str(signed)], check=False)
    write_text(ctx.logs_dir / "apksigner_verify.log", verify.stdout + verify.stderr)
    return verify.returncode == 0


def merge_apks(ctx: AuditContext) -> None:
    if ctx.no_merge:
        log("[*] --no-merge set; skipping merge/decompile.")
        return
    if not ctx.tools.apktool:
        log("[!] apktool not found; skipping merge/decompile.")
        return

    log("[*] Decompiling and merging APK/split APK files")
    base_apk, abi_splits, resource_splits, other_splits = classify_apks(apk_files(ctx))
    if not base_apk:
        raise AuditError("base.apk not found in original APK files.")

    base_out = ctx.static_dir / "apktool-base"
    if not apktool_decode(ctx.tools.apktool, base_apk, base_out, ctx.logs_dir):
        raise AuditError("apktool failed to decode base.apk; cannot continue merge.")

    merge_notes = []
    lib_count = 0
    for split in abi_splits:
        split_out = ctx.static_dir / "apktool-splits" / split.stem
        apktool_decode(ctx.tools.apktool, split, split_out, ctx.logs_dir)
        lib_count += extract_libs_from_apk(split, base_out)
    merge_notes.append(f"Copied {lib_count} native libraries from ABI splits.")

    decoded_resource_splits = []
    for split in resource_splits + other_splits:
        split_out = ctx.static_dir / "apktool-splits" / split.stem
        if apktool_decode(ctx.tools.apktool, split, split_out, ctx.logs_dir):
            res = split_out / "res"
            if res.exists():
                copy_tree_merge(res, base_out / "res")
                decoded_resource_splits.append(f"{split.name}: apktool")
        elif ctx.tools.jadx:
            jadx_out = ctx.static_dir / "jadx-splits" / split.stem
            res = run_jadx_resources(ctx.tools.jadx, split, jadx_out, ctx.logs_dir)
            if res:
                copy_tree_merge(res, base_out / "res", skip_public_xml=True)
                decoded_resource_splits.append(f"{split.name}: jadx")
            else:
                merge_notes.append(f"Could not decode resources from {split.name}.")
        else:
            merge_notes.append(f"Could not decode {split.name}; jadx unavailable.")

    merge_notes.append("Resource split decoders: " + (", ".join(decoded_resource_splits) if decoded_resource_splits else "none"))

    patch_manifest_and_known_resources(base_out)
    renamed = rename_nine_patch_to_png(base_out / "res")
    if renamed:
        merge_notes.append(f"Renamed {renamed} .9.png files to .png for rebuild compatibility.")

    unsigned = ctx.merged_dir / f"{safe_name(ctx.app_name)}_merge-unsigned.apk"
    if not build_with_apktool(ctx.tools.apktool, base_out, unsigned, ctx.logs_dir):
        raise AuditError(f"apktool build failed. See logs in {ctx.logs_dir}")

    signed = ctx.merged_dir / f"{safe_name(ctx.app_name)}_merge.apk"
    if sign_apk(ctx, unsigned, signed):
        # Provide stable name too.
        stable = ctx.merged_dir / "app_merge.apk"
        shutil.copy2(signed, stable)
        merge_notes.append(f"Signed merged APK: {signed.name}")
    else:
        merge_notes.append(f"Unsigned merged APK: {unsigned.name}")

    write_text(ctx.merged_dir / "merge_notes.txt", "\n".join(merge_notes) + "\n")
    write_hash_manifest(ctx.root, ctx.merged_dir.glob("*.apk"), ctx.merged_dir / "sha256.txt")


def write_metadata(ctx: AuditContext) -> None:
    info = ctx.package_info
    metadata = {
        "packageName": ctx.package,
        "appName": ctx.app_name,
        "query": ctx.app_query,
        "versionName": info.version_name,
        "versionCode": info.version_code,
        "targetSdk": info.target_sdk,
        "source": "Installed Android device / adb pull",
        "installerPackageName": info.installer,
        "collectionDate": dt.date.today().isoformat(),
        "month": ctx.month,
        "host": {
            "platform": platform.platform(),
            "python": sys.version.split()[0],
        },
        "environment": {
            "rooted": True,
            "adbDevice": adb(["devices"], ctx.tools, check=False).stdout,
        },
        "originalApks": [p.relative_to(ctx.root).as_posix() for p in sorted(ctx.original_dir.glob("*.apk"))],
        "mergedApks": [p.relative_to(ctx.root).as_posix() for p in sorted(ctx.merged_dir.glob("*.apk"))],
        "runtimeData": "runtime-data/",
        "staticAnalysis": "static-analysis/",
        "notes": [
            "Use original split APKs for faithful dynamic testing.",
            "Merged APK is repacked/debug-signed and may differ from Play Store runtime behavior.",
        ],
    }
    write_text(ctx.root / "metadata.json", json.dumps(metadata, indent=2, ensure_ascii=False) + "\n")

    selected = adb(["shell", "dumpsys", "package", ctx.package], ctx.tools, check=False).stdout
    lines = []
    for line in selected.splitlines():
        if re.search(r"Package \[|versionCode|versionName|firstInstallTime|lastUpdateTime|installerPackageName|signatures|pkgFlags|privateFlags|targetSdk", line):
            lines.append(line)
    write_text(ctx.root / "package_info.txt", "\n".join(lines) + "\n")


def write_readme(ctx: AuditContext) -> None:
    content = f"""# Android Audit Bundle — {ctx.app_name}

Package: `{ctx.package}`  
Version: `{ctx.package_info.version_name}` / `{ctx.package_info.version_code}`  
Month: `{ctx.month}`  
Generated: `{dt.datetime.now().isoformat(timespec='seconds')}`

## Layout

- `original/` — original APK/split APK files pulled from the device.
- `merged/` — best-effort merged/repacked APK for convenience static analysis/testing.
- `runtime-data/` — data pulled from `/data/data/{ctx.package}` after launch/wait.
- `static-analysis/` — apktool/jadx decode outputs.
- `logs/` — command/tool logs.
- `report/` — place for manual findings.
- `metadata.json` — machine-readable metadata.
- `package_info.txt` — selected `dumpsys package` info.

## Important Notes

Use `original/` APK splits for faithful dynamic testing. The merged APK is rebuilt and debug-signed, so it may fail signature/integrity checks and should not be treated as production-equivalent.

## Useful Files

- Original hashes: `original/sha256.txt`
- Merged hashes: `merged/sha256.txt`
- Runtime file list: `runtime-data/file_manifest.txt`
- Runtime hashes: `runtime-data/sha256.txt`
"""
    write_text(ctx.root / "README.md", content)


def print_summary(ctx: AuditContext) -> None:
    original_count = len(list(ctx.original_dir.glob("*.apk")))
    merged_count = len(list(ctx.merged_dir.glob("*.apk")))
    runtime_count = len([p for p in ctx.runtime_dir.rglob("*") if p.is_file()])
    log("\n=== Audit Complete ===")
    log(f"App:      {ctx.app_name}")
    log(f"Package:  {ctx.package}")
    log(f"Bundle:   {ctx.root}")
    log(f"Original APK files: {original_count}")
    log(f"Merged APK files:   {merged_count}")
    log(f"Runtime files:      {runtime_count}")
    if (ctx.merged_dir / "app_merge.apk").exists():
        log(f"Merged APK: {ctx.merged_dir / 'app_merge.apk'}")
    log("Next: open README.md or metadata.json in the bundle.")


def build_context(args: argparse.Namespace, tools: Tools, package: str, app_name: str) -> AuditContext:
    info = get_package_info(package, tools)
    info.label = app_name
    month = args.month or dt.date.today().strftime("%Y-%m")
    output_root = Path(args.output).expanduser().resolve()
    app_dir_name = package
    root = output_root / "apps" / app_dir_name / month
    work = root / "work"
    return AuditContext(
        app_query=args.app,
        package=package,
        app_name=app_name,
        month=month,
        root=root,
        work=work,
        original_dir=root / "original",
        merged_dir=root / "merged",
        runtime_dir=root / "runtime-data",
        static_dir=root / "static-analysis",
        logs_dir=root / "logs",
        report_dir=root / "report",
        tools=tools,
        wait_seconds=args.wait,
        no_launch=args.no_launch,
        no_merge=args.no_merge,
        package_info=info,
    )




def is_executable_or_file(path_text: str) -> bool:
    if not path_text:
        return False
    path = Path(path_text).expanduser()
    return path.exists() and path.is_file()


def prompt_tool_path(name: str, current: Optional[str], auto: Optional[str], note: str) -> Optional[str]:
    print(f"\n{name}")
    print(f"  Role: {note}")
    print(f"  Current config: {current or '-'}")
    print(f"  Auto-detected:   {auto or '-'}")
    print("  Options:")
    print("    [Enter] keep current if set, otherwise use auto-detected")
    print("    path    type a custom executable path")
    print("    skip    leave empty")
    value = input("  Select/path: ").strip().strip('"')
    if value.lower() == "skip":
        return None
    if not value:
        return current or auto
    expanded = str(Path(value).expanduser())
    if not is_executable_or_file(expanded):
        print(f"  [!] Path does not exist or is not a file: {expanded}")
        confirm = input("  Save anyway? [y/N]: ").strip().lower()
        if confirm != "y":
            return current or auto
    return expanded


def setup_ui(args: argparse.Namespace) -> int:
    print("Android Audit Tool Setup")
    print("=" * 24)
    print(f"Config file: {CONFIG_FILE}")
    print("This wizard stores tool paths so future runs do not need --adb/--apktool/etc.\n")

    config = load_config()
    configured = config.get("tools", {})

    # Temporarily ignore configured values to show true auto-detection.
    probe = argparse.Namespace(**vars(args))
    for name in TOOL_NAMES:
        setattr(probe, name, None)
    auto_tools = discover_tools(probe, require_adb=False)

    notes = {
        "adb": "REQUIRED: connect to Android device, launch app, pull APK/data.",
        "apktool": "Required for decompile/rebuild/merge. Optional if using --no-merge.",
        "jadx": "Recommended fallback for resource/density split decoding.",
        "aapt": "Recommended for resolving app label and APK metadata.",
        "zipalign": "Recommended for align merged APK before signing.",
        "apksigner": "Recommended for signing merged APK.",
    }
    auto_map = auto_tools.__dict__
    new_tools = {}
    for name in TOOL_NAMES:
        selected = prompt_tool_path(name, configured.get(name), auto_map.get(name), notes[name])
        if selected:
            new_tools[name] = selected

    config["tools"] = new_tools
    save_config(config)
    print(f"\nSaved config to: {CONFIG_FILE}")
    print("\nNext recommended command:")
    print("  python3 android_audit.py --doctor")
    print("\nThen run an audit, for example:")
    print('  python3 android_audit.py "Example App" --wait 30 --clean --clear-data')
    return 0

def install_recommendations() -> str:
    return r"""
Tool installation recommendations

Official references:
  Android Studio / Command-line tools: https://developer.android.com/studio
  Android SDK Platform-Tools (adb):   https://developer.android.com/tools/releases/platform-tools
  Android SDK Build-Tools:            https://developer.android.com/tools/releases/build-tools
  sdkmanager:                         https://developer.android.com/tools/sdkmanager
  Apktool install guide:              https://apktool.org/docs/install
  Apktool homepage:                   https://apktool.org/
  JADX GitHub:                        https://github.com/skylot/jadx
  JADX releases:                      https://github.com/skylot/jadx/releases
  split-apks-merger:                  https://github.com/DieHertz/split-apks-merger

macOS (Homebrew + Android SDK):
  brew install android-platform-tools apktool jadx openjdk
  # Install Android Studio or Android command-line tools from the official Android Studio page.
  # Then install SDK Build-Tools in Android Studio SDK Manager, or via sdkmanager:
  sdkmanager --install "platform-tools" "build-tools;37.0.0" "cmdline-tools;latest"

Linux (Debian/Ubuntu + Android SDK):
  sudo apt update
  sudo apt install android-tools-adb apktool default-jdk unzip python3
  # Install jadx from GitHub releases if your package manager lacks it.
  # Install official Android command-line tools, then:
  sdkmanager --install "platform-tools" "build-tools;37.0.0" "cmdline-tools;latest"

Windows:
  1. Install Android Studio or Android command-line tools from https://developer.android.com/studio.
  2. Install Android SDK Platform-Tools and Build-Tools in SDK Manager.
  3. Add platform-tools and build-tools to PATH, for example:
     C:\Users\<you>\AppData\Local\Android\Sdk\platform-tools
     C:\Users\<you>\AppData\Local\Android\Sdk\build-tools\37.0.0
  4. Download apktool.bat + apktool.jar from https://apktool.org/docs/install and add their folder to PATH.
  5. Download jadx from https://github.com/skylot/jadx/releases and add jadx\bin to PATH.
  6. Install a JDK if apktool/jadx cannot find Java.

Required/optional roles:
  adb       REQUIRED: device connection, launch app, pull APK/data.
  Java/JDK  REQUIRED by apktool and jadx.
  apktool   REQUIRED for merge/decompile/rebuild. Not needed with --no-merge.
  jadx      Recommended: fallback for density/resource split decoding.
  aapt      Recommended: resolve app label and inspect APK metadata.
  zipalign  Recommended: align merged APK before signing.
  apksigner Recommended: sign merged APK for install testing.
  split-apks-merger Optional: reference implementation/alternative resource merge helper.

Root check:
  adb shell su -c id
  Expected: uid=0(root)
""".strip()


def doctor(tools: Tools) -> int:
    checks = [
        ("adb", tools.adb, True, "Required for all device operations."),
        ("apktool", tools.apktool, False, "Required for merge/decompile/rebuild."),
        ("jadx", tools.jadx, False, "Recommended fallback for split resource decoding."),
        ("aapt", tools.aapt, False, "Recommended for resolving app labels and APK metadata."),
        ("zipalign", tools.zipalign, False, "Recommended for aligned installable merged APK."),
        ("apksigner", tools.apksigner, False, "Recommended for signing merged APK."),
    ]
    print("Android Audit Tool Doctor")
    print("=" * 28)
    missing_required = False
    missing_optional = False
    for name, path, required, note in checks:
        status = "OK" if path else ("MISSING" if required else "NOT FOUND")
        print(f"{name:10} {status:10} {path or '-'}")
        print(f"{'':10} {'':10} {note}")
        if required and not path:
            missing_required = True
        if not required and not path:
            missing_optional = True

    if tools.adb:
        devices_result = adb(["devices"], tools, check=False)
        devices = (devices_result.stdout + devices_result.stderr).strip()
        print("\nadb devices:")
        print(devices or "<no output>")
        root_result = adb_shell("su -c id", tools, check=False)
        root = (root_result.stdout + root_result.stderr).strip()
        print("\nroot check:")
        print(root or "Root not available or su prompt denied.")

    print("\n" + install_recommendations())
    if missing_required:
        return 2
    if missing_optional:
        return 1
    return 0

def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Automate Android split APK audit bundle collection and best-effort merge.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("app", nargs="?", help="App label on device/Play Store name or package name (e.g. com.example.app). Not required with --doctor.")
    parser.add_argument("--doctor", action="store_true", help="Check required/recommended tools and print install guidance.")
    parser.add_argument("--setup", action="store_true", help="Interactive tool path setup UI; saves config to ~/.android-audit/config.json.")
    parser.add_argument("--package", dest="package_override", help="Explicit package name; skips label resolution.")
    parser.add_argument("--output", default="android-security-monthly-review", help="Output audit root directory.")
    parser.add_argument("--month", help="Collection month folder, e.g. 2026-05. Defaults to current YYYY-MM.")
    parser.add_argument("--wait", type=int, default=20, help="Seconds to wait after app launch for runtime data/components.")
    parser.add_argument("--no-launch", action="store_true", help="Do not launch the app; still collect current state.")
    parser.add_argument("--clear-data", action="store_true", help="Run pm clear <package> before the before_snapshot to simulate first launch. This deletes app data.")
    parser.add_argument("--no-merge", action="store_true", help="Skip decompile/merge/build steps.")
    parser.add_argument("--adb", help="Path to adb.")
    parser.add_argument("--apktool", help="Path to apktool.")
    parser.add_argument("--jadx", help="Path to jadx CLI.")
    parser.add_argument("--aapt", help="Path to aapt.")
    parser.add_argument("--zipalign", help="Path to zipalign.")
    parser.add_argument("--apksigner", help="Path to apksigner.")
    parser.add_argument("--clean", action="store_true", help="Remove existing bundle directory before running.")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    try:
        args = parse_args(argv)
        apply_config_to_args(args)
        if args.setup:
            return setup_ui(args)
        tools = discover_tools(args)
        if args.doctor:
            return doctor(tools)
        if not args.app:
            raise AuditError("Missing app argument. Use --doctor to only check tools, or pass an app label/package.")
        log("[*] Tool discovery:")
        for name, value in tools.__dict__.items():
            log(f"    {name}: {value or 'NOT FOUND'}")

        adb(["devices"], tools, check=True)
        with tempfile.TemporaryDirectory(prefix="android-audit-resolve-") as tmp:
            tmp_path = Path(tmp)
            if args.package_override:
                package = args.package_override
                app_name = args.app
            else:
                package, app_name = resolve_package(args.app, tools, tmp_path)

        ctx = build_context(args, tools, package, app_name)
        if args.clean and ctx.root.exists():
            shutil.rmtree(ctx.root)
        mkdirs(ctx)

        log(f"[*] Resolved app: {ctx.app_name} ({ctx.package})")
        log(f"[*] Output bundle: {ctx.root}")

        if args.clear_data:
            log(f"[*] Clearing app data for first-run baseline: {ctx.package}")
            adb(["shell", "pm", "clear", ctx.package], ctx.tools, check=False)
        snapshot(ctx, "before")
        launch_app(ctx)
        snapshot(ctx, "after")
        pull_original_apks(ctx)
        export_runtime_data(ctx)
        merge_apks(ctx)
        write_metadata(ctx)
        write_readme(ctx)
        print_summary(ctx)
        return 0
    except AuditError as exc:
        print(f"[ERROR] {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("\n[ERROR] Interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
