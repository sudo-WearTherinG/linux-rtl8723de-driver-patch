#!/usr/bin/env bash
export PATH="${PATH}:/sbin:/usr/sbin"
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE}")" && pwd)"
SRC_DIR="${REPO_DIR}/src"
PATCH_FILE="${REPO_DIR}/rtw8723de-btusb-shutdown.patch"
KREL="$(uname -r)"
DRY_RUN=0
MODE=""

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_GREEN=$'\033[0;32m'
    C_YELLOW=$'\033[0;33m'
    C_RED=$'\033[0;31m'
    C_RESET=$'\033[0m'
else
    C_GREEN="" C_YELLOW="" C_RED="" C_RESET=""
fi

show_usage() {
    printf '%s\n' \
        "Usage: ./install.sh <mode> [--kernel <kver>]" \
        "" \
        "Available modes:" \
        "  --install     Detect Realtek USB ID, compile, and install patched kernel modules" \
        "  --dry-run     Detect Realtek USB ID and test compilation without installing" \
        "  --uninstall   Remove patched modules from /lib/modules/<kver>/updates and restore stock drivers" \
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

UPDATES_DIR="/lib/modules/${KREL}/updates"
BUILD_DIR="/tmp/rtw8723de-fix-build"
KVER="$(echo "${KREL}" | sed -E 's/[-+].*//; s/\.0$//')"

case "${MODE}" in
    uninstall)
        echo "Removing patched modules from ${UPDATES_DIR}..."
        for mod in btusb btrtl btmtk btintel btbcm; do sudo rm -f "${UPDATES_DIR}/${mod}.ko"; done
        sudo depmod -a "${KREL}"
if command -v update-initramfs >/dev/null 2>&1; then
    echo "==> Updating initramfs for ${KREL}..."
    sudo update-initramfs -u -k "${KREL}"
elif command -v dracut >/dev/null 2>&1 && [[ ! -f /etc/arch-release ]]; then
    echo "==> Updating initramfs via dracut for ${KREL}..."
    sudo dracut --force --kver "${KREL}"
fi
        echo "Done. Stock kernel modules restored for ${KREL}."
        exit 0
        ;;
    verify)
        echo "==> Checking btusb v6 status for kernel ${KREL}..."
        ACTIVE_MOD="$(modinfo -k "${KREL}" -n btusb 2>/dev/null || echo 'not found')"
        if [[ -f "${UPDATES_DIR}/btusb.ko" ]]; then
            DISK_VER="$(modinfo -F srcversion "${UPDATES_DIR}/btusb.ko" 2>/dev/null || echo 'unknown')"
            LIVE_VER="$(cat /sys/module/btusb/srcversion 2>/dev/null || echo 'not loaded')"
            if [[ "${DISK_VER}" == "${LIVE_VER}" && "${KREL}" == "$(uname -r)" ]]; then
                printf '%b\n' "${C_GREEN}[OK] v6 installed and active${C_RESET}"
            else
                printf '%b\n' "${C_YELLOW}[WARN] v6 installed on disk (full shutdown + power-on needed)${C_RESET}"
            fi
            echo "Active module path  : ${ACTIVE_MOD}"
            echo "Installed srcversion: ${DISK_VER}"
            echo "Loaded srcversion   : ${LIVE_VER}"
        else
            printf '%b\n' "${C_RED}[ERR] v3 not installed (using stock kernel driver)${C_RESET}"
            echo "Active module path  : ${ACTIVE_MOD}"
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

if [[ ! -d "/lib/modules/${KREL}/build" ]]; then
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
    if git clone --depth 1 --branch "v${KVER}" --filter=blob:none --no-checkout "https://${KHOST}/${KREPO}" "${BUILD_DIR}" 2>/dev/null && \
       git -C "${BUILD_DIR}" sparse-checkout set --no-cone /drivers/bluetooth/ && \
       git -C "${BUILD_DIR}" checkout && \
       [[ -f "${BUILD_DIR}/drivers/bluetooth/btusb_main.c" || -f "${BUILD_DIR}/drivers/bluetooth/btusb.c" ]]; then
        APPLY_PATCH="${BUILD_DIR}/adapted.patch"
        if [[ -f "${BUILD_DIR}/drivers/bluetooth/btusb_main.c" ]]; then
            PATCH_TARGET="drivers/bluetooth/btusb_main.c"
            sed 's|drivers/bluetooth/btusb\.c|drivers/bluetooth/btusb_main.c|g' "${PATCH_FILE}" > "${APPLY_PATCH}"
        else
            PATCH_TARGET="drivers/bluetooth/btusb.c (adapted from btusb_main.c)"
            sed 's|drivers/bluetooth/btusb_main\.c|drivers/bluetooth/btusb.c|g' "${PATCH_FILE}" > "${APPLY_PATCH}"
        fi
        printf '%b\n' "${C_GREEN}==> Applying rtw8723de-btusb-shutdown.patch to Linux v${KVER} (${PATCH_TARGET})...${C_RESET}"
        if ! patch -d "${BUILD_DIR}" -p1 --fuzz=3 --batch -i "${APPLY_PATCH}" >/dev/null 2>&1; then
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
PID_SOURCE=""
for dev in /sys/bus/usb/devices/*; do
    [[ -r "${dev}/idVendor" && -r "${dev}/idProduct" ]] || continue
    vid="$(<"${dev}/idVendor")"
    pid="$(<"${dev}/idProduct")"
    dclass="$([[ -r "${dev}/bDeviceClass" ]] && cat "${dev}/bDeviceClass" || true)"
    if [[ "${vid,,}" == "0bda" ]]; then
        is_bt=0
        [[ "${dclass,,}" == "e0" ]] && is_bt=1
        if [[ "${is_bt}" -eq 0 ]]; then
            for intf in "${dev}":*; do
                [[ -r "${intf}/bInterfaceClass" ]] || continue
                iclass="$(<"${intf}/bInterfaceClass")"
                if [[ "${iclass,,}" == "e0" ]]; then
                    is_bt=1
                    break
                fi
            done
        fi
        if [[ "${is_bt}" -eq 1 ]]; then
            RTL_PID="${pid,,}"
            PID_SOURCE="sysfs"
            break
        fi
    fi
done

if [[ -z "${RTL_PID}" ]] && command -v lsusb >/dev/null 2>&1; then
    DETECTED_PID="$(lsusb | grep -iE '0bda:.*(bluetooth|802\.11|realtek.*bt)' | head -n1 | sed -n 's/.*0bda:\([0-9a-fA-F]\{4\}\).*/\1/p')"
    if [[ -n "${DETECTED_PID}" ]]; then
        RTL_PID="${DETECTED_PID,,}"
        PID_SOURCE="lsusb"
    fi
fi

if [[ -z "${RTL_PID}" ]]; then
    echo "Warning: Could not auto-detect Realtek Bluetooth USB Product ID via lsusb."
    command -v lsusb >/dev/null 2>&1 && lsusb || true
    read -rp "Enter 4-hex-digit Realtek USB Product ID [default: b009]: " USER_PID
    USER_PID="${USER_PID#0x}"
    if [[ "${USER_PID}" =~ ^[0-9a-fA-F]{4}$ ]]; then
        RTL_PID="${USER_PID,,}"
        PID_SOURCE="prompt"
    else
        RTL_PID="b009"
        PID_SOURCE="default"
    fi
fi

printf '%b\n' "${C_GREEN}==> Configuring USB autosuspend exception for 0x0bda:0x${RTL_PID} (via ${PID_SOURCE})...${C_RESET}"
BTUSB_SRC="${BUILD_DIR}/drivers/bluetooth/btusb.c"
[[ -f "${BUILD_DIR}/drivers/bluetooth/btusb_main.c" ]] && BTUSB_SRC="${BUILD_DIR}/drivers/bluetooth/btusb_main.c"
sed -i "s/0xb009/0x${RTL_PID}/g" "${BTUSB_SRC}"
if ! grep -rq "hci_set_quirk" "/lib/modules/${KREL}/build/include/net/bluetooth/" 2>/dev/null; then
    sed -i "s/hci_set_quirk(hdev, \(HCI_QUIRK_[A-Z0-9_]*\))/set_bit(\1, \&hdev->quirks)/g" "${BTUSB_SRC}"
fi

echo "==> Compiling patched Realtek Bluetooth modules for ${KREL}..."
make -C "/lib/modules/${KREL}/build" M="${BUILD_DIR}/drivers/bluetooth" btusb.ko btrtl.ko btmtk.ko btintel.ko btbcm.ko -j"$(nproc)"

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
if command -v update-initramfs >/dev/null 2>&1; then
    echo "==> Updating initramfs for ${KREL}..."
    sudo update-initramfs -u -k "${KREL}"
elif command -v dracut >/dev/null 2>&1 && [[ ! -f /etc/arch-release ]]; then
    echo "==> Updating initramfs via dracut for ${KREL}..."
    sudo dracut --force --kver "${KREL}"
fi

rm -rf "${BUILD_DIR}"
echo ""
if [[ -t 1 ]]; then
    printf '\033[1;31m[Recommended] Shut down your laptop completely, wait 5 seconds, and power it back on\n'
    printf '              so the RTL8723DE hardware clears any stale stock firmware/PTA state.\033[0m\n'
else
    echo "[Recommended] Shut down your laptop completely, wait 5 seconds, and power it back on"
    echo "              so the RTL8723DE hardware clears any stale stock firmware/PTA state."
fi
echo ""
echo "To verify later, run: ./install.sh --verify"
echo "To remove later, run: ./install.sh --uninstall"
