# NAME

id - print real and effective user and group IDs

# SYNOPSIS

    id [OPTION]... [USER]...

# DESCRIPTION

Prints user and group information for each USER (a name, or a decimal uid when no user has that name) or, with none, for the calling process. Without options it prints `uid=N(name) gid=N(name) [euid=...] [egid=...] groups=N(name),...`; the effective group is listed first. Names come from /etc/passwd and /etc/group, then from the name service cache daemon (nscd, nsncd or unscd) if one is running.

# OPTIONS

**-u**, **--user**, **-g**, **--group**, **-G**, **--groups**
: Print only the effective user id, group id, or all group ids. Only one may be given.

**-n**, **--name**
: Print a name instead of a number (needs **-u**, **-g** or **-G**).

**-r**, **--real**
: Print the real instead of the effective id.

**-z**, **--zero**
: Delimit entries with NUL (not allowed in the default format).

**-a**
: Ignored.

**-Z**, **--context**
: Print only the security context of the process. Refused unless SELinux is enabled, and with a USER operand. On a SELinux system the default format ends in `context=...` (not for a USER, nor with `POSIXLY_CORRECT`).

**--json**: print one JSON object per operand (not in GNU): uid, user, gid, group, euid, euser, egid, egroup, and groups as a list of {id, name}; a name the database lacks is null. Cannot be combined with -u, -g, -G, -n, -r, -z or -Z.

**--help**, **--version**
: Print and exit 0.

# OPERANDS

*USER*: zero or more. With several users each is described on its own line.

# OUTPUT

One line per user. With **-n**, an id that has no name is printed as a number and a warning `id: cannot find name for group ID N` goes to standard error just before it (exit 1). In the default format an unnamed id is simply printed without a name.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure, including a usage error. Processing continues with the next operand after an error on one of them. |


# ENVIRONMENT

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `id` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.
: With it set, the default output also omits the security context.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether file names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/etc/passwd, /etc/group
: User and group names; a user not found there is looked up through the name service cache daemon (nscd, nsncd, unscd) when its socket /var/run/nscd/socket exists.

/proc/mounts, /proc/self/attr/current
: Used for **-Z** and the context shown in the default output on an SELinux system.

# EXAMPLES

    id
    id -un
    id -Gn alice

Names of all groups of the current user, then of another user, one group per NUL-terminated item for `xargs -0`:

    id -Gn
    id -Gn root
    id -G -z

# DIAGNOSTICS

`id: 'X': no such user`; `id: cannot print "only" of more than one choice`; `id: printing only names or real IDs requires -u, -g, or -G`; `id: option --zero not permitted in default format`.

# SECURITY CONSIDERATIONS

Read-only; needs no privileges.

# CONCURRENCY AND ATOMICITY

Reads the account files once per run. The list of supplementary groups of the calling process comes from getgroups(2).

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh). Other Unix-like systems are not supported yet: only Linux has been exercised.

Standards and references

See docs/compatibility/id.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

The SELinux paths have not been run on a system with a policy. The number of supplementary groups is limited only by the kernel (65536); a 1503-group process was tested in a VM. See docs/compatibility/id.md.

# PERFORMANCE

Dominated by process start-up. Measured on 2026-11-07 against GNU id 9.7 (docs/benchmarks/2026-11-07.md): 0.08-0.18 of GNU's cycles, wall 0.45-0.63. The binary is about 6 times larger. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

`id: 'NAME': no such user`
: NAME is in neither /etc/passwd nor the name service. Check with `getent passwd NAME`. Status 1; later operands are still processed.

`id: --context (-Z) works only on an SELinux-enabled kernel`
: The kernel has no SELinux policy loaded (AppArmor is not SELinux). Omit **-Z**.

# SEE ALSO

groups(1), passwd(5), group(5), getgroups(2)

# DIFFERENCES FROM GNU

For a numeric user ID that does not exist, GNU id 9.7 prints "id: 'N': no such user: No such file or directory" (the second part is a stale errno, not information). This id prints "id: 'N': no such user". Standard output and the exit status (1) are the same. See decision 0008.

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

