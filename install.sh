#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE}")" && pwd)"
SRC_DIR="${REPO_DIR}/src"
KREL="$(uname -r)"
UPDATES_DIR="/usr/lib/modules/${KREL}/updates"
BUILD_DIR="/tmp/rtw8723de-fix-build"
DRY_RUN=0

show_usage() {
    printf '%s\n' \
        "Usage: ./install.sh <mode>" \
        "" \
        "Available modes:" \
        "  --install     Detect Realtek USB ID, compile, and install patched kernel modules" \
        "  --dry-run     Detect Realtek USB ID and test compilation without installing" \
        "  --uninstall   Remove patched modules from ${UPDATES_DIR} and restore stock drivers" \
        "  --help        Show this help message"
}

case "${1:-}" in
    --install|-i)
        ;;
    --dry-run)
        DRY_RUN=1
        echo "==> Running in --dry-run mode (no files will be installed to ${UPDATES_DIR})."
        ;;
    --uninstall)
        echo "Removing patched modules from ${UPDATES_DIR}..."
        for mod in btusb btrtl btmtk btintel btbcm rtw88_core rtw88_pci; do sudo rm -f "${UPDATES_DIR}/${mod}.ko"; done
        sudo depmod -a
        echo "Done. Stock kernel modules restored."
        exit 0
        ;;
    --help|-h|"")
        show_usage
        exit 0
        ;;
    *)
        echo "Error: Unknown mode '${1}'"
        echo ""
        show_usage
        exit 1
        ;;
esac

KSERIES="$(echo "${KREL}" | cut -d'.' -f1,2)"
if [[ "${KSERIES}" != "7.2" && "${KSERIES}" != "7.3" ]]; then
    echo "Warning: Bundled src/ is based on Linux 7.2.15, but you are running ${KREL}."
    echo "If compilation fails, apply rtw8723de-btusb-shutdown.patch to your kernel source instead."
    read -rp "Continue anyway? [y/N]: " ans
    [[ "${ans,,}" == "y" ]] || exit 1
fi

if [[ ! -d "${SRC_DIR}" && -f "${REPO_DIR}/src.zip" ]]; then
    unzip -q "${REPO_DIR}/src.zip" -d "${REPO_DIR}"
fi

if [[ ! -d "${SRC_DIR}" ]]; then
    echo "Error: Source folder not found at ${SRC_DIR}"
    exit 1
fi

if [[ ! -d "/usr/lib/modules/${KREL}/build" ]]; then
    echo "Error: Kernel headers for ${KREL} not found."
    echo "See REQUIREMENTS.txt for the install command for your distro."
    exit 1
fi

echo "==> Copying patched driver source into temporary build workspace..."
rm -rf "${BUILD_DIR}"
cp -r "${SRC_DIR}" "${BUILD_DIR}"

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

echo "==> Compiling Bluetooth and rtw88 PCI kernel modules for ${KREL}..."
make -C "/usr/lib/modules/${KREL}/build" M="${BUILD_DIR}/drivers/bluetooth" modules
make -C "/usr/lib/modules/${KREL}/build" M="${BUILD_DIR}/drivers/net/wireless/realtek/rtw88" modules

if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "==> [DRY RUN] Compilation succeeded! Skipping installation to ${UPDATES_DIR}."
    ls -lh "${BUILD_DIR}/drivers/bluetooth/btusb.ko" "${BUILD_DIR}/drivers/net/wireless/realtek/rtw88/"{rtw88_core,rtw88_pci}.ko
    rm -rf "${BUILD_DIR}"
    echo ""
    echo "Dry run complete. No system files were modified."
    exit 0
fi

echo "==> Installing patched modules to ${UPDATES_DIR}..."
sudo mkdir -p "${UPDATES_DIR}"
sudo cp "${BUILD_DIR}/drivers/bluetooth/"{btusb,btrtl,btmtk,btintel,btbcm}.ko "${UPDATES_DIR}/"
sudo cp "${BUILD_DIR}/drivers/net/wireless/realtek/rtw88/"{rtw88_core,rtw88_pci}.ko "${UPDATES_DIR}/"
sudo depmod -a

rm -rf "${BUILD_DIR}"
echo ""
echo "Success! Perform one full shutdown (power off completely) and power back on."
echo "To remove later, run: ./install.sh --uninstall"
