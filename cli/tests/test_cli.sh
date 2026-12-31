#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# test_cli.sh — Automated tests for android-dev CLI modules
# Usage: ./test_cli.sh [--e2e]
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEVKIT_DIR="$(cd "${CLI_DIR}/.." && pwd)"
APPS_ROOT="$(cd "${DEVKIT_DIR}/.." && pwd)"

RUN_E2E="false"
[[ "${1:-}" == "--e2e" ]] && RUN_E2E="true"

PASS_COUNT=0
FAIL_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '\033[1;32m[PASS]\033[0m %s\n' "$*"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local label="$3"
    if [[ "${actual}" == "${expected}" ]]; then
        pass "${label}"
    else
        fail "${label} (expected='${expected}', actual='${actual}')"
    fi
}

TMP_ROOT="$(mktemp -d)"
cleanup() {
    rm -rf "${TMP_ROOT}"
}
trap cleanup EXIT

echo "=== 1. Bash syntax check ==="
for f in "${CLI_DIR}/android-dev" "${CLI_DIR}/lib/"*.sh; do
    if bash -n "${f}"; then
        pass "bash -n $(basename "${f}")"
    else
        fail "bash -n $(basename "${f}")"
    fi
done

echo
echo "=== 2. Subcommand --help smoke tests ==="
for sub in "" dev watch log launch restart stop screenshot shell clear-data build test lint install daemon setup-adb connect pair tcpip adb release new; do
    if [[ -z "${sub}" ]]; then
        "${CLI_DIR}/android-dev" --help >/dev/null && pass "android-dev --help" || fail "android-dev --help"
    else
        "${CLI_DIR}/android-dev" "${sub}" --help >/dev/null && pass "android-dev ${sub} --help" || fail "android-dev ${sub} --help"
    fi
done

# Source libraries in isolated test state
export ANDROID_DEVKIT_DIR="${DEVKIT_DIR}"
export ANDROID_SIGNING_DIR="${TMP_ROOT}/signing"
export ANDROID_DEV_CONFIG_DIR="${TMP_ROOT}/config"
export ANDROID_APPS_DIR="${APPS_ROOT}"
SIGNING_ROOT="${ANDROID_SIGNING_DIR}"
GRADLE_CACHE_DIR="${HOME}/.cache/android-gradle"
# shellcheck source=../lib/common.sh
source "${CLI_DIR}/lib/common.sh"
BUILDER_IMAGE="$(resolve_builder_image)"
# shellcheck source=../lib/daemon.sh
source "${CLI_DIR}/lib/daemon.sh"
# shellcheck source=../lib/adb.sh
source "${CLI_DIR}/lib/adb.sh"
# shellcheck source=../lib/debug.sh
source "${CLI_DIR}/lib/debug.sh"

echo
echo "=== 3. signing.env safe parser & permission guard ==="
INJECTION_MARKER="${TMP_ROOT}/pwned"
SPECIAL_PASS="P@ss\$w0rd 'sq' \"dq\" \$(touch ${INJECTION_MARKER}); echo hi"
save_signing_creds_file "test-app" "myalias" "${SPECIAL_PASS}" "${SPECIAL_PASS}=key"
CREDS_FILE="$(signing_creds_file test-app)"

if is_owner_only_perm "${CREDS_FILE}"; then
    pass "signing.env created with owner-only permissions ($(stat -c '%a' "${CREDS_FILE}"))"
else
    fail "signing.env permissions too broad: $(stat -c '%a' "${CREDS_FILE}")"
fi

unset ANDROID_KEY_ALIAS ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_PASSWORD
load_signing_creds_from_file "${CREDS_FILE}"
assert_eq "${ANDROID_KEY_ALIAS}" "myalias" "signing.env alias parsed"
assert_eq "${ANDROID_KEYSTORE_PASSWORD}" "${SPECIAL_PASS}" "signing.env special-char storepass parsed verbatim"
assert_eq "${ANDROID_KEY_PASSWORD}" "${SPECIAL_PASS}=key" "signing.env keypass with '=' parsed verbatim"
if [[ ! -e "${INJECTION_MARKER}" ]]; then
    pass "signing.env did not execute shell metacharacters"
else
    fail "signing.env executed shell metacharacters!"
fi

# Test permission rejection on 644
chmod 644 "${CREDS_FILE}"
if (load_signing_creds_from_file "${CREDS_FILE}") 2>/dev/null; then
    fail "signing.env with mode 644 should have been rejected"
else
    pass "signing.env with mode 644 properly rejected"
fi
chmod 600 "${CREDS_FILE}"

echo
echo "=== 4. applicationId, dev config & versionCode resolution ==="
DUMMY_APP="${TMP_ROOT}/sample-app"
mkdir -p "${DUMMY_APP}/app"
cat > "${DUMMY_APP}/app/build.gradle.kts" <<'KTS'
android {
    defaultConfig {
        applicationId = "com.example.sampleapp"
    }
}
KTS
cat > "${DUMMY_APP}/.android-dev.conf" <<'CONF'
DEV_LOG_TAGS=SampleTag|ExtraTag
DEV_LOG_LEVEL=I
CONF
(
    cd "${DUMMY_APP}"
    git init -b main >/dev/null 2>&1
    git config user.email "test@example.com"
    git config user.name "Test"
    git commit --allow-empty -m "chore: init" >/dev/null 2>&1
    git tag -a v1.2.3 -m "Release v1.2.3" >/dev/null 2>&1
)

assert_eq "$(detect_application_id "${DUMMY_APP}")" "com.example.sampleapp" "detect_application_id sample-app"
load_project_dev_config "${DUMMY_APP}"
assert_eq "${DEV_LOG_TAGS}" "SampleTag|ExtraTag" "load_project_dev_config DEV_LOG_TAGS"
assert_eq "${DEV_LOG_LEVEL}" "I" "load_project_dev_config DEV_LOG_LEVEL"

unset APP_VERSION_NAME APP_VERSION_CODE
resolve_local_version "${DUMMY_APP}"
assert_eq "${RESOLVED_VERSION_CODE}" "10203" "resolve_local_version derives versionCode from latest tag"

# Mock device versionCode > tag versionCode
get_device_installed_version_code() { echo "99999"; }
unset APP_VERSION_NAME APP_VERSION_CODE
resolve_local_version "${DUMMY_APP}" "mock-serial"
assert_eq "${RESOLVED_VERSION_CODE}" "99999" "resolve_local_version aligns to higher device versionCode"

echo
echo "=== 5. devices.json alias persistence ==="
adb_store_set save_alias "test-device" "192.0.2.10:35661" "TestPhone" "true"
assert_eq "$(adb_store_query alias_address test-device)" "192.0.2.10:35661" "devices.json alias saved"
assert_eq "$(adb_store_query default_address)" "192.0.2.10:35661" "devices.json default set"
adb_store_set record_last "192.0.2.10:5555"
assert_eq "$(adb_store_query alias_address test-device)" "192.0.2.10:5555" "devices.json refreshes port for same IP"

if [[ "${RUN_E2E}" == "true" ]]; then
    echo
    echo "=== 6. E2E: Release-signed Debug APK + On-demand Daemon ==="
    TEST_APP_DIR="${E2E_APP_DIR:-}"
    if [[ -z "${TEST_APP_DIR}" ]]; then
        for cand in "${APPS_ROOT}"/*; do
            if [[ -f "${cand}/gradlew" && -f "${cand}/app/build.gradle.kts" ]]; then
                TEST_APP_DIR="${cand}"
                break
            fi
        done
    fi
    [[ -n "${TEST_APP_DIR}" && -d "${TEST_APP_DIR}" ]] || { fail "No Gradle app found under ${APPS_ROOT} (set E2E_APP_DIR)"; exit 1; }
    TEST_APP_NAME="$(basename "${TEST_APP_DIR}")"

    # Generate disposable test keystore inside TMP_ROOT
    mkdir -p -m 700 "${TMP_ROOT}/e2e-signing/${TEST_APP_NAME}"
    TEST_KS="${TMP_ROOT}/e2e-signing/${TEST_APP_NAME}/release.jks"
    docker run --rm \
        -u "$(id -u):$(id -g)" \
        -v "${TMP_ROOT}/e2e-signing/${TEST_APP_NAME}:/out" \
        "${BUILDER_IMAGE}" \
        keytool -genkeypair -noprompt \
            -keystore /out/release.jks \
            -alias testkey \
            -keyalg RSA -keysize 2048 -validity 365 \
            -storepass testpass123 -keypass testpass123 \
            -dname "CN=E2E-Test-Release, OU=Test, O=AndroidDevkit" >/dev/null

    KEYTOOL_OUT="$(docker run --rm -u "$(id -u):$(id -g)" -v "${TEST_KS}:/in/release.jks:ro" "${BUILDER_IMAGE}" \
        keytool -list -v -keystore /in/release.jks -alias testkey -storepass testpass123)"
    EXPECTED_SHA="$(printf '%s\n' "${KEYTOOL_OUT}" \
        | awk '/SHA256:/ && !done {gsub(/:/,"",$2); print tolower($2); done=1}')"
    [[ -n "${EXPECTED_SHA}" ]] || { fail "Could not extract EXPECTED_SHA"; exit 1; }

    # Save creds in disposable SIGNING_DIR
    ANDROID_SIGNING_DIR="${TMP_ROOT}/e2e-signing" SIGNING_ROOT="${TMP_ROOT}/e2e-signing" \
        save_signing_creds_file "${TEST_APP_NAME}" "testkey" "testpass123" "testpass123"

    # Clear dummy credentials exported during section 3 unit tests
    unset ANDROID_KEYSTORE_PATH ANDROID_KEY_ALIAS ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_PASSWORD

    # Ensure clean daemon state
    "${CLI_DIR}/android-dev" daemon stop >/dev/null 2>&1 || true

    echo "  -> E2E Run 1 (${TEST_APP_NAME}: cold daemon + signed debug build, versionCode=20001)..."
    T1_START=${SECONDS}
    (
        cd "${TEST_APP_DIR}"
        ANDROID_SIGNING_DIR="${TMP_ROOT}/e2e-signing" \
        APP_VERSION_NAME="2.0.1-e2e" \
        APP_VERSION_CODE="20001" \
        "${CLI_DIR}/android-dev" build debug --signed --fast --daemon
    )
    T1_ELAPSED=$((SECONDS - T1_START))

    APK1="${TEST_APP_DIR}/dist/${TEST_APP_NAME}-debug-signed.apk"
    META1="$(inspect_apk_metadata "${APK1}")"
    ACTUAL_SHA="$(printf '%s\n' "${META1}" | awk '/Signer #1 certificate SHA-256 digest:/ {print tolower($NF); exit}')"
    assert_eq "${ACTUAL_SHA}" "${EXPECTED_SHA}" "E2E APK1 signed with test Release keystore SHA-256"
    if printf '%s\n' "${META1}" | grep -q "versionCode='20001'"; then
        pass "E2E APK1 has versionCode=20001"
    else
        fail "E2E APK1 missing expected versionCode=20001"
    fi
    if printf '%s\n' "${META1}" | grep -q "application-debuggable"; then
        pass "E2E APK1 is debuggable (fast debug build)"
    else
        fail "E2E APK1 should be debuggable"
    fi

    echo "  -> E2E Run 2 (warm daemon + changed versionCode=20002)..."
    T2_START=${SECONDS}
    (
        cd "${TEST_APP_DIR}"
        ANDROID_SIGNING_DIR="${TMP_ROOT}/e2e-signing" \
        APP_VERSION_NAME="2.0.2-e2e" \
        APP_VERSION_CODE="20002" \
        "${CLI_DIR}/android-dev" build debug --signed --fast --daemon
    )
    T2_ELAPSED=$((SECONDS - T2_START))

    META2="$(inspect_apk_metadata "${APK1}")"
    if printf '%s\n' "${META2}" | grep -q "versionCode='20002'"; then
        pass "E2E APK2 via warm daemon picked up updated env versionCode=20002"
    else
        fail "E2E APK2 via warm daemon did NOT pick up updated env versionCode=20002!"
    fi

    echo "  -> Build timing: cold daemon=${T1_ELAPSED}s, warm daemon=${T2_ELAPSED}s"

    # Clean up daemon & temporary dist artifacts
    "${CLI_DIR}/android-dev" daemon stop
    if ! daemon_is_running; then
        pass "E2E daemon stopped cleanly"
    else
        fail "E2E daemon still running after stop"
    fi
    rm -f "${APK1}" "${APK1}.sha256"
fi

echo
echo "=== Summary: PASS=${PASS_COUNT}, FAIL=${FAIL_COUNT} ==="
(( FAIL_COUNT == 0 ))
