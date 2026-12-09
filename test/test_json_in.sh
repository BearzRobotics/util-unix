#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# test_json_in.sh - --json-in of chmod, chown, chgrp and chcon (not in GNU), and the
# description files in data/structured (decision 0007). Needs python3.
# a memory-limited scope of its own, so a runaway case cannot take the caller down
[ "${TEST_CONTAINED:-}" = "cg:$(cat /proc/self/cgroup 2>/dev/null)" ] || exec sh "$(dirname "$0")/contain.sh" sh "$0" "$@"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="${OURS_DIR:-$ROOT/zig-out/bin}"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
W="$(mktemp -d)" || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1

uid=$(id -u); gid=$(id -g)
: > a; : > "sp ace"; : > ./-; : > "$(printf 'bad\377')"
chmod 644 a "sp ace" ./- bad*
modes() { stat -c %a a "sp ace" ./- bad* | tr '\n' ' '; }

records='{"path":"a"}
{"path":"sp ace"}
{"path":"-"}
{"path":"x","path_bytes":"626164ff"}
{"path":"total","total":true}'
printf '%s\n' "$records" | "$BIN/chmod" --json-in 600 && [ "$(modes)" = "600 600 600 600 " ] && ok "chmod --json-in" || bad "chmod --json-in"
printf '%s\n' "$records" | "$BIN/chmod" --json-in -x,u+x && [ "$(modes)" = "700 700 700 700 " ] && ok "chmod with an option mode" || bad "chmod with an option mode"
chmod 640 a
printf '{"path":"sp ace"}' | "$BIN/chmod" --reference=a --json-in && [ "$(stat -c %a "sp ace")" = 640 ] && ok "chmod --reference --json-in" || bad "chmod --reference --json-in"

for prog in chown chgrp; do
    spec=$gid; [ $prog = chown ] && spec=$uid:$gid
    out=$(printf '%s\n' "$records" | "$BIN/$prog" -v --json-in "$spec") && [ "$(printf '%s\n' "$out" | wc -l)" = 4 ] && ok "$prog --json-in" || bad "$prog --json-in: $out"
    printf '{"path":"a"}' | "$BIN/$prog" --reference=a --json-in && ok "$prog --reference --json-in" || bad "$prog --reference --json-in"
done

for cmd in "chmod --json-in 600" "chown --json-in $uid" "chgrp --json-in $gid"; do
    name=${cmd%% *}
    out=$(printf '[]' | "$BIN/"$cmd 2>&1) && [ -z "$out" ] && ok "$name: no records, nothing to do" || bad "$name: no records: $out"
    out=$(printf '{"path":"a"}' | "$BIN/"$cmd a 2>&1) && bad "$name: operands beside the option" || ok "$name: operands beside the option are refused"
done
chmod 644 a
printf '{"path":"a"}\n{"name":"b"}\n' | "$BIN/chmod" --json-in 600 2>/dev/null
[ $? = 1 ] && [ "$(stat -c %a a)" = 644 ] && ok "a bad record changes nothing" || bad "a bad record changes nothing"
printf '{"path":"a"}' | "$BIN/chmod" --json-in nonsense 2>/dev/null
[ $? = 1 ] && ok "the mode is still checked" || bad "the mode is still checked"

# chcon: no SELinux is needed to see that the records are read and checked
out=$(printf '[]' | "$BIN/chcon" --json-in a:b:c:d 2>&1) && [ -z "$out" ] && ok "chcon: no records, nothing to do" || bad "chcon: no records: $out"
out=$(printf '{"path":"a"}' | "$BIN/chcon" --json-in a:b:c:d a 2>&1) && bad "chcon: operands beside the option" || { [ $? = 1 ] && ok "chcon: operands beside the option are refused" || bad "chcon: operands status"; }
out=$(printf '{"path":"sp ace"}\n{"path":"total","total":true}\n' | "$BIN/chcon" --json-in a:b:c:d 2>&1); rc=$?
[ $rc = 1 ] && case $out in *"sp ace"*) true;; *) false;; esac && ok "chcon --json-in reads the files from the records" || bad "chcon --json-in reads the records: $rc $out"
out=$(printf '{"path":"a"}\n{"name":"b"}\n' | "$BIN/chcon" --json-in a:b:c:d 2>&1); rc=$?
[ $rc = 1 ] && case $out in *"record 2"*) true;; *) false;; esac && ok "chcon: a bad record is refused before any file is touched" || bad "chcon: bad record: $rc $out"
out=$(printf '{"path":"b\\ufffd"}' | "$BIN/chcon" --json-in a:b:c:d 2>&1); rc=$?
[ $rc = 1 ] && case $out in *"path_bytes"*) true;; *) false;; esac && ok "chcon: U+FFFD without path_bytes is refused" || bad "chcon: U+FFFD: $rc $out"
out=$(printf '{"path":"a"}' | "$BIN/chcon" --json-in 2>&1); [ $? = 1 ] && ok "chcon: --json-in still needs a context" || bad "chcon: no context: $out"
out=$(printf '{"path":"a"}' | "$BIN/chcon" --json-in -t type_t 2>&1); rc=$?
[ $rc = 1 ] && case $out in *"missing operand"*) false;; *) true;; esac && ok "chcon: components stand without file operands" || bad "chcon: components: $rc $out"
out=$(printf '{"path":"a"}' | "$BIN/chcon" --json-in --reference=nosuch 2>&1); rc=$?
[ $rc = 1 ] && case $out in *"nosuch"*) true;; *) false;; esac && ok "chcon: --reference stays an argument" || bad "chcon: --reference: $rc $out"

python3 - "$ROOT" "$BIN" <<'PY' && ok "description files match the programs" || bad "description files match the programs"
import json, os, pathlib, shutil, subprocess, sys

root, bin_dir = sys.argv[1:3]
build = pathlib.Path(root, "build.zig").read_text()
listed = sorted(x.strip().strip('"') for x in build.split("const described = [_][]const u8{")[1].split("}")[0].split(",") if x.strip())
files = sorted(p.stem for p in pathlib.Path(root, "data/structured").glob("*.json"))
bad = [] if listed == files else ["build.zig does not install every description"]
for name in files:
    d = json.loads(pathlib.Path(root, "data/structured", name + ".json").read_text())
    prog = os.path.join(bin_dir, name)
    help_text = subprocess.run([prog, "--help"], capture_output=True, text=True).stdout
    if d["command"] != name or d["version"] != 1 or not all(m in help_text for m in d["identify"]):
        bad.append(name + ": identify")
    if not d["identify"]:
        bad.append(name + ": identify is empty")
    # a program of the same name elsewhere in PATH (GNU's) must not be taken for ours
    path = [x for x in os.environ.get("PATH", "").split(":") if x and os.path.realpath(x) != os.path.realpath(bin_dir)]
    other = shutil.which(name, path=":".join(path))
    if other and os.path.realpath(other) != os.path.realpath(prog):
        try:
            theirs = subprocess.run([other, "--help"], capture_output=True, text=True, timeout=10).stdout
        except Exception:
            theirs = ""
        if d["identify"] and all(m in theirs for m in d["identify"]):
            bad.append(name + ": identify also matches " + other)
    if "json_args" in d and "columns" in d:
        r = subprocess.run([prog, *d["json_args"]], capture_output=True, text=True)
        value = json.loads(r.stdout)
        records = value if isinstance(value, list) else [value]
        if r.returncode or any(c not in rec for rec in records for c in d.get("columns", [])):
            bad.append(name + ": columns")
for line in bad:
    print(line)
sys.exit(1 if bad else 0)
PY

printf ' json-in: %d/%d passed\n' "$pass" $((pass + fail))
[ "$fail" = 0 ]
