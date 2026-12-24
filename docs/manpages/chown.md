# NAME

chown - change file owner and group

# SYNOPSIS

    chown [OPTION]... [OWNER][:[GROUP]] FILE...

    chown [OPTION]... --reference=RFILE FILE...

# DESCRIPTION

Changes the owner and/or group of each FILE. OWNER and GROUP are names or decimal ids; "OWNER:" also sets the group to OWNER's login group; a missing part is left unchanged. A part that names an existing user or group is that user or group even if it looks like a number; a leading "+" forces the numeric reading. Names are looked up in /etc/passwd and /etc/group, then in the name service cache daemon (nscd, nsncd or unscd) if one is running.

# OPTIONS

**-c**, **--changes**, **-v**, **--verbose**, **-f**, **--silent**, **--quiet**
: As for chmod(1).

**--dereference**, **-h**, **--no-dereference**
: Affect the referent of a symbolic link (default) or the link itself.

**--from**=*CURRENT_OWNER:CURRENT_GROUP*
: Change a file only if its current owner and/or group match; an omitted part is not required to match.

**--preserve-root**, **--no-preserve-root**, **--reference**=*RFILE*, **-R**, **-H**, **-L**, **-P**
: As for chmod(1), except that **-P** is the default traversal.

**--help**, **--version**
: Print and exit 0.

**--json-in**
: Take the files from JSON records on standard input, one array or one object per line, as `ls --json` and `find -json` of util-core write them: each file is `path_bytes` if the record has it, else `path`; records with `"total":true` are skipped. Every record is checked first, and a bad one means nothing is changed; a `path` containing U+FFFD with no `path_bytes` is refused. No records, nothing to do. It cannot be combined with file operands. Nothing is read as JSON without this option. Not in GNU chown.

# OPERANDS

*OWNER[:GROUP]* (omitted with **--reference**) and one or more *FILE*.

# OUTPUT

Standard output: with **-c** or **-v**, `changed ownership of 'NAME' from OLD to NEW`, `ownership of 'NAME' retained as OWNER` or `failed to change ownership of ...`. Standard error: diagnostics, including a warning for the old "OWNER.GROUP" separator.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure, including a usage error. Processing continues with the next operand after an error on one of them. |


# ENVIRONMENT

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `chown` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether file names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/etc/passwd, /etc/group
: Looked up for names; a name not found there is asked of the name service cache daemon at /var/run/nscd/socket if it exists.

# EXAMPLES

    chown alice:staff report.txt
    chown -R --from=root:root alice /srv/data
    chown -h alice link

# DIAGNOSTICS

`chown: invalid user: 'X'` / `invalid group`: no such name and not a number; exit 1.

`chown: changing ownership of 'F': Operation not permitted`: only a privileged process may give files away.

# SECURITY CONSIDERATIONS

Privileged operation: changing owners normally needs root (CAP_CHOWN). Changes are made through fchownat relative to open directories so a path swapped for a symbolic link during a walk cannot redirect them.

# CONCURRENCY AND ATOMICITY

Not atomic across files. A directory is processed after its contents (post-order), as fts does for chown.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh). Other Unix-like systems are not supported yet: only Linux has been exercised.

Standards and references

See docs/compatibility/chown.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

Accounts that exist only in LDAP, SSSD or systemd-userdb are seen only through a running name service cache daemon. See docs/compatibility/chown.md.

# PERFORMANCE

Measured on 2026-11-07 against GNU chown 9.7 (docs/benchmarks/2026-11-07.md): recursive ownership changes over 10,000 files used about half of GNU's cycles (0.43-0.54) with wall time 0.71-0.89 of GNU's. The binary is about 4.4 times larger. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

`chown: invalid user: 'X'`
: No such user in /etc/passwd or the cache daemon, and X is not a number. Check with `getent passwd X`. Status 1, nothing changed.

`changing ownership of 'F': Operation not permitted`
: Only root (CAP_CHOWN) may give a file away. Rerun with sudo. Status 1; other files are still processed, so a rerun after the fix is safe.

`it is dangerous to operate recursively on '/'`
: **-R** on the root directory is refused only with **--preserve-root**; there is no safeguard by default. Add **--preserve-root** to scripts that build the path from a variable that may be empty.

Recovery after a wrong `chown -R`
: Nothing records the old owners. Before a bulk change, save them: `find DIR -printf '%U:%G %p\n' > owners.txt` (or `chown --reference` from a good copy). Use **-c** or **-v** to log changes.

# SEE ALSO

chgrp(1), chmod(1), passwd(5), group(5), chown(2)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

