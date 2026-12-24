# NAME

getent - get entries from administrative databases

# SYNOPSIS

    getent [OPTION...] database [key ...]

# DESCRIPTION

Looks up each key in the named database and prints the matching entries in the same format as glibc's getent; with no key it lists the whole database where that is possible. On a glibc system the entries come from the name services, in the order /etc/nsswitch.conf gives (files, DNS, mDNS, LDAP, systemd and so on). A musl build reads the files under /etc, asking the C library's resolver for a host name /etc/hosts does not hold, and asking the name service cache daemon (nscd, nsncd or unscd) for a passwd, group or initgroups key the files do not hold.

# OPTIONS

**-s**, **--service**=*CONFIG*
: Service configuration; only "files" returns anything.

**-A**, **--no-addrconfig**, **-i**, **--no-idn**
: Accepted and ignored.

**--json**
: Print each entry found as one JSON object on a line, with the database's fields as keys (not in GNU). A key not found prints nothing and the exit status is as without the option (2). Keys by database: passwd `name`, `password`, `uid`, `gid`, `gecos`, `dir`, `shell`; group `name`, `password`, `gid`, `members` (a list); shadow `name`, `password`, `last_change`, `min`, `max`, `warn`, `inactive`, `expire`, `flag` (numbers, null where the field is empty); gshadow `name`, `password`, `admins`, `members` (lists); hosts `address`, `name`, `aliases`; ahosts, ahostsv4, ahostsv6 `address`, `name`, `types` (one object per address, not one line per socket type); services `name`, `port`, `protocol`, `aliases`; protocols and rpc `name`, `number`, `aliases`; networks `name`, `address`, `aliases`; ethers `address`, `name`; aliases `name`, `members`; initgroups `user`, `gids`. netgroup cannot be listed, with or without the option.

**-?**, **--help**, **--usage**, **-V**, **--version**
: Print and exit 0.

Databases: ahosts ahostsv4 ahostsv6 aliases ethers group gshadow hosts initgroups netgroup networks passwd protocols rpc services shadow.

# OPERANDS

*database*, then zero or more *key*s.

# LOOKUP ORDER

    getent DATABASE KEY
          |
          v
    read /etc/DATABASE ------ key found? --yes--> print entry, status 0
                                  |
                                  no
                                  v
    passwd, group or initgroups,  socket /var/run/nscd/socket present?
                                  |no                  |yes
                                  v                    v
                         status 2 (not found)   ask nscd/nsncd/unscd
                                                found: print, status 0
                                                else:  status 2

With no key the whole file is listed, with status 0 even when it is empty, missing or unreadable; `ethers`, `initgroups` and `netgroup` cannot be listed (status 3).

A key of `ahosts*` that is an address answers for itself, without the file: any form `inet_aton` reads (`127.1`, `0x7f.1`), or IPv6 with an optional `%interface`. `hosts` does the same for the short forms written with digits and dots.

# OUTPUT

Entries on standard output, one per line, in glibc's formats. Errors on standard error.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | All keys found (or the database listed). |
| 1 | Usage error or unknown database. |
| 2 | At least one key not found. |
| 3 | Enumeration not supported for that database. |
| 64 | Invalid option. |


# ENVIRONMENT

None. getent reads no environment variable; its sources are the files below and, for accounts, the name service cache daemon. **-A**, **-i** and their long forms are accepted for glibc compatibility and ignored. **-s** *CONFIG* accepts only the `files` service (also `DATABASE:files`); any other service answers nothing, as a service with no entries would (status 2).

# FILES

/etc/passwd, /etc/group, /etc/shadow, /etc/gshadow, /etc/hosts, /etc/networks, /etc/protocols, /etc/services, /etc/rpc, /etc/ethers, /etc/aliases
: The file behind each database of the same name; `ahosts*` and `hosts` use /etc/hosts and `initgroups` uses /etc/group. `netgroup` has no source: a lookup finds nothing (status 2) and enumeration is not supported (status 3).

/var/run/nscd/socket
: Asked, for a passwd or group key that the file does not have, when the socket exists (nscd, nsncd, unscd). The file is always read first; the daemon is not asked when a database file was given for testing.

A query that is not by file (the DNS, LDAP, NIS) is not made except through nscd.

# EXAMPLES

    getent passwd root
    getent group 0 100

Look up several keys; the status is 2 when any is missing, but the others are still printed:

    getent passwd root nosuch; echo $?

Ask the files only (`-s files`):

    getent -s files passwd root

# DIAGNOSTICS

`Unknown database: X`; `Enumeration not supported on X`.

# SECURITY CONSIDERATIONS

Reading shadow and gshadow needs privilege; as an ordinary user they read as empty.

# CONCURRENCY AND ATOMICITY

None.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build and the unit tests also passed natively on Alpine 3.22 (musl), which CI repeats (scripts/ci-musl.sh); it has no reference command for this one, so the comparison suite runs on glibc only. Other Unix-like systems are not supported yet: only Linux has been exercised.

Standards and references

See docs/compatibility/getent.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

Answers that glibc gets from a non-file source differ ("not found"). See docs/compatibility/getent.md.

# PERFORMANCE

Measured on 2026-11-07 against glibc 2.43 getent (docs/benchmarks/2026-11-07.md): 0.08-0.23 of its cycles, wall 0.49-0.82. The programs measured read the files only and were static, which is no longer so on glibc (decision 0014); the figures have not been measured again. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

Status 2 for a key that exists
: getent reads files and nscd only; a name that lives in LDAP or the DNS and that no cache daemon serves is "not found". Start nscd/nsncd, or use `getent` from glibc.

Status 3
: Enumeration (no key) is not supported for that database: `netgroup`; `getent hosts` and `getent passwd` do list. Give a key.

Status 64
: An invalid option; run `getent --usage`. Note this differs from the usage error of an unknown database, which is 1.

# SEE ALSO

passwd(5), group(5), services(5), hosts(5), nsswitch.conf(5)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

