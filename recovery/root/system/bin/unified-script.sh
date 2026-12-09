#!/system/bin/sh
# Automatically set variant-specific device properties for unified miatoll.

set_props() {
    local brand="$1"
    local model="$2"
    local device="$3"
    resetprop "ro.product.brand" "$brand"
    resetprop "ro.product.model" "$model"
    resetprop "ro.product.name" "$device"
    resetprop "ro.build.product" "$device"
    resetprop "ro.product.device" "$device"
    resetprop "ro.vendor.product.device" "$device"
    if [ -w /config/usb_gadget/g1/strings/0x409/product ]; then
        echo "$model" > /config/usb_gadget/g1/strings/0x409/product
    fi
}

project=$(getprop ro.boot.hwname)
hwc=$(getprop ro.boot.hwc)

case "$project" in
    "curtana")
        if [ "$hwc" = "India" ]; then
            set_props "Redmi" "Redmi Note 9 Pro | Redmi Note 10 Lite" "curtana"
        else
            set_props "Redmi" "Redmi Note 9S" "curtana"
        fi
        ;;
    "joyeuse")
        set_props "Redmi" "Redmi Note 9 Pro" "joyeuse"
        ;;
    "excalibur")
        set_props "Redmi" "Redmi Note 9 Pro Max" "excalibur"
        ;;
    "gram")
        set_props "POCO" "POCO M2 Pro" "gram"
        ;;
    *)
        set_props "Redmi" "Redmi Note 9S" "curtana"
        ;;
esac

exit 0
