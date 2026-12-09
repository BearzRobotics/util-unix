# NAME

who - show who is logged in

# SYNOPSIS

    who [OPTION]... [FILE | ARG1 ARG2]

# DESCRIPTION

Lists the login records in FILE (/var/log/wtmp is common). Without FILE it takes the first of: /var/run/utmp, if it has any record; the sessions of systemd-logind or elogind; and the terminals that processes are attached to, as /proc shows them. With ARG1 ARG2 (for example `am i`) it shows only the entry for the terminal on standard input.

# OPTIONS

**-a**, **--all**: **-b -d --login -p -r -t -T -u**.

**-b**, **--boot**: time of last boot. **-d**, **--dead**: dead processes. **-l**, **--login**: login processes. **-p**, **--process**: processes spawned by init. **-r**, **--runlevel**: run level. **-t**, **--time**: last clock change. **-u**, **--users**: users logged in, with idle time and process id.

**-H**, **--heading**: print a heading line.

**-m**: only the entry for standard input's terminal.

**-q**, **--count**: all login names and their number.

**-s**, **--short**: name, line and time (the default).

**-T**, **-w**, **--mesg**, **--message**, **--writable**: add the terminal's message status (`+` writable, `-` not, `?` unknown).

**--lookup**: accepted and ignored (no DNS).

**--json**: print the selected records as a JSON array, one object per line (not in GNU); with **-q**, {"users":[...],"count":n}. Fields: type, user, line, id, pid, host, time (epoch seconds), plus mesg, exit_termination and exit_status, or runlevel and previous, depending on the record type. Column options such as -H and -s do not apply.

**--help**, **--version**: print and exit 0.

# OUTPUT

Columns: name, optional message status, line, time, optional idle (`.` under a minute, `HH:MM`, `old`, `?`), optional pid, host in parentheses. Time is `Nov  7 13:39` in the C and POSIX locales and `2025-11-07 13:39` otherwise (decided from LC_ALL, LC_TIME, LANG).

Times are local, in the zone **TZ** selects: a zone name or file, or a POSIX rule such as `EST5EDT,M3.2.0,M11.1.0`; without it, /etc/localtime. A rule that names daylight saving time but no dates uses today's United States dates for every year (GNU takes older years' dates from the posixrules file), and a malformed value is UTC (GNU uses what it can read of it).

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success (also when FILE is missing or empty). |
| 1 | Usage error, unreadable FILE, or write error. |


# EXAMPLES

    who
    who -aH /var/log/wtmp
    who -q

# DIAGNOSTICS

`who: extra operand 'X'`.

# SECURITY CONSIDERATIONS

When standard output is a terminal, control characters in the file's strings are shown as '?'. Otherwise they are written unchanged, as GNU who writes them.

# CONCURRENCY AND ATOMICITY

The file is read once, whole.

# COMPATIBILITY

Platforms

Linux (`struct utmp` as glibc lays it out: 384 bytes on x86-64, 400 on AArch64, LoongArch 64 and s390x). Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7.

Standards and references

See docs/compatibility/who.md. Decision 0006 records why this command is here.

# LIMITATIONS

The musl C library keeps no utmp, so a musl system has logind's sessions or /proc to go by. Where systemd is the init system, its sessions are the whole list. Otherwise (dinit and others, with or without elogind) every terminal in use is listed under its owner, terminal windows and multiplexer panes included, with no remote host; a console that root holds without `login`, such as the X server's, is left out. Systemd marks its session files private; the supported interfaces need libsystemd or D-Bus.

# PERFORMANCE

Dominated by process start-up. Not benchmarked.

# SEE ALSO

utmp(5), pinky(1)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.7.0 (see build.zig.zon).

