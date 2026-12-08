# OrangeFox Recovery Device Tree for Xiaomi `miatoll` (`fox_16.0`)

Unified OrangeFox Recovery (`fox_16.0`) device tree for Xiaomi Snapdragon 720G (`SM6250` / `SM7125`) devices:
- **Redmi Note 9S / Redmi Note 9 Pro (India) / Redmi Note 10 Lite** (`curtana`)
- **Redmi Note 9 Pro (Global)** (`joyeuse`)
- **Redmi Note 9 Pro Max** (`excalibur`)
- **POCO M2 Pro** (`gram`)

## Sources & Provenance
- **Kernel**: Prebuilt clean `Image.gz`, `dtb.img` (`cust-atoll-ab.dtb`), and `dtbo.img` compiled from `kernel_xiaomi_sm6250` (`vendor/xiaomi/miatoll_defconfig`, no KernelSU / no NoMount). See `prebuilt/KERNEL_INFO.txt`.
- **Device & Vendor Reference**: Derived from [`mi-atoll/device_xiaomi_miatoll`](https://github.com/mi-atoll/device_xiaomi_miatoll) (`17-volt`) and [`mi-atoll/vendor_xiaomi_miatoll`](https://github.com/mi-atoll/vendor_xiaomi_miatoll) (`17`) for partition layout, `ueventd.qcom.rc`, touchscreen/haptic firmware, and QSEE/Keymaster 4.1/Gatekeeper 1.0 decryption blobs.
- **Encryption**: Defaults to FBEv2 `inlinecrypt` (matching `mi-atoll` `17-volt`), with `wrappedkey-fix.sh` auto-switching to `recovery-fbev2-wrap0.fstab` if the installed ROM uses `wrappedkey_v0`.

## Building via GitHub Actions
1. Push this repository to GitHub on branch `fox_16.0`.
2. Open **Actions** -> **Build OrangeFox Recovery (miatoll - fox_16.0)** -> **Run workflow**.
3. Optional secrets for Telegram notifications: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`.

## Building Locally (`fox_16.0`)
```bash
git clone https://gitlab.com/OrangeFox/sync.git
cd sync && ./orangefox_sync.sh --branch 16.0 --path ~/fox_16.0
git clone <this-repo-url> -b fox_16.0 ~/fox_16.0/device/xiaomi/miatoll
git clone --depth=1 -b lineage-24.0 https://github.com/LineageOS/android_vendor_qcom_opensource_vibrator.git ~/fox_16.0/vendor/qcom/opensource/vibrator

cd ~/fox_16.0
export ALLOW_MISSING_DEPENDENCIES=true
export FOX_BUILD_DEVICE=miatoll
export LC_ALL="C.UTF-8"
source build/envsetup.sh
lunch twrp_miatoll-bp2a-eng || lunch twrp_miatoll-eng
mka adbd recoveryimage
```

## Flashing
```bash
fastboot flash recovery OrangeFox-*.img
fastboot reboot recovery
```
Or flash the generated `OrangeFox-*.zip` from an existing custom recovery.
