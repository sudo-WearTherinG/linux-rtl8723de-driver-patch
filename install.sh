#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE}")" && pwd)"
SRC_DIR="${REPO_DIR}/src"
PATCH_FILE="${REPO_DIR}/rtw8723de-btusb-shutdown.patch"
KREL="$(uname -r)"
DRY_RUN=0
MODE=""

show_usage() {
    printf '%s\n' \
        "Usage: ./install.sh <mode> [--kernel <kver>]" \
        "" \
        "Available modes:" \
        "  --install     Detect Realtek USB ID, compile, and install patched kernel modules" \
        "  --dry-run     Detect Realtek USB ID and test compilation without installing" \
        "  --uninstall   Remove patched modules from /usr/lib/modules/<kver>/updates and restore stock drivers" \
        "  --verify      Check if the patched btusb module is installed, loaded, and list updates/" \
        "  --help        Show this help message" \
        "" \
        "Options:" \
        "  --kernel <kver>  Target a specific installed kernel version (default: uname -r)"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            MODE="install"
            shift
            ;;
        --dry-run)
            MODE="install"
            DRY_RUN=1
            shift
            ;;
        --uninstall)
            MODE="uninstall"
            shift
            ;;
        --verify|-v)
            MODE="verify"
            shift
            ;;
        --kernel|-k)
            KREL="${2:-}"
            [[ -n "${KREL}" ]] || { echo "Error: --kernel requires a version string"; exit 1; }
            shift 2
            ;;
        --help|-h)
            show_usage
            exit 0
            ;;
        *)
            echo "Error: Unknown argument '${1}'"
            echo ""
            show_usage
            exit 1
            ;;
    esac
done

[[ -n "${MODE}" ]] || { show_usage; exit 0; }

UPDATES_DIR="/usr/lib/modules/${KREL}/updates"
BUILD_DIR="/tmp/rtw8723de-fix-build"
KVER="$(echo "${KREL}" | cut -d'-' -f1)"

case "${MODE}" in
    uninstall)
        echo "Removing patched modules from ${UPDATES_DIR}..."
        for mod in btusb btrtl btmtk btintel btbcm; do sudo rm -f "${UPDATES_DIR}/${mod}.ko"; done
        sudo depmod -a "${KREL}"
        echo "Done. Stock kernel modules restored for ${KREL}."
        exit 0
        ;;
    verify)
        echo "==> Checking btusb patch status for kernel ${KREL}..."
        ACTIVE_MOD="$(modinfo -k "${KREL}" -n btusb 2>/dev/null || echo 'not found')"
        echo "Active module path : ${ACTIVE_MOD}"
        if [[ -f "${UPDATES_DIR}/btusb.ko" ]]; then
            DISK_VER="$(modinfo -F srcversion "${UPDATES_DIR}/btusb.ko" 2>/dev/null || echo 'unknown')"
            LIVE_VER="$(cat /sys/module/btusb/srcversion 2>/dev/null || echo 'not loaded')"
            echo "Installed srcversion: ${DISK_VER}"
            echo "Loaded srcversion   : ${LIVE_VER}"
            if [[ "${DISK_VER}" == "${LIVE_VER}" && "${KREL}" == "$(uname -r)" ]]; then
                echo "Status              : INSTALLED & ACTIVE (loaded in running kernel)"
            else
                echo "Status              : INSTALLED ON DISK (perform one full shutdown + power-on to load)"
            fi
        else
            echo "Status              : NOT INSTALLED (using stock kernel driver)"
        fi
        echo ""
        echo "==> Contents of ${UPDATES_DIR}:"
        if [[ -d "${UPDATES_DIR}" ]]; then
            ls -la "${UPDATES_DIR}"
        else
            echo "(directory does not exist)"
        fi
        exit 0
        ;;
esac

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "==> Running in --dry-run mode for ${KREL} (no files will be installed to ${UPDATES_DIR})."
fi

if [[ ! -d "/usr/lib/modules/${KREL}/build" ]]; then
    echo "Error: Kernel headers for ${KREL} not found."
    echo "See REQUIREMENTS.txt for the install command for your distro."
    exit 1
fi

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

USE_BUNDLED=0
if [[ "${KVER}" == "7.2.15" ]]; then
    USE_BUNDLED=1
elif command -v git >/dev/null 2>&1 && [[ -f "${PATCH_FILE}" ]]; then
    echo "==> Fetching matching Linux v${KVER} drivers/bluetooth source..."
    KHOST="kernel."
    KHOST+="googlesource.com"
    KREPO="pub/scm/linux/kernel/git/stable/linux.git"
    if git clone --depth 1 --branch "v${KVER}" --filter=blob:none --sparse "https://${KHOST}/${KREPO}" "${BUILD_DIR}" 2>/dev/null && \
       git -C "${BUILD_DIR}" sparse-checkout set drivers/bluetooth 2>/dev/null; then
        echo "==> Applying rtw8723de-btusb-shutdown.patch to Linux v${KVER}..."
        if ! git -C "${BUILD_DIR}" apply "${PATCH_FILE}"; then
            echo "Warning: Patch did not apply cleanly to v${KVER}; falling back to bundled source..."
            USE_BUNDLED=1
        fi
    else
        echo "Warning: Could not fetch v${KVER} online; falling back to bundled source..."
        USE_BUNDLED=1
    fi
else
    USE_BUNDLED=1
fi

if [[ "${USE_BUNDLED}" -eq 1 ]]; then
    if [[ ! -d "${SRC_DIR}" && -f "${REPO_DIR}/src.zip" ]]; then
        unzip -q "${REPO_DIR}/src.zip" -d "${REPO_DIR}"
    fi
    if [[ ! -d "${SRC_DIR}" ]]; then
        echo "Error: Source folder not found at ${SRC_DIR}"
        exit 1
    fi
    echo "==> Copying bundled patched driver source into temporary build workspace..."
    rm -rf "${BUILD_DIR}"
    cp -r "${SRC_DIR}" "${BUILD_DIR}"
fi

RTL_PID=""
if command -v lsusb >/dev/null 2>&1; then
    DETECTED_PID="$(lsusb | grep -iE '0bda:.*(bluetooth|802\.11|realtek.*bt)' | head -n1 | sed -n 's/.*0bda:\([0-9a-fA-F]\{4\}\).*/\1/p')"
    if [[ -n "${DETECTED_PID}" ]]; then
        RTL_PID="${DETECTED_PID,,}"
    fi
fi

if [[ -z "${RTL_PID}" ]]; then
    echo "Warning: Could not auto-detect Realtek Bluetooth USB Product ID via lsusb."
    command -v lsusb >/dev/null 2>&1 && lsusb || true
    read -rp "Enter 4-hex-digit Realtek USB Product ID [default: b009]: " USER_PID
    USER_PID="${USER_PID#0x}"
    if [[ "${USER_PID}" =~ ^[0-9a-fA-F]{4}$ ]]; then
        RTL_PID="${USER_PID,,}"
    else
        RTL_PID="b009"
    fi
fi

echo "==> Configuring USB autosuspend exception for 0x0bda:0x${RTL_PID}..."
sed -i "s/0xb009/0x${RTL_PID}/g" "${BUILD_DIR}/drivers/bluetooth/btusb.c"

echo "==> Compiling patched Realtek Bluetooth modules for ${KREL}..."
make -C "/usr/lib/modules/${KREL}/build" M="${BUILD_DIR}/drivers/bluetooth" btusb.ko btrtl.ko btmtk.ko btintel.ko btbcm.ko -j"$(nproc)"

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "==> [DRY RUN] Compilation succeeded! Skipping installation to ${UPDATES_DIR}."
    ls -lh "${BUILD_DIR}/drivers/bluetooth/btusb.ko"
    rm -rf "${BUILD_DIR}"
    echo ""
    echo "Dry run complete. No system files were modified."
    exit 0
fi

echo "==> Installing patched modules to ${UPDATES_DIR}..."
sudo mkdir -p "${UPDATES_DIR}"
sudo cp "${BUILD_DIR}/drivers/bluetooth/"{btusb,btrtl,btmtk,btintel,btbcm}.ko "${UPDATES_DIR}/"
sudo depmod -a "${KREL}"

rm -rf "${BUILD_DIR}"
echo ""
echo "Success! Perform one full shutdown (power off completely) and power back on."
echo "To verify later, run: ./install.sh --verify"
echo "To remove later, run: ./install.sh --uninstall"
