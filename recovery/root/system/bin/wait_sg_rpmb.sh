#!/system/bin/sh
# Bounded wait for UFS RPMB sg nodes before qseecomd's one-shot scan.

i=0
say() {
    echo "wait_sg_rpmb: $1" > /dev/kmsg 2>/dev/null || true
    echo "wait_sg_rpmb: $1" >> /tmp/wait_sg_rpmb.log
}

say "waiting for sg0 sg1 sg2"
while [ "$i" -lt 100 ]; do
    if [ -e /dev/sg0 ] && [ -e /dev/sg1 ] && [ -e /dev/sg2 ]; then
        say "ready after $i tries"
        exit 0
    fi
    sleep 0.2
    i=$((i + 1))
done

say "TIMEOUT, proceeding anyway"
exit 1
