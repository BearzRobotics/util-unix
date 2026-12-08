#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""A stand-in for the name service cache daemon, for test_nscd.sh.

    nscd_mock.py SOCKET COMMAND [ARG...]

Serves a few made-up accounts on SOCKET while COMMAND runs.
"""
import os
import socket
import struct
import subprocess
import sys
import threading

path = sys.argv[1]
USERS = {b"remote": (b"remote", b"x", 70001, 70002, b"Remote User", b"/net/remote", b"/bin/rsh")}
GROUPS = {b"netgrp": (b"netgrp", b"x", 70002, [b"remote", b"other"]), b"extra": (b"extra", b"", 70003, [b"remote"])}
def z(s): return s + b"\0"
def reply(kind, key):
    if kind in (0, 1):
        u = USERS.get(key) if kind == 0 else next((u for u in USERS.values() if str(u[2]).encode() == key), None)
        if u is None: return struct.pack("=iiiiIIiii", 2, 0, 0, 0, 0, 0, 0, 0, 0)
        n, p, uid, gid, g, d, s = u
        head = struct.pack("=iiiiIIiii", 2, 1, len(n)+1, len(p)+1, uid, gid, len(g)+1, len(d)+1, len(s)+1)
        return head + z(n) + z(p) + z(g) + z(d) + z(s)
    if kind in (2, 3):
        gr = GROUPS.get(key) if kind == 2 else next((g for g in GROUPS.values() if str(g[2]).encode() == key), None)
        if gr is None: return struct.pack("=iiiiIi", 2, 0, 0, 0, 0, 0)
        n, p, gid, mem = gr
        out = struct.pack("=iiiiIi", 2, 1, len(n)+1, len(p)+1, gid, len(mem))
        out += b"".join(struct.pack("=I", len(m)+1) for m in mem)
        return out + z(n) + z(p) + b"".join(z(m) for m in mem)
    if kind == 15:
        ids = [g[2] for g in GROUPS.values() if key in g[3]]
        return struct.pack("=iii", 2, 1 if ids else 0, len(ids)) + b"".join(struct.pack("=I", i) for i in ids)
    return None
def serve(c):
    with c:
        head = c.recv(12, socket.MSG_WAITALL)
        if len(head) != 12: return
        version, kind, klen = struct.unpack("=iii", head)
        key = c.recv(klen, socket.MSG_WAITALL).rstrip(b"\0")
        if os.environ.get("MOCK_LOG"): print("mock: type", kind, "key", key, file=sys.stderr, flush=True)
        r = reply(kind, key)
        if r is not None: c.sendall(r)
s = socket.socket(socket.AF_UNIX); s.bind(path); s.listen(16)
def loop():
    while True: threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
threading.Thread(target=loop, daemon=True).start()
sys.exit(subprocess.call(sys.argv[2:]))
