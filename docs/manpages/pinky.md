# NAME

pinky - lightweight finger

# SYNOPSIS

    pinky [-s] [-fwiq] [USER]...

    pinky -l [-bhp] USER...

# DESCRIPTION

Short format (the default) lists the user sessions (found as who(1) finds them), optionally only those of the named users: login, real name, terminal, idle time, login time and remote host. Long format (**-l**) describes the named accounts from /etc/passwd and their .project and .plan files.

# OPTIONS

**-l**: long format. **-s**: short format. The last of the two on the line wins.

A .plan or .project file is shown only if it is a regular file that the account owns or that everyone may read, so that a link in a home directory cannot make **pinky**, run by someone with more rights, print another's private file (GNU pinky prints whatever the path leads to, and waits on a FIFO).

**-b**: omit the directory and shell in long format. **-h**: omit the .project file. **-p**: omit the .plan file.

**-f**: omit the heading line. **-w**: omit the real name. **-i**: omit the real name and the remote host. **-q**: omit the real name, remote host and idle time.

**--json**: print the result as JSON (not in GNU). Short format: one array of the sessions the text form would list (limited to the USERs named), one object each with `user`, `name` (the real name, null without an account), `line`, `mesg` (`+` writable, `-` not, `?` no such terminal, as in `who --json`), `idle` (seconds since the terminal was used, null when unknown), `pid`, `host` and `time` (epoch seconds). Long format (**-l**): one object per USER, one per line, with `user`, `name`, `dir`, `shell`, `project` and `plan` (the files' contents, null when there is none to show, by the rule above; at most 1 MiB of each is given); for a USER the database lacks every key but `user` is null. The column and line options (**-b -h -p -f -w -i -q**) do not apply to JSON.

**--lookup**: show a host by its canonical name. **--help**, **--version**: print and exit 0.

# OUTPUT

Short: `Login Name TTY Idle When Where`. The terminal column starts with `*` when the terminal does not accept messages and `?` when it cannot be examined. Idle is blank under a minute, `HH:MM` under a day, `Nd` beyond. Long: `Login name:`, `In real life:`, `Directory:`, `Shell:`, `Project:` and `Plan:` followed by the file text, then a blank line. An unknown account shows `???` as its name and nothing else.

Times are local, in the zone **TZ** selects: a zone name or file, or a POSIX rule such as `EST5EDT,M3.2.0,M11.1.0`; without it, /etc/localtime. A rule that names daylight saving time but no dates uses today's United States dates for every year (GNU takes older years' dates from the posixrules file), and a malformed value is UTC (GNU uses what it can read of it).

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Usage error, or `-l` without a user. |


# ENVIRONMENT

**LC_ALL**, **LC_TIME**, **LANG**
: The first that is set decides the time format, as for who(1).

**TZ**
: Time zone for the login times, as for who(1).

**POSIXLY_CORRECT**
: When set (to any value), option parsing stops at the first operand, so `pinky` treats a later `-x` as an operand; without it options may follow operands, as with GNU getopt.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

/var/run/utmp, /run/systemd/sessions, /proc
: Where logins come from, in that order, as for who(1).

/etc/passwd, /etc/group, nscd
: Real name (GECOS field), home directory and shell of each user.

~/.project, ~/.plan
: Shown by long format (**-l**) unless **-h** or **-p** omits them. Their line breaks are kept; control characters are shown as `?`.

# EXAMPLES

    pinky
    pinky -l alice

# DIAGNOSTICS

`pinky: no username specified; at least one must be specified when using -l`.

# SECURITY CONSIDERATIONS

When standard output is a terminal, control characters in login records, account fields and the .plan and .project files are shown as '?' (the files keep their newlines and tabs). Otherwise they are written unchanged, as GNU pinky writes them.

# CONCURRENCY AND ATOMICITY

Files are read once.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (long format only).

Standards and references

See docs/compatibility/pinky.md. Decision 0006 records why this command is here.

# LIMITATIONS

The short format is not verified against GNU: the available GNU pinky reads systemd-logind sessions, not the utmp file. Where there is no utmp file it reads the same sources as who(1).

# PERFORMANCE

Dominated by process start-up. Not benchmarked.

# TROUBLESHOOTING

`-l` with no user gives status 1
: The long format needs at least one USER; list everyone in the short format with `pinky` or `pinky -s`.

Unknown login in long format
: Only the line `Login name: X    In real life:  ???` is printed for a name that is not in the user database; the status stays 0.

# SEE ALSO

who(1), utmp(5), passwd(5)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

