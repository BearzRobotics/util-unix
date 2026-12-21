#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# testlib.sh - Shared helpers for all util test scripts
# a memory-limited scope of its own, so a runaway case cannot take the caller down
[ "${TEST_CONTAINED:-}" = "cg:$(cat /proc/self/cgroup 2>/dev/null)" ] || exec sh "$(dirname "$0")/contain.sh" sh "$0" "$@"

# Safety net: no test may write more than ~100 MB to any one file.
# (soft, so that a case that needs a larger file can raise it for its own setup)
ulimit -S -f 200000 2>/dev/null

PASS=0
FAIL=0
SKIP=0

# Check if we should use colors
USE_COLOR=0
if [ -z "${NO_COLOR+x}" ] && [ -t 1 ]; then
    USE_COLOR=1
fi

# util-unix commands are tested against the GNU coreutils/util-linux binary of
# the same name in /usr/bin.
# Resolve the bin dir relative to the test script location
BIN_DIR="$(cd "$(dirname "$0")/../zig-out/bin" 2>/dev/null && pwd)"

# The reference must be GNU: a different implementation (e.g. uutils) would make
# every differential comparison below meaningless.
# (getent is glibc's, not GNU coreutils': a test sets REF_PATTERN=GLIBC.)
# UU_NO_REFERENCE names the commands this system has no usable reference for
# (scripts/ci-musl.sh); their suites are reported as skipped.
case " ${UU_NO_REFERENCE:-} " in
    *" $UTIL "*) echo "SKIP $UTIL: no usable reference command on this system"; exit 0 ;;
esac
if ! "/usr/bin/$UTIL" --version 2>/dev/null | head -n 1 | grep -q "${REF_PATTERN:-GNU}"; then
    echo "FATAL: /usr/bin/$UTIL is not a ${REF_PATTERN:-GNU} implementation; refusing to run." >&2
    exit 2
fi

# SANDBOX is empty except inside root_sandboxed (below).
SANDBOX=""
gnu() { $SANDBOX "/usr/bin/$UTIL" "$@"; }
# OURS_MULTICALL=1 runs the same tests through the multicall binary
# (`util-unix <command> ...`), SPEC §8 mode 3.
ours() {
    if [ -n "${OURS_MULTICALL:-}" ]; then $SANDBOX "$BIN_DIR/util-unix" "$UTIL" "$@"; else $SANDBOX "$BIN_DIR/$UTIL" "$@"; fi
}

# root_sandboxed SCRATCH HELPER DESCRIPTION ARG...
# For cases that name the real "/": the only thing between such a case and the
# host is the guard under test (--preserve-root), so a regression there must not
# be able to change anything. HELPER runs with the whole file system read-only
# except SCRATCH, an existing directory that holds the case's fixtures. The
# sandbox is first shown to block a mode change outside SCRATCH; without that
# proof the case is skipped, never run unprotected.
# SANDBOX_EXTRA adds bwrap options for one case (e.g. "--tmpfs /proc").
sandbox_cmd() { printf 'timeout -s KILL 60 bwrap --ro-bind / / --dev /dev %s --bind %s %s --die-with-parent' "${SANDBOX_EXTRA:-}" "$1" "$1"; }
sandbox_blocks_writes() {
    probe_dir=$(mktemp -d) || return 1
    : > "$probe_dir/victim" && chmod 600 "$probe_dir/victim"
    result=1
    if $(sandbox_cmd "$1") sh -c ': > "$1/inside" && ! chmod 777 "$2" 2>/dev/null' sh "$1" "$probe_dir/victim" >/dev/null 2>&1 &&
        [ "$(stat -c %a "$probe_dir/victim")" = 600 ]; then result=0; fi
    rm -f "$1/inside"; rm -rf "$probe_dir"
    return $result
}
root_sandboxed() {
    scratch="$1"; helper="$2"; shift 2
    if ! sandbox_blocks_writes "$scratch"; then
        if [ -n "${UU_REQUIRE_SANDBOX:-}" ]; then
            FAIL=$((FAIL + 1)); printf "FAIL %s (UU_REQUIRE_SANDBOX is set and bwrap does not work here)\n" "$1"
        else
            skip_test "$1 (needs a working bwrap sandbox: it names the real /)"
        fi
        return 0
    fi
    SANDBOX=$(sandbox_cmd "$scratch")
    "$helper" "$@"
    SANDBOX=""
}

run_test() {
    description="$1"
    shift

    expected=$(gnu "$@" 2>&1)
    actual=$(ours "$@" 2>&1)

    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;32mPASS\033[0m %s\n" "$description"
        else
            printf "PASS %s\n" "$description"
        fi
    else
        FAIL=$((FAIL + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;31mFAIL\033[0m %s\n" "$description"
        else
            printf "FAIL %s\n" "$description"
        fi
        printf "     GNU : %s\n" "$(printf '%s' "$expected" | cat -A)"
        printf "     OURS: %s\n" "$(printf '%s' "$actual"   | cat -A)"
    fi
}

# For tests that check exit codes only
run_test_exit() {
    description="$1"
    shift

    gnu "$@" > /dev/null 2>&1
    expected_exit=$?
    ours "$@" > /dev/null 2>&1
    actual_exit=$?

    if [ "$expected_exit" = "$actual_exit" ]; then
        PASS=$((PASS + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;32mPASS\033[0m %s\n" "$description"
        else
            printf "PASS %s\n" "$description"
        fi
    else
        FAIL=$((FAIL + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;31mFAIL\033[0m %s\n" "$description"
        else
            printf "FAIL %s\n" "$description"
        fi
        printf "     GNU exit : %s\n" "$expected_exit"
        printf "     OURS exit: %s\n" "$actual_exit"
    fi
}

# For tests comparing output on files
run_test_file() {
    description="$1"
    input_file="$2"
    shift 2

    expected=$(gnu "$@" "$input_file" 2>&1)
    actual=$(ours "$@" "$input_file" 2>&1)

    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;32mPASS\033[0m %s\n" "$description"
        else
            printf "PASS %s\n" "$description"
        fi
    else
        FAIL=$((FAIL + 1))
        if [ "$USE_COLOR" -eq 1 ]; then
            printf "\033[0;31mFAIL\033[0m %s\n" "$description"
        else
            printf "FAIL %s\n" "$description"
        fi
        printf "     GNU : %s\n" "$(printf '%s' "$expected" | cat -A)"
        printf "     OURS: %s\n" "$(printf '%s' "$actual"   | cat -A)"
    fi
}

# run_cmp DESCRIPTION ARG...
# Compares stdout, stderr and exit status separately. Stdin comes from the file
# named by $CMP_STDIN (default /dev/null). GNU runs with LC_ALL=C so its quotes
# are ASCII; the "Try '<program> --help'" program path is normalised because GNU
# prints the path it was invoked with.
# Documented difference (decision 0008, "DIFFERENCES FROM GNU" in id(1)): GNU id
# 9.7 appends ": No such file or directory" (a stale errno) when a numeric
# user ID does not exist; we print only "no such user". Only that suffix is
# stripped before comparing. Our "note: ... was read as a MODE" line after
# chmod's "cannot access" (decision 0008) is dropped too; test_chmod.sh checks it.
norm_err() { sed -e "/^[^ ]*: note: .* was read as a MODE, not as an option/d" -e "s#^[^ ]*/\\([a-z0-9]*\\): #\\1: #" -e "s#Try '[^']*'#Try 'PROG'#" -e "s#: no such user: No such file or directory\$#: no such user#"; }
run_cmp() {
    description="$1"
    shift
    in="${CMP_STDIN:-/dev/null}"
    LC_ALL=C gnu "$@" < "$in" > "$TMPDIR_CMP.go" 2> "$TMPDIR_CMP.ge"; gx=$?
    ours "$@" < "$in" > "$TMPDIR_CMP.oo" 2> "$TMPDIR_CMP.oe"; ox=$?
    norm_err < "$TMPDIR_CMP.ge" > "$TMPDIR_CMP.ge2"; norm_err < "$TMPDIR_CMP.oe" > "$TMPDIR_CMP.oe2"
    if cmp -s "$TMPDIR_CMP.go" "$TMPDIR_CMP.oo" && cmp -s "$TMPDIR_CMP.ge2" "$TMPDIR_CMP.oe2" && [ "$gx" = "$ox" ]; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$description"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s\n" "$description"
        printf "     GNU  (rc=%s) out: %s err: %s\n" "$gx" "$(cat -A "$TMPDIR_CMP.go")" "$(cat -A "$TMPDIR_CMP.ge2")"
        printf "     OURS (rc=%s) out: %s err: %s\n" "$ox" "$(cat -A "$TMPDIR_CMP.oo")" "$(cat -A "$TMPDIR_CMP.oe2")"
    fi
}
# Standard output that cannot be written: the message and status must be GNU's.
# A suite whose gnu() filters the output overrides gnu_full() with the plain
# program, so that it is GNU's write that fails and not the filter's.
gnu_full() { gnu "$@"; }
run_full() { # description, args...
    description="$1"
    shift
    LC_ALL=C gnu_full "$@" < /dev/null 2> "$TMPDIR_CMP.ge" > /dev/full; gx=$?
    ours "$@" < /dev/null 2> "$TMPDIR_CMP.oe" > /dev/full; ox=$?
    norm_err < "$TMPDIR_CMP.ge" > "$TMPDIR_CMP.ge2"; norm_err < "$TMPDIR_CMP.oe" > "$TMPDIR_CMP.oe2"
    # Built on musl, GNU can give no reason for a report made along the way
    # (chown -v): ours still does.
    if grep -q ': write error$' "$TMPDIR_CMP.ge2"; then
        sed 's/\(: write error\): No space left on device$/\1/' "$TMPDIR_CMP.oe2" > "$TMPDIR_CMP.oe3"
        mv "$TMPDIR_CMP.oe3" "$TMPDIR_CMP.oe2"
    fi
    if cmp -s "$TMPDIR_CMP.ge2" "$TMPDIR_CMP.oe2" && [ "$gx" = "$ox" ]; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$description"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s\n" "$description"
        printf "     GNU  (rc=%s) err: %s\n" "$gx" "$(cat -A "$TMPDIR_CMP.ge2")"
        printf "     OURS (rc=%s) err: %s\n" "$ox" "$(cat -A "$TMPDIR_CMP.oe2")"
    fi
}
TMPDIR_CMP="$(mktemp -d)/cmp"
SCRATCH="$(dirname "$TMPDIR_CMP")"

# Trees that a walk can only finish if it does not recurse on its own stack or
# hold a descriptor for every level.
# WIDE_DEEP: 30 levels with a file and a sibling directory at each, and a chain
# of links for -L, so that a walk short of descriptors has to find its way back
# up many times.
WIDE_DEEP='mkdir w links; (cd w && i=0; while [ $i -lt 30 ]; do touch f; mkdir side n; touch side/g; cd n; i=$((i+1)); done)
    i=0; while [ $i -lt 30 ]; do mkdir links/$i; touch links/$i/h; ln -s ../$((i+1)) links/$i/next; i=$((i+1)); done; mkdir links/30'

# low_fd_tree DESC ARGS...: run_tree on WIDE_DEEP with 20 descriptors (the test
# shell itself needs some above 9). GNU must succeed, so that two commands that
# never ran cannot compare equal.
low_fd_tree() {
    lf_desc=$1; shift
    TREE_PRE='ulimit -n 20'
    run_tree "$lf_desc" "$WIDE_DEEP" "$@"
    TREE_PRE=
    lf_base="$(dirname "$TMPDIR_CMP")/tree"
    [ "$(cat "$lf_base/g.rc" 2>/dev/null)" = 0 ] || { FAIL=$((FAIL + 1)); printf "FAIL %s (the reference did not succeed)\n" "$lf_desc"; }
}

# very_deep_case DESC PREDICATE ARGS...: our $UTIL runs ARGS on "deep", a
# directory 20000 levels down, with 64 descriptors and an 8 MiB stack. It must
# exit 0, and every one of the directories must then satisfy find's PREDICATE.
very_deep_case() {
    vd_desc=$1; vd_pred=$2; shift 2
    vd="$SCRATCH/verydeep"; rm -rf "$vd"; mkdir -p "$vd"
    (cd "$vd" && python3 -I -c 'import os
os.mkdir("deep"); os.chdir("deep")
for i in range(20000):
    os.mkdir("a"); os.chdir("a")')
    (cd "$vd" && ulimit -s 8192 && ulimit -c 0 && ulimit -n 64 && ours "$@" > /dev/null 2> ../verydeep.err)
    vd_rc=$?
    vd_n=$(cd "$vd" && find deep $vd_pred -printf 'x\n' | wc -l)
    if [ "$vd_rc" -eq 0 ] && [ "$vd_n" -eq 20001 ]; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$vd_desc"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s (rc=%s, %s of 20001 as expected) %s\n" "$vd_desc" "$vd_rc" "$vd_n" "$(head -c 300 "$SCRATCH/verydeep.err")"
    fi
    rm -rf "$vd"
}
trap 'chmod -R u+rwx "$(dirname "$TMPDIR_CMP")" 2>/dev/null; rm -rf "$(dirname "$TMPDIR_CMP")"' EXIT

# run_tree DESC SETUP_CMD ARGS...   (stdin: file $TREE_STDIN, default /dev/null;
# $TREE_PRE: shell snippet run first in each subshell, e.g. "ulimit -n 20")
# For commands that change the file system. SETUP_CMD (a shell snippet) runs in
# two fresh directories, then GNU and ours run the same arguments, one in each.
# Compared: stdout, normalised stderr, exit status, and the resulting tree
# (path, type, octal mode). Set TREE_UMASK to run both under a given umask.
run_tree() {
    description="$1"; setup="$2"; shift 2
    base="$(dirname "$TMPDIR_CMP")/tree"; chmod -R u+rwx "$base" 2>/dev/null; rm -rf "$base"; mkdir -p "$base/g" "$base/o"
    # a setup that does not run must not pass as two programs failing alike
    for x in g o; do
        if ! (cd "$base/$x" && eval "$setup"); then
            FAIL=$((FAIL + 1)); printf "FAIL %s\n     the setup failed\n" "$description"
            return
        fi
    done
    (umask "${TREE_UMASK:-022}"; eval "${TREE_PRE:-:}"; cd "$base/g" && LC_ALL=C gnu "$@" < "${TREE_STDIN:-/dev/null}" > "$base/g.out" 2> "$base/g.err"; echo $? > "$base/g.rc")
    (umask "${TREE_UMASK:-022}"; eval "${TREE_PRE:-:}"; cd "$base/o" && ours "$@" < "${TREE_STDIN:-/dev/null}" > "$base/o.out" 2> "$base/o.err"; echo $? > "$base/o.rc")
    # The tree listing includes a checksum of every regular file: for split
    # the content of the pieces is the whole point.
    for x in g o; do (cd "$base/$x" && { find . -printf '%p %y %m %u %g\n'; find . -type f -exec md5sum {} + ; } 2>/dev/null | sort > "$base/$x.tree"); norm_err < "$base/$x.err" > "$base/$x.err2"; norm_err < "$base/$x.out" > "$base/$x.out2"; done
    if cmp -s "$base/g.out2" "$base/o.out2" && cmp -s "$base/g.err2" "$base/o.err2" && cmp -s "$base/g.rc" "$base/o.rc" && cmp -s "$base/g.tree" "$base/o.tree"; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$description"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s\n     GNU  rc=%s err=%s\n     OURS rc=%s err=%s\n" "$description" "$(cat "$base/g.rc")" "$(cat -A "$base/g.err2")" "$(cat "$base/o.rc")" "$(cat -A "$base/o.err2")"
        diff "$base/g.tree" "$base/o.tree" | head -6
    fi
}

skip_test() {
    SKIP=$((SKIP + 1))
    if [ "$USE_COLOR" -eq 1 ]; then
        printf "\033[0;33mSKIP\033[0m %s\n" "$1"
    else
        printf "SKIP %s\n" "$1"
    fi
}

print_summary() {
    TOTAL=$((PASS + FAIL + SKIP))
    printf "\n======================================\n"
    printf " %s: %d/%d passed" "$UTIL" "$PASS" "$TOTAL"
    if [ "$SKIP" -gt 0 ]; then
        printf " (%d skipped)" "$SKIP"
    fi
    printf "\n"
    if [ "$FAIL" -gt 0 ]; then
        if [ "$USE_COLOR" -eq 1 ]; then
            printf " \033[0;31m%d test(s) failed\033[0m\n" "$FAIL"
        else
            printf " %d test(s) failed\n" "$FAIL"
        fi
    else
        if [ "$USE_COLOR" -eq 1 ]; then
            printf " \033[0;32mAll tests passed!\033[0m\n"
        else
            printf " All tests passed!\n"
        fi
    fi
    printf "======================================\n"
    # The suite's exit status: print_summary is every suite's last command.
    [ "$FAIL" -eq 0 ]
}