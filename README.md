# Realtek RTL8723DE (`10ec:d723` / `0bda:b009`) Warm-Reboot Hang & Coexistence Analysis

> **Release & Upstream Status:** The **V6 release** fixes the RTL8723DE Bluetooth warm-reboot failure and has been hardware-tested and verified on five Linux distributions.
>
> <img src="https://cdn.simpleicons.org/omarchy" height="24" valign="middle"/> `Omarchy/Arch (7.3.10)` . <img src="https://cdn.simpleicons.org/debian/D70A53" height="24" valign="middle"/> `Debian 13.8 (6.12.122)` . <img src="https://cdn.simpleicons.org/fedora/51A2DA" height="24" valign="middle"/> `Fedora 45 (7.3.9)` . <img src="https://cdn.simpleicons.org/linuxmint/86BE43" height="24" valign="middle"/> `Mint 22.3 (7.0.0-44)` . <img src="https://cdn.simpleicons.org/zorin/15A6F0" height="24" valign="middle"/> `Zorin OS 18.2 (7.0.0-44)`
>
> **Upstream:** The corresponding `[PATCH bluetooth-next v6]` is currently undergoing maintainer discussion and code review on `linux-bluetooth`. Upstream acceptance and merging are still pending.
>
> **Scope:** V6 modifies the Bluetooth `btusb` shutdown path; the Wi-Fi `rtw88` driver remains stock. Bluetooth/Wi-Fi coexistence throughput improvements are maintained separately in the companion project.

> [!NOTE]
> **Web Documentation**  
> [Interactive Analysis & Benchmarks](https://sudo-wearthering.github.io/linux-rtl8723de-driver-patch/index.html) · [Step-by-Step Manual Patch Guide](https://sudo-wearthering.github.io/linux-rtl8723de-driver-patch/apply_yourself_guide.html)

> [!TIP]
> **Companion Project (`rtw88/coex.c`):** Experiencing slow 2.4 GHz Wi-Fi (~40–500 KB/s) or firmware TX timeouts while playing Bluetooth A2DP audio or scanning for devices? Use the companion `rtw88/coex.c` coexistence patch:  
> [rtw88-8723de-coex-fix](https://github.com/sudo-WearTherinG/rtw88-8723de-coex-fix) · [Web Guide](https://sudo-wearthering.github.io/rtw88-8723de-coex-fix/index.html)

## 1. Hardware & System Overview

The **Realtek RTL8723DE** M.2 combo adapter integrates two distinct host bus interfaces onto a single silicon die sharing an internal power-management unit, coexistence scheduler, and a single (`1x1`) 2.4 GHz antenna:

| Function | Bus Interface | PCI / USB ID | Linux Kernel Driver |
| :--- | :--- | :--- | :--- |
| **Wi-Fi (802.11b/g/n)** | PCIe | `10ec:d723` | `rtw88_8723de` (`rtw88_core rtw88_pci`) |
| **Bluetooth (4.2)** | USB | `0bda:b009` | `btusb` + `btrtl` |

- **Tested Platform:** HP Laptop (`15-da0xxx`), Arch-based Omarchy Linux (`7.2.15-4-omarchy`, `7.3.6-17-omarchy`), Fedora (`7.2.11`), and Debian/Ubuntu (`7.1.3+deb14-amd64`)
- **Firmware Versions:** Wi-Fi `48.0.0` (`H2C version 0`), Bluetooth `rtl8723d_fw.bin` (`0x828a96f1`)

### Hardware Compatibility & Supported Realtek Cards

| Status | Chip Models | Notes |
| :--- | :--- | :--- |
| **Verified** | **RTL8723DE** (`10ec:d723` / `0bda:b009`) | Physically tested and confirmed across all cold and warm reboot states. |
| **Expected (Untested)** | **RTL8821CE**, **RTL8822BE**, **RTL8822CE**, **RTL8814AE** | Shares the same `btusb` shutdown path; `install.sh` auto-detects `0bda:xxxx` via `lsusb`. |
| **Not Applicable** | **RTL8851BE**, **RTL8852AE/BE/CE**, **RTL8922AE**, **RTL8723AE/BE**, **RTL8821AE** | Uses `rtw89`, legacy `rtlwifi`, or standalone USB drivers instead of `rtw88_pci`. |

---

## 2. The Two Distinct Issues on RTL8723DE

### Issue A: Complete Loss of Wi-Fi and Bluetooth After Warm Reboot (Kernel Driver Bug)

When performing a warm reboot (`reboot` / `systemctl reboot`) from a cold boot with internal Bluetooth active, **both** the USB Bluetooth controller and PCIe Wi-Fi adapter fail to initialize on the next boot.

#### Kernel Log Evidence (`dmesg` / `journalctl -k`)

1. **USB Bluetooth fails enumeration first (`-71` / `EPROTO`):**

   ```text
   usb 1-6: new full-speed USB device number 3 using xhci_hcd
   usb 1-6: device descriptor read/64, error -71
   usb 1-6: Device not responding to setup address.
   usb 1-6: device not accepting address 5, error -71
   ```

2. **PCIe Wi-Fi fails MAC power-on immediately afterward (-16 / -EBUSY):**

   ```text
   rtw88_8723de 0000:02:00.0: Firmware version 48.0.0, H2C version 0
   rtw88_8723de 0000:02:00.0: failed to poll offset=0x5 mask=0x1 value=0x0
   rtw88_8723de 0000:02:00.0: mac power on failed
   rtw88_8723de 0000:02:00.0: failed to power on mac
   rtw88_8723de 0000:02:00.0: failed to setup chip efuse info
   rtw88_8723de 0000:02:00.0: probe with driver rtw88_8723de failed with error -16
   ```

   - offset=0x5 (mask=0x1) corresponds to BIT_APFM_ONMAC in REG_APS_FSMCO + 1 (the shared Auto Power-On MAC state machine). Because the shared silicon power domain was not cleanly reset prior to the warm reset, polling for 0x0 times out and returns -EBUSY (-16).

### Issue B: 2.4 GHz Single-Antenna Coexistence Throughput Collapse (Firmware/Hardware Limit)

When streaming A2DP Bluetooth audio over internal Bluetooth (0bda:b009) while connected to 2.4 GHz Wi-Fi (rtw88_8723de):

- Wi-Fi RX bitrates collapse to 1–2 MBit/s (CCK_1M) and dmesg logs:

  ```text
  rtw88_8723de 0000:02:00.0: failed to get tx report from firmware
  ```

- Root cause: The RTL8723DE is a 1x1 single-antenna chip. Time-division multiplexing (TDMA) arbitration between Bluetooth SCO/A2DP slots and 2.4 GHz Wi-Fi frames is executed inside Realtek's closed-source firmware (rtw8723d_fw.bin), starving Wi-Fi RX/TX windows during continuous audio streaming.
- Workaround: Disabling internal Realtek Bluetooth (0bda:b009) and offloading Bluetooth audio to an external USB Bluetooth adapter eliminates single-antenna 2.4 GHz airtime contention completely.

---

## 3. Empirical Reboot State Matrix (Unpatched Kernel 7.2.15)

Controlled testing across cold boots and consecutive warm reboots established the exact trigger condition:

| Initial State Before Reboot | Warm Reboot #1 | Warm Reboot #2 (from broken state) |
| :--- | :--- | :--- |
| Cold boot → BT ON, Wi-Fi ON | FAIL (both vanish) | PASS (both recover) |
| Cold boot → BT ON, Wi-Fi OFF | FAIL (both vanish) | PASS (both recover) |
| Cold boot → BT OFF, Wi-Fi ON | PASS | PASS |
| Cold boot → BT OFF, Wi-Fi OFF | PASS | PASS |

### Key Takeaways from the Matrix

1. Bluetooth's pre-reboot state is the decisive trigger: Whether Wi-Fi is ON or OFF before reboot does not prevent the failure if internal Bluetooth was active.
2. A second warm reboot from a broken state always recovers: Because neither btusb nor rtw88_8723de successfully probed or loaded firmware during the failed boot, the chip sits unconfigured during the subsequent warm reboot and resets cleanly.

---

## 4. Kernel Source Root-Cause Analysis

### 1. Missing .shutdown Handler in drivers/bluetooth/btusb.c

- In drivers/bluetooth/btrtl.c, Realtek defines btrtl_shutdown_realtek(struct hci_dev *hdev), which sends HCI_OP_RESET with the explicit vendor comment:

  ```c
  /* According to the vendor driver, BT must be reset on close to avoid
   * firmware crash.
   */
  ```

- However, btusb_driver (drivers/bluetooth/btusb.c) registers .disconnect = btusb_disconnect, but omits .shutdown.
- During kernel_restart() → device_shutdown(), .disconnect is not called. When userspace (systemd) stops bluetooth.service moments before kernel device shutdown, btusb_close() leaves needs_remote_wakeup = 1 armed on the USB interface (BTUSB_WAKEUP_AUTOSUSPEND) while Realtek firmware remains resident in chip RAM.

### 2. Critical Deadlocks & Edge Cases Discovered During Testing

1. **Never call btusb_disconnect() or usb_reset_device() inside usb_driver.shutdown():**
   - device_shutdown() already holds device_lock(&udev->dev). Calling hci_unregister_dev() (via btusb_disconnect) or usb_reset_device() inside .shutdown() deadlocks on the USB device mutex and triggers a kernel panic during reboot.

2. **Never wake an autosuspended Bluetooth controller if it was never opened during that boot:**
   - Calling usb_autopm_get_interface() unconditionally in btusb_shutdown() when Bluetooth was already toggled OFF in userspace wakes the suspended controller (RPM_ACTIVE), while __hci_cmd_sync() aborts with -ENETDOWN (!HCI_UP)—causing consecutive reboots with Bluetooth OFF to wedge on Reboot #2.
   - Tracking BTUSB_NEEDS_SHUTDOWN_RESET in btusb_open() ensures btusb_shutdown() wakes and resets the controller only when Bluetooth was actually opened during that session, while always clearing needs_remote_wakeup = 0 and stopping active URBs.

---

## 5. Final Verified Kernel Patch (`v6` — `btusb_main.c` / `btusb.c`)

> **Kernel 7.3+ File Split Note:** Linux `7.3` split `drivers/bluetooth/btusb.c` into `drivers/bluetooth/btusb_main.c`. `install.sh` automatically targets `btusb_main.c` on `7.3+` and rewrites the path to `btusb.c` on `<= 7.2`.

```diff
diff --git i/drivers/bluetooth/btusb_main.c w/drivers/bluetooth/btusb_main.c
index c18844e..8c8b0cc 100644
--- i/drivers/bluetooth/btusb_main.c
+++ w/drivers/bluetooth/btusb_main.c
@@ -1018,6 +1018,7 @@ struct btqca_data {
 #define BTUSB_HW_SSR_ACTIVE	17
 #define BTUSB_WAKEUP_BROKEN	18
 #define BTUSB_RESET		19
+#define BTUSB_NEEDS_SHUTDOWN_RESET	20
 
 #define BTUSB_PROTO_LEGACY	0x00
 #define BTUSB_PROTO_H4		0x01
@@ -2157,6 +2158,7 @@ static int btusb_open(struct hci_dev *hdev)
 	}
 
 	data->intf->needs_remote_wakeup = 1;
+	set_bit(BTUSB_NEEDS_SHUTDOWN_RESET, &data->flags);
 
 	if (data->proto == BTUSB_PROTO_LEGACY) {
 		if (test_and_set_bit(BTUSB_INTR_RUNNING, &data->flags))
@@ -4740,8 +4742,14 @@ static int btusb_probe(struct usb_interface *intf,
 		hdev->reset = btusb_rtl_reset;
 		hdev->hw_error = btusb_rtl_hw_error;
 
-		/* Realtek devices need to set remote wakeup on auto-suspend */
-		set_bit(BTUSB_WAKEUP_AUTOSUSPEND, &data->flags);
+		if (le16_to_cpu(data->udev->descriptor.idVendor) == 0x0bda &&
+		    le16_to_cpu(data->udev->descriptor.idProduct) == 0xb009) {
+			usb_disable_autosuspend(data->udev);
+			hci_set_quirk(hdev, HCI_QUIRK_NON_PERSISTENT_SETUP);
+		} else {
+			/* Realtek devices need to set remote wakeup on auto-suspend */
+			set_bit(BTUSB_WAKEUP_AUTOSUSPEND, &data->flags);
+		}
 		set_bit(BTUSB_USE_ALT3_FOR_WBS, &data->flags);
 	}
 
@@ -4829,7 +4837,9 @@ static int btusb_probe(struct usb_interface *intf,
 			data->diag = NULL;
 	}
 
-	if (enable_autosuspend)
+	if (enable_autosuspend &&
+	    !(le16_to_cpu(data->udev->descriptor.idVendor) == 0x0bda &&
+	      le16_to_cpu(data->udev->descriptor.idProduct) == 0xb009))
 		usb_enable_autosuspend(data->udev);
 
 	if (data->proto == BTUSB_PROTO_LEGACY)
@@ -5110,10 +5120,55 @@ static void btusb_coredump(struct device *dev)
 }
 #endif
 
+static void btusb_shutdown(struct usb_interface *intf)
+{
+	struct btusb_data *data = usb_get_intfdata(intf);
+	struct hci_dev *hdev;
+	int err = -1;
+
+	if (!data || intf != data->intf)
+		return;
+
+	if (le16_to_cpu(data->udev->descriptor.idVendor) != 0x0bda ||
+	    le16_to_cpu(data->udev->descriptor.idProduct) != 0xb009)
+		return;
+
+	hdev = data->hdev;
+	data->intf->needs_remote_wakeup = 0;
+
+	if (test_and_clear_bit(BTUSB_NEEDS_SHUTDOWN_RESET, &data->flags) &&
+	    hdev->shutdown) {
+		bool user_chan;
+
+		hci_req_sync_lock(hdev);
+		user_chan = hci_dev_test_and_clear_flag(hdev, HCI_USER_CHANNEL);
+		err = usb_autopm_get_interface(data->intf);
+		if (!err)
+			hdev->shutdown(hdev);
+		if (user_chan)
+			hci_dev_set_flag(hdev, HCI_USER_CHANNEL);
+		hci_req_sync_unlock(hdev);
+	}
+
+	cancel_work_sync(&data->work);
+	cancel_work_sync(&data->waker);
+	clear_bit(BTUSB_ISOC_RUNNING, &data->flags);
+	clear_bit(BTUSB_BULK_RUNNING, &data->flags);
+	clear_bit(BTUSB_INTR_RUNNING, &data->flags);
+	clear_bit(BTUSB_DIAG_RUNNING, &data->flags);
+	btusb_stop_traffic(data);
+	usb_kill_anchored_urbs(&data->tx_anchor);
+	cancel_delayed_work_sync(&data->rx_work);
+
+	if (!err)
+		usb_autopm_put_interface(data->intf);
+}
+
 static struct usb_driver btusb_driver = {
 	.name		= "btusb",
 	.probe		= btusb_probe,
 	.disconnect	= btusb_disconnect,
+	.shutdown	= btusb_shutdown,
 	.suspend	= pm_ptr(btusb_suspend),
 	.resume		= pm_ptr(btusb_resume),
 	.id_table	= btusb_table,
```

### Post-Patch Verification Matrix

- Cold boot → Wi-Fi ON + BT ON → Consecutive Warm Reboots: PASS
- Cold boot → Wi-Fi OFF + BT ON → Consecutive Warm Reboots: PASS
- Cold boot → Wi-Fi ON + BT OFF → Consecutive Warm Reboots: PASS
- Cold boot → Wi-Fi OFF + BT OFF → Consecutive Warm Reboots: PASS

> [!NOTE]
> **Resolved in `V6` (`btusb_probe()` Autosuspend Fix):** Skipping `usb_enable_autosuspend(data->udev)` at the end of `btusb_probe()` (so probe does not re-enable runtime autosuspend after `usb_disable_autosuspend()`) eliminated the warm-reboot compound toggle lockup as well. Both standalone and rapid Wi-Fi/Bluetooth toggles, S3/`s2idle` suspend/resume, and consecutive warm reboots pass cleanly.

## 6. Installation & Rollback

### Prerequisites

See REQUIREMENTS.txt to install matching kernel headers and build tools (base-devel and linux-headers / linux-omarchy-headers).

### Install

```bash
chmod +x install.sh
./install.sh             # show available modes
./install.sh --dry-run   # optional: test USB ID detection & build without installing
./install.sh --install   # compile and install patched kernel modules
./install.sh --verify    # verify the patched module is active and list updates/
```

After installation completes, perform one full shutdown (power off completely) and power back on so the patched modules load cleanly.

### Verify Active Override

Run `./install.sh --verify` (or `modinfo btusb | grep -E "filename|srcversion"`) to confirm `btusb.ko` resolves to `/lib/modules/$(uname -r)/updates/` and matches the running kernel `srcversion`.

### Rollback to Stock Kernel Modules

```bash
./install.sh --uninstall
```

> **Update (`0x0bda:0xb009` Autosuspend Quirk):** Also disables USB runtime autosuspend (`usb_disable_autosuspend(data->udev)`) for `0x0bda:0xb009` in `btusb.c` so toggling Bluetooth off mid-session does not wedge the shared power rail across warm reboots.

---

## 7. Patch Version History

| Version | Scope | Summary | Status |
| :--- | :--- | :--- | :--- |
| **V6** | `btusb_main.c` / `btusb.c` | Scoped `btusb_shutdown()` strictly to `0x0bda:0xb009`, skipped `usb_enable_autosuspend()` at the end of `btusb_probe()`, dropped `btusb_disconnect()` autosuspend re-enable and unlocked `do_remote_wakeup` write, serialized `hdev->shutdown()` with `hci_req_sync_lock()` + `HCI_USER_CHANNEL` handling, and canceled `work`/`waker`/`rx_work` on shutdown. Adds multi-distro `install.sh` support for Omarchy/Arch, Fedora (`dracut`), and Debian/Ubuntu (`update-initramfs`). | **Current** |
| **V3** | `btusb.c` only | Added `HCI_QUIRK_NON_PERSISTENT_SETUP` + per-device `usb_disable_autosuspend(data->udev)` + `btusb_shutdown()`; reverted `rtw88` back to stock. | Superseded |
| **V2** | `btusb.c` + `rtw88` | Added `rtw_enter_ips()` in `rtw_pci_shutdown()` and `usb_disable_autosuspend()`. Fixed warm reboots, but broke runtime `BT OFF -> ON` and dual `Wi-Fi + BT OFF` toggles. | Superseded |
| **V1** | `btusb.c` + `rtw88` | Initial prototype using module-global `enable_autosuspend = false` and manual `rtw88` shutdown flags. | Superseded |
