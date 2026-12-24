# NAME

hostname - show or set the system host name

# SYNOPSIS

    hostname [-b] [NAME | -F FILE]

    hostname [-a | -A | -d | -f | -i | -I | -s | -y]

# DESCRIPTION

With no operand prints the host name. With a NAME, or the first non-comment line of FILE, sets it (needs privilege). The display options print part of the name or look it up in /etc/hosts.

# OPTIONS

**-s**, **--short**: the name up to the first dot.

**-f**, **--fqdn**, **--long**: the first name on the /etc/hosts line that lists the host name.

**-d**, **--domain**: what follows the first dot of that name.

**-a**, **--alias**: the other names on that line.

**-i**, **--ip-address**: the IPv4 addresses on the matching lines.

**-y**, **--yp**, **--nis**: the NIS domain name from the kernel.

**-b**, **--boot**: if the host name is empty or `(none)`, set it from /etc/hostname, else `localhost`.

**-F** FILE, **--file** FILE: read the new name from FILE.

**-V**, **--version**, **-h**, **--help**: print and exit. (**-h** and **--help** print the usage and exit 255, as the reference does; **-V** and **--version** exit 0.)

**-I**, **--all-ip-addresses**: every address of the interfaces that are up, other than the loopback and IPv6 link-local ones, each followed by a space.

**-A**, **--all-fqdns**: the /etc/hosts names of those addresses. Addresses the file does not name are left out; the DNS is not asked.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | The change was refused, the file could not be read, or a lookup failed. |
| 255 | Usage error. |


# ENVIRONMENT

None. hostname reads no environment variable. The behavior depends on the name it is run as: `domainname`, `nisdomainname` and `ypdomainname` behave as **-y**, and `dnsdomainname` as **-d**.

# FILES

/etc/hostname
: Read by **-b** (when the host name is empty or `(none)`, it is set from this file, else to `localhost`).

/etc/hosts
: Searched by **-f**, **-d**, **-i**, **-a** and **-A** for the names and addresses of the host; the DNS is never asked.

# EXAMPLES

    hostname
    hostname -s
    hostname -F /etc/hostname

Set the name from a file, as root (an unreadable FILE gives `hostname: No such file or directory`, status 1):

    hostname -F /etc/hostname

# DIAGNOSTICS

`hostname: you must be root to change the host name`, `hostname: Name or service not known` (the name is not in /etc/hosts).

# SECURITY CONSIDERATIONS

Changing the host name needs CAP_SYS_ADMIN in the UTS namespace.

# CONCURRENCY AND ATOMICITY

The change is one system call.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against hostname 3.25.

Standards and references

See docs/compatibility/hostname.md. Decision 0006 records why this command is here.

# LIMITATIONS

Names come from the system's resolver: on glibc whatever /etc/nsswitch.conf names, on musl /etc/hosts, then DNS.

# PERFORMANCE

Dominated by process start-up. Not benchmarked.

# TROUBLESHOOTING

`hostname: you must be root to change the host name`
: Setting the name needs CAP_SYS_ADMIN in the UTS namespace; run with sudo or in a container that grants it. Status 1; nothing was changed.

`hostname: Name or service not known` with **-f** or **-i**
: The host name has no line in /etc/hosts. Add `127.0.1.1 NAME` to /etc/hosts. Status 1.

`hostname: Local domain name not set` with **-y**
: The kernel's NIS domain name is empty (the usual case); set it with `hostname -y NAME` as root or ignore it.

Status 255 after **-h** or **--help**
: Deliberate: the usage text is printed and the status is 255, as the reference implementation does. In a script, use `hostname -V` to test for presence.

# SEE ALSO

hostname(7), gethostname(2), sethostname(2), hosts(5)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

