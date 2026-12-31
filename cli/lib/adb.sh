#!/usr/bin/env bash
# ==============================================================================
# adb.sh — Host/container transparent ADB wrapper & wireless debug management
# Part of android-devkit
# ==============================================================================

ADB_CONFIG_DIR="${ANDROID_DEV_CONFIG_DIR:-${HOME}/.config/android-dev}"
ADB_DEVICES_FILE="${ADB_CONFIG_DIR}/devices.json"
PLATFORM_TOOLS_DIR="${ANDROID_PLATFORM_TOOLS_DIR:-${HOME}/.local/opt/android-platform-tools}"

find_host_adb() {
    if command -v adb >/dev/null 2>&1; then
        command -v adb
        return 0
    fi
    if [[ -x "${PLATFORM_TOOLS_DIR}/adb" ]]; then
        echo "${PLATFORM_TOOLS_DIR}/adb"
        return 0
    fi
    return 1
}

# Execute adb via host binary if available, or safely via builder container with persistent ~/.android.
run_adb() {
    local adb_bin
    if adb_bin="$(find_host_adb 2>/dev/null)"; then
        "${adb_bin}" "$@"
        return $?
    fi

    ensure_builder_image
    mkdir -p -m 700 "${HOME}/.android"

    local docker_flags=(
        --rm
        --network host
        -u "$(id -u):$(id -g)"
        -e HOME=/tmp/adb-home
        -v "${HOME}/.android:/tmp/adb-home/.android"
    )
    if [[ -d /dev/bus/usb ]]; then
        docker_flags+=(--privileged -v /dev/bus/usb:/dev/bus/usb)
    fi

    # Avoid leaving a lingering adb server inside the ephemeral container if port 5037 was not already running
    local host_5037_up="false"
    if (exec 3<>/dev/tcp/127.0.0.1/5037) 2>/dev/null; then
        exec 3>&- 3<&-
        host_5037_up="true"
    fi

    if [[ "${host_5037_up}" == "true" ]]; then
        docker run "${docker_flags[@]}" "${BUILDER_IMAGE}" adb "$@"
    else
        docker run "${docker_flags[@]}" "${BUILDER_IMAGE}" \
            bash -c 'trap "adb kill-server >/dev/null 2>&1 || true" EXIT; adb "$@"' _ "$@"
    fi
}

# Dedicated install wrapper that mounts the APK file when falling back to container adb.
run_adb_install() {
    local serial="$1"
    local apk_path="$2"
    shift 2

    local adb_bin
    if adb_bin="$(find_host_adb 2>/dev/null)"; then
        local args=()
        [[ -n "${serial}" ]] && args+=(-s "${serial}")
        "${adb_bin}" "${args[@]}" install "$@" "${apk_path}"
        return $?
    fi

    ensure_builder_image
    mkdir -p -m 700 "${HOME}/.android"
    local apk_abs
    apk_abs="$(realpath "${apk_path}")"

    local docker_flags=(
        --rm
        --network host
        -u "$(id -u):$(id -g)"
        -e HOME=/tmp/adb-home
        -v "${HOME}/.android:/tmp/adb-home/.android"
        -v "${apk_abs}:/tmp/app.apk:ro"
    )
    if [[ -d /dev/bus/usb ]]; then
        docker_flags+=(--privileged -v /dev/bus/usb:/dev/bus/usb)
    fi

    local serial_arg=()
    if [[ -n "${serial}" ]]; then
        serial_arg=(-s "${serial}")
    fi

    docker run "${docker_flags[@]}" -e "ADB_TARGET_SERIAL=${serial}" "${BUILDER_IMAGE}" \
        bash -c '
            trap "adb kill-server >/dev/null 2>&1 || true" EXIT
            if [[ -n "${ADB_TARGET_SERIAL}" && "${ADB_TARGET_SERIAL}" == *:* ]]; then
                adb connect "${ADB_TARGET_SERIAL}" >/dev/null 2>&1 || true
            fi
            adb "$@" /tmp/app.apk
        ' _ "${serial_arg[@]}" install "$@"
}

# --- devices.json persistence helpers ---

adb_store_set() {
    local action="$1"
    shift
    mkdir -p -m 700 "${ADB_CONFIG_DIR}"
    chmod 700 "${ADB_CONFIG_DIR}"
    (
        umask 077
        python3 - "${ADB_DEVICES_FILE}" "${action}" "$@" <<'PY'
import datetime, json, os, sys

path = sys.argv[1]
action = sys.argv[2]
args = sys.argv[3:]

data = {"default": "", "last_connected": "", "devices": {}}
if os.path.isfile(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict):
                data.update(loaded)
                data.setdefault("devices", {})
    except Exception:
        pass

now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")

if action == "record_last":
    addr = args[0]
    data["last_connected"] = addr
    # Also update existing alias if IP matches
    ip = addr.split(":")[0] if ":" in addr else ""
    if ip:
        for alias, info in data["devices"].items():
            if info.get("ip") == ip:
                info["address"] = addr
                info["updated_at"] = now
elif action == "save_alias":
    alias, addr, model, make_default = args[0], args[1], args[2], args[3] == "true"
    ip = addr.split(":")[0] if ":" in addr else ""
    data["devices"][alias] = {
        "address": addr,
        "ip": ip,
        "model": model,
        "updated_at": now,
    }
    data["last_connected"] = addr
    if make_default or not data.get("default"):
        data["default"] = alias
elif action == "set_default":
    data["default"] = args[0]
elif action == "remove_alias":
    alias = args[0]
    data["devices"].pop(alias, None)
    if data.get("default") == alias:
        data["default"] = ""

tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
os.replace(tmp, path)
PY
    )
    chmod 600 "${ADB_DEVICES_FILE}"
}

adb_store_query() {
    local query="$1"
    local arg="${2:-}"
    [[ -f "${ADB_DEVICES_FILE}" ]] || return 1
    python3 - "${ADB_DEVICES_FILE}" "${query}" "${arg}" <<'PY'
import json, sys

path, query, arg = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)

devices = data.get("devices", {})
if query == "alias_address":
    info = devices.get(arg)
    if info and info.get("address"):
        print(info["address"])
    else:
        sys.exit(1)
elif query == "alias_ip":
    info = devices.get(arg)
    if info and info.get("ip"):
        print(info["ip"])
    else:
        sys.exit(1)
elif query == "default_address":
    d = data.get("default", "")
    if d and d in devices and devices[d].get("address"):
        print(devices[d]["address"])
    elif d:
        print(d)
    elif data.get("last_connected"):
        print(data["last_connected"])
    else:
        sys.exit(1)
elif query == "default_name":
    print(data.get("default", ""))
elif query == "list":
    d = data.get("default", "")
    for alias, info in sorted(devices.items()):
        mark = "*" if alias == d else " "
        print(f"  {mark} {alias:<16} {info.get('address',''):<24} model={info.get('model','')}")
    if not devices:
        print("  (none)")
    if data.get("last_connected"):
        print(f"  last_connected: {data['last_connected']}")
PY
}

# List currently online adb device serials (state == "device").
list_online_adb_serials() {
    run_adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}'
}

# Discover _adb-tls-connect._tcp endpoints via mDNS (outputs "ip:port" lines).
discover_mdns_connect_endpoints() {
    local filter_ip="${1:-}"
    run_adb mdns services 2>/dev/null | python3 - "${filter_ip}" <<'PY'
import re, sys
filter_ip = sys.argv[1]
for line in sys.stdin:
    if "_adb-tls-connect._tcp" not in line:
        continue
    m = re.search(r'(\d+\.\d+\.\d+\.\d+:\d+)', line)
    if not m:
        continue
    ep = m.group(1)
    if not filter_ip or ep.startswith(filter_ip + ":"):
        print(ep)
PY
}

# Try connecting to an endpoint and return 0 if adb confirms connection.
try_adb_connect() {
    local target="$1"
    local out
    out="$(run_adb connect "${target}" 2>&1 || true)"
    if [[ "${out}" == *"connected to"* || "${out}" == *"already connected"* ]]; then
        return 0
    fi
    return 1
}

# Resolve target serial from explicit arg/alias, connected devices, mDNS, or saved default.
resolve_target_serial() {
    local requested="${1:-}"
    local allow_auto_connect="${2:-true}"

    # 1. Explicit serial or alias
    if [[ -n "${requested}" ]]; then
        local resolved_addr=""
        local alias_ip=""
        if resolved_addr="$(adb_store_query alias_address "${requested}" 2>/dev/null)"; then
            alias_ip="$(adb_store_query alias_ip "${requested}" 2>/dev/null || true)"
            # Already connected?
            if list_online_adb_serials | grep -Fxq "${resolved_addr}"; then
                echo "${resolved_addr}"
                return 0
            fi
            # Check if same IP is already online under a refreshed wireless port
            if [[ -n "${alias_ip}" ]]; then
                local online_same_ip
                online_same_ip="$(list_online_adb_serials | grep -E "^${alias_ip}:" | head -n 1 || true)"
                if [[ -n "${online_same_ip}" ]]; then
                    adb_store_set record_last "${online_same_ip}"
                    echo "${online_same_ip}"
                    return 0
                fi
                # Try mDNS for refreshed wireless port
                if [[ "${allow_auto_connect}" == "true" ]]; then
                    local mdns_ep
                    mdns_ep="$(discover_mdns_connect_endpoints "${alias_ip}" | head -n 1 || true)"
                    if [[ -n "${mdns_ep}" ]] && try_adb_connect "${mdns_ep}"; then
                        adb_store_set record_last "${mdns_ep}"
                        echo "${mdns_ep}"
                        return 0
                    fi
                fi
            fi
            if [[ "${allow_auto_connect}" == "true" && "${resolved_addr}" == *:* ]]; then
                if try_adb_connect "${resolved_addr}"; then
                    adb_store_set record_last "${resolved_addr}"
                    echo "${resolved_addr}"
                    return 0
                fi
            fi
            die "エイリアス '${requested}' (${resolved_addr}) へ接続できませんでした。実機のワイヤレスデバッグ設定を確認するか 'android-dev connect <ip:port> --save ${requested}' を実行してください。"
        fi

        # Direct host:port or USB serial
        if [[ "${requested}" == *:* ]]; then
            if ! list_online_adb_serials | grep -Fxq "${requested}"; then
                if [[ "${allow_auto_connect}" == "true" ]]; then
                    try_adb_connect "${requested}" || die "ADB 接続に失敗しました: ${requested}"
                fi
            fi
            adb_store_set record_last "${requested}"
        fi
        echo "${requested}"
        return 0
    fi

    # 2. Check already-connected devices
    local online=()
    mapfile -t online < <(list_online_adb_serials)
    if [[ ${#online[@]} -eq 1 ]]; then
        echo "${online[0]}"
        return 0
    elif [[ ${#online[@]} -gt 1 ]]; then
        local def_addr=""
        def_addr="$(adb_store_query default_address 2>/dev/null || true)"
        if [[ -n "${def_addr}" ]]; then
            local s
            for s in "${online[@]}"; do
                if [[ "${s}" == "${def_addr}" ]]; then
                    echo "${s}"
                    return 0
                fi
            done
        fi
        color_err "複数の ADB 端末が接続されています。--serial <id|alias> で指定してください:"
        printf '  - %s\n' "${online[@]}" >&2
        return 1
    fi

    # 3. No devices currently online: try mDNS auto-discovery, then saved default/last
    if [[ "${allow_auto_connect}" == "true" ]]; then
        local mdns_eps=()
        mapfile -t mdns_eps < <(discover_mdns_connect_endpoints)
        if [[ ${#mdns_eps[@]} -eq 1 ]]; then
            color_info "mDNS でワイヤレスデバッグ端末を検出しました: ${mdns_eps[0]}" >&2
            if try_adb_connect "${mdns_eps[0]}"; then
                adb_store_set record_last "${mdns_eps[0]}"
                echo "${mdns_eps[0]}"
                return 0
            fi
        fi

        local saved_addr=""
        saved_addr="$(adb_store_query default_address 2>/dev/null || true)"
        if [[ -n "${saved_addr}" && "${saved_addr}" == *:* ]]; then
            local saved_ip="${saved_addr%%:*}"
            local refreshed_ep=""
            refreshed_ep="$(discover_mdns_connect_endpoints "${saved_ip}" | head -n 1 || true)"
            if [[ -n "${refreshed_ep}" ]] && try_adb_connect "${refreshed_ep}"; then
                color_info "mDNS でポート更新を検出し再接続しました: ${refreshed_ep}" >&2
                adb_store_set record_last "${refreshed_ep}"
                echo "${refreshed_ep}"
                return 0
            fi
            color_info "保存済み端末へ再接続を試行中: ${saved_addr}" >&2
            if try_adb_connect "${saved_addr}"; then
                adb_store_set record_last "${saved_addr}"
                echo "${saved_addr}"
                return 0
            fi
        fi
    fi

    die "接続中の ADB 端末が見つかりません。'android-dev connect <ip:port>' または USB 接続を行ってください。"
}

get_device_installed_version_code() {
    local serial="$1"
    local app_id="$2"
    run_adb -s "${serial}" shell dumpsys package "${app_id}" 2>/dev/null | python3 - <<'PY'
import re, sys
text = sys.stdin.read()
m = re.search(r'versionCode=(\d+)', text)
if m:
    print(m.group(1))
PY
}

get_device_model() {
    local serial="$1"
    run_adb -s "${serial}" shell getprop ro.product.model 2>/dev/null | tr -d '\r\n' | tr ' ' '_' || true
}

cmd_setup_adb() {
    local force="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force|-f) force="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev setup-adb [--force]

公式 Android platform-tools (adb) を ~/.local/opt/android-platform-tools に導入し、
~/.local/bin/adb へシンボリックリンクを作成します。
USAGE
                return 0
                ;;
            *) die "不明なオプション: $1" ;;
        esac
        shift
    done

    if [[ -x "${PLATFORM_TOOLS_DIR}/adb" && "${force}" != "true" ]]; then
        color_ok "Host adb is already installed at ${PLATFORM_TOOLS_DIR}/adb"
        "${PLATFORM_TOOLS_DIR}/adb" version | head -n 2
        return 0
    fi

    local url="https://dl.google.com/android/repository/platform-tools-latest-linux.zip"
    local tmp_dir
    tmp_dir="$(mktemp -d)"

    color_info "Downloading official Android platform-tools..."
    if ! curl -fsSL "${url}" -o "${tmp_dir}/platform-tools.zip"; then
        rm -rf "${tmp_dir}"
        die "platform-tools のダウンロードに失敗しました。"
    fi

    color_info "Extracting to ${PLATFORM_TOOLS_DIR}..."
    if ! python3 - "${tmp_dir}/platform-tools.zip" "${tmp_dir}" <<'PY'
import os, sys, zipfile
zip_path, dest = sys.argv[1:3]
with zipfile.ZipFile(zip_path) as zf:
    for info in zf.infolist():
        zf.extract(info, dest)
        # Preserve Unix executable permissions stored in zip external_attr
        out_path = os.path.join(dest, info.filename)
        mode = info.external_attr >> 16
        if mode and os.path.exists(out_path) and not os.path.isdir(out_path):
            os.chmod(out_path, mode)
PY
    then
        rm -rf "${tmp_dir}"
        die "platform-tools の展開に失敗しました。"
    fi

    mkdir -p "$(dirname "${PLATFORM_TOOLS_DIR}")" "${HOME}/.local/bin"
    rm -rf "${PLATFORM_TOOLS_DIR}"
    mv "${tmp_dir}/platform-tools" "${PLATFORM_TOOLS_DIR}"
    rm -rf "${tmp_dir}"
    chmod +x "${PLATFORM_TOOLS_DIR}/adb"
    ln -sf "${PLATFORM_TOOLS_DIR}/adb" "${HOME}/.local/bin/adb"

    color_ok "Installed host adb: ${HOME}/.local/bin/adb -> ${PLATFORM_TOOLS_DIR}/adb"
    "${PLATFORM_TOOLS_DIR}/adb" version | head -n 2
}

cmd_devices() {
    color_info "Connected ADB devices:"
    run_adb devices -l
    echo
    color_info "mDNS discovered wireless debugging services:"
    local mdns_out
    mdns_out="$(run_adb mdns services 2>/dev/null || true)"
    if [[ -n "${mdns_out}" ]]; then
        printf '%s\n' "${mdns_out}"
    else
        echo "  (none)"
    fi
    echo
    color_info "Saved device aliases (${ADB_DEVICES_FILE}):"
    if [[ -f "${ADB_DEVICES_FILE}" ]]; then
        adb_store_query list
    else
        echo "  (none)"
    fi
}

cmd_connect() {
    local target=""
    local save_alias=""
    local make_default="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --save) save_alias="$2"; shift ;;
            --default) make_default="true" ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev connect [<ip:port|alias>] [--save <alias>] [--default]

引数なしの場合は接続中端末・mDNS 検出端末・保存済みデフォルト端末の順で自動接続します。
USAGE
                return 0
                ;;
            -*) die "不明なオプション: $1" ;;
            *) target="$1" ;;
        esac
        shift
    done

    local serial
    serial="$(resolve_target_serial "${target}" true)"
    local model
    model="$(get_device_model "${serial}")"

    if [[ -n "${save_alias}" ]]; then
        adb_store_set save_alias "${save_alias}" "${serial}" "${model}" "${make_default}"
        color_ok "Connected & saved alias '${save_alias}' -> ${serial} (model=${model:-unknown})"
    else
        adb_store_set record_last "${serial}"
        color_ok "Connected: ${serial} (model=${model:-unknown})"
    fi
}

cmd_pair() {
    local endpoint=""
    local code=""
    local save_alias=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --save) save_alias="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev pair <ip:pairing-port> [6-digit-code] [--save <alias>]

Android 11+ ワイヤレスデバッグのペアリングを実行し、mDNS で接続ポートを自動検出して接続します。
USAGE
                return 0
                ;;
            -*) die "不明なオプション: $1" ;;
            *)
                if [[ -z "${endpoint}" ]]; then
                    endpoint="$1"
                elif [[ -z "${code}" ]]; then
                    code="$1"
                else
                    die "余分な引数です: $1"
                fi
                ;;
        esac
        shift
    done

    [[ -n "${endpoint}" ]] || die "Usage: android-dev pair <ip:pairing-port> [6-digit-code] [--save <alias>]"
    if [[ -z "${code}" ]]; then
        read -rp "Pairing code (6 digits): " code
    fi

    color_info "Pairing with ${endpoint}..."
    run_adb pair "${endpoint}" "${code}"

    local ip="${endpoint%%:*}"
    color_info "Searching mDNS for connect port on ${ip}..."
    sleep 1
    local connect_ep=""
    local i
    for ((i = 0; i < 5; i++)); do
        connect_ep="$(discover_mdns_connect_endpoints "${ip}" | head -n 1 || true)"
        [[ -n "${connect_ep}" ]] && break
        sleep 1
    done

    if [[ -n "${connect_ep}" ]]; then
        if try_adb_connect "${connect_ep}"; then
            local model
            model="$(get_device_model "${connect_ep}")"
            if [[ -n "${save_alias}" ]]; then
                adb_store_set save_alias "${save_alias}" "${connect_ep}" "${model}" true
                color_ok "Paired & connected (${save_alias} -> ${connect_ep})"
            else
                adb_store_set record_last "${connect_ep}"
                color_ok "Paired & connected: ${connect_ep}"
            fi
            return 0
        fi
    fi
    color_warn "ペアリングは完了しましたが接続ポートを自動検出できませんでした。'android-dev connect ${ip}:<port>' を実行してください。"
}

cmd_tcpip() {
    local port="5555"
    local serial_arg=""
    local use_root="false"
    local save_alias=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --serial|-s) serial_arg="$2"; shift ;;
            --root) use_root="true" ;;
            --save) save_alias="$2"; shift ;;
            -h|--help)
                cat <<'USAGE'
Usage: android-dev tcpip [port=5555] [--serial <id|alias>] [--root] [--save <alias>]

実機の ADB ポートを固定（既定 5555）し、端末 IP へワイヤレス接続します。
--root を指定すると Root 端末上で adbd を直接 5555 ポートへ切り替えます（USB 不要）。
USAGE
                return 0
                ;;
            -*) die "不明なオプション: $1" ;;
            *) port="$1" ;;
        esac
        shift
    done

    [[ "${port}" =~ ^[0-9]+$ ]] || die "ポート番号が不正です: ${port}"
    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"

    # Detect device WLAN IP before switching port
    local device_ip=""
    if [[ "${serial}" == *:* ]]; then
        device_ip="${serial%%:*}"
    else
        device_ip="$(run_adb -s "${serial}" shell ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n 1 || true)"
        if [[ -z "${device_ip}" ]]; then
            device_ip="$(run_adb -s "${serial}" shell ip route 2>/dev/null | awk '/src /{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
        fi
    fi

    if [[ "${use_root}" == "true" ]]; then
        color_info "Switching adbd to fixed TCP port ${port} via root on ${serial}..."
        run_adb -s "${serial}" shell "su -c 'setprop service.adb.tcp.port ${port} && stop adbd && start adbd'" || true
    else
        color_info "Enabling adb tcpip ${port} on ${serial}..."
        run_adb -s "${serial}" tcpip "${port}"
    fi

    sleep 2
    if [[ -n "${device_ip}" ]]; then
        local target="${device_ip}:${port}"
        color_info "Connecting to ${target}..."
        if try_adb_connect "${target}"; then
            local model
            model="$(get_device_model "${target}")"
            if [[ -n "${save_alias}" ]]; then
                adb_store_set save_alias "${save_alias}" "${target}" "${model}" true
                color_ok "Fixed TCP/IP ADB ready & saved: ${save_alias} -> ${target}"
            else
                adb_store_set record_last "${target}"
                color_ok "Fixed TCP/IP ADB ready: ${target}"
            fi
            return 0
        fi
    fi
    color_warn "ポート ${port} の設定は完了しましたが自動接続できませんでした。'android-dev connect <device-ip>:${port}' を実行してください。"
}

cmd_adb() {
    if [[ $# -eq 0 || "$1" == "-h" || "$1" == "--help" ]]; then
        cat <<'USAGE'
Usage: android-dev adb [--serial <id|alias>] <adb-args...>

ホスト adb（または修正済みコンテナ adb）を透過実行します。
-s / --serial が省略された場合、単一接続端末または保存済みデフォルト端末を自動解決します。
USAGE
        return 0
    fi

    # Pass global server commands directly without target resolution
    case "$1" in
        devices|connect|disconnect|pair|mdns|start-server|kill-server|version|help|-s|-d|-e|-t)
            run_adb "$@"
            return $?
            ;;
    esac

    local serial_arg=""
    if [[ "$1" == "--serial" ]]; then
        serial_arg="$2"
        shift 2
    fi

    local serial
    serial="$(resolve_target_serial "${serial_arg}" true)"
    run_adb -s "${serial}" "$@"
}
