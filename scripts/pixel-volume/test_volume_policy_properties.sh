#!/bin/sh
# Property tests for the pure functions in volume_policy.sh.
#
# Seeded and deterministic (no network, no clock). Invariants:
#   - clamp is idempotent and pins integers to the legal range
#   - minute-of-day normalization is a residue in [0, 1439]
#   - a dip is one circular arc whose length is the clamped duration
#   - target percent is the dip level or the starting level, then capped by max
#   - stream index is monotone in percent, floored, and never above the stream max
#   - the legacy default schedule is 100% from 07:00 inclusive to 22:00 exclusive
#   - the Magisk copy of this file matches the copy these tests source
#     (the device enforcer runs magisk/kidvid_lock/volume_policy.sh)
set -eu

HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
. "$HERE/volume_policy.sh"

fail=0
INITIAL_SEED=20261212
SEED=$INITIAL_SEED
RANDOM_POLICIES=32
FULL_SCANS=0

assert_eq() {
    local got=$1 want=$2 msg=$3
    if [ "$got" != "$want" ]; then
        echo "FAIL: $msg (got=$got want=$want)" >&2
        fail=$((fail + 1))
        if [ "$fail" -ge 25 ]; then
            echo "FAILED: too many volume policy property failures" >&2
            exit 1
        fi
    fi
}

note_awk_failure() {
    fail=$((fail + 1))
    if [ "$fail" -ge 25 ]; then
        echo "FAILED: too many volume policy property failures" >&2
        exit 1
    fi
}

next_u31() {
    SEED=$(( (1103515245 * SEED + 12345) & 2147483647 ))
}

# Sets RAND_VAL in the current shell. Callers must not wrap this in $(...);
# a command substitution would run next_u31 in a subshell and freeze SEED.
rand_between() {
    local lo=$1 hi=$2 span
    next_u31
    span=$((hi - lo + 1))
    RAND_VAL=$((lo + SEED % span))
}

spec_clamp_pct() {
    local v=$1
    if [ "$v" -lt 0 ]; then v=0; fi
    if [ "$v" -gt 100 ]; then v=100; fi
    printf '%s\n' "$v"
}

spec_clamp_duration() {
    local v=$1
    if [ "$v" -lt 0 ]; then v=0; fi
    if [ "$v" -gt 1440 ]; then v=1440; fi
    printf '%s\n' "$v"
}

spec_norm() {
    local v=$1
    v=$((v % 1440))
    if [ "$v" -lt 0 ]; then v=$((v + 1440)); fi
    printf '%s\n' "$v"
}

spec_in_dip() {
    local minute=$1 normalized elapsed
    if [ "$KIDVID_PREF_DIP_ENABLED" != 1 ] || [ "$KIDVID_PREF_DIP_DURATION" -le 0 ]; then
        printf '0\n'
        return
    fi
    if [ "$KIDVID_PREF_DIP_DURATION" -ge 1440 ]; then
        printf '1\n'
        return
    fi
    normalized=$((minute % 1440))
    if [ "$normalized" -lt 0 ]; then normalized=$((normalized + 1440)); fi
    elapsed=$(( (normalized - KIDVID_PREF_DIP_START + 1440) % 1440 ))
    if [ "$elapsed" -lt "$KIDVID_PREF_DIP_DURATION" ]; then
        printf '1\n'
    else
        printf '0\n'
    fi
}

write_prefs() {
    local path=$1 start=$2 maxp=$3 enabled=$4 dip_start=$5 dip_dur=$6 dip_pct=$7
    cat > "$path" <<EOF
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
    <int name="vol_starting_pct" value="${start}" />
    <int name="vol_max_pct" value="${maxp}" />
    <boolean name="vol_dip_enabled" value="${enabled}" />
    <int name="vol_dip_start_min" value="${dip_start}" />
    <int name="vol_dip_duration_min" value="${dip_dur}" />
    <int name="vol_dip_pct" value="${dip_pct}" />
</map>
EOF
}

# One result per integer, written in-process (no command-substitution fork).
dump_series() {
    local outfile=$1 lo=$2 hi=$3
    local n
    exec 3>"$outfile"
    n=$lo
    while [ "$n" -le "$hi" ]; do
        case $DUMP_KIND in
            norm) kidvid_norm_minute "$n" >&3 ;;
            pct) kidvid_clamp_pct "$n" >&3 ;;
            dur) kidvid_clamp_duration "$n" >&3 ;;
            dip) kidvid_is_in_dip "$n" >&3 ;;
            target) kidvid_target_percent "$n" >&3 ;;
            index25) kidvid_target_index "$n" 25 >&3 ;;
            desired) kidvid_desired_index "$n" "$DUMP_STREAM" >&3 ;;
        esac
        n=$((n + 1))
    done
    exec 3>&-
}

check_clamp_dump() {
    local label=$1 lo=$2 hi=$3 range_max=$4 file=$5
    if ! awk -v label="$label" -v lo="$lo" -v hi="$hi" -v range_max="$range_max" '
        {
            n = lo + NR - 1
            got = $1 + 0
            if (n < 0) expect = 0
            else if (n > range_max) expect = range_max
            else expect = n
            if (got != expect) {
                printf "FAIL: %s clamp at %d (got=%d want=%d)\n", label, n, got, expect > "/dev/stderr"
                bad++
                if (bad >= 20) exit 1
            }
        }
        END {
            if (NR != hi - lo + 1) {
                printf "FAIL: %s clamp dump length %d\n", label, NR > "/dev/stderr"
                exit 1
            }
            if (bad) exit 1
        }
    ' "$file"; then
        note_awk_failure
    fi
}

check_norm_dump() {
    local lo=$1 hi=$2 file=$3
    if ! awk -v lo="$lo" -v hi="$hi" '
        {
            n = lo + NR - 1
            got = $1 + 0
            val[n] = got
            if (got < 0 || got >= 1440) {
                printf "FAIL: norm_minute range at %d (got=%d)\n", n, got > "/dev/stderr"
                bad++
            } else if ((n - got) % 1440 != 0) {
                printf "FAIL: norm_minute congruent at %d (got=%d)\n", n, got > "/dev/stderr"
                bad++
            }
            if (bad >= 20) exit 1
        }
        END {
            if (NR != hi - lo + 1) {
                printf "FAIL: norm dump length %d\n", NR > "/dev/stderr"
                exit 1
            }
            for (n = lo; n <= hi; n++) {
                got = val[n]
                if (val[got] != got) {
                    printf "FAIL: norm_minute idempotent at %d\n", n > "/dev/stderr"
                    bad++
                }
                if (n + 1440 <= hi && val[n + 1440] != got) {
                    printf "FAIL: norm_minute +1440 at %d\n", n > "/dev/stderr"
                    bad++
                }
                if (n - 1440 >= lo && val[n - 1440] != got) {
                    printf "FAIL: norm_minute -1440 at %d\n", n > "/dev/stderr"
                    bad++
                }
                if (bad >= 20) exit 1
            }
            if (bad) exit 1
        }
    ' "$file"; then
        note_awk_failure
    fi
}

# Full day: dip arc, percent cap, and (for the legacy schedule) clock bounds.
full_scan() {
    local label=$1 legacy=${2:-}
    FULL_SCANS=$((FULL_SCANS + 1))
    DUMP_KIND=dip
    dump_series "$TMP/dip" 0 1439
    DUMP_KIND=target
    dump_series "$TMP/percent" 0 1439
    if ! awk -v label="$label" \
        -v enabled="$KIDVID_PREF_DIP_ENABLED" \
        -v duration="$KIDVID_PREF_DIP_DURATION" \
        -v start="$KIDVID_PREF_DIP_START" \
        -v dip="$KIDVID_PREF_DIP_PCT" \
        -v starting="$KIDVID_PREF_STARTING" \
        -v maxp="$KIDVID_PREF_MAX" '
        function spec_in(minute, normalized, elapsed) {
            if (enabled != 1 || duration <= 0) return 0
            if (duration >= 1440) return 1
            normalized = minute % 1440
            if (normalized < 0) normalized += 1440
            elapsed = (normalized - start + 1440) % 1440
            return (elapsed < duration) ? 1 : 0
        }
        FNR == NR {
            flag[FNR] = $1 + 0
            next
        }
        {
            minute = FNR - 1
            got_flag = flag[FNR]
            percent = $1 + 0
            want_flag = spec_in(minute)
            if (got_flag != want_flag) {
                printf "FAIL: %s minute %d dip (got=%d want=%d)\n", label, minute, got_flag, want_flag > "/dev/stderr"
                bad++
            }
            raw = (got_flag == 1) ? dip : starting
            if (raw > maxp) raw = maxp
            if (percent != raw) {
                printf "FAIL: %s minute %d percent (got=%d want=%d)\n", label, minute, percent, raw > "/dev/stderr"
                bad++
            }
            if (percent < 0 || percent > 100 || percent > maxp) {
                printf "FAIL: %s minute %d percent out of range (%d)\n", label, minute, percent > "/dev/stderr"
                bad++
            }
            if (bad >= 20) exit 1
        }
        END {
            if (FNR != 1440) {
                printf "FAIL: %s expected 1440 minutes, got %d\n", label, FNR > "/dev/stderr"
                exit 1
            }
            prev = flag[1440]
            transitions = 0
            count = 0
            for (i = 1; i <= 1440; i++) {
                if (flag[i] != prev) transitions++
                prev = flag[i]
                if (flag[i] == 1) count++
            }
            if (enabled != 1 || duration <= 0) expect = 0
            else if (duration >= 1440) expect = 1440
            else expect = duration
            if (count != expect) {
                printf "FAIL: %s dip minute count (got=%d want=%d)\n", label, count, expect > "/dev/stderr"
                bad++
            }
            if (transitions != 0 && transitions != 2) {
                printf "FAIL: %s dip window transitions %d (want 0 or 2)\n", label, transitions > "/dev/stderr"
                bad++
            }
            if (bad) exit 1
        }
    ' "$TMP/dip" "$TMP/percent"; then
        note_awk_failure
    fi

    if [ "$legacy" = legacy ]; then
        if ! awk '
            {
                minute = NR - 1
                percent = $1 + 0
                if (minute >= 420 && minute < 1320) expect = 100
                else expect = 50
                if (percent != expect) {
                    printf "FAIL: default clock percent at %d (got=%d want=%d)\n", minute, percent, expect > "/dev/stderr"
                    bad++
                    if (bad >= 20) exit 1
                }
            }
            END { if (bad) exit 1 }
        ' "$TMP/percent"; then
            note_awk_failure
        fi
        DUMP_KIND=index25
        dump_series "$TMP/index" 0 1439
        if ! awk '
            {
                minute = NR - 1
                idx = $1 + 0
                if (minute >= 420 && minute < 1320) expect = 25
                else expect = 12
                if (idx != expect) {
                    printf "FAIL: default clock index at %d (got=%d want=%d)\n", minute, idx, expect > "/dev/stderr"
                    bad++
                    if (bad >= 20) exit 1
                }
            }
            END { if (bad) exit 1 }
        ' "$TMP/index"; then
            note_awk_failure
        fi
    fi
    far_minutes "$label"
}

# Window edges plus the legacy day/night boundaries. Catches off-by-ones
# without rescanning all 1440 minutes.
spot_check() {
    local label=$1
    local minute start_m last_inside first_outside before
    start_m=$KIDVID_PREF_DIP_START
    last_inside=$(( (start_m + KIDVID_PREF_DIP_DURATION + 1439) % 1440 ))
    first_outside=$(( (start_m + KIDVID_PREF_DIP_DURATION) % 1440 ))
    before=$(( (start_m + 1439) % 1440 ))
    for minute in 0 419 420 1319 1320 1439 "$start_m" "$before" "$last_inside" "$first_outside"; do
        flag=$(kidvid_is_in_dip "$minute")
        percent=$(kidvid_target_percent "$minute")
        assert_eq "$flag" "$(spec_in_dip "$minute")" "$label minute $minute dip membership"
        if [ "$flag" = 1 ]; then
            raw=$KIDVID_PREF_DIP_PCT
        else
            raw=$KIDVID_PREF_STARTING
        fi
        if [ "$raw" -gt "$KIDVID_PREF_MAX" ]; then
            raw=$KIDVID_PREF_MAX
        fi
        assert_eq "$percent" "$raw" "$label minute $minute target percent"
        assert_eq "$(kidvid_target_index "$minute" 25)" "$(kidvid_desired_index "$percent" 25)" \
            "$label minute $minute index composition"
        assert_eq "$(kidvid_is_in_dip $((minute + 1440)))" "$flag" "$label minute $minute +1440"
    done
    far_minutes "$label"
}

far_minutes() {
    local label=$1 sample=0 far normed far0="" far1="" far2=""
    while [ "$sample" -lt 3 ]; do
        rand_between -20000 20000
        far=$RAND_VAL
        case $sample in
            0) far0=$far ;;
            1) far1=$far ;;
            2) far2=$far ;;
        esac
        normed=$(spec_norm "$far")
        assert_eq "$(kidvid_target_percent "$far")" "$(kidvid_target_percent "$normed")" \
            "$label far minute $far matches normalized"
        assert_eq "$(kidvid_is_in_dip "$far")" "$(kidvid_is_in_dip "$normed")" \
            "$label far dip $far matches normalized"
        sample=$((sample + 1))
    done
    if [ "$far0" = "$far1" ] && [ "$far1" = "$far2" ]; then
        echo "FAIL: $label far minutes did not vary (seed frozen at $far0)" >&2
        fail=$((fail + 1))
    fi
}

check_index_grid() {
    local maxp=$1 stream=$2
    if ! awk -v maxp="$maxp" -v stream="$stream" '
        {
            pct = NR - 1
            idx = $1 + 0
            if (idx < prev) {
                printf "FAIL: index not monotone pct=%d stream=%d max=%d (got=%d prev=%d)\n", pct, stream, maxp, idx, prev > "/dev/stderr"
                bad++
            }
            prev = idx
            capped = pct
            if (capped > maxp) capped = maxp
            if (stream <= 0) {
                if (idx != 0) {
                    printf "FAIL: nonpositive stream pct=%d\n", pct > "/dev/stderr"
                    bad++
                }
                next
            }
            product = capped * stream
            cap = int(maxp * stream / 100)
            if (cap > stream) cap = stream
            if (cap < 0) cap = 0
            if (idx < 0 || idx > stream || idx > cap || idx * 100 > product) {
                printf "FAIL: index bounds/floor pct=%d stream=%d max=%d idx=%d\n", pct, stream, maxp, idx > "/dev/stderr"
                bad++
            } else if (idx < cap && (idx + 1) * 100 <= product) {
                printf "FAIL: index below floor pct=%d stream=%d max=%d idx=%d\n", pct, stream, maxp, idx > "/dev/stderr"
                bad++
            }
            if (bad >= 20) exit 1
        }
        END {
            if (NR != 101) {
                printf "FAIL: index grid length %d\n", NR > "/dev/stderr"
                exit 1
            }
            if (bad) exit 1
        }
    ' "$TMP/desired"; then
        note_awk_failure
    fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/kidvid-vol-prop.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

MAGISK=$HERE/../../magisk/kidvid_lock/volume_policy.sh
if [ ! -f "$MAGISK" ]; then
    echo "FAIL: missing $MAGISK" >&2
    fail=$((fail + 1))
elif ! cmp -s "$HERE/volume_policy.sh" "$MAGISK"; then
    echo "FAIL: magisk/kidvid_lock/volume_policy.sh drifted from scripts/pixel-volume/volume_policy.sh" >&2
    fail=$((fail + 1))
fi

DUMP_KIND=pct
dump_series "$TMP/clamp-pct" -1000 1100
check_clamp_dump "percent" -1000 1100 100 "$TMP/clamp-pct"

DUMP_KIND=dur
dump_series "$TMP/clamp-dur" -100 1600
check_clamp_dump "duration" -100 1600 1440 "$TMP/clamp-dur"

DUMP_KIND=norm
dump_series "$TMP/norm" -2880 4319
check_norm_dump -2880 4319 "$TMP/norm"

assert_eq "$(kidvid_clamp_pct "")" 0 "empty percent clamps to 0"
assert_eq "$(kidvid_clamp_duration "")" 0 "empty duration clamps to 0"
assert_eq "$(kidvid_norm_minute "")" 0 "empty minute normalizes to 0"

# Hand-checked floor anchors. 50% of Pixel max 25 is 12, not 13.
kidvid_policy_reset_defaults
assert_eq "$(kidvid_desired_index 0 25)" 0 "0% of 25"
assert_eq "$(kidvid_desired_index 1 25)" 0 "1% of 25"
assert_eq "$(kidvid_desired_index 4 25)" 1 "4% of 25"
assert_eq "$(kidvid_desired_index 50 25)" 12 "50% of 25"
assert_eq "$(kidvid_desired_index 99 25)" 24 "99% of 25"
assert_eq "$(kidvid_desired_index 100 25)" 25 "100% of 25"
assert_eq "$(kidvid_desired_index 150 25)" 25 "percent above 100 clamps before indexing"
assert_eq "$(kidvid_desired_index -10 25)" 0 "negative percent indexes 0"
assert_eq "$(kidvid_desired_index 50 15)" 7 "50% of 15"
assert_eq "$(kidvid_desired_index 100 1)" 1 "100% of 1"
assert_eq "$(kidvid_desired_index 50 1)" 0 "50% of 1"
assert_eq "$(kidvid_desired_index 100 0)" 0 "stream max 0"
assert_eq "$(kidvid_desired_index 100 -3)" 0 "negative stream max"
assert_eq "$(kidvid_desired_index 100 abc)" 0 "non-numeric stream max"
assert_eq "$(kidvid_desired_index)" 0 "omitted percent is 0"
assert_eq "$(kidvid_desired_index 100)" 25 "omitted stream max defaults to 25"
assert_eq "$(kidvid_desired_index 50 "")" 12 "empty stream max defaults to 25"
assert_eq "$(kidvid_target_index)" 12 "omitted minute is midnight night index 12"
KIDVID_PREF_MAX=40
assert_eq "$(kidvid_desired_index 100 25)" 10 "max 40 caps 100% of 25 at floor(0.4*25)"
assert_eq "$(kidvid_desired_index 10 25)" 2 "10% of 25 under max 40"
assert_eq "$(kidvid_desired_index 80 25)" 10 "80% still capped by max 40"

for maxp in 0 50 100; do
    for stream in 1 6 15 25 100; do
        kidvid_policy_reset_defaults
        KIDVID_PREF_MAX=$maxp
        DUMP_KIND=desired
        DUMP_STREAM=$stream
        dump_series "$TMP/desired" 0 100
        check_index_grid "$maxp" "$stream"
    done
done

kidvid_policy_reset_defaults
full_scan "defaults" legacy

write_prefs "$TMP/bounds.xml" -5 140 true 1500 2000 180
kidvid_load_policy "$TMP/bounds.xml"
assert_eq "$KIDVID_PREFS_LOADED" 1 "bounds prefs loaded"
assert_eq "$KIDVID_PREF_STARTING" 0 "starting clamped"
assert_eq "$KIDVID_PREF_MAX" 100 "max clamped"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 1 "true enables dip"
assert_eq "$KIDVID_PREF_DIP_START" "$(spec_norm 1500)" "dip start normalized"
assert_eq "$KIDVID_PREF_DIP_DURATION" 1440 "duration clamped to a full day"
assert_eq "$KIDVID_PREF_DIP_PCT" 100 "dip percent clamped"
full_scan "bounds xml"

write_prefs "$TMP/off.xml" 70 90 false 100 -8 15
kidvid_load_policy "$TMP/off.xml"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 0 "false disables dip"
assert_eq "$KIDVID_PREF_DIP_DURATION" 0 "negative duration clamps to 0"
full_scan "dip disabled"

write_prefs "$TMP/true-upper.xml" 80 80 TRUE 0 90 10
kidvid_load_policy "$TMP/true-upper.xml"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 1 "TRUE enables dip"
full_scan "TRUE"

write_prefs "$TMP/capped.xml" 90 40 true 1320 540 80
kidvid_load_policy "$TMP/capped.xml"
assert_eq "$KIDVID_PREF_MAX" 40 "cap max stored"
assert_eq "$(kidvid_target_percent $((12 * 60)))" 40 "day level capped by max"
assert_eq "$(kidvid_target_percent $((23 * 60)))" 40 "dip level capped by max"
full_scan "max binds both levels"

cat > "$TMP/bool-one.xml" <<'EOF'
<map>
    <boolean name="vol_dip_enabled" value="1" />
    <int name="vol_dip_pct" value="20" />
    <int name="vol_dip_duration_min" value="1" />
    <int name="vol_dip_start_min" value="1439" />
</map>
EOF
kidvid_load_policy "$TMP/bool-one.xml"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 1 "boolean 1 enables dip"
assert_eq "$KIDVID_PREF_STARTING" 100 "missing starting stays default"
assert_eq "$KIDVID_PREF_DIP_DURATION" 1 "one-minute dip"
assert_eq "$KIDVID_PREF_DIP_START" 1439 "dip starts at 23:59"
full_scan "one-minute wrap"

cat > "$TMP/bool-zero.xml" <<'EOF'
<map>
    <boolean name="vol_dip_enabled" value="0" />
    <int name="vol_starting_pct" value="60" />
</map>
EOF
kidvid_load_policy "$TMP/bool-zero.xml"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 0 "boolean 0 disables dip"
spot_check "boolean 0"

cat > "$TMP/bool-false-word.xml" <<'EOF'
<map>
    <boolean name="vol_dip_enabled" value="FALSE" />
    <int name="vol_dip_pct" value="5" />
</map>
EOF
kidvid_load_policy "$TMP/bool-false-word.xml"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 0 "FALSE disables dip"
spot_check "FALSE"

cat > "$TMP/invalid.xml" <<'EOF'
<map>
    <int name="vol_starting_pct" value="12abc" />
    <int name="vol_max_pct" value="80" />
    <boolean name="vol_dip_enabled" value="yes" />
    <int name="vol_dip_start_min" value="nope" />
    <int name="vol_dip_duration_min" value="10min" />
    <int name="vol_dip_pct" value="+" />
</map>
EOF
kidvid_load_policy "$TMP/invalid.xml"
assert_eq "$KIDVID_PREFS_LOADED" 1 "invalid tokens still mark prefs loaded"
assert_eq "$KIDVID_PREF_STARTING" 100 "non-decimal starting falls back"
assert_eq "$KIDVID_PREF_MAX" 80 "valid max kept beside invalid keys"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 1 "unrecognized boolean falls back to enabled"
assert_eq "$KIDVID_PREF_DIP_START" 1320 "non-decimal start falls back"
assert_eq "$KIDVID_PREF_DIP_DURATION" 540 "non-decimal duration falls back"
assert_eq "$KIDVID_PREF_DIP_PCT" 50 "non-decimal dip percent falls back"
spot_check "invalid tokens"

cat > "$TMP/first-wins.xml" <<'EOF'
<map>
    <int name="vol_starting_pct" value="15" />
    <int name="vol_starting_pct" value="95" />
    <int name="vol_max_pct" value="100" />
</map>
EOF
kidvid_load_policy "$TMP/first-wins.xml"
assert_eq "$KIDVID_PREF_STARTING" 15 "first starting value wins"
spot_check "first wins"

cat > "$TMP/partial.xml" <<'EOF'
<map>
    <int name="vol_dip_pct" value="33" />
</map>
EOF
kidvid_load_policy "$TMP/partial.xml"
assert_eq "$KIDVID_PREFS_LOADED" 1 "partial prefs loaded"
assert_eq "$KIDVID_PREF_DIP_PCT" 33 "partial dip percent"
assert_eq "$KIDVID_PREF_STARTING" 100 "partial starting default"
assert_eq "$KIDVID_PREF_MAX" 100 "partial max default"
assert_eq "$KIDVID_PREF_DIP_ENABLED" 1 "partial dip enabled default"
assert_eq "$KIDVID_PREF_DIP_START" 1320 "partial dip start default"
assert_eq "$KIDVID_PREF_DIP_DURATION" 540 "partial dip duration default"
spot_check "partial"

kidvid_load_policy "$TMP/does-not-exist.xml"
assert_eq "$KIDVID_PREFS_LOADED" 0 "missing file is not loaded"
assert_eq "$KIDVID_PREF_STARTING" 100 "missing file keeps default starting"
spot_check "missing file"

: > "$TMP/empty.xml"
kidvid_load_policy "$TMP/empty.xml"
assert_eq "$KIDVID_PREFS_LOADED" 0 "empty file is not loaded"
spot_check "empty file"

printf 'not xml at all\n' > "$TMP/garbage.xml"
kidvid_load_policy "$TMP/garbage.xml"
assert_eq "$KIDVID_PREFS_LOADED" 0 "garbage file is not loaded"
spot_check "garbage file"

kidvid_load_policy - <<'EOF'
<map>
    <int name="vol_starting_pct" value="45" />
    <int name="vol_max_pct" value="60" />
    <boolean name="vol_dip_enabled" value="true" />
    <int name="vol_dip_start_min" value="60" />
    <int name="vol_dip_duration_min" value="120" />
    <int name="vol_dip_pct" value="15" />
</map>
EOF
assert_eq "$KIDVID_PREFS_LOADED" 1 "stdin prefs loaded"
assert_eq "$KIDVID_PREF_STARTING" 45 "stdin starting"
assert_eq "$KIDVID_PREF_MAX" 60 "stdin max"
full_scan "stdin"

kidvid_load_policy '<map><int name="vol_dip_pct" value="33" /></map>'
assert_eq "$KIDVID_PREFS_LOADED" 1 "inline snippet loaded"
assert_eq "$KIDVID_PREF_DIP_PCT" 33 "inline dip percent"
spot_check "inline snippet"

kidvid_load_policy 'not a pref'
assert_eq "$KIDVID_PREFS_LOADED" 0 "plain argument is not prefs"
spot_check "plain argument"

i=0
distinct_starts=0
last_start=""
while [ "$i" -lt "$RANDOM_POLICIES" ]; do
    rand_between -80 180
    start=$RAND_VAL
    rand_between -20 150
    maxp=$RAND_VAL
    rand_between -3000 3000
    dip_start=$RAND_VAL
    rand_between -20 1600
    dip_dur=$RAND_VAL
    rand_between -30 140
    dip_pct=$RAND_VAL
    rand_between 0 1
    if [ "$RAND_VAL" -eq 1 ]; then
        enabled=true
        expect_enabled=1
    else
        enabled=false
        expect_enabled=0
    fi
    if [ "$i" -eq 0 ] || [ "$start" != "$last_start" ]; then
        distinct_starts=$((distinct_starts + 1))
        last_start=$start
    fi
    write_prefs "$TMP/rand-$i.xml" "$start" "$maxp" "$enabled" "$dip_start" "$dip_dur" "$dip_pct"
    kidvid_load_policy "$TMP/rand-$i.xml"
    assert_eq "$KIDVID_PREFS_LOADED" 1 "random $i loaded"
    assert_eq "$KIDVID_PREF_STARTING" "$(spec_clamp_pct "$start")" "random $i starting"
    assert_eq "$KIDVID_PREF_MAX" "$(spec_clamp_pct "$maxp")" "random $i max"
    assert_eq "$KIDVID_PREF_DIP_ENABLED" "$expect_enabled" "random $i enabled"
    assert_eq "$KIDVID_PREF_DIP_START" "$(spec_norm "$dip_start")" "random $i start"
    assert_eq "$KIDVID_PREF_DIP_DURATION" "$(spec_clamp_duration "$dip_dur")" "random $i duration"
    assert_eq "$KIDVID_PREF_DIP_PCT" "$(spec_clamp_pct "$dip_pct")" "random $i dip percent"
    if [ $((i % 4)) -eq 0 ]; then
        full_scan "random $i"
    else
        spot_check "random $i"
    fi
    i=$((i + 1))
done
if [ "$distinct_starts" -lt 8 ]; then
    echo "FAIL: random policies reused one starting percent ($distinct_starts distinct runs)" >&2
    fail=$((fail + 1))
fi

if [ "$fail" -eq 0 ]; then
    echo "OK: volume_policy.sh property tests passed (seed=$INITIAL_SEED, random policies=$RANDOM_POLICIES, full-day scans=$FULL_SCANS)"
    exit 0
fi
echo "FAILED: $fail volume policy property assertion(s)" >&2
exit 1
