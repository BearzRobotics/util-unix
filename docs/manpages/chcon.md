# NAME

chcon - change the SELinux security context of files

# SYNOPSIS

    chcon [OPTION]... CONTEXT FILE...

    chcon [OPTION]... [-u USER] [-r ROLE] [-l RANGE] [-t TYPE] FILE...

    chcon [OPTION]... --reference=RFILE FILE...

    chcon [OPTION]... --json-in CONTEXT < records

# DESCRIPTION

Sets the `security.selinux` attribute of each FILE to CONTEXT, to RFILE's context, or, with **-u -r -t -l**, to the file's current context with those parts replaced. A context is `user:role:type[:range]`.

# OPTIONS

**-u**, **--user=**USER, **-r**, **--role=**ROLE, **-t**, **--type=**TYPE, **-l**, **--range=**RANGE: replace that part of each file's current context.

**--reference=**RFILE: use RFILE's context.

**-R**, **--recursive**: recurse into directories; a directory is changed after its contents.

**-H**: follow a command-line symbolic link to a directory. **-L**: follow every such link. **-P**: follow none (default). The last of the three wins; they matter only with **-R**.

**-h**, **--no-dereference**: change a symbolic link itself. **--dereference**: change what it points to (the default without **-R**).

**-v**, **--verbose**: print `changing security context of 'FILE'` for each file.

**--preserve-root**: refuse **-R** on `/`. **--no-preserve-root**: do not (the default).

**--json-in**: take the files from JSON records on standard input, one array or one object per line, as `ls --json` and `find -json` of util-core write them: each file is `path_bytes` if the record has it, else `path`; records with `"total":true` are skipped. The context (CONTEXT, **--reference**, **-u -r -t -l**) stays an ordinary argument, so with a CONTEXT it is still the one operand. Every record is checked first, and a bad one means nothing is changed; a `path` containing U+FFFD with no `path_bytes` is refused. No records, nothing to do. It cannot be combined with file operands (usage error, status 1). Nothing is read as JSON without this option. Not in GNU chcon.

**--help**, **--version**: print and exit 0.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Every file was changed. |
| 1 | A file could not be examined or changed, or the usage was wrong. |


# ENVIRONMENT

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `chcon` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether file names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/proc/mounts
: Used to detect a mounted selinuxfs.

/proc/self/fd/N
: Used to reach the file being changed by descriptor, so a path swapped during a walk cannot redirect the change.

# EXAMPLES

    chcon system_u:object_r:httpd_sys_content_t:s0 index.html
    chcon -R -t httpd_sys_content_t /srv/www
    chcon --reference=/etc/passwd newfile

# DIAGNOSTICS

`chcon: cannot access 'F': No such file or directory`, `chcon: can't apply partial context to unlabeled file 'F'`, `chcon: failed to change context of 'F' to 'C': Operation not supported`.

# SECURITY CONSIDERATIONS

Changing a context needs the permission the policy requires; the kernel decides. This program does not check a context against a policy. With **-R**, each file below the operand is opened relative to its parent directory and changed through that descriptor, so replacing a directory during the walk does not redirect a change; this needs /proc. The operand's own path, and the links **-L** is asked to follow, are not covered.

# CONCURRENCY AND ATOMICITY

Each file is one attribute write; a recursive run is not atomic.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2), where `security.selinux` is a plain attribute (no SELinux), against GNU coreutils 9.7.

Standards and references

See docs/compatibility/chcon.md. Decision 0006 records why this command is here.

# LIMITATIONS

Behaviour under a loaded policy was not run.

# PERFORMANCE

Dominated by process start-up and the attribute calls. Not benchmarked.

# TROUBLESHOOTING

`chcon: failed to change context of 'F' to 'C': Operation not supported`
: The file system does not store SELinux labels (tmpfs without labeling, some network or FUSE systems), or SELinux is off. Check `ls -Z F` and `mount`.

`Invalid argument`
: CONTEXT is not valid in the loaded policy (a bad user, role or type, or a missing range). Compare with `ls -Z` on a file that has the label you want, or use **--reference**.

A recursive run stopped halfway
: chcon continues after an error on one file and reports status 1 at the end; rerun the same command after fixing the cause, which is safe because setting a label is idempotent.

# SEE ALSO

runcon(1), selinux(8), xattr(7)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

