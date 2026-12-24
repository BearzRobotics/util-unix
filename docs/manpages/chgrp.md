# NAME

chgrp - change group ownership

# SYNOPSIS

    chgrp [OPTION]... GROUP FILE...

    chgrp [OPTION]... --reference=RFILE FILE...

# DESCRIPTION

Changes the group of each FILE to GROUP (a name or a decimal id), or to that of RFILE. Shares its engine and options with chown(1); see that page for the option list. GROUP is looked up as chown(1) looks names up.

# OPTIONS

**-c**, **--changes**
: Like **-v**, but report only the files whose group actually changed.

**-v**, **--verbose**
: Report every file processed on standard output.

**-f**, **--silent**, **--quiet**
: Suppress most error messages. The exit status still shows failure.

**--dereference**, **-h**, **--no-dereference**
: Affect the file a symbolic link points to (the default), or the link itself (**-h**, useful only where a link's group can be changed).

**--from**=*CURRENT_OWNER:CURRENT_GROUP*
: Change a file only if its current owner and/or group match; an omitted part is not required to match. Either part may be a name or a number.

**--preserve-root**, **--no-preserve-root**
: With **-R**, refuse to operate on "/" (default: **--no-preserve-root**).

**--reference**=*RFILE*
: Use the group of RFILE (always dereferenced) instead of GROUP.

**-R**, **--recursive**
: Operate on directories and their contents recursively.

**-H**, **-L**, **-P**
: With **-R**: follow a symbolic link named on the command line only (**-H**), follow every link to a directory (**-L**), or follow none (**-P**, the default). The last one given wins.

**--help**, **--version**
: Print help or version information on standard output and exit 0.

Unambiguous abbreviations of long options are accepted (`--ref=F`).

**--json-in**
: Take the files from JSON records on standard input, one array or one object per line, as `ls --json` and `find -json` of util-core write them: each file is `path_bytes` if the record has it, else `path`; records with `"total":true` are skipped. Every record is checked first, and a bad one means nothing is changed; a `path` containing U+FFFD with no `path_bytes` is refused. No records, nothing to do. It cannot be combined with file operands. Nothing is read as JSON without this option. Not in GNU chgrp.

# OPERANDS

*GROUP* (omitted with **--reference**) and one or more *FILE*.

# OUTPUT

As chown(1), with "group" wording: `changed group of 'NAME' from OLD to NEW` or `group of 'NAME' retained as GROUP`.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure, including a usage error. Processing continues with the next operand after an error on one of them. |


# ENVIRONMENT

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `chgrp` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether file names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/etc/passwd, /etc/group
: Looked up for names; a name not found there is asked of the name service cache daemon at /var/run/nscd/socket if it exists.

# EXAMPLES

    chgrp staff notes.txt
    chgrp -R 1000 build/

# DIAGNOSTICS

`chgrp: invalid group: 'X'`; `chgrp: changing group of 'F': Operation not permitted`.

# SECURITY CONSIDERATIONS

A non-root user may change a file only to a group they belong to. Same walk safety as chown(1).

# CONCURRENCY AND ATOMICITY

As chown(1).

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh). Other Unix-like systems are not supported yet: only Linux has been exercised.

Standards and references

See docs/compatibility/chgrp.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

See chown(1) and docs/compatibility/chgrp.md.

# PERFORMANCE

Measured on 2026-11-07 against GNU chgrp 9.7 (docs/benchmarks/2026-11-07.md): recursive group changes over 10,000 files used 0.45-0.54 of GNU's cycles, with wall time 0.76-0.91 of GNU's. The binary is about 4.7 times larger. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

`chgrp: invalid group: 'X'`
: No such group; check with `getent group X`. Status 1.

`changing group of 'F': Operation not permitted`
: A non-root user may change a file only if they own it and belong to the new group (`id -G`). Status 1; other files are still processed.

Recovery after a wrong `chgrp -R`
: The old groups are not recorded. Save them first: `find DIR -printf '%G %p\n' > groups.txt`.

# SEE ALSO

chown(1), chmod(1), group(5)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

