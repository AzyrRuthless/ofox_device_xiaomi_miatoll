#!/system/bin/sh
# Wait for UFS RPMB sg nodes before exec'ing qseecomd in the same PID.

/system/bin/wait_sg_rpmb.sh
exec /vendor/bin/qseecomd
