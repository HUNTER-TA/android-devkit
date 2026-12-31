#!/usr/bin/env bash
# ==============================================================================
# daemon.sh — On-demand Gradle builder daemon with idle auto-shutdown
# Part of android-devkit
# ==============================================================================

DAEMON_CONTAINER_NAME="${ANDROID_DAEMON_NAME:-android-dev-builder-daemon}"
DAEMON_IDLE_SECONDS="${ANDROID_DAEMON_IDLE_SECONDS:-900}"
DAEMON_MEMORY_LIMIT="${ANDROID_DAEMON_MEMORY:-8g}"

daemon_is_running() {
    local running
    running="$(docker inspect -f '{{.State.Running}}' "${DAEMON_CONTAINER_NAME}" 2>/dev/null || echo "false")"
    [[ "${running}" == "true" ]]
}

daemon_start() {
    ensure_builder_image
    mkdir -p "${GRADLE_CACHE_DIR}"

    if daemon_is_running; then
        return 0
    fi

    # Remove any exited container with the same name
    docker rm -f "${DAEMON_CONTAINER_NAME}" >/dev/null 2>&1 || true

    local ks_mounts=()
    if [[ -d "${SIGNING_ROOT}" ]]; then
        local ks app_dir_name ks_abs
        for ks in "${SIGNING_ROOT}"/*/release.jks; do
            [[ -f "${ks}" ]] || continue
            app_dir_name="$(basename "$(dirname "${ks}")")"
            ks_abs="$(realpath "${ks}")"
            ks_mounts+=(-v "${ks_abs}:/tmp/signing/${app_dir_name}/release.jks:ro")
        done
    fi

    local apps_abs
    apps_abs="$(realpath "${APPS_ROOT}")"

    color_info "Starting on-demand Gradle builder daemon (${DAEMON_CONTAINER_NAME}, idle timeout: ${DAEMON_IDLE_SECONDS}s)..."
    docker run -d --rm \
        --name "${DAEMON_CONTAINER_NAME}" \
        --memory "${DAEMON_MEMORY_LIMIT}" \
        -u "$(id -u):$(id -g)" \
        -e HOME=/tmp/gradle-home \
        -e ANDROID_USER_HOME=/tmp/android-home \
        -e GRADLE_USER_HOME=/tmp/gradle-cache \
        -e DAEMON_IDLE_SECONDS="${DAEMON_IDLE_SECONDS}" \
        -v "${apps_abs}:/workspaces" \
        -v "${GRADLE_CACHE_DIR}:/tmp/gradle-cache" \
        "${ks_mounts[@]}" \
        "${BUILDER_IMAGE}" \
        bash -c '
            mkdir -p /tmp/gradle-home /tmp/android-home /tmp/daemon-state
            date +%s > /tmp/daemon-state/last_activity
            trap "exit 0" TERM INT
            while true; do
                sleep 15 &
                wait $! || break
                if ls /tmp/daemon-state/busy.* >/dev/null 2>&1; then
                    date +%s > /tmp/daemon-state/last_activity
                    continue
                fi
                now="$(date +%s)"
                last="$(cat /tmp/daemon-state/last_activity 2>/dev/null || echo "${now}")"
                if (( now - last >= DAEMON_IDLE_SECONDS )); then
                    exit 0
                fi
            done
        ' >/dev/null

    # Wait briefly for state dir initialization
    local i
    for ((i = 0; i < 20; i++)); do
        if docker exec "${DAEMON_CONTAINER_NAME}" test -d /tmp/daemon-state >/dev/null 2>&1; then
            color_ok "Gradle builder daemon started (auto-stops after ${DAEMON_IDLE_SECONDS}s idle)"
            return 0
        fi
        sleep 0.1
    done
    die "Gradle builder daemon の起動に失敗しました。"
}

daemon_stop() {
    if docker inspect "${DAEMON_CONTAINER_NAME}" >/dev/null 2>&1; then
        color_info "Stopping Gradle builder daemon (${DAEMON_CONTAINER_NAME})..."
        docker stop -t 5 "${DAEMON_CONTAINER_NAME}" >/dev/null 2>&1 || docker rm -f "${DAEMON_CONTAINER_NAME}" >/dev/null 2>&1 || true
        color_ok "Gradle builder daemon stopped."
    else
        color_info "Gradle builder daemon is not running."
    fi
}

daemon_status() {
    if ! daemon_is_running; then
        echo "Status: stopped (${DAEMON_CONTAINER_NAME})"
        return 0
    fi
    local started_at last_act now idle_sec remaining busy_count
    started_at="$(docker inspect -f '{{.State.StartedAt}}' "${DAEMON_CONTAINER_NAME}" 2>/dev/null || true)"
    last_act="$(docker exec "${DAEMON_CONTAINER_NAME}" cat /tmp/daemon-state/last_activity 2>/dev/null || echo "")"
    busy_count="$(docker exec "${DAEMON_CONTAINER_NAME}" bash -c 'ls /tmp/daemon-state/busy.* 2>/dev/null | wc -l' 2>/dev/null || echo "0")"
    now="$(date +%s)"
    echo "Status:       running (${DAEMON_CONTAINER_NAME})"
    echo "StartedAt:    ${started_at}"
    echo "MemoryLimit:  ${DAEMON_MEMORY_LIMIT}"
    echo "ActiveBuilds: ${busy_count}"
    if [[ "${last_act}" =~ ^[0-9]+$ ]]; then
        idle_sec=$(( now - last_act ))
        remaining=$(( DAEMON_IDLE_SECONDS - idle_sec ))
        (( remaining < 0 )) && remaining=0
        echo "IdleSeconds:  ${idle_sec}s / ${DAEMON_IDLE_SECONDS}s (auto-stop in ~${remaining}s)"
    fi
}

# Run a Gradle command either via the on-demand daemon or one-shot container.
# Usage: run_gradle_in_builder <project_dir> <use_daemon:true|false> <gradle_cmd_args...>
run_gradle_in_builder() {
    local project_dir="$1"
    local use_daemon="$2"
    shift 2

    if [[ "${use_daemon}" != "true" ]]; then
        run_in_builder "${project_dir}" "./gradlew --no-daemon --build-cache --parallel -Duser.home=/tmp/gradle-home $*"
        return $?
    fi

    local apps_abs proj_abs
    apps_abs="$(realpath "${APPS_ROOT}")"
    proj_abs="$(realpath "${project_dir}")"

    # Fall back to one-shot container if project is outside APPS_ROOT
    if [[ "${proj_abs}" != "${apps_abs}/"* ]]; then
        color_warn "Project is outside APPS_ROOT (${apps_abs}); falling back to one-shot builder."
        run_in_builder "${project_dir}" "./gradlew --no-daemon --build-cache --parallel -Duser.home=/tmp/gradle-home $*"
        return $?
    fi

    local rel_path="${proj_abs#${apps_abs}/}"
    local container_ks_path=""

    if [[ -n "${ANDROID_KEYSTORE_PATH:-}" && -f "${ANDROID_KEYSTORE_PATH}" ]]; then
        local ks_abs signing_abs
        ks_abs="$(realpath "${ANDROID_KEYSTORE_PATH}")"
        if [[ -d "${SIGNING_ROOT}" ]]; then
            signing_abs="$(realpath "${SIGNING_ROOT}")"
        else
            signing_abs=""
        fi

        if [[ -n "${signing_abs}" && "${ks_abs}" == "${signing_abs}/"*"/release.jks" ]]; then
            local ks_app
            ks_app="$(basename "$(dirname "${ks_abs}")")"
            container_ks_path="/tmp/signing/${ks_app}/release.jks"
            daemon_start
            # If this keystore was created after the daemon started, restart once to mount it
            if ! docker exec "${DAEMON_CONTAINER_NAME}" test -f "${container_ks_path}" >/dev/null 2>&1; then
                color_info "Refreshing builder daemon mounts for newly added keystore (${ks_app})..."
                daemon_stop
                daemon_start
            fi
        else
            # Custom keystore outside SIGNING_ROOT (e.g. test temp keystore): use one-shot container
            color_info "Custom keystore path outside SIGNING_ROOT; using one-shot builder."
            run_in_builder "${project_dir}" "./gradlew --no-daemon --build-cache --parallel $*"
            return $?
        fi
    else
        daemon_start
    fi

    local exec_envs=(
        -e "APP_VERSION_NAME=${APP_VERSION_NAME:-0.1.0}"
        -e "APP_VERSION_CODE=${APP_VERSION_CODE:-1}"
        -e "ANDROID_SIGN_DEBUG_WITH_RELEASE=${ANDROID_SIGN_DEBUG_WITH_RELEASE:-}"
        -e "ANDROID_KEYSTORE_PASSWORD=${ANDROID_KEYSTORE_PASSWORD:-}"
        -e "ANDROID_KEY_ALIAS=${ANDROID_KEY_ALIAS:-}"
        -e "ANDROID_KEY_PASSWORD=${ANDROID_KEY_PASSWORD:-}"
    )
    if [[ -n "${container_ks_path}" ]]; then
        exec_envs+=(-e "ANDROID_KEYSTORE_PATH=${container_ks_path}")
    else
        exec_envs+=(-e "ANDROID_KEYSTORE_PATH=")
    fi

    docker exec \
        -u "$(id -u):$(id -g)" \
        -w "/workspaces/${rel_path}" \
        "${exec_envs[@]}" \
        "${DAEMON_CONTAINER_NAME}" \
        bash -c "
            mkdir -p /tmp/daemon-state
            busy_file=\"/tmp/daemon-state/busy.\$\$\"
            touch \"\${busy_file}\"
            trap 'rm -f \"\${busy_file}\"; date +%s > /tmp/daemon-state/last_activity' EXIT
            ./gradlew --daemon --build-cache --parallel -Duser.home=/tmp/gradle-home $*
        "
}

cmd_daemon() {
    local sub="${1:-status}"
    shift || true
    case "${sub}" in
        start)  daemon_start ;;
        stop)   daemon_stop ;;
        status) daemon_status ;;
        -h|--help)
            cat <<'USAGE'
Usage: android-dev daemon <start|stop|status>

オンデマンド Gradle デーモンコンテナを管理します。
無操作が ANDROID_DAEMON_IDLE_SECONDS（既定 900 秒 = 15 分）続くと自動停止・削除されます。
USAGE
            ;;
        *) die "不明なサブコマンド: android-dev daemon ${sub}" ;;
    esac
}
