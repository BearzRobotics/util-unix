#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# chmod: differential tests against GNU chmod 9.7 (C locale) using run_tree
# (modes are part of the compared tree).
UTIL="chmod"
. "$(dirname "$0")/testlib.sh"
S='echo A > f; echo B > g; mkdir d; echo C > d/c; chmod 640 f; chmod 600 g; chmod 750 d; chmod 644 d/c; ln -s f sl; ln -s d sd; ln -s nowhere dang; touch x; chmod 4755 x; mkdir sg; chmod 2775 sg; mkdir st; chmod 1777 st'
printf "\n[ Octal modes ]\n"
for m in 0 1 7 70 644 755 600 4755 2755 1777 7777 0644 00644 000644 12345 8 78 9 777777; do
    run_tree "chmod $m f"          "$S" $m f
    run_tree "chmod $m d"          "$S" $m d
done
run_tree "chmod 755 setuid file"   "$S" 755 x
run_tree "chmod 644 setgid dir"    "$S" 644 sg
run_tree "chmod 0644 setgid dir"   "$S" 0644 sg
run_tree "chmod 00644 setgid dir"  "$S" 00644 sg
run_tree "chmod 755 sticky dir"    "$S" 755 st
run_tree "chmod 0755 sticky dir"   "$S" 0755 st
printf "\n[ Symbolic modes ]\n"
for m in u+x g-r o=r a+w +x -x =r =rwx u=rw,g=r,o= u+rw,g+r a=u g=u o=g u-x,g+x u=g+w a-rwx ug+s o+t u+s u-s g+s g-s a+t a-t +X a+X u+X go-w a+rX ug=rwX o-rwx,u+x 'u +x' u+ u= =  +r,-w ugo+x ao+x u=rwxs u+rx,g-w,o=r a=rwxst X u+X+x u+x-x u=r+w, ,u+x u+x, ug,u+x z+x u+z rw 'u=rw g=r'; do
    run_tree "chmod $m f"          "$S" "$m" f
    run_tree "chmod $m d"          "$S" "$m" d
done
run_tree "chmod u+x x (setuid)"    "$S" u+x x
run_tree "chmod u-s x"             "$S" u-s x
run_tree "chmod g-s sg"            "$S" g-s sg
run_tree "chmod =rwx sg"           "$S" =rwx sg
run_tree "chmod -t st"             "$S" -t st
run_tree "chmod u=g on f"          "$S" u=g f
run_tree "chmod a=o on d"          "$S" a=o d
printf "\n[ Umask interplay ]\n"
for um in 000 022 077 027 002; do
    for m in +x +w -r =rw a+w g+w o+r '+rw,-x' =x; do
        TREE_UMASK=$um run_tree "umask $um chmod $m" "$S" $m f
    done
done
printf "\n[ Several files, verbose, quiet ]\n"
run_tree "two files"               "$S" 600 f g
run_tree "missing file"            "$S" 600 nofile
run_tree "missing among good"      "$S" 600 f nofile g
run_tree "-f missing"              "$S" -f 600 nofile
run_tree "-f good"                 "$S" -f 600 f
run_tree "--quiet missing"         "$S" --quiet 600 nofile
run_tree "--silent missing"        "$S" --silent 600 nofile
run_tree "-v change"               "$S" -v 600 f
run_tree "-v no change"            "$S" -v 640 f
run_tree "-v several"              "$S" -v 600 f g d
run_tree "-c change"               "$S" -c 600 f
run_tree "-c no change"            "$S" -c 640 f
run_tree "-c several"              "$S" -c 640 f g d
run_tree "-vc"                     "$S" -vc 600 f
run_tree "-cv"                     "$S" -cv 600 f
run_tree "--verbose"               "$S" --verbose 600 f
run_tree "--changes"               "$S" --changes 600 f
run_tree "-v setuid change"        "$S" -v 4755 f
run_tree "-v sticky"               "$S" -v 1777 f
run_tree "-v sgid"                 "$S" -v 2755 d
run_tree "-v symbolic"             "$S" -v u+x,g-r f
run_tree "-v name with space"      'echo A > "a b"' -v 600 "a b"
run_tree "-v name with quote"      "echo A > \"it's\"" -v 600 "it's"
printf "\n[ Reference ]\n"
run_tree "--reference"             "$S" --reference=g f
run_tree "--reference dir"         "$S" --reference=d f
run_tree "--reference setuid"      "$S" --reference=x f
run_tree "--reference missing"     "$S" --reference=nofile f
run_tree "--reference symlink"     "$S" --reference=sl g
run_tree "--reference several"     "$S" --reference=g f d c 2>/dev/null
run_tree "--reference arg sep"     "$S" --reference g f
run_tree "--reference and mode"    "$S" --reference=g 600 f
run_tree "--reference no files"    "$S" --reference=g
printf "\n[ Recursive ]\n"
R='mkdir -p t/a/b t/c; echo 1 > t/f1; echo 2 > t/a/f2; echo 3 > t/a/b/f3; ln -s ../f1 t/a/sl; ln -s a t/dl; ln -s t tl; chmod 644 t/f1 t/a/f2 t/a/b/f3; chmod 755 t t/a t/a/b t/c'
run_tree "-R 700"                  "$R" -R 700 t
run_tree "-R u+x"                  "$R" -R u+x t
run_tree "-R go-rwx"               "$R" -R go-rwx t
run_tree "-R a+X"                  "$R" -R a+X t
# a directory with no x and an executable file: where the X shows, and the recursion
run_tree "-R a+X adds x"            "$R; chmod 600 t/c; chmod u+x t/f1; chmod 700 t/a/b" -R a+X t
run_tree "-R -v"                   "$R" -Rv 600 t
run_tree "-R -c"                   "$R" -Rc 700 t
run_tree "-R symlink arg default"  "$R" -R 700 tl
run_tree "-R -H symlink arg"       "$R" -RH 700 tl
run_tree "-R -L symlink arg"       "$R" -RL 700 tl
run_tree "-R -P symlink arg"       "$R" -RP 700 tl
run_tree "-R -L tree"              "$R" -RL 700 t
run_tree "-R -P tree"              "$R" -RP 700 t
run_tree "-R -h"                   "$R" -Rh 700 t
run_tree "-R on file"              "$R" -R 700 t/f1
# links back up the tree: each is changed once and not descended into. The file
# size limit ends a walk that runs away (-v makes it write for every entry).
LOOPS="$R; ln -s . t/a/self; ln -s . t/a/self2; ln -s .. t/a/b/up"
TREE_PRE='ulimit -f 2000; ulimit -n 64'
run_tree "-R -L with symlink loops"  "$LOOPS" -R -L -v u+rwx t
run_tree "-R -H with symlink loops"  "$LOOPS" -R -H -v u+rwx t
TREE_PRE=

printf "\n[ Deep trees ]\n"
low_fd_tree "-R short of descriptors"              -R -v go-rwx w
low_fd_tree "-R -L short of descriptors, links"    -R -L -v go-rwx links/0
very_deep_case "-R 20000 levels" "-perm 0700" -R go-rwx deep
run_tree "-R missing"              "$R" -R 700 nofile
# links left alone are reported with -v; -h does not stop -R going through them
LINKS='mkdir d e; chmod 700 d e; : > d/f; : > e/g; chmod 600 d/f e/g; ln -s ../e d/sub; ln -s f d/fl; ln -s d l; ln -s nowhere d/dang'
# --dereference with -R changes what the links met name, without walking them
DEREF="$LINKS; : > out; chmod 600 out; ln -s ../out d/ol"
for o in "-R --dereference" "-R --dereference -H" "-R --dereference -L" "-R --dereference -P" "-R -P --dereference" \
    "--dereference" "-R -h --dereference" "-R --dereference -h" "-h --dereference"; do
    run_tree "links: $o"               "$DEREF" $o -v go+r l
done
for o in "-R -h" "-R -h -H" "-R -h -L" "-R -h -P" "-R" "-R -P" "-R -L" "-h" "-R -P -h"; do
    run_tree "links: $o -v"            "$LINKS" $o -v go+r l
    run_tree "links: $o -c"            "$LINKS" $o -c go+r l
done
run_tree "--recursive"             "$R" --recursive 700 t
run_tree "-R dangling in tree"     'mkdir t; ln -s nowhere t/dang; touch t/f' -R 700 t
run_tree "-R unreadable subdir"    'mkdir -p t/u; touch t/u/f; chmod 000 t/u' -R 755 t
root_sandboxed "$SCRATCH" run_tree "-R --preserve-root /"    "$R" -R --preserve-root 700 /
root_sandboxed "$SCRATCH" run_tree "-R --preserve-root /."   "$R" -R --preserve-root 700 /.
run_tree "--preserve-root not rec" "$R" --preserve-root 700 t
root_sandboxed "$SCRATCH" run_tree "-R -L --preserve-root: link to / in the tree" "$R; ln -s / t/a/rootlink" -R -L --preserve-root u+rwx t
root_sandboxed "$SCRATCH" run_tree "-R -L -f --preserve-root: link to / in the tree" "$R; ln -s / t/a/rootlink" -R -L -f --preserve-root u+rwx t
# Changed but not entered. The tree holds only the link: after refusing it, GNU
# leaves some siblings alone, which is not copied.
root_sandboxed "$SCRATCH" run_tree "-R -H --dereference --preserve-root: link to / in the tree" "mkdir t; ln -s / t/rootlink" -R -H --dereference --preserve-root u+rwx t
# the guard must not depend on /proc (chroots and rescue systems often lack it)
SANDBOX_EXTRA="--tmpfs /proc"
for op in /. /.. /tmp/..; do
    root_sandboxed "$SCRATCH" run_tree "no /proc: -R --preserve-root $op" "$R" -R --preserve-root 700 "$op"
done
root_sandboxed "$SCRATCH" run_tree "no /proc: -R --preserve-root rootlink/" "$R; ln -s / rootlink" -R --preserve-root 700 rootlink/
SANDBOX_EXTRA=""
printf "\n[ Symbolic links ]\n"
run_tree "symlink arg"             "$S" 600 sl
run_tree "symlink to dir arg"      "$S" 700 sd
run_tree "dangling symlink arg"    "$S" 600 dang
run_tree "-h symlink"              "$S" -h 600 sl
run_tree "-h dangling"             "$S" -h 600 dang
run_tree "--no-dereference"        "$S" --no-dereference 600 sl
run_tree "--dereference"           "$S" --dereference 600 sl
run_tree "-v symlink"              "$S" -v 600 sl
run_tree "-v dangling"             "$S" -v 600 dang
# -P belongs to -R. GNU 9.7 takes the new mode from the link's own 0777 when it
# is given without -R (go-rwx gives the target 0700, u+x gives it 0777); ours
# ignores it, as both ignore -H and -L (docs/compatibility/chmod.md).
for case in "go-rwx 600" "u+x 766"; do
    d="$SCRATCH/pflag"; rm -rf "$d"; mkdir -p "$d"; echo x > "$d/f"; chmod 666 "$d/f"; ln -s f "$d/l"
    out=$(cd "$d" && ours -P "${case% *}" l 2>&1); rc=$?
    got="$rc $(stat -c %a "$d/f") $out"
    if [ "$got" = "0 ${case#* } " ]; then PASS=$((PASS + 1)); printf "PASS -P without -R changes the target (%s)\n" "${case% *}"
    else FAIL=$((FAIL + 1)); printf "FAIL -P without -R changes the target (%s): got %s\n" "${case% *}" "$got"; fi
done
run_tree "-H without -R"            "$S" -v -H go-rwx sl
run_tree "-L without -R"            "$S" -v -L u+x sl

printf "\n[ Option forms and errors ]\n"
run_tree "mode that looks like option -x"   "$S" -x f
run_tree "-w mode"                 "$S" -w f
run_tree "-rwx mode"               "$S" -rwx f
run_tree "-- then mode"            "$S" -- 600 f
run_tree "-- then -x"              "$S" -- -x f
run_tree "mode only"               "$S" 600
run_tree "no operand"              "$S"
run_tree "bad mode"                "$S" 999 f
# the set-id bits of a directory go only through a part that names them
for m in u+s,g=rx g=rx,u+s g=u u=rwx,g+x =755 00755 g-s a=rx -022; do
    run_tree "setgid directory $m"     'umask 022; mkdir d; chmod 7777 d' "$m" d
    run_tree "setgid 2775 $m"          'mkdir d; chmod 2775 d' "$m" d
done
# modes given where options go are joined; every operand is then a file
for m in "-r -w" "-w -r" "-r,-w" "-x,u+r" "-w,a+x" "-755" "-022" "=755" "+111" "a=r,+1"; do
    run_tree "option mode $m"          'umask 022; : > f; chmod 666 f' $m f
done
run_tree "option mode after the file"  'umask 022; : > f; chmod 666 f' -r f -w
run_tree "operand mode after an option mode is a file" 'umask 022; : > f; chmod 666 f' u+x -w f
run_tree "option mode with --reference" ': > r; : > f; chmod 600 r; chmod 666 f' --reference=r -w f
run_tree "--reference then an option mode" ': > r; : > f; chmod 600 r; chmod 666 f' -w --reference=r f
for m in -wR -Rw "-w,+q" u=755 =755x +10000; do
    run_tree "bad mode $m"             ': > f; chmod 666 f' $m f
done
# only a mode given like an option is checked against the umask
for m in g+w,-w +x,-w; do
    run_tree "umask silent for operand $m" 'umask 022; : > f; chmod 666 f' "$m" f
done
run_tree "umask silent after --"       'umask 022; : > f; chmod 666 f' -- -w f
for m in 7_77 0_0 0_755 u=r_w; do
    run_tree "bad mode $m"             "$S" "$m" f
done
run_tree "bad mode u+q"            "$S" u+q f
run_tree "empty mode"              "$S" '' f
run_tree "--bogus"                 "$S" --bogus 600 f
run_tree "-y"                      "$S" -y 600 f
run_tree "--reference missing arg" "$S" 600 f --reference
run_tree "permission denied dir"   'mkdir d; touch d/f; chmod 000 d' 600 d/f
run_tree "file owned by root"      "$S" 600 /etc/passwd
run_tree "name with space"         'echo A > "a b"' 600 "a b"
# a message about a very long name must come out whole (a fixed buffer dropped it)
LONG=$(printf '%0200d' 0)
run_tree "long path: diagnostic is not dropped" ':' 600 "$LONG/$LONG/$LONG/$LONG/$LONG/$LONG"
run_tree "very long path with control characters" ':' -v 600 "$(printf '\001%.0s' $(seq 250))/$LONG/$LONG/$LONG/$LONG/$LONG/$LONG/$LONG/$LONG"
LONG_TREE='L=$(printf "%0200d" 0); mkdir -p $L/$L/$L/$L/$L/$L && touch $L/$L/$L/$L/$L/$L/f'
run_tree "long paths: every -v line" "$LONG_TREE" -R -v 600 "$(printf '%0200d' 0)"

# GNU and ours each change their own copy, so both have a line to report
for who in g o; do : > "$TMPDIR_CMP.$who"; chmod 644 "$TMPDIR_CMP.$who"; done
x=$( (LC_ALL=C gnu -v 600 "$TMPDIR_CMP.g" > /dev/full) 2>&1; echo "$?" ); y=$( (ours -v 600 "$TMPDIR_CMP.o" > /dev/full) 2>&1; echo "$?" )
# GNU built on musl gives no reason here; ours still does
case "$x" in *": write error
"*) y="$(printf '%s' "$y" | sed 's/\(: write error\): No space left on device$/\1/')" ;; esac
if [ "$x" = "$y" ]; then PASS=$((PASS + 1)); echo "PASS -v, full disk"
else FAIL=$((FAIL + 1)); echo "FAIL -v, full disk"; echo "     GNU : $x"; echo "     OURS: $y"; fi
for n in '\t'"'"'q' '\t'"'"'' '\t'"''"'' '\t'"'"'\tz' "a'"'\tb'"'" "'"'\t' '\t'"'"' x'; do
    run_cmp "a ' beside escapes: $n"   600 "$(printf "$n")"
done
# in a UTF-8 locale printable names stay as they are; others are escaped
utf="$(mktemp -d)"
for n in 'caf\303\251' 'a b \303\251' '\303\251'"'"'q' '\346\227\245\346\234\254' 'c1\302\233z' 'bad\377' 'tab\t\303\251'; do
    name="$(printf "$n")"
    x="$(cd "$utf" && LC_ALL=C.UTF-8 /usr/bin/chmod 600 "$name" 2>&1; echo $?)"
    y="$(cd "$utf" && LC_ALL=C.UTF-8 "$BIN_DIR/chmod" 600 "$name" 2>&1; echo $?)"
    x="$(printf '%s' "$x" | sed 's/^[^:]*chmod:/chmod:/')"
    if [ "$x" = "$y" ]; then PASS=$((PASS + 1)); echo "PASS UTF-8 locale name: $n"
    else FAIL=$((FAIL + 1)); echo "FAIL UTF-8 locale name: $n"; echo "     GNU : $x"; echo "     OURS: $y"; fi
done
# decision 0008: the note after "cannot access" when an option-style mode was
# used; GNU prints no note, everything else is compared with GNU's
printf "\n[ Note: a mode given like an option ]\n"
run_tree "-r u+w d (meant -R)"     "$S" -r u+w d
run_tree "-w missing file"         "$S" -w nofile
run_tree "-f -r u+w d: quiet"      "$S" -f -r u+w d
nd="$(mktemp -d)"
check_note() { # description, expected stderr, args...
    description="$1"; want="$2"; shift 2
    got="$(cd "$nd" && "$BIN_DIR/chmod" "$@" 2>&1 >/dev/null | sed 's#^[^ ]*/chmod:#chmod:#')"
    if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); echo "PASS $description"
    else FAIL=$((FAIL + 1)); echo "FAIL $description"; echo "     WANT: $want"; echo "     GOT : $got"; fi
}
check_note "note for -r" "chmod: cannot access 'u+w': No such file or directory
chmod: cannot access 'dir': No such file or directory
chmod: note: '-r' was read as a MODE, not as an option (for recursion use -R)" -r u+w dir
check_note "note for -w" "chmod: cannot access 'nofile': No such file or directory
chmod: note: '-w' was read as a MODE, not as an option" -w nofile
check_note "no note for a plain mode" "chmod: cannot access 'nofile': No such file or directory" u+w nofile
check_note "no note when -f" "" -f -r nofile
rm -rf "$nd"
printf "\n[ Failures under -v ]\n"
if [ "$(id -u)" -ne 0 ] && [ -e /usr/bin/env ] && [ ! -O /usr/bin/env ]; then
    for o in -v -c -fv -fc; do run_cmp "$o, a mode that cannot be changed" $o 700 /usr/bin/env; done
else
    skip_test "-v on a file of another user (running as its owner)"
fi
if [ "$(id -u)" -ne 0 ]; then
    for o in -Rv -Rfv -Rc; do run_tree "$o, a directory that cannot be read" 'mkdir z; chmod 000 z' $o 000 z; done
fi
run_cmp "--re (ambiguous)"         --re x
# with POSIXLY_CORRECT, what follows the first operand is not an option
POSIXLY_CORRECT=1; export POSIXLY_CORRECT
run_tree "POSIXLY_CORRECT: -v after MODE is a file" ': > f; : > ./-v; chmod 666 f ./-v' 600 f -v
unset POSIXLY_CORRECT
print_summary
