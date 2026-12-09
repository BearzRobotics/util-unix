#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# test_json_more.sh - --json of groups, getent, pinky and stty (not in GNU;
# decision 0007): the JSON parses, agrees with the text output, and the error
# cases. Needs python3. stty needs a pseudo-terminal, made with python's pty.
[ "${TEST_CONTAINED:-}" = "cg:$(cat /proc/self/cgroup 2>/dev/null)" ] || exec sh "$(dirname "$0")/contain.sh" sh "$0" "$@"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="${OURS_DIR:-$ROOT/zig-out/bin}"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "PASS $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
if ! command -v python3 >/dev/null 2>&1; then echo "SKIP json_more (python3 needed)"; exit 0; fi
W="$(mktemp -d)" || exit 1
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 1

# a python check: reads JSON lines on stdin; the arguments say what to compare
chk() { python3 -I -c "$1" "${@:2}" 2>&1; }

# --- groups
me=$(id -un)
text=$("$BIN/groups" "$me" root)
json=$("$BIN/groups" --json "$me" root)
printf '%s\n' "$json" | python3 -I -c '
import json, sys
rows = [json.loads(l) for l in sys.stdin]
text = sys.argv[1].splitlines()
assert len(rows) == len(text) == 2, rows
for r, t in zip(rows, text):
    user, names = t.split(" : ")
    assert r["user"] == user and [g["name"] for g in r["groups"]] == names.split(" "), (r, t)
    assert all(isinstance(g["gid"], int) for g in r["groups"])
' "$text" && ok "groups --json agrees with the text form" || bad "groups --json agrees with the text form"
"$BIN/groups" --json | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read()); assert r["user"] and r["groups"] and "gid" in r["groups"][0]' && ok "groups --json without operands" || bad "groups --json without operands"
out=$("$BIN/groups" --json root nosuch-user-x "$me" 2>"$W/err"); rc=$?
[ $rc = 1 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 2 ] && grep -q "no such user" "$W/err" && ok "groups --json: an unknown user costs only its line" || bad "groups --json: an unknown user"
[ "$("$BIN/groups" --json=x 2>&1 >/dev/null | head -c 6)" = "groups" ] && ok "groups --json takes no value" || bad "groups --json takes no value"
"$BIN/groups" --help | grep -q -e '--json .*(not in GNU)$' && ok "groups --help lists --json" || bad "groups --help lists --json"

# --- getent, on the real databases (files, and whatever the daemon adds)
g=$("$BIN/getent" passwd root)
"$BIN/getent" --json passwd root | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read())
f = sys.argv[1].split(":")
assert [r[k] for k in ("name","password","gecos","dir","shell")] == [f[0],f[1],f[4],f[5],f[6]], r
assert r["uid"] == int(f[2]) and r["gid"] == int(f[3]) and list(r) == ["name","password","uid","gid","gecos","dir","shell"], r
' "$g" && ok "getent --json passwd" || bad "getent --json passwd"
g=$("$BIN/getent" group root)
"$BIN/getent" --json group root | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read())
f = sys.argv[1].split(":")
assert r["name"] == f[0] and r["gid"] == int(f[2]) and r["members"] == [m for m in f[3].split(",") if m], r
' "$g" && ok "getent --json group" || bad "getent --json group"
n=$("$BIN/getent" passwd | wc -l)
[ "$("$BIN/getent" --json passwd | wc -l)" = "$n" ] && ok "getent --json lists every entry, one per line" || bad "getent --json lists every entry"
out=$("$BIN/getent" --json passwd no-such-user-x); rc=$?
[ $rc = 2 ] && [ -z "$out" ] && ok "getent --json: not found prints nothing, status 2" || bad "getent --json: not found"
out=$("$BIN/getent" --json passwd root no-such-user-x root); rc=$?
[ $rc = 2 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 2 ] && ok "getent --json: found keys still print" || bad "getent --json: mixed keys"
out=$("$BIN/getent" --json netgroup 2>&1); rc=$?
[ $rc = 3 ] && ok "getent --json netgroup cannot be listed (status 3)" || bad "getent --json netgroup: $rc"
"$BIN/getent" --json nosuchdb >/dev/null 2>&1; [ $? = 1 ] && ok "getent --json: unknown database, status 1" || bad "getent --json: unknown database"
for db in hosts services protocols networks rpc ethers aliases gshadow shadow ahosts; do
    "$BIN/getent" --json $db 2>/dev/null | python3 -I -c '
import json, sys
for l in sys.stdin: assert isinstance(json.loads(l), dict)' && ok "getent --json $db parses" || bad "getent --json $db parses"
done
"$BIN/getent" --json services http | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read())
assert r["name"] == "http" and r["port"] == 80 and r["protocol"] == "tcp" and isinstance(r["aliases"], list), r' && ok "getent --json services http" || bad "getent --json services http"
"$BIN/getent" --json hosts localhost | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read())
assert r["address"] in ("127.0.0.1", "::1") and r["name"] == "localhost" and isinstance(r["aliases"], list), r' && ok "getent --json hosts localhost" || bad "getent --json hosts localhost"
"$BIN/getent" --json protocols tcp | python3 -I -c '
import json, sys
r = json.loads(sys.stdin.read()); assert r["name"] == "tcp" and r["number"] == 6, r' && ok "getent --json protocols tcp" || bad "getent --json protocols tcp"

# --- pinky
"$BIN/pinky" --json | python3 -I -c '
import json, sys
rows = json.loads(sys.stdin.read())
assert isinstance(rows, list)
for r in rows:
    for k in ("user","name","line","mesg","idle","pid","host","time"): assert k in r, (k, r)
    assert isinstance(r["time"], int) and r["mesg"] in "+-?"
' && ok "pinky --json: an array of sessions" || bad "pinky --json: an array of sessions"
n=$("$BIN/pinky" -f | wc -l)
[ "$("$BIN/pinky" --json | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')" = "$n" ] && ok "pinky --json has the sessions of the text form" || bad "pinky --json count"
[ "$("$BIN/pinky" --json no-such-user-x | tr -d '\n')" = "[]" ] && ok "pinky --json USER: no session, an empty array" || bad "pinky --json USER"
"$BIN/pinky" -l --json root no-such-user-x | python3 -I -c '
import json, sys
a, b = [json.loads(l) for l in sys.stdin]
assert a["user"] == "root" and a["dir"] and a["shell"] and "project" in a and "plan" in a, a
assert b == {"user":"no-such-user-x","name":None,"dir":None,"shell":None,"project":None,"plan":None}, b
' && ok "pinky -l --json: one object per user" || bad "pinky -l --json"
mkdir home; printf 'my "project"\n' > home/.project; printf 'plan A\nplan B\n' > home/.plan
"$BIN/pinky" -l --json "$me" >/dev/null && ok "pinky -l --json runs for the caller" || bad "pinky -l --json caller"
"$BIN/pinky" --json -l 2>/dev/null; [ $? = 1 ] && ok "pinky -l --json needs a user" || bad "pinky -l --json needs a user"
"$BIN/pinky" --help | grep -q -e '--json .*(not in GNU)$' && ok "pinky --help lists --json" || bad "pinky --help lists --json"

# --- stty, on a pseudo-terminal
cat > "$W/pty.py" <<'PY'
import os, pty, subprocess, sys
exe, *args = sys.argv[1:]
m, s = pty.openpty()
p = subprocess.run([exe, *args], stdin=s, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
sys.stdout.write(p.stdout.decode())
sys.stderr.write(p.stderr.decode())
sys.exit(p.returncode)
PY
python3 -I "$W/pty.py" "$BIN/stty" --json > "$W/stty.json" 2>"$W/err"; rc=$?
python3 -I "$W/pty.py" "$BIN/stty" -a > "$W/stty.txt"
python3 -I -c '
import json, re, sys
r = json.load(open(sys.argv[1])); text = open(sys.argv[2]).read()
assert len(open(sys.argv[1]).read().splitlines()) == 1
sp = re.search(r"speed (\d+) baud", text)
assert r["speed"] == int(sp.group(1)), r["speed"]
m = re.search(r"rows (\d+); columns (\d+)", text)
assert (r["rows"], r["columns"]) == (int(m.group(1)), int(m.group(2)))
assert str(r["line"]) == re.search(r"line = (\d+);", text).group(1)
for name, shown in re.findall(r"(\w+) = (\S+?);", text):
    if name in r["special"]:
        want = None if shown == "<undef>" else shown
        assert r["special"][name] == want, (name, shown, r["special"][name])
assert re.search(r"min = (\d+); time = (\d+);", text).groups() == (str(r["min"]), str(r["time"]))
for flag, v in r["flags"].items():
    assert isinstance(v, bool)
    on = re.search(r"(?<![-\w])" + flag + r"(?!\w)", text) is not None
    off = re.search(r"(?<!\w)-" + flag + r"(?!\w)", text) is not None
    assert on != off and on == v, (flag, v)
for v in r["values"]:
    assert re.search(r"(?<![-\w])" + v + r"(?!\w)", text), v
' "$W/stty.json" "$W/stty.txt" && [ $rc = 0 ] && ok "stty --json agrees with stty -a" || bad "stty --json agrees with stty -a: $(cat "$W/err")"
python3 -I "$W/pty.py" "$BIN/stty" --json -a | cmp -s - "$W/stty.json" && ok "stty --json -a is the same as --json" || bad "stty --json -a"
python3 -I "$W/pty.py" "$BIN/stty" --json -g >/dev/null 2>"$W/err"; [ $? = 1 ] && grep -q -e '-g' "$W/err" && ok "stty --json -g is refused" || bad "stty --json -g is refused"
python3 -I "$W/pty.py" "$BIN/stty" --json -echo >/dev/null 2>"$W/err"; [ $? = 1 ] && grep -q "may not be set" "$W/err" && ok "stty --json with a setting is refused" || bad "stty --json with a setting is refused"
"$BIN/stty" --json </dev/null >"$W/out" 2>"$W/err"; [ $? = 1 ] && [ ! -s "$W/out" ] && grep -q "stty:" "$W/err" && ok "stty --json: not a terminal, text error, status 1" || bad "stty --json: not a terminal"
"$BIN/stty" --help | grep -q -e '--json .*(not in GNU)$' && ok "stty --help lists --json" || bad "stty --help lists --json"

printf ' json_more: %d/%d passed\n' "$pass" $((pass + fail))
[ "$fail" = 0 ]
