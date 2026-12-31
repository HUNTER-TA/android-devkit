#!/usr/bin/env bash
# ==============================================================================
# common.sh — Shared helpers, project detection, version & signing utilities
# Part of android-devkit
# ==============================================================================

color_info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
color_ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
color_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
color_err()  { printf '\033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }

die() {
    color_err "$*"
    exit 1
}

detect_git_repo_slug() {
    local repo_dir="$1"
    local remote
    remote="$(git -C "${repo_dir}" remote get-url origin 2>/dev/null || true)"
    if [[ "${remote}" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
        echo "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

detect_devkit_repo() {
    if [[ -n "${ANDROID_DEVKIT_REPO:-}" ]]; then
        echo "${ANDROID_DEVKIT_REPO}"
        return 0
    fi
    detect_git_repo_slug "${DEVKIT_DIR}"
}

detect_github_owner() {
    if [[ -n "${ANDROID_GITHUB_OWNER:-}" ]]; then
        echo "${ANDROID_GITHUB_OWNER}"
        return 0
    fi
    local devkit_repo
    if devkit_repo="$(detect_devkit_repo 2>/dev/null)"; then
        echo "${devkit_repo%%/*}"
        return 0
    fi
    local gh_bin
    if gh_bin="$(find_gh 2>/dev/null)"; then
        local login
        login="$("${gh_bin}" api user -q .login 2>/dev/null || true)"
        if [[ -n "${login}" ]]; then
            echo "${login}"
            return 0
        fi
    fi
    return 1
}

resolve_builder_image() {
    if [[ -n "${ANDROID_BUILDER_IMAGE:-}" ]]; then
        echo "${ANDROID_BUILDER_IMAGE}"
        return 0
    fi
    local devkit_repo
    if devkit_repo="$(detect_devkit_repo 2>/dev/null)"; then
        local owner_lower="${devkit_repo%%/*}"
        owner_lower="${owner_lower,,}"
        echo "ghcr.io/${owner_lower}/android-builder:sdk35"
        return 0
    fi
    echo "android-builder:sdk35"
}

find_gh() {
    if [[ -n "${GH_BIN:-}" && -x "${GH_BIN}" ]]; then
        echo "${GH_BIN}"
    elif command -v gh >/dev/null 2>&1; then
        command -v gh
    else
        die "gh CLI が見つかりません。GitHub CLI を導入するか GH_BIN を設定してください。"
    fi
}

find_project_root() {
    local dir="${1:-${PWD}}"
    while [[ "${dir}" != "/" ]]; do
        if [[ -f "${dir}/gradlew" && ( -f "${dir}/settings.gradle.kts" || -f "${dir}/settings.gradle" ) ]]; then
            echo "${dir}"
            return 0
        fi
        dir="$(dirname "${dir}")"
    done
    die "Gradle プロジェクトルート（gradlew + settings.gradle.kts）が見つかりません。アプリディレクトリ内で実行してください。"
}

ensure_builder_image() {
    if docker image inspect "${BUILDER_IMAGE}" >/dev/null 2>&1; then
        return 0
    fi
    color_info "Pulling builder image ${BUILDER_IMAGE}..."
    if docker pull "${BUILDER_IMAGE}" >/dev/null 2>&1; then
        return 0
    fi
    if [[ -f "${DEVKIT_DIR}/docker/Dockerfile" ]]; then
        color_warn "Pull に失敗したため ${DEVKIT_DIR}/docker/Dockerfile からローカルビルドします..."
        docker build -f "${DEVKIT_DIR}/docker/Dockerfile" -t "${BUILDER_IMAGE}" "${DEVKIT_DIR}/docker"
        return 0
    fi
    die "ビルダーイメージ ${BUILDER_IMAGE} を取得できませんでした。"
}

# Check that group and other permission bits are zero (e.g. 600 or 700 on ZFS).
is_owner_only_perm() {
    local path="$1"
    [[ -e "${path}" ]] || return 1
    local perm
    perm="$(stat -c '%a' "${path}")"
    (( (8#${perm} & 0077) == 0 ))
}

detect_application_id() {
    local project_dir="$1"
    local gradle_file=""
    if [[ -f "${project_dir}/app/build.gradle.kts" ]]; then
        gradle_file="${project_dir}/app/build.gradle.kts"
    elif [[ -f "${project_dir}/app/build.gradle" ]]; then
        gradle_file="${project_dir}/app/build.gradle"
    else
        return 1
    fi
    python3 - "${gradle_file}" <<'PY'
import re, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    text = f.read()
m = re.search(r'applicationId\s*=?\s*["\']([^"\']+)["\']', text)
if not m:
    sys.exit(1)
print(m.group(1))
PY
}

# Resolve tag-derived version (compatible with reusable-android-release.yml).
# Outputs two lines: VERSION_NAME, VERSION_CODE
resolve_tag_version() {
    local project_dir="$1"
    local latest_tag=""
    local short_sha=""
    if git -C "${project_dir}" rev-parse --git-dir >/dev/null 2>&1; then
        latest_tag="$(git -C "${project_dir}" tag --list 'v*' --sort=-v:refname 2>/dev/null | head -n 1 || true)"
        short_sha="$(git -C "${project_dir}" rev-parse --short HEAD 2>/dev/null || true)"
    fi

    local base_ver="0.1.0"
    local code=1
    if [[ -n "${latest_tag}" ]]; then
        local stripped="${latest_tag#v}"
        if [[ "${stripped}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
            local major="${BASH_REMATCH[1]}"
            local minor="${BASH_REMATCH[2]}"
            local patch="${BASH_REMATCH[3]}"
            base_ver="${major}.${minor}.${patch}"
            code=$(( 10#${major} * 10000 + 10#${minor} * 100 + 10#${patch} ))
        fi
    fi

    local vname="${base_ver}-local"
    if [[ -n "${short_sha}" ]]; then
        vname="${base_ver}-local.${short_sha}"
    fi
    printf '%s\n%s\n' "${vname}" "${code}"
}

# Sets RESOLVED_VERSION_NAME and RESOLVED_VERSION_CODE.
# Respects explicit APP_VERSION_NAME / APP_VERSION_CODE if provided.
resolve_local_version() {
    local project_dir="$1"
    local device_serial="${2:-}"

    local tag_info tag_name tag_code
    tag_info="$(resolve_tag_version "${project_dir}")"
    tag_name="$(printf '%s\n' "${tag_info}" | sed -n '1p')"
    tag_code="$(printf '%s\n' "${tag_info}" | sed -n '2p')"

    local resolved_code="${tag_code}"
    local resolved_name="${tag_name}"

    if [[ -n "${device_serial}" ]] && declare -F get_device_installed_version_code >/dev/null 2>&1; then
        local app_id=""
        app_id="$(detect_application_id "${project_dir}" 2>/dev/null || true)"
        if [[ -n "${app_id}" ]]; then
            local dev_code=""
            dev_code="$(get_device_installed_version_code "${device_serial}" "${app_id}" 2>/dev/null || true)"
            if [[ "${dev_code}" =~ ^[0-9]+$ ]] && (( dev_code > resolved_code )); then
                resolved_code="${dev_code}"
            fi
        fi
    fi

    RESOLVED_VERSION_NAME="${APP_VERSION_NAME:-${resolved_name}}"
    RESOLVED_VERSION_CODE="${APP_VERSION_CODE:-${resolved_code}}"
}

signing_creds_file() {
    local app_name="$1"
    echo "${SIGNING_ROOT}/${app_name}/signing.env"
}

# Safely parse signing.env (never sourced/eval'd; strictly whitelisted keys).
load_signing_creds_from_file() {
    local creds_file="$1"
    [[ -f "${creds_file}" ]] || return 1

    if ! is_owner_only_perm "${creds_file}"; then
        local perm
        perm="$(stat -c '%a' "${creds_file}")"
        die "認証情報ファイルの権限が広すぎます (${perm}): ${creds_file}。'chmod 600 \"${creds_file}\"' を実行してください。"
    fi

    local key val
    while IFS= read -r -d '' key && IFS= read -r -d '' val; do
        case "${key}" in
            ANDROID_KEY_ALIAS)
                [[ -z "${ANDROID_KEY_ALIAS:-}" ]] && export ANDROID_KEY_ALIAS="${val}"
                ;;
            ANDROID_KEYSTORE_PASSWORD)
                [[ -z "${ANDROID_KEYSTORE_PASSWORD:-}" ]] && export ANDROID_KEYSTORE_PASSWORD="${val}"
                ;;
            ANDROID_KEY_PASSWORD)
                [[ -z "${ANDROID_KEY_PASSWORD:-}" ]] && export ANDROID_KEY_PASSWORD="${val}"
                ;;
        esac
    done < <(python3 - "${creds_file}" <<'PY'
import sys
ALLOWED = {"ANDROID_KEY_ALIAS", "ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_PASSWORD"}
with open(sys.argv[1], "r", encoding="utf-8") as f:
    for raw in f:
        line = raw.rstrip("\r\n")
        if not line or line.lstrip().startswith("#"):
            continue
        if "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        if k in ALLOWED:
            sys.stdout.write(k + "\0" + v + "\0")
PY
    )
    return 0
}

save_signing_creds_file() {
    local app_name="$1"
    local key_alias="$2"
    local store_pass="$3"
    local key_pass="$4"

    if [[ "${key_alias}" == *$'\n'* || "${store_pass}" == *$'\n'* || "${key_pass}" == *$'\n'* ]]; then
        die "認証情報に改行は含められません。"
    fi

    local app_dir="${SIGNING_ROOT}/${app_name}"
    local creds_file="${app_dir}/signing.env"
    local tmp_file="${app_dir}/.signing.env.tmp.$$"

    mkdir -p -m 700 "${SIGNING_ROOT}" "${app_dir}"
    chmod 700 "${SIGNING_ROOT}" "${app_dir}"
    (
        umask 077
        python3 - "${tmp_file}" "${key_alias}" "${store_pass}" "${key_pass}" <<'PY'
import os, sys
path, alias, sp, kp = sys.argv[1:5]
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write("# Managed by android-dev (do not commit)\n")
    f.write(f"ANDROID_KEY_ALIAS={alias}\n")
    f.write(f"ANDROID_KEYSTORE_PASSWORD={sp}\n")
    f.write(f"ANDROID_KEY_PASSWORD={kp}\n")
PY
    )
    chmod 600 "${tmp_file}"
    mv -f "${tmp_file}" "${creds_file}"
    chmod 600 "${creds_file}"
}

# Prepare release signing environment variables for <app_name>.
# Returns 0 if complete signing config is available, 1 otherwise (only when allow_missing=true).
prepare_release_signing() {
    local app_name="$1"
    local prompt_if_missing="${2:-true}"
    local require_signing="${3:-false}"

    local default_ks="${SIGNING_ROOT}/${app_name}/release.jks"
    if [[ -z "${ANDROID_KEYSTORE_PATH:-}" && -f "${default_ks}" ]]; then
        export ANDROID_KEYSTORE_PATH="${default_ks}"
        color_info "Using unified keystore: ${default_ks}"
    fi

    if [[ -z "${ANDROID_KEYSTORE_PATH:-}" || ! -f "${ANDROID_KEYSTORE_PATH}" ]]; then
        if [[ "${require_signing}" == "true" ]]; then
            die "Release Keystore が見つかりません: ${ANDROID_KEYSTORE_PATH:-${default_ks}}（先に 'android-dev keystore create ${app_name}' を実行するか ANDROID_KEYSTORE_PATH を指定してください）"
        fi
        return 1
    fi

    local creds_file
    creds_file="$(signing_creds_file "${app_name}")"
    if [[ -f "${creds_file}" ]]; then
        load_signing_creds_from_file "${creds_file}"
        color_info "Loaded signing credentials from ${creds_file}"
    fi

    if [[ "${prompt_if_missing}" == "true" ]]; then
        local default_alias="${app_name//-/}"
        if [[ -z "${ANDROID_KEY_ALIAS:-}" ]]; then
            read -rp "Key Alias [${default_alias}]: " ANDROID_KEY_ALIAS
            [[ -z "${ANDROID_KEY_ALIAS}" ]] && ANDROID_KEY_ALIAS="${default_alias}"
            export ANDROID_KEY_ALIAS
        fi
        if [[ -z "${ANDROID_KEYSTORE_PASSWORD:-}" ]]; then
            read -rsp "Keystore Password: " ANDROID_KEYSTORE_PASSWORD
            echo
            export ANDROID_KEYSTORE_PASSWORD
        fi
        if [[ -z "${ANDROID_KEY_PASSWORD:-}" ]]; then
            read -rsp "Key Password (Enter to reuse Keystore Password): " ANDROID_KEY_PASSWORD
            echo
            [[ -z "${ANDROID_KEY_PASSWORD}" ]] && ANDROID_KEY_PASSWORD="${ANDROID_KEYSTORE_PASSWORD}"
            export ANDROID_KEY_PASSWORD
        fi
    fi

    if [[ -n "${ANDROID_KEY_ALIAS:-}" && -n "${ANDROID_KEYSTORE_PASSWORD:-}" && -n "${ANDROID_KEY_PASSWORD:-}" ]]; then
        return 0
    fi

    if [[ "${require_signing}" == "true" ]]; then
        die "署名認証情報が不足しています。'android-dev keystore save-creds ${app_name}' で保存するか環境変数を指定してください。"
    fi
    return 1
}

# Safely parse optional .android-dev.conf and .android-dev.local.conf in project root.
# Sets: DEV_LOG_TAGS, DEV_LOG_LEVEL, DEV_POST_INSTALL_RESTART_PKGS, DEV_DEFAULT_BUILD_MODE, DEV_DEFAULT_SERIAL
load_project_dev_config() {
    local project_dir="$1"
    DEV_LOG_TAGS=""
    DEV_LOG_LEVEL=""
    DEV_POST_INSTALL_RESTART_PKGS=""
    DEV_DEFAULT_BUILD_MODE=""
    DEV_DEFAULT_SERIAL=""

    local conf_files=()
    [[ -f "${project_dir}/.android-dev.conf" ]] && conf_files+=("${project_dir}/.android-dev.conf")
    [[ -f "${project_dir}/.android-dev.local.conf" ]] && conf_files+=("${project_dir}/.android-dev.local.conf")
    [[ ${#conf_files[@]} -gt 0 ]] || return 0

    local key val
    while IFS= read -r -d '' key && IFS= read -r -d '' val; do
        case "${key}" in
            DEV_LOG_TAGS)                  DEV_LOG_TAGS="${val}" ;;
            DEV_LOG_LEVEL)                 DEV_LOG_LEVEL="${val}" ;;
            DEV_POST_INSTALL_RESTART_PKGS) DEV_POST_INSTALL_RESTART_PKGS="${val}" ;;
            DEV_DEFAULT_BUILD_MODE)        DEV_DEFAULT_BUILD_MODE="${val}" ;;
            DEV_DEFAULT_SERIAL)            DEV_DEFAULT_SERIAL="${val}" ;;
        esac
    done < <(python3 - "${conf_files[@]}" <<'PY'
import sys
ALLOWED = {
    "DEV_LOG_TAGS",
    "DEV_LOG_LEVEL",
    "DEV_POST_INSTALL_RESTART_PKGS",
    "DEV_DEFAULT_BUILD_MODE",
    "DEV_DEFAULT_SERIAL",
}
merged = {}
for path in sys.argv[1:]:
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k = k.strip()
            v = v.strip()
            if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
                v = v[1:-1]
            if k in ALLOWED:
                merged[k] = v
for k, v in merged.items():
    sys.stdout.write(k + "\0" + v + "\0")
PY
    )
}

# One-shot docker builder execution (no persistent container).
run_in_builder() {
    local project_dir="$1"
    shift
    ensure_builder_image
    mkdir -p "${GRADLE_CACHE_DIR}"

    # Prevent Gradle journal-1.lock contention if the on-demand daemon container is currently active
    if declare -F daemon_is_running >/dev/null 2>&1 && daemon_is_running; then
        color_info "Stopping active builder daemon before one-shot build to avoid Gradle cache lock contention..."
        daemon_stop
    fi

    local extra_mounts=()
    local extra_envs=()
    if [[ -n "${ANDROID_KEYSTORE_PATH:-}" && -f "${ANDROID_KEYSTORE_PATH}" ]]; then
        local ks_abs
        ks_abs="$(realpath "${ANDROID_KEYSTORE_PATH}")"
        extra_mounts+=(-v "${ks_abs}:/tmp/signing/release.jks:ro")
        extra_envs+=(-e "ANDROID_KEYSTORE_PATH=/tmp/signing/release.jks")
    fi

    docker run --rm \
        -u "$(id -u):$(id -g)" \
        -e HOME=/tmp/gradle-home \
        -e ANDROID_USER_HOME=/tmp/android-home \
        -e GRADLE_USER_HOME=/tmp/gradle-cache \
        -e APP_VERSION_NAME="${APP_VERSION_NAME:-0.1.0}" \
        -e APP_VERSION_CODE="${APP_VERSION_CODE:-1}" \
        -e ANDROID_SIGN_DEBUG_WITH_RELEASE="${ANDROID_SIGN_DEBUG_WITH_RELEASE:-}" \
        -e ANDROID_KEYSTORE_PASSWORD="${ANDROID_KEYSTORE_PASSWORD:-}" \
        -e ANDROID_KEY_ALIAS="${ANDROID_KEY_ALIAS:-}" \
        -e ANDROID_KEY_PASSWORD="${ANDROID_KEY_PASSWORD:-}" \
        "${extra_envs[@]}" \
        -v "${project_dir}:/workspace" \
        -v "${GRADLE_CACHE_DIR}:/tmp/gradle-cache" \
        "${extra_mounts[@]}" \
        "${BUILDER_IMAGE}" \
        bash -c "mkdir -p /tmp/gradle-home /tmp/android-home && $*"
}
