#!/system/bin/sh
# Post-recovery-boot adjustments for dynamic logical partitions and log pruning.

set_read_write_partitions() {
    for part in system system_ext vendor product odm; do
        if [ -b "/dev/block/mapper/$part" ]; then
            echo "I:OrangeFox: setting $part to read/write" >> /tmp/recovery.log
            blockdev --setrw "/dev/block/mapper/$part" 2>/dev/null || true
        fi
    done
}

F=$(getprop "ro.orangefox.fastbootd")
if [ "$F" != "1" ]; then
    if [ -x /system/bin/qcom-time-fix.sh ]; then
        /system/bin/qcom-time-fix.sh || true
    fi
    set_read_write_partitions
    if [ -x /sbin/prune_historic_logs.sh ]; then
        /sbin/prune_historic_logs.sh "7"
    fi
fi

exit 0
