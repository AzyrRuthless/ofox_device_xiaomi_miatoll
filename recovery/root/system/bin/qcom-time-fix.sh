#!/system/bin/sh
# Fix system clock on Qualcomm SM6250 (PM6150 qcom,qpnp-rtc-write = <0>)
# without clobbering the clock back to 1970 when /data/*/time/ats_* is absent.

RTC_EPOCH_FILE="${RTC_EPOCH_FILE:-/sys/class/rtc/rtc0/since_epoch}"
DATA_ROOT="${DATA_ROOT:-/data}"
PERSIST_ROOT="${PERSIST_ROOT:-/mnt/vendor/persist}"
PERSIST_ALT="${PERSIST_ALT:-/persist}"
FOX_CFG="${FOX_CFG:-/etc/fox.cfg}"
PROP_FILES="${PROP_FILES:-/default.prop /prop.default /system/build.prop}"
LOGF="${LOGF:-/tmp/recovery.log}"
DRY_RUN="${DRY_RUN:-0}"

MIN_VALID_EPOCH=1700000000
MAX_VALID_EPOCH=2140000000

log_msg() {
    printf '%s\n' "$1" >> "$LOGF" 2>/dev/null || true
}

strip_zeros() {
    _sz="$1"
    while [ "${#_sz}" -gt 1 ]; do
        case "$_sz" in
            0*) _sz="${_sz#0}" ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$_sz"
}

is_uint() {
    case "$1" in
        ""|*[!0-9]*) return 1 ;;
    esac
    _u="$(strip_zeros "$1")"
    [ "${#_u}" -le 10 ] || return 1
    if [ "${#_u}" -eq 10 ]; then
        case "$_u" in
            [01]*|20*|21[0-3]*|214[0-6]*|2147[0-3]*|21474[0-7]*|214748[0-2]*|2147483[0-5]*|21474836[0-3]*|214748364[0-7]) ;;
            *) return 1 ;;
        esac
    fi
    return 0
}

is_valid_epoch() {
    is_uint "$1" || return 1
    _ve="$(strip_zeros "$1")"
    [ "$_ve" -ge "$MIN_VALID_EPOCH" ] && [ "$_ve" -le "$MAX_VALID_EPOCH" ]
}

read_ats_seconds() {
    _f="$1"
    [ -f "$_f" ] && [ ! -L "$_f" ] && [ -r "$_f" ] || return 1
    _hex="$(od -An -tx1 -N8 "$_f" 2>/dev/null)" || return 1
    # shellcheck disable=SC2086
    set -- $_hex
    [ "$#" -eq 8 ] || return 1
    for _tok in "$@"; do
        case "$_tok" in
            [0-9a-fA-F][0-9a-fA-F]) ;;
            *) return 1 ;;
        esac
    done
    _b0="$1" _b1="$2" _b2="$3" _b3="$4" _b4="$5" _b5="$6" _b6="$7" _b7="$8"
    [ "$_b7" = "00" ] && [ "$_b6" = "00" ] || return 1
    _b5_val=$((0x$_b5))
    [ "$_b5_val" -le 7 ] || return 1

    # Base-256 long division by 1000 so 32-bit mksh never overflows.
    _rem=0
    _sec=0
    for _tok in "$_b5" "$_b4" "$_b3" "$_b2" "$_b1" "$_b0"; do
        _byte=$((0x$_tok))
        _val=$((_rem * 256 + _byte))
        _q=$((_val / 1000))
        _rem=$((_val % 1000))
        [ "$_sec" -le 8388607 ] || return 1
        _sec=$((_sec * 256 + _q))
    done

    [ "$_sec" -gt 0 ] && [ "$_sec" -le "$MAX_VALID_EPOCH" ] || return 1
    printf '%s\n' "$_sec"
    return 0
}

check_offset_candidate() {
    _off_raw="$1"
    _src="$2"
    is_uint "$_off_raw" || return 1
    _off="$(strip_zeros "$_off_raw")"
    [ "$_off" -gt 0 ] && [ "$_off" -le "$MAX_VALID_EPOCH" ] || return 1
    _max_rtc=$((MAX_VALID_EPOCH - _off))
    [ "$RTC_SEC" -le "$_max_rtc" ] || return 1
    _cand=$((RTC_SEC + _off))
    if is_valid_epoch "$_cand"; then
        TARGET_SEC="$_cand"
        SOURCE="$_src"
        return 0
    fi
    return 1
}

try_ats_dir() {
    _dir="$1"
    [ -d "$_dir" ] || return 1
    if [ -f "$_dir/ats_2" ] && [ ! -L "$_dir/ats_2" ]; then
        if _off="$(read_ats_seconds "$_dir/ats_2")"; then
            if check_offset_candidate "$_off" "$_dir/ats_2"; then
                return 0
            fi
        fi
    fi
    for _af in "$_dir"/ats_*; do
        [ -f "$_af" ] && [ ! -L "$_af" ] || continue
        [ "$_af" = "$_dir/ats_2" ] && continue
        if _off="$(read_ats_seconds "$_af")"; then
            if check_offset_candidate "$_off" "$_af"; then
                return 0
            fi
        fi
    done
    return 1
}

try_timekeep() {
    if [ "$DRY_RUN" != "1" ] && command -v getprop >/dev/null 2>&1; then
        _gp="$(getprop persist.vendor.timeadjust 2>/dev/null | tr -d ' \t\r\n')"
        if check_offset_candidate "$_gp" "prop:persist.vendor.timeadjust"; then
            return 0
        fi
    fi

    _pf="$DATA_ROOT/property/persistent_properties"
    if [ -f "$_pf" ] && [ ! -L "$_pf" ] && [ -r "$_pf" ] && command -v strings >/dev/null 2>&1; then
        _val="$(strings "$_pf" 2>/dev/null | (
            _prev=""
            while IFS= read -r _line; do
                _clean="$(printf '%s' "$_line" | tr -d '\r')"
                if [ "$_prev" = "persist.vendor.timeadjust" ]; then
                    case "$_clean" in
                        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9])
                            printf '%s\n' "$_clean"
                            break
                            ;;
                    esac
                fi
                _prev="$_clean"
            done
        ))"
        if check_offset_candidate "$_val" "$_pf"; then
            return 0
        fi
    fi
    return 1
}

try_drift_file() {
    _df="$1"
    [ -f "$_df" ] && [ ! -L "$_df" ] && [ -r "$_df" ] || return 1
    _raw="$(head -n 1 "$_df" 2>/dev/null | tr -d ' \t\r\n')"
    check_offset_candidate "$_raw" "$_df"
}

read_prop_from_file() {
    _pfile="$1"
    _pkey="$2"
    [ -f "$_pfile" ] && [ -r "$_pfile" ] || return 1
    grep "^${_pkey}=" "$_pfile" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d ' \t\r\n'
}

try_build_date() {
    _val="$(read_prop_from_file "$FOX_CFG" "ro.build.date.utc_fox" || true)"
    if is_valid_epoch "$_val"; then
        TARGET_SEC="$(strip_zeros "$_val")"
        SOURCE="${FOX_CFG}:ro.build.date.utc_fox"
        return 0
    fi

    if [ "$DRY_RUN" != "1" ] && command -v getprop >/dev/null 2>&1; then
        for _pk in ro.bootimage.build.date.utc ro.build.date.utc; do
            _val="$(getprop "$_pk" 2>/dev/null | tr -d ' \t\r\n')"
            if is_valid_epoch "$_val"; then
                TARGET_SEC="$(strip_zeros "$_val")"
                SOURCE="prop:${_pk}"
                return 0
            fi
        done
    fi

    for _pf in $PROP_FILES; do
        for _pk in ro.bootimage.build.date.utc ro.build.date.utc; do
            _val="$(read_prop_from_file "$_pf" "$_pk" || true)"
            if is_valid_epoch "$_val"; then
                TARGET_SEC="$(strip_zeros "$_val")"
                SOURCE="${_pf}:${_pk}"
                return 0
            fi
        done
    done
    return 1
}

within_tolerance() {
    _got="$1"
    _want="$2"
    is_uint "$_got" || return 1
    _g="$(strip_zeros "$_got")"
    _lo=$((_want - 120))
    _hi=$((_want + 120))
    [ "$_g" -ge "$_lo" ] && [ "$_g" -le "$_hi" ]
}

set_epoch() {
    _target="$1"
    _src="$2"
    if [ "$DRY_RUN" = "1" ]; then
        printf 'DRY_RUN target=%s source=%s\n' "$_target" "$_src"
        return 0
    fi

    if [ -x /sbin/gnudate ]; then
        /sbin/gnudate -u -s "@${_target}" >/dev/null 2>&1 || true
    fi
    _after="$(date +%s 2>/dev/null || echo 0)"
    if ! within_tolerance "$_after" "$_target"; then
        date -u "@${_target}" >/dev/null 2>&1 || true
        _after="$(date +%s 2>/dev/null || echo 0)"
    fi
    if ! within_tolerance "$_after" "$_target"; then
        date -u -s "@${_target}" >/dev/null 2>&1 || true
        _after="$(date +%s 2>/dev/null || echo 0)"
    fi
    if ! within_tolerance "$_after" "$_target" && command -v busybox >/dev/null 2>&1; then
        busybox date -u -D %s -s "$_target" >/dev/null 2>&1 || true
        _after="$(date +%s 2>/dev/null || echo 0)"
    fi

    if within_tolerance "$_after" "$_target"; then
        log_msg "I:qcom-time-fix: set time to $(date -u 2>/dev/null) (epoch=${_after}) from ${_src}"
        return 0
    fi
    log_msg "W:qcom-time-fix: failed to set time to epoch=${_target} (got=${_after}) from ${_src}"
    return 1
}

RTC_SEC=0
if [ -r "$RTC_EPOCH_FILE" ]; then
    _rtc_raw="$(head -n 1 "$RTC_EPOCH_FILE" 2>/dev/null | tr -d ' \t\r\n')"
    if is_uint "$_rtc_raw"; then
        RTC_SEC="$(strip_zeros "$_rtc_raw")"
    fi
fi

TARGET_SEC=""
SOURCE=""

# 1. Raw RTC epoch if already valid.
if is_valid_epoch "$RTC_SEC"; then
    set_epoch "$RTC_SEC" "$RTC_EPOCH_FILE"
    exit 0
fi

# 2. Decrypted /data ATS files.
for _d in "$DATA_ROOT/vendor/time" "$DATA_ROOT/system/time" "$DATA_ROOT/time"; do
    if try_ats_dir "$_d"; then
        set_epoch "$TARGET_SEC" "$SOURCE"
        exit 0
    fi
done

# 3. Decrypted LineageOS TimeKeep offset.
if try_timekeep; then
    set_epoch "$TARGET_SEC" "$SOURCE"
    exit 0
fi

# 4. Unencrypted persist ATS files.
for _d in "$PERSIST_ROOT/time" "$PERSIST_ALT/time"; do
    if try_ats_dir "$_d"; then
        set_epoch "$TARGET_SEC" "$SOURCE"
        exit 0
    fi
done

# 5. OrangeFox epoch drift files.
for _df in "$PERSIST_ALT/.fox_epoch_drift.cfg" "$PERSIST_ROOT/.fox_epoch_drift.cfg"; do
    if try_drift_file "$_df"; then
        set_epoch "$TARGET_SEC" "$SOURCE"
        exit 0
    fi
done

# 6. Keep current valid clock; otherwise fall back to recovery build timestamp.
if [ "$DRY_RUN" = "1" ]; then
    NOW_SEC="${FAKE_NOW:-0}"
else
    NOW_SEC="$(date +%s 2>/dev/null || echo 0)"
fi
if is_valid_epoch "$NOW_SEC"; then
    exit 0
fi

if try_build_date; then
    set_epoch "$TARGET_SEC" "$SOURCE"
fi

exit 0
