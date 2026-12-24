#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# chcon: differential tests against GNU chcon 9.7. The host kernel has no SELinux,
# where `security.selinux` is an ordinary extended attribute that an unprivileged
# user may set on tmpfs in a user namespace of their own; so contexts are plain
# strings and the result is compared by reading the attribute of every file
# afterwards. When the scratch directory refuses security.* attributes, the suite
# runs itself again on a tmpfs in a user and mount namespace; it is skipped only
# where that is not possible either.
UTIL="chcon"
export LC_ALL=C
. "$(dirname "$0")/testlib.sh"

if ! command -v python3 >/dev/null 2>&1; then echo "SKIP chcon (python3 needed)"; exit 0; fi
BASE="$(mktemp -d)"; trap 'rm -rf "$BASE"' EXIT
touch "$BASE/probe"
if ! /usr/bin/chcon a:b:c:d "$BASE/probe" 2>/dev/null; then
    if [ -z "${UU_CHCON_NAMESPACE:-}" ]; then
        mnt="$BASE/tmpfs"; mkdir "$mnt"
        if unshare -rm sh -c 'mount -t tmpfs tmpfs "$1"' sh "$mnt" 2>/dev/null; then
            # not exec: this shell's EXIT trap still has $BASE to remove
            UU_CHCON_NAMESPACE=1 unshare -rm sh -c 'mount -t tmpfs tmpfs "$1" && TMPDIR="$1" exec sh "$2"' sh "$mnt" "$0"
            status=$?; rm -rf "$BASE" "$(dirname "$TMPDIR_CMP")"; exit "$status"
        fi
    fi
    echo "SKIP chcon (cannot set security.* attributes here, even on a tmpfs in a user namespace)"; exit 0
fi

# Attribute dump: path, kind, context (NUL shown as <NUL>), for the whole tree.
dump() { python3 - "$1" <<'PY'
import os, sys
root = sys.argv[1]
for dirpath, dirs, files in os.walk(root):
    for n in sorted(dirs + files):
        p = os.path.join(dirpath, n)
        try: v = os.getxattr(p, "security.selinux", follow_symlinks=False).decode().replace("\0", "<NUL>")
        except OSError as e: v = "ERR%d" % e.errno
        print(os.path.relpath(p, root), "L" if os.path.islink(p) else "-", v)
PY
}

SETUP='mkdir -p d/sub e && touch d/f d/sub/g e/h plain && ln -s d/f link && ln -s nowhere dangling && ln -s d dlink &&
       for x in d/f d/sub/g d/sub d e/h; do /usr/bin/chcon -h u:r:t:s0 $x; done'
ctree() { # description, args...
    description="$1"; shift
    rm -rf "$BASE/g" "$BASE/o"; mkdir -p "$BASE/g" "$BASE/o"
    for x in g o; do (cd "$BASE/$x" && eval "$SETUP"); done
    (cd "$BASE/g" && $SANDBOX /usr/bin/chcon "$@" > "$BASE/g.out" 2> "$BASE/g.err"; echo $? > "$BASE/g.rc")
    if [ -n "${OURS_MULTICALL:-}" ]; then (cd "$BASE/o" && $SANDBOX "$BIN_DIR/util-unix" chcon "$@" > "$BASE/o.out" 2> "$BASE/o.err"; echo $? > "$BASE/o.rc")
    else (cd "$BASE/o" && $SANDBOX "$BIN_DIR/chcon" "$@" > "$BASE/o.out" 2> "$BASE/o.err"; echo $? > "$BASE/o.rc"); fi
    norm_err < "$BASE/g.err" > "$BASE/g.err2"; norm_err < "$BASE/o.err" > "$BASE/o.err2"
    dump "$BASE/g" > "$BASE/g.tree"; dump "$BASE/o" > "$BASE/o.tree"
    if cmp -s "$BASE/g.out" "$BASE/o.out" && cmp -s "$BASE/g.err2" "$BASE/o.err2" && cmp -s "$BASE/g.rc" "$BASE/o.rc" && cmp -s "$BASE/g.tree" "$BASE/o.tree"; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$description"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s\n     GNU  rc=%s out=%s err=%s\n     OURS rc=%s out=%s err=%s\n" "$description" \
            "$(cat "$BASE/g.rc")" "$(cat -A "$BASE/g.out")" "$(cat -A "$BASE/g.err2")" "$(cat "$BASE/o.rc")" "$(cat -A "$BASE/o.out")" "$(cat -A "$BASE/o.err2")"
        diff "$BASE/g.tree" "$BASE/o.tree" | head -8
    fi
}

ctree "full context"                 a:b:c:d d/f plain
ctree "full context -v"              -v a:b:c:d d/f plain
ctree "full context on a link follows it"        x:y:z:w link
ctree "full context -h on a link"    -h x:y:z:w link
ctree "-h dangling"                  -h -v x:y:z:w dangling
ctree "dangling without -h"          -v x:y:z:w dangling
ctree "several files, one missing"   -v q:q:q:q d/f nosuch plain
ctree "recursive"                    -R -v a:b:c:d d
ctree "recursive, two operands"      -R a:b:c:d d e
ctree "recursive -h"                 -R -h a:b:c:d d link
ctree "-R -H on a link to a directory" -R -H -v a:b:c:d dlink
ctree "-R -L on a link to a directory" -R -L -v a:b:c:d dlink
ctree "-R -P on a link to a directory" -R -P -v a:b:c:d dlink
ctree "-R --dereference"             -R --dereference a:b:c:d d
ctree "-R --dereference -L"          -R --dereference -L a:b:c:d dlink
root_sandboxed "$BASE" ctree "-R --preserve-root /"         -R --preserve-root a:b:c:d /
ctree "-R --no-preserve-root nofile" -R --no-preserve-root a:b:c:d nofile
# links met during the walk: to a file, to a directory, to nothing
PLAIN_SETUP=$SETUP
SETUP="$SETUP && ln -s ../e/h d/to_file && ln -s ../../e d/sub/to_dir && ln -s nowhere d/sub/to_nothing"
ctree "links in the tree, -R"                 -R -v a:b:c:d d
ctree "links in the tree, -R -h"              -R -h -v a:b:c:d d
ctree "links in the tree, -R -L"              -R -L -v a:b:c:d d
ctree "links in the tree, partial -R -L"      -R -L -v -t newt d
ctree "links in the tree, -R with trailing slash" -R -v a:b:c:d d/
# -h is at odds with following links; the last of -h and --dereference counts
ctree "-R -L -h is refused"                   -R -L -h a:b:c:d d
ctree "-R -H -h is refused, partial"          -R -H -h -t newt d
ctree "-R -L --dereference -h is refused"     -R -L --dereference -h a:b:c:d d
ctree "-R -L -h --dereference is not"         -R -L -h --dereference -v a:b:c:d d
# what is said of a file inside a tree names it as it was reached
ctree "links in the tree, -R -H"              -R -H -v a:b:c:d d
ctree "links in the tree, partial -R"         -R -v -t newt d
ctree "links in the tree, partial -R -h"      -R -h -v -t newt d
ctree "links in the tree, partial -R -H"      -R -H -v -t newt d
SETUP=$PLAIN_SETUP

# A directory replaced by a link while the walk is under way must not send the
# change outside the tree: strace holds the first attribute change open while the
# swap is made.
race_case() {
    description="$1"; shift
    if ! command -v strace >/dev/null 2>&1; then skip_test "$description (strace needed)"; return; fi
    w="$BASE/race"; rm -rf "$w"; mkdir -p "$w/t/sub" "$w/victim"; : > "$w/t/sub/f"; : > "$w/victim/f"
    /usr/bin/chcon -h u:r:orig:s0 "$w/t/sub/f" "$w/victim/f"
    (cd "$w" && exec timeout -s KILL 30 strace -f -o trace -e trace=setxattr,lsetxattr \
        -e inject=setxattr,lsetxattr:delay_enter=2000000:when=1 "$BIN_DIR/chcon" "$@" t > out 2> err) &
    tries=0
    while ! grep -q 'setxattr' "$w/trace" 2>/dev/null && [ $tries -lt 200 ]; do tries=$((tries + 1)); sleep 0.05; done
    mv "$w/t/sub" "$w/t/moved" && ln -s ../victim "$w/t/sub"
    wait
    got=$(python3 -c 'import os,sys; print(os.getxattr(sys.argv[1], "security.selinux").decode().rstrip(chr(0)))' "$w/victim/f")
    moved=$(python3 -c 'import os,sys; print(os.getxattr(sys.argv[1], "security.selinux").decode().rstrip(chr(0)))' "$w/t/moved/f")
    # the file the walk was working on gets the change wherever it has moved to
    if [ "$got" = u:r:orig:s0 ] && [ "$moved" != u:r:orig:s0 ]; then
        PASS=$((PASS + 1)); printf "PASS %s\n" "$description"
    else
        FAIL=$((FAIL + 1)); printf "FAIL %s\n     outside the tree: %s, the walked file: %s\n     %s\n" "$description" "$got" "$moved" "$(cat "$w/err")"
    fi
}
race_case "a directory swapped for a link, -R"          -R u:r:new:s0
race_case "a directory swapped for a link, partial -R"  -R -t newt

ctree "type only"                    -t newtype d/f
ctree "type, -v"                     -v -t newtype d/f
ctree "user role range"              -u nu -r nr -l s0:c1.c9 d/f
ctree "user only, two files"         -u nu d/f d/sub/g
ctree "attached option values"       -tnewt -unewu d/f
ctree "long options"                 --type=newt --user=newu --role=newr --range=s1 d/f
ctree "long options with separate values" --type newt --user newu d/f
ctree "range with colons"            -l s0:c0.c1023 d/f
ctree "empty range removes it"       -l '' d/f
ctree "partial on unlabeled file"    -t x plain
ctree "partial -v on unlabeled file" -v -t x plain
ctree "partial on missing file"      -t x nofile
ctree "partial recursive"            -R -t newt d
ctree "partial recursive, some unlabeled" -R -t newt d e plain
ctree "bad component"                -t 'a:b' d/f
ctree "bad user component"           -u 'a:b' d/f
ctree "bad existing context"         -t x d/f plain
ctree "--reference"                  --reference=d/f plain
ctree "--reference -v"               -v --reference=d/f plain
ctree "--reference missing"          --reference=nofile plain
for o in -u -r -t -l; do
    ctree "--reference with $o"      --reference=d/f $o x plain
done
ctree "--reference unlabeled"        --reference=plain d/f
ctree "unlabeled --reference and -u" -u x --reference=plain d/f
ctree "--reference recursive"        -R --reference=d/f e
ctree "full context 2 components"    a:b d/f
ctree "empty context"                '' d/f
ctree "-- separates operands"        -- a:b:c:d d/f
ctree "no arguments"
ctree "context only"                 a:b:c:d
ctree "components only"              -t x
ctree "--reference only"             --reference=d/f
ctree "-t without value"             -t
ctree "-x"                           -x
ctree "--bogus"                      --bogus
ctree "--type without value"         --type
ctree "--verbose=1"                  --verbose=1 a:b:c:d d/f
ctree "--rec abbreviation"           --rec a:b:c:d d
ctree "--re (ambiguous)"             --re a:b:c:d d
g="$(/usr/bin/chcon --help | sed 's#/usr/bin/chcon#chcon#g' | sed '/^GNU coreutils online help/,$d' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
o="$(ours --help | grep -v -e "--json-in")"
if [ "$g" = "$o" ]; then PASS=$((PASS + 1)); echo "PASS --help"; else FAIL=$((FAIL + 1)); echo "FAIL --help"; fi
print_summary
