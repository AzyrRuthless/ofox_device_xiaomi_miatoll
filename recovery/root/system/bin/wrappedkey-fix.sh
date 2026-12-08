#!/system/bin/sh
# Auto-detect wrappedkey_v0 in the installed ROM's vendor fstab and switch
# /system/etc/recovery.fstab if needed. Default stays non-wrappedkey inlinecrypt
# to match mi-atoll (17-volt).

LOGF="/tmp/recovery.log"
VENDOR_MNT="/tmp/vendor_check"
VENDOR_BLK=""

if [ -b /dev/block/mapper/vendor ]; then
    VENDOR_BLK="/dev/block/mapper/vendor"
elif [ -b /dev/block/bootdevice/by-name/vendor ]; then
    VENDOR_BLK="/dev/block/bootdevice/by-name/vendor"
else
    echo "I:OrangeFox: wrappedkey-fix: vendor block device not mapped yet; keeping default inlinecrypt fstab" >> "$LOGF"
    exit 0
fi

mkdir -p "$VENDOR_MNT"
if ! mount -o ro "$VENDOR_BLK" "$VENDOR_MNT" 2>/dev/null; then
    rmdir "$VENDOR_MNT" 2>/dev/null || true
    echo "I:OrangeFox: wrappedkey-fix: could not mount $VENDOR_BLK read-only; keeping default inlinecrypt fstab" >> "$LOGF"
    exit 0
fi

FOUND_WRAP0=0
for fstab in "$VENDOR_MNT/etc/fstab.qcom" "$VENDOR_MNT/etc/fstab.default"; do
    if [ -f "$fstab" ] && grep -E '/userdata[[:space:]]' "$fstab" | grep -q 'wrappedkey_v0'; then
        FOUND_WRAP0=1
        break
    fi
done

umount "$VENDOR_MNT" 2>/dev/null || true
rmdir "$VENDOR_MNT" 2>/dev/null || true

if [ "$FOUND_WRAP0" = "1" ] && [ -f /system/etc/recovery-fbev2-wrap0.fstab ]; then
    cp /system/etc/recovery-fbev2-wrap0.fstab /system/etc/recovery.fstab
    echo "I:OrangeFox: wrappedkey-fix: detected wrappedkey_v0 in ROM vendor fstab; applied wrap0 fstab" >> "$LOGF"
else
    echo "I:OrangeFox: wrappedkey-fix: using default non-wrappedkey inlinecrypt fstab" >> "$LOGF"
fi

exit 0
