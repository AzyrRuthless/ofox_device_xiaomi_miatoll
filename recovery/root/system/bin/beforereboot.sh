#!/system/bin/sh
# Ensure OrangeFox persistent folders keep readable media_rw permissions & contexts.

fix_fox_folders_permissions_contexts() {
    for D in /sdcard/Fox /data/recovery/Fox /persist/Fox; do
        if [ -d "$D" ]; then
            echo "I:Correcting SELinux context and permissions of $D..." >> /tmp/recovery.log
            chown -R media_rw:media_rw "$D" 2>/dev/null || true
            chmod -R 0777 "$D" 2>/dev/null || true
            chcon -R u:object_r:media_rw_data_file:s0 "$D" 2>/dev/null || true
        fi
    done
    sync
}

fix_fox_folders_permissions_contexts
exit 0
