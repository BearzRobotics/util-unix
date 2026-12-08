#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# test_nscd.sh - accounts that only the name service cache daemon knows
# (decision 0012). A stand-in daemon runs in a sandbox, where the system's
# programs and ours must give the same answers. Needs python3 and bwrap.
# a memory-limited scope of its own, so a runaway case cannot take the caller down
[ "${TEST_CONTAINED:-}" = "cg:$(cat /proc/self/cgroup 2>/dev/null)" ] || exec sh "$(dirname "$0")/contain.sh" sh "$0" "$@"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="${OURS_DIR:-$ROOT/zig-out/bin}"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

# /run is a scratch file system in the sandbox, so the socket is ours
sandbox() {
    timeout 60 bwrap --ro-bind / / --tmpfs /run --dir /run/nscd --dev /dev --proc /proc \
        --unshare-all --die-with-parent "$@"
}
command -v python3 > /dev/null 2>&1 && sandbox true 2>/dev/null ||
    { echo "SKIP nscd (python3 and bwrap needed)"; exit 0; }
daemon() { sandbox python3 -I "$ROOT/test/nscd_mock.py" /run/nscd/socket "$@"; }

W="$(mktemp -d)" || exit 1
trap 'rm -rf "$W"' EXIT

daemon env PROGS=/usr/bin sh "$ROOT/test/nscd_cases.sh" > "$W/system" 2>&1
daemon env PROGS="$BIN" sh "$ROOT/test/nscd_cases.sh" > "$W/ours" 2>&1
# other getent, id and groups print differently
if ! /usr/bin/getent --version 2>/dev/null | grep -qi 'glibc\|GNU' ||
    ! grep -q '^uid=70001(remote)' "$W/system"; then
    echo "SKIP nscd comparison (no glibc programs that ask the daemon here)"
elif diff "$W/system" "$W/ours" > "$W/diff"; then
    ok "getent, id and groups answer as the system's do"
else
    bad "getent, id and groups differ from the system's:"
    cat "$W/diff"
fi

check() { # description, expected, command...
    desc=$1 want=$2; shift 2
    got=$(daemon "$@" 2>&1)
    [ "$got" = "$want" ] && ok "$desc" || bad "$desc: $got"
}
check "id of a daemon's user" "uid=70001(remote) gid=70002(netgrp) groups=70002(netgrp),70003(extra)" "$BIN/id" remote
check "getent of a daemon's group" "netgrp:x:70002:remote,other" "$BIN/getent" group 70002
check "~user in sh" /net/remote "$BIN/sh" -c 'echo ~remote'
check "~user nobody knows stays" '~nosuch' "$BIN/sh" -c 'echo ~nosuch'
# root's files belong to nobody in the sandbox, and cannot be given away
check "chown knows the names" "to remote:netgrp" \
    sh -c '"$0" -v remote:netgrp /etc/hostname 2>/dev/null | sed "s/.* to /to /"' "$BIN/chown"
got=$(sandbox "$BIN/id" remote 2>&1)
case $got in *"no such user"*) ok "no daemon, no such user" ;; *) bad "no daemon: $got" ;; esac

echo "nscd: $pass/$((pass + fail)) passed"
[ "$fail" -eq 0 ]
