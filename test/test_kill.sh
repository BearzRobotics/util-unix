#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# kill: differential tests against procps-ng 4.0.4 kill (docs/compatibility/kill.md).
# Every signal goes to a child of this script or to a process ID above pid_max,
# which no process can have; nothing here can signal anything else.
UTIL="kill"
REF_PATTERN="procps"
. "$(dirname "$0")/testlib.sh"

NOPID=$(( $(cat /proc/sys/kernel/pid_max) + 7 ))
sleep 300 & CHILD=$!
trap 'kill -9 $CHILD 2>/dev/null' EXIT
OPERANDS="stdout, stderr and status"

# stdout and exit status only: the usage errors differ in wording (documented)
run_out() {
    description="$1"; shift
    LC_ALL=C gnu "$@" < /dev/null > "$TMPDIR_CMP.go" 2> /dev/null; gx=$?
    ours "$@" < /dev/null > "$TMPDIR_CMP.oo" 2> /dev/null; ox=$?
    if cmp -s "$TMPDIR_CMP.go" "$TMPDIR_CMP.oo" && [ "$gx" = "$ox" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description (GNU rc=$gx, ours rc=$ox)"; diff "$TMPDIR_CMP.go" "$TMPDIR_CMP.oo" | head -4; fi
}
# our standard error, exactly (command name without its directory)
run_err() { # description, expected stderr, args...
    description="$1"; want="$2"; shift 2
    got="$(ours "$@" 2>&1 >/dev/null </dev/null)"
    if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     WANT: $want"; echo "     GOT : $got"; fi
}
run_head() { # description, lines, expected first lines of stderr, args...
    description="$1"; n="$2"; want="$3"; shift 3
    got="$(ours "$@" 2>&1 >/dev/null </dev/null | head -n "$n")"
    if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     WANT: $want"; echo "     GOT : $got"; fi
}
run_ours() { # description, expected stdout, expected status, args...
    description="$1"; want="$2"; wantrc="$3"; shift 3
    got="$(ours "$@" 2>/dev/null </dev/null)"; rc=$?
    if [ "$got" = "$want" ] && [ "$rc" = "$wantrc" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     WANT ($wantrc): $want"; echo "     GOT  ($rc): $got"; fi
}

printf "\n[ Listing: -l, -L ]\n"
run_cmp "-l"                     -l
run_cmp "--list"                 --list
run_cmp "-L"                     -L
run_cmp "--table"                --table
run_cmp "-L with an operand"     -L 9
run_cmp "-Lx"                    -Lx
for s in 1 2 9 15 17 19 29 31 007; do run_cmp "-l $s" -l $s; run_cmp "--list=$s" --list=$s; done
run_cmp "--list 9"               --list 9
for s in HUP hup SIGHUP KILL sigkill TERM SYS POLL STKFLT; do run_cmp "-l $s" -l $s; done
run_cmp "-lKILL"                 -lKILL
run_cmp "--li=9"                 --li=9
run_cmp "-l after -s"            -s 9 -l
run_cmp "-l -"                   -l -
run_cmp "-l -9 lists all"        -l -9
run_cmp "-l -V lists all"        -l -V
run_cmp "-hl"                    -hl
for s in 0 32 64 15x FOO IOT IO CLD +9 '' =9; do run_cmp "-l $s: unknown, status 0" -l "$s"; done

printf "\n[ Sending: the signal is chosen as procps chooses it ]\n"
for s in -0 -s0 "-s 0" "-s TERM" -TERM -SIGTERM -term -15 --signal=TERM "--signal TERM" "--sig TERM" -sTERM "-s 255" "-s 65" -65 -64 -IOT -CLD -IO -STKFLT -sigkill -USR1 "-s usr1" -KILL -kill; do
    run_cmp "kill $s (no such process)" $s $NOPID
done
for s in -0 "-s 0" "-q 7 -s 0" "--queue=7 -0" "-q 7 -0"; do run_cmp "kill $s CHILD" $s $CHILD; done
run_cmp "two pids, one missing"  -0 $CHILD $NOPID $CHILD
run_cmp "-- ends options"        -0 -- $CHILD
run_cmp "-0 after the pid"       $CHILD -0
run_cmp "+PID"                   -0 +$CHILD
run_cmp "-- negative group"      -0 -- -$NOPID
run_cmp "-s 255 on a real process" -s 255 $CHILD
run_cmp "-q 5: sigqueue to nobody" -q 5 -s TERM $NOPID
run_cmp "-q5"                    -q5 $NOPID
run_cmp "pid above INT_MAX"      -0 2147483648

printf "\n[ Arguments that do not parse ]\n"
run_cmp "abc"                    abc
run_cmp "pid then abc: stops"    $NOPID abc
run_cmp "abc then pid: stops"    abc $NOPID
run_cmp "0x10"                   0x10
run_cmp "-9x"                    -9x 1
run_cmp "1.0"                    -0 1.0
run_cmp "1e3"                    -0 1e3
run_cmp "empty pid"              -0 ''
run_cmp "huge pid"               -0 99999999999999999999
run_cmp "-q x"                   -q x 1
run_cmp "-qTERM"                 -qTERM 1

printf "\n[ Help, version and usage errors: output and status ]\n"
run_cmp "-h"                     -h
run_cmp "--help"                 --help
run_out "no arguments"
run_out "-x"                     -x
run_out "-n 9 1"                 -n 9 1
run_out "--bogus"                --bogus
run_out "-t"                     -t
run_out "-S 9 1"                 -S 9 1
run_out "-s without value"       -s
run_out "-q without value"       -q
run_out "--signal without value" --signal
run_out "--table=1"              --table=1
run_out "-UNUSED"                -UNUSED 1
run_out "only a signal"          -0

printf "\n[ Delivery: the child dies as the signal says ]\n"
for s in TERM HUP KILL USR1 9 15; do
    for prog in gnu ours; do
        sh -c 'sleep 60 & echo $!; wait $!; echo "status $?" >&2' > "$TMPDIR_CMP.pid" 2> "$TMPDIR_CMP.st" &
        while [ ! -s "$TMPDIR_CMP.pid" ]; do sleep 0.05; done
        pid=$(cat "$TMPDIR_CMP.pid")
        $prog -s $s $pid
        wait $! 2>/dev/null
        eval "st_$prog=\$(cat $TMPDIR_CMP.st)"
        : > "$TMPDIR_CMP.pid"
    done
    if [ "$st_gnu" = "$st_ours" ]; then PASS=$((PASS + 1)); echo "PASS delivery of $s ($st_ours)"
    else FAIL=$((FAIL + 1)); echo "FAIL delivery of $s: GNU $st_gnu, ours $st_ours"; fi
done

printf "\n[ Extensions and deliberate differences (docs/compatibility/kill.md) ]\n"
run_ours "-l converts every operand"        "KILL
TERM
1" 0 -l 9 15 HUP
run_ours "-l 128+N is the signal of a killed process" "KILL" 0 -l 137
run_ours "-l 129"                           "HUP" 0 -l 129
run_ours "-l 160 is unknown"                "" 0 -l 160
run_err "-l FOO says so"                    "kill: unknown signal name FOO" -l FOO
run_err "-s FOO is refused"                 "kill: unknown signal name 'FOO'" -s FOO $CHILD
run_err "-sig is -s ig"                     "kill: unknown signal name 'ig'" -sig $CHILD
run_err "-RTMAX names a signal"             "kill: ($NOPID): No such process" -RTMAX $NOPID
run_err "-RTMIN+3"                          "kill: ($NOPID): No such process" -RTMIN+3 $NOPID
run_err "-s RTMAX+1 is refused"             "kill: unknown signal name 'RTMAX+1'" -s RTMAX+1 $CHILD
run_head "no process ID after a signal"    2 "$(printf '\nUsage:')" -0 -9
run_head "no arguments: usage only"        2 "$(printf '\nUsage:')"
run_head "invalid option"                  1 "kill: invalid option -- 'x'" -x 1
run_head "option without value"            1 "kill: option requires an argument -- 's'" -s
run_head "unrecognised long option"        1 "kill: unrecognized option '--bogus'" --bogus
run_err "missing process"                   "kill: ($NOPID): No such process" -0 $NOPID
run_err "unparsable"                        "kill: failed to parse argument: 'x1'" x1
run_err "out of range"                      "kill: failed to parse argument: '99999999999999999999': Numerical result out of range" 99999999999999999999
run_err "bad queue value"                   "kill: must be an integer value to be passed with the signal.: 'x'" -q x 1
run_err "pid beyond pid_t"                  "kill: (2147483648): No such process" -0 2147483648
# a write error is reported, with status 1 (procps ignores it and exits 0)
for o in -l -L; do
    got="$(ours $o 2>&1 >/dev/full)"; rc=$?
    if [ "$got" = "kill: write error: No space left on device" ] && [ $rc = 1 ]; then PASS=$((PASS + 1)); echo "PASS $o, full disk: reported"
    else FAIL=$((FAIL + 1)); echo "FAIL $o, full disk: rc=$rc $got"; fi
done
v="$(ours -V)"; rc=$?
case "$v" in "kill (util-unix) "*) [ $rc = 0 ] && { PASS=$((PASS + 1)); echo "PASS -V names this program"; } || { FAIL=$((FAIL + 1)); echo "FAIL -V status"; } ;; *) FAIL=$((FAIL + 1)); echo "FAIL -V: $v" ;; esac
# several signal options: the last one given wins (procps is inconsistent here)
sh -c 'sleep 60 & echo $!; wait $!; echo "status $?"' > "$TMPDIR_CMP.m" 2>&1 &
while [ ! -s "$TMPDIR_CMP.m" ]; do sleep 0.05; done
ours -TERM -s HUP -s USR1 "$(head -n 1 "$TMPDIR_CMP.m")"; wait $! 2>/dev/null
if [ "$(tail -n 1 "$TMPDIR_CMP.m")" = "status 138" ]; then PASS=$((PASS + 1)); echo "PASS the last signal option wins"
else FAIL=$((FAIL + 1)); echo "FAIL the last signal option wins: $(tail -n 1 "$TMPDIR_CMP.m")"; fi
ours -0 $CHILD && { PASS=$((PASS + 1)); echo "PASS the child is reached"; } || { FAIL=$((FAIL + 1)); echo "FAIL the child is reached"; }
ours -q 3 -0 $CHILD && { PASS=$((PASS + 1)); echo "PASS -q to the child"; } || { FAIL=$((FAIL + 1)); echo "FAIL -q to the child"; }
print_summary
