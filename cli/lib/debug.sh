#!/usr/bin/env bash
# ==============================================================================
# debug.sh — Fast dev loop, smart logcat, watch mode & APK/device diagnostics
# Part of android-devkit
# ==============================================================================

# Inspect an APK inside the builder image using apksigner + aapt2.
inspect_apk_metadata() {
    local apk_path="$1"
    [[ -f "${apk_path}" ]] || die "APK が見つかりません: ${apk_path}"
    ensure_builder_image
    local apk_abs
    apk_abs="$(realpath "${apk_path}")"

    docker run --rm \
        -u "$(id -u):$(id -g)" \
        -v "${apk_abs}:/tmp/inspect.apk:ro" \
        "${BUILDER_IMAGE}" \
        bash -c '
            BT="/opt/android-sdk/build-tools/35.0.0"
            if [[ -x "${BT}/aapt2" ]]; then
                echo "=== AAPT2 ==="
                "${BT}/aapt2" dump badging /tmp/inspect.apk 2>/dev/null | grep -E "^(package:|application-debuggable|sdkVersion:|targetSdkVersion:)" || true
            fi
            echo "=== APKSIGNER ==="
            "${BT}/apksigner" verify --verbose --print-certs /tmp/inspect.apk 2>&1 || true
        '
}

# Quick verification that an APK is signed with a non-debug certificate.
verify_release_signed_apk() {
    local apk_path="$1"
    local info
    info="$(inspect_apk_metadata "${apk_path}")"
    local sha256 dn
    sha256="$(printf '%s\n' "${info}" | awk '/Signer #1 certificate SHA-256 digest:/ && !d {print $NF; d=1}')"
    dn="$(printf '%s\n' "${info}" | awk -F': ' '/Signer #1 certificate DN:/ && !d {print $2; d=1}')"

    if [[ -z "${sha256}" ]]; then
        color_err "APK の署名検証に失敗しました: ${apk_path}"
        printf '%s\n' "${info}" >&2
        return 1
    fi
    if [[ "${dn}" == *"CN=Android Debug"* ]]; then
        color_err "APK が Release 鍵ではなく Debug 鍵 (${dn}) で署名されています: ${apk_path}"
        color_warn "アプリの app/build.gradle.kts が ANDROID_SIGN_DEBUG_WITH_RELEASE=true に対応しているか確認してください。"
        return 1
    fi
    color_ok "Verified Release signature: SHA-256=${sha256:0:16}... (${dn})"
}

resolve_launcher_component() {
    local serial="$1"
    local app_id="$2"
    run_adb -s "${serial}" shell cmd package resolve-activity --brief "${app_id}" 2>/dev/null \
        | tr -d '\r' | tail -n 1 | grep -E '^[^/[:space:]]+/[^[:space:]]+$' || true
}

launch_app_on_device() {
    local serial="$1"
    local app_id="$2"
    local comp
    comp="$(resolve_launcher_component "${serial}" "${app_id}")"
    if [[ -n "${comp}" ]]; then
        run_adb -s "${serial}" shell am start -W -n "${comp}" >/dev/null 2>&1 \
            && return 0
    fi
    run_adb -s "${serial}" shell monkey -p "${app_id}" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
}

force_stop_package_on_device() {
    local serial="$1"
    local pkg="$2"
    if run_adb -s "${serial}" shell am force-stop "${pkg}" >/dev/null 2>&1; then
        return 0
    fi
    # Fallback via root for system/third-party target apps (e.g. Xposed host process)
    run_adb -s "${serial}" shell "su -c 'am force-stop ${pkg}'" >/dev/null 2>&1 || true
}

cmd_launch() {
    local serial_arg=""
    local restart="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            --restart|-r) restart="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev launch [--serial <id|alias>] [--restart]
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local project_dir app_id serial
    project_dir="$(find_project_root)"
    app_id="$(detect_application_id "${project_dir}")" || die "applicationId を検出できませんでした。"
    load_project_dev_config "${project_dir}"
    [[ -z "${serial_arg}" && -n "${DEV_DEFAULT_SERIAL}" ]] && serial_arg="${DEV_DEFAULT_SERIAL}"
    serial="$(resolve_target_serial "${serial_arg}" true)"

    if [[ "${restart}" == "true" ]]; then
        color_info "Force-stopping ${app_id} on ${serial}..."
        force_stop_package_on_device "${serial}" "${app_id}"
    fi
    color_info "Launching ${app_id} on ${serial}..."
    launch_app_on_device "${serial}" "${app_id}"
    color_ok "Launched ${app_id}"
}

cmd_restart() {
    cmd_launch --restart "$@"
}

cmd_stop() {
    local serial_arg=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev stop [--serial <id|alias>]
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local project_dir app_id serial
    project_dir="$(find_project_root)"
    app_id="$(detect_application_id "${project_dir}")" || die "applicationId を検出できませんでした。"
    load_project_dev_config "${project_dir}"
    [[ -z "${serial_arg}" && -n "${DEV_DEFAULT_SERIAL}" ]] && serial_arg="${DEV_DEFAULT_SERIAL}"
    serial="$(resolve_target_serial "${serial_arg}" true)"

    color_info "Force-stopping ${app_id} on ${serial}..."
    force_stop_package_on_device "${serial}" "${app_id}"
    color_ok "Stopped ${app_id}"
}

cmd_clear_data() {
    local serial_arg=""
    local yes="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            --yes|-y) yes="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev clear-data [--serial <id|alias>] [--yes]
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local project_dir app_id serial
    project_dir="$(find_project_root)"
    app_id="$(detect_application_id "${project_dir}")" || die "applicationId を検出できませんでした。"
    load_project_dev_config "${project_dir}"
    [[ -z "${serial_arg}" && -n "${DEV_DEFAULT_SERIAL}" ]] && serial_arg="${DEV_DEFAULT_SERIAL}"
    serial="$(resolve_target_serial "${serial_arg}" true)"

    if [[ "${yes}" != "true" ]]; then
        read -rp "端末 ${serial} の ${app_id} データを消去しますか？ [y/N]: " ans
        [[ "${ans}" =~ ^[Yy]$ ]] || { color_info "キャンセルしました。"; return 0; }
    fi
    run_adb -s "${serial}" shell pm clear "${app_id}"
    color_ok "Cleared data for ${app_id} on ${serial}"
}

cmd_screenshot() {
    local serial_arg=""
    local out_file=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            -o|--output) out_file="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev screenshot [-o <output.png>] [--serial <id|alias>]
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"
    if [[ -z "${out_file}" ]]; then
        local ts base_dir app_slug
        ts="$(date +%Y%m%d-%H%M%S)"
        if base_dir="$(find_project_root 2>/dev/null)"; then
            app_slug="$(basename "${base_dir}")"
            mkdir -p "${base_dir}/dist/screenshots"
            out_file="${base_dir}/dist/screenshots/${app_slug}-${ts}.png"
        else
            out_file="./screenshot-${ts}.png"
        fi
    else
        mkdir -p "$(dirname "${out_file}")"
    fi

    color_info "Capturing screenshot from ${serial}..."
    run_adb -s "${serial}" exec-out screencap -p > "${out_file}"
    [[ -s "${out_file}" ]] || die "スクリーンショットの取得に失敗しました。"
    color_ok "Saved screenshot: ${out_file}"
}

cmd_shell() {
    local serial_arg=""
    local as_root="false"
    local run_as="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            --root) as_root="true" ;;
            --run-as) run_as="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev shell [--serial <id|alias>] [--root|--run-as] [command...]
USAGE
                return 0
                ;;
            --) shift; break ;;
            *) break ;;
        esac
        shift
    done

    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"
    if [[ "${as_root}" == "true" ]]; then
        if [[ $# -gt 0 ]]; then
            run_adb -s "${serial}" shell su -c "$*"
        else
            run_adb -s "${serial}" shell su
        fi
    elif [[ "${run_as}" == "true" ]]; then
        local project_dir app_id
        project_dir="$(find_project_root)"
        app_id="$(detect_application_id "${project_dir}")" || die "applicationId を検出できませんでした。"
        run_adb -s "${serial}" shell run-as "${app_id}" "$@"
    else
        run_adb -s "${serial}" shell "$@"
    fi
}

cmd_apk() {
    local sub="${1:-info}"
    shift || true
    [[ "${sub}" == "info" ]] || die "Usage: android-dev apk info [debug|debug-signed|release|<path>] [--serial <id|alias>]"

    local target="debug-signed"
    local serial_arg=""
    local explicit_target="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev apk info [debug|debug-signed|release|<apk-path>] [--serial <id|alias>]

ローカル APK の署名証明書 SHA-256・バージョン・debuggable 属性を表示し、
接続中端末があれば実機インストール済み情報と比較診断します。
USAGE
                return 0
                ;;
            -*) die "不明なオプション: $1" ;;
            *) target="$1"; explicit_target="true" ;;
        esac
        shift
    done

    local project_dir="" app_name="" apk_path="" app_id=""
    if [[ -f "${target}" ]]; then
        apk_path="${target}"
    else
        project_dir="$(find_project_root)"
        app_name="$(basename "${project_dir}")"
        if [[ "${explicit_target}" == "false" ]]; then
            # Pick newest among dist/{debug-signed,release,debug}.apk
            local cand
            for cand in \
                "${project_dir}/dist/${app_name}-debug-signed.apk" \
                "${project_dir}/dist/${app_name}-release.apk" \
                "${project_dir}/dist/${app_name}-debug.apk"; do
                if [[ -f "${cand}" ]]; then
                    apk_path="${cand}"
                    break
                fi
            done
            [[ -n "${apk_path}" ]] || die "dist/ 配下にビルド済み APK が見つかりません。先に 'android-dev build' を実行してください。"
        else
            apk_path="${project_dir}/dist/${app_name}-${target}.apk"
            [[ -f "${apk_path}" ]] || die "APK が見つかりません: ${apk_path}"
        fi
    fi

    color_info "Inspecting local APK: ${apk_path}"
    local meta
    meta="$(inspect_apk_metadata "${apk_path}")"

    local parsed
    parsed="$(python3 - "${meta}" <<'PY'
import re, sys
text = sys.argv[1]
m_pkg = re.search(r"package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", text)
pkg = m_pkg.group(1) if m_pkg else ""
vcode = m_pkg.group(2) if m_pkg else ""
vname = m_pkg.group(3) if m_pkg else ""
debuggable = "true" if "application-debuggable" in text else "false"
m_sha = re.search(r"Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]+)", text)
sha = m_sha.group(1) if m_sha else ""
m_dn = re.search(r"Signer #1 certificate DN:\s*(.+)", text)
dn = m_dn.group(1).strip() if m_dn else ""
verified = "Verifies" in text and "DOES NOT VERIFY" not in text
print(f"pkg={pkg}")
print(f"vcode={vcode}")
print(f"vname={vname}")
print(f"debuggable={debuggable}")
print(f"sha={sha}")
print(f"dn={dn}")
print(f"verified={verified}")
PY
)"
    local local_pkg local_vcode local_vname local_dbg local_sha local_dn local_ver
    local_pkg="$(printf '%s\n' "${parsed}" | awk -F= '$1=="pkg"{print $2}')"
    local_vcode="$(printf '%s\n' "${parsed}" | awk -F= '$1=="vcode"{print $2}')"
    local_vname="$(printf '%s\n' "${parsed}" | awk -F= '$1=="vname"{print $2}')"
    local_dbg="$(printf '%s\n' "${parsed}" | awk -F= '$1=="debuggable"{print $2}')"
    local_sha="$(printf '%s\n' "${parsed}" | awk -F= '$1=="sha"{print $2}')"
    local_dn="$(printf '%s\n' "${parsed}" | awk -F= '$1=="dn"{print substr($0,4)}')"
    local_ver="$(printf '%s\n' "${parsed}" | awk -F= '$1=="verified"{print $2}')"

    echo "  File:          ${apk_path} ($(du -h "${apk_path}" | awk '{print $1}'))"
    echo "  Package:       ${local_pkg:-unknown}"
    echo "  Version:       ${local_vname:-unknown} (versionCode=${local_vcode:-unknown})"
    echo "  Debuggable:    ${local_dbg}"
    echo "  Verified:      ${local_ver}"
    echo "  Signer DN:     ${local_dn:-unknown}"
    echo "  Signer SHA256: ${local_sha:-unknown}"

    app_id="${local_pkg}"
    if [[ -z "${app_id}" && -n "${project_dir}" ]]; then
        app_id="$(detect_application_id "${project_dir}" 2>/dev/null || true)"
    fi

    local serial=""
    if serial="$(resolve_target_serial "${serial_arg}" false 2>/dev/null)" && [[ -n "${app_id}" ]]; then
        echo
        color_info "Installed on device (${serial}): ${app_id}"
        local dump
        dump="$(run_adb -s "${serial}" shell dumpsys package "${app_id}" 2>/dev/null || true)"
        if [[ "${dump}" == *"Unable to find package"* || -z "${dump}" ]]; then
            echo "  Status:        not installed on device"
            return 0
        fi
        local dev_vcode dev_vname dev_flags dev_updated dev_pid
        dev_vcode="$(printf '%s\n' "${dump}" | grep -oE 'versionCode=[0-9]+' | head -n 1 | cut -d= -f2 || true)"
        dev_vname="$(printf '%s\n' "${dump}" | grep -oE 'versionName=[^[:space:]]+' | head -n 1 | cut -d= -f2 || true)"
        dev_flags="$(printf '%s\n' "${dump}" | grep -E 'pkgFlags=\[' | head -n 1 | sed 's/^[[:space:]]*//' || true)"
        dev_updated="$(printf '%s\n' "${dump}" | grep -E 'lastUpdateTime=' | head -n 1 | sed 's/^[[:space:]]*//' || true)"
        dev_pid="$(run_adb -s "${serial}" shell pidof "${app_id}" 2>/dev/null | tr -d '\r\n' || true)"

        echo "  Version:       ${dev_vname:-unknown} (versionCode=${dev_vcode:-unknown})"
        echo "  Updated:       ${dev_updated:-unknown}"
        echo "  Flags:         ${dev_flags:-unknown}"
        echo "  Running PID:   ${dev_pid:-(not running)}"

        if [[ "${local_vcode}" =~ ^[0-9]+$ && "${dev_vcode}" =~ ^[0-9]+$ ]]; then
            if (( local_vcode >= dev_vcode )); then
                color_ok "Version check OK: local (${local_vcode}) >= device (${dev_vcode})"
            else
                color_warn "Version downgrade: local (${local_vcode}) < device (${dev_vcode}) — use 'android-dev dev' to auto-align versionCode"
            fi
        fi
        if [[ "${local_dn}" == *"CN=Android Debug"* ]]; then
            color_warn "Local APK uses Debug key; overwriting a Release-signed app on device will fail with INSTALL_FAILED_UPDATE_INCOMPATIBLE."
        fi
    fi
}

cmd_log() {
    local serial_arg=""
    local tag_regex=""
    local grep_regex=""
    local min_level=""
    local crash_only="false"
    local clear_first="false"
    local dump_only="false"
    local all_procs="false"
    local no_color="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            --tag|-t) tag_regex="$2"; shift ;;
            --grep|-g) grep_regex="$2"; shift ;;
            --level|-L) min_level="$2"; shift ;;
            --crash) crash_only="true" ;;
            --clear|-c) clear_first="true" ;;
            --dump|-d) dump_only="true" ;;
            --all|-a) all_procs="true" ;;
            --no-color) no_color="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev log [options]

現在のアプリ（applicationId 自動検出）の PID に自動追従してカラー logcat を表示します。
.android-dev.conf の DEV_LOG_TAGS や --tag を併用すると、Xposed ホストプロセス等の関連ログも同時に横断監視できます。

Options:
  -s, --serial <id|alias>   対象デバイス
  -t, --tag <regex>         追加で監視するタグ正規表現（例: "MyApp|MyModule"）
  -g, --grep <regex>        メッセージ本文フィルタ正規表現
  -L, --level <V|D|I|W|E>   最低ログレベル（既定: D）
  --crash                   直近クラッシュログ (-b crash -d) のみ表示
  -c, --clear               監視前に logcat バッファをクリア
  -d, --dump                現在のバッファをダンプして終了
  -a, --all                 PID フィルタを無効化しタグ/grep のみで表示
  --no-color                カラー表示を無効化
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local project_dir="" app_id=""
    if project_dir="$(find_project_root 2>/dev/null)"; then
        app_id="$(detect_application_id "${project_dir}" 2>/dev/null || true)"
        load_project_dev_config "${project_dir}"
        [[ -z "${tag_regex}" && -n "${DEV_LOG_TAGS}" ]] && tag_regex="${DEV_LOG_TAGS}"
        [[ -z "${min_level}" && -n "${DEV_LOG_LEVEL}" ]] && min_level="${DEV_LOG_LEVEL}"
        [[ -z "${serial_arg}" && -n "${DEV_DEFAULT_SERIAL}" ]] && serial_arg="${DEV_DEFAULT_SERIAL}"
    fi
    [[ -z "${min_level}" ]] && min_level="D"

    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"

    if [[ "${crash_only}" == "true" ]]; then
        color_info "Crash logs on ${serial}:"
        run_adb -s "${serial}" logcat -b crash -d -v threadtime
        return 0
    fi

    if [[ "${clear_first}" == "true" ]]; then
        run_adb -s "${serial}" logcat -c
    fi

    local adb_bin=""
    adb_bin="$(find_host_adb 2>/dev/null || true)"
    if [[ -z "${adb_bin}" ]]; then
        color_warn "ホスト adb が未導入のためコンテナ adb で簡易実行します（'android-dev setup-adb' 導入推奨）。"
        local args=(logcat -v threadtime)
        [[ "${dump_only}" == "true" ]] && args+=(-d)
        run_adb -s "${serial}" "${args[@]}"
        return $?
    fi

    color_info "Streaming logcat on ${serial} (app=${app_id:-none}, tags=${tag_regex:-none}, level>=${min_level}) — Ctrl+C to stop"

    python3 -u - "${adb_bin}" "${serial}" "${app_id}" "${tag_regex}" "${grep_regex}" "${min_level}" "${dump_only}" "${all_procs}" "${no_color}" <<'PY'
import re
import signal
import subprocess
import sys
import threading
import time

adb_bin, serial, app_id, tag_rx_s, grep_rx_s, min_level, dump_only_s, all_procs_s, no_color_s = sys.argv[1:10]
dump_only = dump_only_s == "true"
all_procs = all_procs_s == "true"
use_color = (no_color_s != "true") and sys.stdout.isatty()

LEVEL_RANK = {"V": 0, "D": 1, "I": 2, "W": 3, "E": 4, "F": 5, "A": 5}
min_rank = LEVEL_RANK.get(min_level.upper(), 1)

COLORS = {
    "V": "\033[90m",
    "D": "\033[36m",
    "I": "\033[32m",
    "W": "\033[33m",
    "E": "\033[31;1m",
    "F": "\033[41;97;1m",
}
RESET = "\033[0m"
DIM = "\033[2m"

tag_rx = re.compile(tag_rx_s, re.IGNORECASE) if tag_rx_s else None
grep_rx = re.compile(grep_rx_s, re.IGNORECASE) if grep_rx_s else None

# threadtime: MM-DD HH:MM:SS.mmm  PID  TID L TAG: message
LINE_RX = re.compile(r"^(\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\.\d{3})\s+(\d+)\s+(\d+)\s+([VDIWEFA])\s+(.*?):\s?(.*)$")

tracked_pids = set()
pid_lock = threading.Lock()
stop_event = threading.Event()

def fetch_pids():
    if not app_id or all_procs:
        return set()
    try:
        out = subprocess.check_output(
            [adb_bin, "-s", serial, "shell", "pidof", app_id],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=3,
        ).strip()
        return {p for p in out.split() if p.isdigit()}
    except Exception:
        return set()

def pid_watcher():
    global tracked_pids
    prev = set()
    while not stop_event.is_set():
        cur = fetch_pids()
        with pid_lock:
            tracked_pids = cur
        if cur != prev and app_id and not all_procs:
            if cur:
                sys.stderr.write(f"\033[1;35m[logcat]\033[0m Tracking {app_id} PID(s): {', '.join(sorted(cur))}\n")
            elif prev:
                sys.stderr.write(f"\033[1;35m[logcat]\033[0m {app_id} stopped; waiting for restart...\n")
            sys.stderr.flush()
            prev = cur
        stop_event.wait(2.0)

if app_id and not all_procs:
    with pid_lock:
        tracked_pids = fetch_pids()
    if tracked_pids:
        sys.stderr.write(f"\033[1;35m[logcat]\033[0m Tracking {app_id} PID(s): {', '.join(sorted(tracked_pids))}\n")
    else:
        sys.stderr.write(f"\033[1;35m[logcat]\033[0m Waiting for {app_id} PID (tag filter still active)...\n")
    sys.stderr.flush()
    if not dump_only:
        t = threading.Thread(target=pid_watcher, daemon=True)
        t.start()

cmd = [adb_bin, "-s", serial, "logcat", "-v", "threadtime"]
if dump_only:
    cmd.append("-d")
else:
    cmd.extend(["-T", "50"])

proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, errors="replace")

def handle_sig(signum, frame):
    stop_event.set()
    proc.terminate()
    sys.exit(0)

signal.signal(signal.SIGINT, handle_sig)
signal.signal(signal.SIGTERM, handle_sig)

try:
    for line in proc.stdout:
        line = line.rstrip("\r\n")
        m = LINE_RX.match(line)
        if not m:
            continue
        ts, pid, tid, lvl, tag, msg = m.groups()
        tag_clean = tag.strip()
        if LEVEL_RANK.get(lvl, 0) < min_rank:
            continue

        with pid_lock:
            pids_now = set(tracked_pids)

        matched = False
        if all_procs or not app_id:
            if tag_rx is None or tag_rx.search(tag_clean):
                matched = True
        else:
            if pid in pids_now:
                matched = True
            elif tag_rx is not None and tag_rx.search(tag_clean):
                matched = True

        if not matched:
            continue
        if grep_rx is not None and not (grep_rx.search(msg) or grep_rx.search(tag_clean)):
            continue

        if use_color:
            c = COLORS.get(lvl, "")
            sys.stdout.write(f"{DIM}{ts}{RESET} {DIM}{pid:>5}{RESET} {c}{lvl} {tag_clean}{RESET}: {msg}\n")
        else:
            sys.stdout.write(f"{ts} {pid:>5} {lvl} {tag_clean}: {msg}\n")
        sys.stdout.flush()
finally:
    stop_event.set()
    proc.terminate()
    proc.wait()
PY
}

cmd_dev() {
    local build_mode="debug-signed"
    local skip_checks="true"
    local use_daemon="true"
    local serial_arg=""
    local do_launch="true"
    local do_clear="false"
    local do_log="false"
    local log_tag=""
    local restart_pkgs=()
    local explicit_vname=""
    local explicit_vcode=""
    local explicit_mode="false"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --debug-signed) build_mode="debug-signed"; explicit_mode="true" ;;
            --release)      build_mode="release"; explicit_mode="true" ;;
            --debug-key)    build_mode="debug"; explicit_mode="true" ;;
            --with-checks)  skip_checks="false" ;;
            --skip-checks|--fast) skip_checks="true" ;;
            --daemon)       use_daemon="true" ;;
            --no-daemon)    use_daemon="false" ;;
            --serial|-s)    serial_arg="$2"; shift ;;
            --no-launch)    do_launch="false" ;;
            --clear-data)   do_clear="true" ;;
            --restart-pkg)  restart_pkgs+=("$2"); shift ;;
            --log|-l)       do_log="true" ;;
            --tag|-t)       log_tag="$2"; shift ;;
            --version-name) explicit_vname="$2"; shift ;;
            --version-code) explicit_vcode="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev dev [options]

編集 → 署名ビルド → 実機上書きインストール → 自動起動（→ 任意で logcat）を
ワンコマンドで高速実行します。

Default:
  - オンデマンド Gradle デーモン利用（無操作 15 分で自動停止）
  - Release 鍵署名済み Debug APK（R8 なし・高速・本番アプリへデータ保持のまま上書き可）
  - versionCode は max(最新 Git タグ, 実機インストール済み versionCode) に自動整合

Options:
  --debug-signed            Release 鍵署名済み Debug APK（既定・最速）
  --release                 本番同等 Release APK（R8 難読化・ProGuard 込み）
  --debug-key               従来の Debug 鍵ビルド（上書き不要時）
  --with-checks             テストと Lint も実行
  --no-daemon               オンデマンドデーモンを使わず単発コンテナでビルド
  -s, --serial <id|alias>   対象デバイスまたは保存済みエイリアス
  --no-launch               インストール後に自動起動しない
  --clear-data              インストール後にアプリデータをクリアしてから起動
  --restart-pkg <pkg>       追加で再起動するパッケージ（Xposed 対象プロセス等・複数指定可）
  -l, --log                 起動後にそのまま PID 追従カラー logcat を開始
  -t, --tag <regex>         --log 併用時の追加監視タグ正規表現
  --version-name <ver>      APP_VERSION_NAME を明示指定
  --version-code <num>      APP_VERSION_CODE を明示指定
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    local project_dir app_name app_id
    project_dir="$(find_project_root)"
    app_name="$(basename "${project_dir}")"
    app_id="$(detect_application_id "${project_dir}")" || die "applicationId を検出できませんでした。"
    load_project_dev_config "${project_dir}"

    if [[ "${explicit_mode}" == "false" && -n "${DEV_DEFAULT_BUILD_MODE}" ]]; then
        build_mode="${DEV_DEFAULT_BUILD_MODE}"
    fi
    [[ -z "${serial_arg}" && -n "${DEV_DEFAULT_SERIAL}" ]] && serial_arg="${DEV_DEFAULT_SERIAL}"
    if [[ -n "${DEV_POST_INSTALL_RESTART_PKGS}" ]]; then
        local pkg_item
        IFS=',' read -ra extra_pkgs <<< "${DEV_POST_INSTALL_RESTART_PKGS}"
        for pkg_item in "${extra_pkgs[@]}"; do
            pkg_item="${pkg_item// /}"
            [[ -n "${pkg_item}" ]] && restart_pkgs+=("${pkg_item}")
        done
    fi

    local total_start=${SECONDS}

    # 1. Resolve ADB target device early so we can align versionCode with installed app
    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"
    color_info "Target device: ${serial} (app=${app_id}, mode=${build_mode})"

    # 2. Resolve versionCode / versionName
    [[ -n "${explicit_vname}" ]] && export APP_VERSION_NAME="${explicit_vname}"
    [[ -n "${explicit_vcode}" ]] && export APP_VERSION_CODE="${explicit_vcode}"
    resolve_local_version "${project_dir}" "${serial}"
    export APP_VERSION_NAME="${RESOLVED_VERSION_NAME}"
    export APP_VERSION_CODE="${RESOLVED_VERSION_CODE}"
    color_info "Resolved version: ${APP_VERSION_NAME} (versionCode=${APP_VERSION_CODE})"

    # 3. Build APK
    local build_start=${SECONDS}
    local build_args=()
    case "${build_mode}" in
        debug-signed) build_args+=(debug --signed) ;;
        release)      build_args+=(release) ;;
        debug)        build_args+=(debug) ;;
        *)            die "不明なビルドモード: ${build_mode}" ;;
    esac
    [[ "${skip_checks}" == "true" ]] && build_args+=(--skip-checks)
    if [[ "${use_daemon}" == "true" ]]; then
        build_args+=(--daemon)
    else
        build_args+=(--no-daemon)
    fi

    cmd_build "${build_args[@]}"
    local build_elapsed=$(( SECONDS - build_start ))

    # 4. Install APK (-r -d)
    local apk_path="${project_dir}/dist/${app_name}-${build_mode}.apk"
    local install_start=${SECONDS}
    color_info "Installing ${apk_path} -> ${serial}..."
    if ! run_adb_install "${serial}" "${apk_path}" -r -d; then
        color_err "ADB インストールに失敗しました。"
        color_warn "署名やバージョン不整合の確認には 'android-dev apk info ${build_mode} -s ${serial}' を実行してください。"
        return 1
    fi
    local install_elapsed=$(( SECONDS - install_start ))

    # 5. Optional clear-data & restart target packages (e.g. Xposed host app)
    if [[ "${do_clear}" == "true" ]]; then
        color_info "Clearing app data for ${app_id}..."
        run_adb -s "${serial}" shell pm clear "${app_id}" >/dev/null
    fi

    local rpkg
    for rpkg in "${restart_pkgs[@]}"; do
        color_info "Restarting companion package: ${rpkg}..."
        force_stop_package_on_device "${serial}" "${rpkg}"
    done

    # 6. Restart & launch main app
    if [[ "${do_launch}" == "true" ]]; then
        force_stop_package_on_device "${serial}" "${app_id}"
        launch_app_on_device "${serial}" "${app_id}"
    fi

    local total_elapsed=$(( SECONDS - total_start ))
    color_ok "Dev cycle completed in ${total_elapsed}s (build=${build_elapsed}s, install=${install_elapsed}s) -> ${serial}"

    # 7. Optional logcat tail
    if [[ "${do_log}" == "true" ]]; then
        local log_args=(-s "${serial}")
        [[ -n "${log_tag}" ]] && log_args+=(-t "${log_tag}")
        cmd_log "${log_args[@]}"
    fi
}

cmd_watch() {
    local dev_args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                cat <<'USAGE'
Usage: android-dev watch [android-dev dev options...]

app/src や build.gradle.kts のファイル変更を監視し、保存時に自動で
'android-dev dev --no-log' を実行して実機へ反映します（Ctrl+C で終了）。
USAGE
                return 0
                ;;
            *) dev_args+=("$1") ;;
        esac
        shift
    done

    local project_dir
    project_dir="$(find_project_root)"

    color_info "Watching ${project_dir}/app for changes — Ctrl+C to stop"
    color_info "Initial build & deploy..."
    cmd_dev "${dev_args[@]}" || color_warn "初回ビルドに失敗しました。ファイル保存で再試行します。"

    while true; do
        local changed_file
        changed_file="$(python3 - "${project_dir}" <<'PY'
import os, sys, time

root = sys.argv[1]
watch_paths = [
    os.path.join(root, "app", "src"),
    os.path.join(root, "app", "build.gradle.kts"),
    os.path.join(root, "app", "proguard-rules.pro"),
    os.path.join(root, "gradle", "libs.versions.toml"),
]
exts = {".kt", ".java", ".xml", ".aidl", ".kts", ".pro", ".toml", ".properties"}

def snapshot():
    snap = {}
    for wp in watch_paths:
        if os.path.isfile(wp):
            try:
                snap[wp] = os.stat(wp).st_mtime_ns
            except OSError:
                pass
        elif os.path.isdir(wp):
            for dp, _, fns in os.walk(wp):
                for fn in fns:
                    if os.path.splitext(fn)[1].lower() not in exts:
                        continue
                    p = os.path.join(dp, fn)
                    try:
                        snap[p] = os.stat(p).st_mtime_ns
                    except OSError:
                        pass
    return snap

base = snapshot()
try:
    while True:
        time.sleep(1.0)
        cur = snapshot()
        if cur != base:
            # Debounce rapid multi-file saves
            time.sleep(0.5)
            cur2 = snapshot()
            diff = [p for p in set(cur2) | set(base) if cur2.get(p) != base.get(p)]
            if diff:
                print(os.path.relpath(diff[0], root))
                sys.exit(0)
except KeyboardInterrupt:
    sys.exit(130)
PY
        )" || {
            local rc=$?
            [[ ${rc} -eq 130 ]] && return 0
            return ${rc}
        }
        color_info "Change detected: ${changed_file}"
        cmd_dev "${dev_args[@]}" || color_warn "ビルド/インストールに失敗しました。次の変更を待機します..."
    done
}
