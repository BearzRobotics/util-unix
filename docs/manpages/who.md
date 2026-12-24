# NAME

who - show who is logged in

# SYNOPSIS

    who [OPTION]... [FILE | ARG1 ARG2]

# DESCRIPTION

Lists the login records in FILE (/var/log/wtmp is common). Without FILE it takes the first of: /var/run/utmp, if it has any record; the sessions of systemd-logind or elogind; and the terminals that processes are attached to, as /proc shows them. With ARG1 ARG2 (for example `am i`) it shows only the entry for the terminal on standard input.

# SOURCES

    who [FILE]
       |
       +-- FILE given ---------------------------> read FILE (utmp format)
       |
       +-- none: /var/run/utmp has a record? ----> use it
       |            | no
       |            v
       +-- logind/elogind sessions found? -------> use /run/systemd/sessions
                    | no
                    v
                use /proc: terminals that processes are attached to

Where systemd is the init system, logind knows every login and /proc is not used. With elogind beside another init, only logins made through its PAM module are known, so the sessions and the /proc terminals are put together. On a musl system with dinit and no elogind, /proc alone is used.

# OPTIONS

**-a**, **--all**: **-b -d --login -p -r -t -T -u**.

**-b**, **--boot**: time of last boot. **-d**, **--dead**: dead processes. **-l**, **--login**: login processes. **-p**, **--process**: processes spawned by init. **-r**, **--runlevel**: run level. **-t**, **--time**: last clock change. **-u**, **--users**: users logged in, with idle time and process id.

**-H**, **--heading**: print a heading line.

**-m**: only the entry for standard input's terminal.

**-q**, **--count**: all login names and their number.

**-s**, **--short**: name, line and time (the default).

**-T**, **-w**, **--mesg**, **--message**, **--writable**: add the terminal's message status (`+` writable, `-` not, `?` unknown).

**--lookup**: show a host by its canonical name.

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


# ENVIRONMENT

**LC_ALL**, **LC_TIME**, **LANG**
: The first that is set decides the time format: `Nov  7 13:39` in the C and POSIX locales, `2025-11-07 13:39` otherwise.

**TZ**
: Time zone for the times shown: a zone name under /usr/share/zoneinfo, a file, or a POSIX rule such as `EST5EDT,M3.2.0,M11.1.0`. Unset: /etc/localtime. A malformed value gives UTC.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/var/run/utmp
: The default record file, used when it holds at least one record. Pass another file (for example /var/log/wtmp) as FILE.

/run/systemd/sessions, /run/systemd/system
: The systemd-logind or elogind session records, used when there is no utmp record.

/proc, /dev, /sys/dev/char
: Last resort: terminals that processes are attached to, with their owners, and the message status of each terminal.

/etc/localtime, /usr/share/zoneinfo
: Time zone data.

# EXAMPLES

    who
    who -aH /var/log/wtmp
    who -q

Count the logged-in users (a `# users=N` line follows the names):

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

# TROUBLESHOOTING

Empty output on a system without utmp
: Not an error. who falls back to logind sessions and then to /proc; if none lists a login the output is empty and the status 0. Try `who -a` and `who /var/log/wtmp`.

A user is missing
: A login that has no utmp record and no logind session is found only through /proc, which is consulted when there is no utmp record and either systemd is not the init system or elogind is beside another init. Under systemd-logind a login that logind does not know is not shown. Compare with `who -a`.

Status 1 with FILE
: FILE exists but cannot be read (permissions) or is not a utmp file. A missing or empty FILE is not an error and gives status 0.

# SEE ALSO

utmp(5), pinky(1)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

