#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# uptime: differential tests against procps-ng 4.0.4 uptime (docs/compatibility/uptime.md).
# Both programs run in a bubblewrap sandbox where /proc/uptime, /proc/loadavg and
# the login sessions are fixtures, so every uptime and load can be tried; the
# clock is the real one and is masked where it is printed.
UTIL="uptime"
REF_PATTERN="procps"
. "$(dirname "$0")/testlib.sh"

if ! bwrap --ro-bind / / true 2>/dev/null; then
    skip_test "uptime: bubblewrap is needed for the /proc fixtures"
    print_summary
    exit 0
fi
FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT
mkdir "$FIX/none" "$FIX/two"
printf 'CLASS=user\nSTATE=active\nUSER=ann\nSEAT=seat0\nLEADER=7\nREALTIME=1000000500\n' > "$FIX/two/2"
printf 'CLASS=user\nSTATE=online\nUSER=bob\nTTY=pts/9\nLEADER=8\nREALTIME=1000000600\n' > "$FIX/two/4"
printf 'CLASS=manager\nUSER=ann\nLEADER=9\n' > "$FIX/two/5"
printf 'CLASS=greeter\nSTATE=active\nUSER=gdm\nLEADER=11\n' > "$FIX/two/7"

# fixture UPTIME_SECONDS "LOADS" SESSIONS_DIR: sets what both programs see
fixture() {
    echo "$1 1.00" > "$FIX/uptime"
    echo "$2 1/1 1" > "$FIX/loadavg"
    SANDBOX="bwrap --ro-bind / / --dev /dev --proc /proc --ro-bind $FIX/uptime /proc/uptime --ro-bind $FIX/loadavg /proc/loadavg --tmpfs /run --dir /run/systemd/system --bind $FIX/$3 /run/systemd/sessions"
}
# a sandbox that cannot start would make both programs print nothing and agree
sandbox_works() {
    fixture 1.00 "0.00 0.00 0.00" none
    $SANDBOX true 2>/dev/null
}
mask() { sed 's/^ [0-9][0-9]:[0-9][0-9]:[0-9][0-9] / HH:MM:SS /'; }

# the standard line and -p, clock masked, for one fixture
same() { # description, uptime, loads, sessions, args...
    description="$1"; fixture "$2" "$3" "$4"; shift 4
    g="$(LC_ALL=C gnu "$@" 2>&1 < /dev/null | mask; echo "rc=$?")"
    o="$(LC_ALL=C ours "$@" 2>&1 < /dev/null | mask; echo "rc=$?")"
    if [ "$g" = "$o" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     GNU : $g"; echo "     OURS: $o"; fi
}
# -s: now less the uptime; a second boundary between the two runs is retried
since() { # description, uptime, TZ
    description="$1"; fixture "$2" "0.00 0.00 0.00" none
    for try in 1 2 3; do
        g="$(TZ="$3" gnu -s)"; o="$(TZ="$3" ours -s)"
        [ "$g" = "$o" ] && break
    done
    if [ "$g" = "$o" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description: GNU $g, ours $o"; fi
}
# the standard error of ours, first line
head1() { # description, expected first line, args...
    description="$1"; want="$2"; shift 2
    got="$(ours "$@" 2>&1 >/dev/null </dev/null | head -n 1)"
    if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     WANT: $want"; echo "     GOT : $got"; fi
}

sandbox_works || { FAIL=$((FAIL + 1)); echo "FAIL the bubblewrap fixtures cannot start here"; print_summary; exit 1; }

printf "\n[ The standard line ]\n"
for s in 0.00 0.99 59.99 60.00 61.00 3599.50 3600.00 3660.00 7322.00 43200.00 86399.99 86400.00 86460.00 90000.00 172800.00 604800.00 700000.00 31536000.00 99999999.00; do
    same "up $s s, no users"   "$s" "0.05 0.10 0.15" none
    same "up $s s, two users"  "$s" "0.05 0.10 0.15" two
done
for l in "0.00 0.00 0.00" "1.00 2.00 3.00" "12.34 56.78 90.12" "100.00 100.01 99.99" "1234567.89 0.01 0.02"; do
    same "load $l" 100.00 "$l" two
done

printf "\n[ -s, --since ]\n"
for s in 0.00 0.99 59.99 3599.50 86399.99 700000.00 31536000.00; do
    since "-s after $s s (UTC)" "$s" UTC
done
since "-s in New York" 90000.00 America/New_York
since "-s in Kolkata"  90000.00 Asia/Kolkata
since "-s with a POSIX rule" 90000.00 "EST5EDT,M3.2.0,M11.1.0"
same "--since"  3000.00 "0.00 0.00 0.00" none --since
same "--sin"    3000.00 "0.00 0.00 0.00" none --sin
fixture 3000.00 "0.00 0.00 0.00" none
for a in -sp -ps "--pretty --since" "--since --pretty"; do
    for try in 1 2 3; do g="$(gnu $a)"; o="$(ours $a)"; plain="$(ours -s)"; [ "$g" = "$o" ] && [ "$o" = "$plain" ] && break; done
    if [ "$g" = "$o" ] && [ "$o" = "$plain" ]; then PASS=$((PASS + 1)); echo "PASS $a: since wins over pretty"
    else FAIL=$((FAIL + 1)); echo "FAIL $a: GNU $g, ours $o, -s $plain"; fi
done

printf "\n[ -p, --pretty: where procps 4.0.4 is right ]\n"
for s in 0.00 0.99 59.99 61.00 119.99 120.00 3599.00 86399.00 172799.00 604799.00 700000.00; do
    same "-p after $s s" "$s" "0.00 0.00 0.00" none -p
done
same "--pretty"  3599.00 "0.00 0.00 0.00" none --pretty
same "--pre"     3599.00 "0.00 0.00 0.00" none --pre
same "-pp"       3599.00 "0.00 0.00 0.00" none -pp

printf "\n[ -p: where procps 4.0.4 is wrong (ours says what it meant) ]\n"
PROCPS_VERSION="$(/usr/bin/uptime -V 2>&1 | head -n 1)"
differs() { # uptime, procps text, our text
    if [ "$PROCPS_VERSION" != "uptime from procps-ng 4.0.4" ]; then skip_test "-p after $1 s: the recorded output is procps-ng 4.0.4's ($PROCPS_VERSION here)"; return; fi
    fixture "$1" "0.00 0.00 0.00" none
    g="$(gnu -p)"; o="$(ours -p)"
    if [ "$g" = "$2" ] && [ "$o" = "$3" ]; then PASS=$((PASS + 1)); echo "PASS -p after $1 s: procps '$g', ours '$o'"
    else FAIL=$((FAIL + 1)); echo "FAIL -p after $1 s: procps '$g' (recorded '$2'), ours '$o' (want '$3')"; fi
}
differs 60.00     "up "                          "up 1 minute"
differs 3600.00   "up 60 minutes"                "up 1 hour"
differs 3601.00   "up 1 hour, 0 minutes"         "up 1 hour"
differs 3660.00   "up 1 hour"                    "up 1 hour, 1 minute"
differs 7260.00   "up 2 hours"                   "up 2 hours, 1 minute"
differs 86400.00  "up 24 hours, 0 minutes"       "up 1 day"
differs 86460.00  "up 1 day"                     "up 1 day, 1 minute"
differs 90000.00  "up 1 day, 60 minutes"         "up 1 day, 1 hour"
differs 90060.00  "up 1 day, 1 hour"             "up 1 day, 1 hour, 1 minute"
differs 604800.00 "up 7 days, 0 minutes"         "up 1 week"
differs 1209600.00 "up 2 weeks, 0 minutes"        "up 2 weeks"
differs 1296000.00 "up 2 weeks, 24 hours, 0 minutes" "up 2 weeks, 1 day"

printf "\n[ Users ]\n"
same "two users, one session of class manager and one greeter" 100.00 "0.00 0.00 0.00" two
same "no users"        100.00 "0.00 0.00 0.00" none

printf "\n[ Usage, help and version ]\n"
for a in -x --bogus foo "-p foo" "-- -p" --pretty=x --since=1; do
    description="usage error: $a"
    fixture 100.00 "0.00 0.00 0.00" none
    gnu $a >"$TMPDIR_CMP.go" 2>/dev/null </dev/null; gx=$?
    ours $a >"$TMPDIR_CMP.oo" 2>/dev/null </dev/null; ox=$?
    if [ $gx = $ox ] && cmp -s "$TMPDIR_CMP.go" "$TMPDIR_CMP.oo"; then PASS=$((PASS + 1)); echo "PASS $description (stdout empty, status $ox)"
    else FAIL=$((FAIL + 1)); echo "FAIL $description (GNU $gx, ours $ox)"; fi
done
same "-- ends options"  100.00 "0.00 0.00 0.00" none --
head1 "-x"          "uptime: invalid option -- 'x'" -x
head1 "--bogus"     "uptime: unrecognized option '--bogus'" --bogus
head1 "an operand"  "uptime: extra operand 'foo'" foo
head1 "--json with -p" "uptime: --json cannot be combined with -p or -s" --json -p
for o in -h --help; do
    got="$(ours $o 2>&1; echo "rc=$?")"
    case "$got" in "
Usage:
 uptime [options]
"*"rc=0") PASS=$((PASS + 1)); echo "PASS $o" ;; *) FAIL=$((FAIL + 1)); echo "FAIL $o: $got" ;; esac
done
v="$(ours -V)"; case "$v" in "uptime (util-unix) "*) PASS=$((PASS + 1)); echo "PASS -V names this program" ;; *) FAIL=$((FAIL + 1)); echo "FAIL -V: $v" ;; esac

printf "\n[ Output that cannot be written ]\n"
fixture 100.00 "0.00 0.00 0.00" none
run_full "standard line, full disk"
run_full "-p, full disk" -p
run_full "-s, full disk" -s

printf "\n[ --json (not in procps) ]\n"
fixture 3661.50 "1.00 2.50 0.12" two
j="$(ours --json | sed 's/"time":[0-9]*/"time":T/; s/"since":[0-9]*/"since":S/')"
want='{"time":T,"since":S,"up":3661.50,"users":2,"load":[1.00,2.50,0.12]}'
if [ "$j" = "$want" ]; then PASS=$((PASS + 1)); echo "PASS --json"; else FAIL=$((FAIL + 1)); echo "FAIL --json: $j"; fi
if command -v python3 >/dev/null; then
    ours --json | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["time"] - d["since"] in (3661, 3662), d
assert d["users"] == 2 and d["load"] == [1.0, 2.5, 0.12], d
' && { PASS=$((PASS + 1)); echo "PASS --json parses, since = time - up"; } || { FAIL=$((FAIL + 1)); echo "FAIL --json parse"; }
fi
print_summary
