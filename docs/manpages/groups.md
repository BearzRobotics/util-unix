# NAME

groups - print the groups a user is in

# SYNOPSIS

    groups [OPTION]... [USERNAME]...

# DESCRIPTION

Prints the group names of each USERNAME, or of the calling process with none. Same data as `id -Gn`; with user names each line is prefixed `NAME : `. Unlike id(1), a USERNAME must be a name (a number is not tried). Names come from /etc/passwd and /etc/group, then from the name service cache daemon (nscd, nsncd or unscd) if one is running.

# OPTIONS

**--json**: print one JSON object per USERNAME (or one for the calling process), one per line (not in GNU): `{"user":NAME,"groups":[{"name":..,"gid":N},...]}`, the effective group first as in the text form. `user` is the name asked for, or for the calling process the name of its user (null when the database has none); a group the database has no name for has `"name":null`, and no warning is printed. An unknown USERNAME is reported on standard error as in the text form, exit status 1, and costs only its own line.

**--help**, **--version**: print and exit 0.

# OPERANDS

*USERNAME*: zero or more existing user names.

# OUTPUT

One line per user, group names separated by spaces; an unnamed group is printed as its number with a warning on standard error (exit 1).

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure, including a usage error. Processing continues with the next operand after an error on one of them. |


# ENVIRONMENT

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `groups` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether file names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/etc/passwd, /etc/group, /var/run/nscd/socket
: As for id(1).

# EXAMPLES

    groups
    groups root alice

Groups of another account (read from the databases, so a membership added a minute ago shows):

    groups root

Exit status 1 and a message for an unknown user, while the others are still listed:

    groups root nosuchuser

# DIAGNOSTICS

`groups: 'X': no such user`.

# SECURITY CONSIDERATIONS

Read-only; needs no privileges.

# CONCURRENCY AND ATOMICITY

None beyond reading the account files.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build and the unit tests also passed natively on Alpine 3.22 (musl), which CI repeats (scripts/ci-musl.sh); it has no reference command for this one, so the comparison suite runs on glibc only. Other Unix-like systems are not supported yet: only Linux has been exercised.

Standards and references

See docs/compatibility/groups.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

Same group-count limit as id(1). See docs/compatibility/groups.md.

# PERFORMANCE

Dominated by process start-up. Measured on 2026-11-07 against GNU groups 9.7 (docs/benchmarks/2026-11-07.md): 0.12-0.20 of GNU's cycles, wall 0.66-0.72. The binary is about 7 times larger. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

`groups: 'NAME': no such user`
: As for id(1); check with `getent passwd NAME`. Status 1.

A group is missing from the list
: With no operand groups reports the running process, whose supplementary groups were fixed at login; a group added to /etc/group later appears only after a new login. With a USERNAME it reads the databases, so it shows the new membership at once.

# SEE ALSO

id(1), group(5)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

