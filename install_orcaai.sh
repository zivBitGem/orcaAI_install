#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

PACKAGE="com.orcaai"
DEVICE_ADMIN="com.orcaai/com.orcaai.utils.DeviceAdminBroadcastReceiver"
HOME_ACTIVITY="com.orcaai/com.orcaai.PcView"
SAMSUNG_LAUNCHER="com.sec.android.app.launcher"
WHITELIST="DeviceWhitelist.json"
REPORT="device_support_report.txt"

# ========================================
# Command-line arguments
# ========================================

SKIP_WHITELIST=false

for arg in "$@"; do
    case "$arg" in

        --skip-whitelist)
            SKIP_WHITELIST=true
            ;;

        --help|-h)
            echo "OrcaAI Installation Script"
            echo ""
            echo "Usage:"
            echo "  $0"
            echo "  $0 --skip-whitelist"
            echo ""
            echo "Options:"
            echo "  --skip-whitelist  Skip device whitelist verification."
            echo "  --help, -h        Show this help message."
            exit 0
            ;;

        *)
            echo "ERROR: Unknown argument: $arg" >&2
            exit 1
            ;;

    esac
done

# ========================================
# Check installation dependencies
# ========================================

command -v adb >/dev/null || {
    echo 'ERROR: adb is required.' >&2
    exit 1
}

command -v python3 >/dev/null || {
    echo 'ERROR: Python 3 is required.' >&2
    exit 1
}

echo "========================================"
echo "OrcaAI Installation"
echo "========================================"

if [[ "$SKIP_WHITELIST" == "true" ]]; then
    echo "WARNING: Whitelist verification is DISABLED."
else
    echo "Whitelist verification is ENABLED."
fi

# ========================================
# Check connected ADB device
# ========================================

echo "=== Checking connected ADB device ==="

if [[ "$(adb get-state)" != "device" ]]; then
    echo 'ERROR: No authorized ADB device.' >&2
    exit 1
fi

# Pin all subsequent commands to the same device.
export ANDROID_SERIAL="$(adb get-serialno)"

# ========================================
# Collect device data and check whitelist
# ========================================

echo "=== Reading device data ==="

python3 - "$WHITELIST" "$REPORT" "$SKIP_WHITELIST" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

whitelist_path, report_path = map(Path, sys.argv[1:3])
skip_whitelist = sys.argv[3] == "true"

groups = {
    'identification': ('DEVICE IDENTIFICATION', [
        'ro.product.manufacturer',
        'ro.product.brand',
        'ro.product.model',
        'ro.product.device',
        'ro.product.name',
        'ro.product.board'
    ]),

    'android': ('ANDROID VERSION', [
        'ro.build.version.release',
        'ro.build.version.sdk',
        'ro.build.version.security_patch',
        'ro.build.version.incremental',
        'ro.build.version.codename'
    ]),

    'firmware': ('FIRMWARE / BUILD', [
        'ro.build.display.id',
        'ro.build.id',
        'ro.build.fingerprint',
        'ro.build.type',
        'ro.build.tags',
        'ro.bootloader',
        'gsm.version.baseband'
    ]),
}


def fail(message):

    print(f'ERROR: {message}', file=sys.stderr)

    print(
        'Installation aborted. '
        'No APK or kiosk configuration changes performed.',
        file=sys.stderr
    )

    sys.exit(1)


actual = {}
lines = []

# ========================================
# Collect device properties
# ========================================

try:

    for group, (heading, keys) in groups.items():

        lines.append(f'========== {heading} ==========')

        actual[group] = {}

        for key in keys:

            value = subprocess.check_output(
                ['adb', 'shell', 'getprop', key],
                text=True
            ).rstrip('\r\n')

            actual[group][key] = value

            lines.append(value)

    report_path.write_text(
        '\n'.join(lines) + '\n',
        encoding='utf-8'
    )

    print(
        f'Local report saved: {report_path}',
        flush=True
    )

    subprocess.run([
        'adb',
        'push',
        str(report_path),
        '/storage/self/primary/Download/device_support_report.txt'
    ], check=True)

except (OSError, subprocess.SubprocessError) as exc:

    fail(f'Could not collect or save device report: {exc}')


# ========================================
# Print device information
# ========================================

print(
    f'Model: {actual["identification"]["ro.product.model"]}'
)

print(
    f'Android: {actual["android"]["ro.build.version.release"]}'
)

print(
    f'SDK: {actual["android"]["ro.build.version.sdk"]}'
)

print(
    f'Firmware: {actual["firmware"]["ro.build.display.id"]}'
)


# ========================================
# Skip whitelist if explicitly requested
# ========================================

if skip_whitelist:

    print('========================================')
    print('WARNING: Device whitelist verification skipped.')
    print('WARNING: Installing on an unverified device.')
    print('========================================')

    sys.exit(0)


# ========================================
# Load and validate whitelist
# ========================================

print('=== Checking device whitelist ===')

try:

    data = json.loads(
        whitelist_path.read_text(encoding='utf-8')
    )

    if not isinstance(data, dict) or not isinstance(data.get('devices'), list):

        raise ValueError('Expected a devices array')

    devices = data['devices']

    # Validate every entry before granting approval.
    # Malformed lists fail closed.

    for entry in devices:

        if not isinstance(entry, dict) or type(entry.get('enabled')) is not bool:

            raise ValueError(
                'Each device must define a boolean enabled field'
            )

        if not isinstance(entry.get('name'), str):

            raise ValueError(
                'Each device must define a name'
            )

        for group, (_, keys) in groups.items():

            expected = entry.get(group)

            if not isinstance(expected, dict) or set(expected) != set(keys):

                raise ValueError(
                    f'Invalid or incomplete {group} fields for {entry["name"]}'
                )

            for key, value in expected.items():

                if value is not None and not isinstance(value, str):

                    raise ValueError(
                        f'{key} must be a string or null'
                    )

        # Device model is mandatory.

        if not entry['identification']['ro.product.model']:

            raise ValueError(
                'ro.product.model must be non-empty'
            )

except (OSError, ValueError) as exc:

    fail(f'Invalid or missing whitelist: {exc}')


# ========================================
# Compare device against whitelist
# ========================================

for entry in devices:

    if not entry['enabled']:

        continue

    if all(
        expected is None or actual[group][key] == expected
        for group in groups
        for key, expected in entry[group].items()
    ):

        print(f'APPROVED: {entry["name"]}')

        sys.exit(0)


# ========================================
# Device rejected
# ========================================

fail('Device is not approved in DeviceWhitelist.json.')

PY

# ========================================
# Push server configuration
# ========================================

echo "=== Pushing serverIP.txt ==="

adb push serverIP.txt /storage/self/primary/Download/

# ========================================
# Install Watchdog APK
# ========================================

echo "=== Installing watchdog APK ==="

adb install -r app_watchdog.apk

# ========================================
# Install OrcaAI APK
# ========================================

echo "=== Installing orca APK ==="

adb install -r app.apk

# ========================================
# Configure Device Owner
# ========================================

echo "=== Checking existing Device Owner ==="

DEVICE_OWNERS="$(adb shell dpm list-owners | tr -d '\r')"

if echo "$DEVICE_OWNERS" | grep -Fq "com.orcaai/.utils.DeviceAdminBroadcastReceiver" ||
   echo "$DEVICE_OWNERS" | grep -Fq "$DEVICE_ADMIN"; then

    echo "SUCCESS: OrcaAI is already configured as Device Owner."

else

    echo "=== Setting Device Owner ==="

    adb shell dpm set-device-owner "$DEVICE_ADMIN"

fi

echo "=== Verifying Device Owner ==="

adb shell dumpsys device_policy | grep -i "device owner" || true

# ========================================
# Grant secure settings permission
# ========================================

echo "=== Granting Wireless ADB permission ==="

adb shell pm grant "$PACKAGE" android.permission.WRITE_SECURE_SETTINGS

# ========================================
# Disable Android automatic date and time
# ========================================

echo "=== Disabling automatic date and time ==="

adb shell settings put global auto_time 0

echo "=== Verifying automatic date and time ==="

AUTO_TIME="$(adb shell settings get global auto_time | tr -d '\r\n')"

if [[ "$AUTO_TIME" != "0" ]]; then

    echo "ERROR: Failed to disable automatic date and time." >&2
    echo "Current auto_time value: $AUTO_TIME" >&2

    exit 1

fi

echo "SUCCESS: Automatic date and time is disabled."

# ========================================
# Configure OrcaAI as HOME application
# ========================================

echo "=== Setting OrcaAI as HOME app ==="

adb shell cmd package set-home-activity "$HOME_ACTIVITY"

echo "=== Verifying HOME app ==="

adb shell cmd package resolve-activity --brief \
    -a android.intent.action.MAIN \
    -c android.intent.category.HOME

echo "=== Checking Lock Task state ==="

adb shell dumpsys activity | grep -i "locktask" || true

# ========================================
# Disable Samsung launcher
# ========================================

echo "=== Disabling Samsung launcher ==="

adb shell pm disable-user --user 0 "$SAMSUNG_LAUNCHER"

# ========================================
# Final verification
# ========================================

echo "=== Final verification ==="

echo "--- Device Owner ---"

adb shell dumpsys device_policy | grep -i "device owner" || true

echo "--- HOME Activity ---"

adb shell cmd package resolve-activity --brief \
    -a android.intent.action.MAIN \
    -c android.intent.category.HOME || true

echo "--- Samsung Launcher State ---"

adb shell pm list packages -d | grep -F "$SAMSUNG_LAUNCHER" || true

sleep 4

# ========================================
# Grant external storage access
# ========================================

adb shell appops set --uid "$PACKAGE" MANAGE_EXTERNAL_STORAGE allow

sleep 4

echo "=== Verifying Wireless ADB permission ==="

adb shell dumpsys package "$PACKAGE" | grep WRITE_SECURE_SETTINGS || true

echo "=== Checking Wireless Debugging setting ==="

adb shell settings get global adb_wifi_enabled

# ========================================
# Final automatic date and time verification
# ========================================

echo "=== Final automatic date and time verification ==="

AUTO_TIME="$(adb shell settings get global auto_time | tr -d '\r\n')"

if [[ "$AUTO_TIME" != "0" ]]; then

    echo "ERROR: Automatic date and time is enabled again." >&2

    exit 1

fi

echo "Automatic date and time: DISABLED"

# ========================================
# Activate Watchdog package
# ========================================

echo "=== Activating Watchdog package ==="

adb shell pm unstop com.orcaai.watchdog

echo "=== Waiting for package state persistence ==="

sleep 30

adb shell sync

echo "=== Verifying Watchdog package state ==="

WATCHDOG_STATE="$(adb shell dumpsys package com.orcaai.watchdog | grep 'User 0:')"

if [[ "$WATCHDOG_STATE" != *"stopped=false"* ]]; then

    echo "ERROR: Watchdog package is stopped." >&2

    exit 1

fi

echo "SUCCESS: Watchdog package is activated."

# ========================================
# Installation summary
# ========================================

echo "========================================"
echo "Setup completed successfully."
echo "========================================"

if [[ "$SKIP_WHITELIST" == "true" ]]; then

    echo "Whitelist verification: SKIPPED"

else

    echo "Whitelist verification: PASSED"

fi

echo "OrcaAI installation: SUCCESS"
echo "Watchdog installation: SUCCESS"
echo "Watchdog activation: SUCCESS"
echo "Automatic date and time: DISABLED"

# ========================================
# Reboot device
# ========================================

echo "=== Rebooting device ==="

adb reboot