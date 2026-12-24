# NAME

stty - show or change terminal settings

# SYNOPSIS

    stty [-F DEVICE | --file=DEVICE] [SETTING]...

    stty [-F DEVICE] -a | --all

    stty [-F DEVICE] -g | --save

# DESCRIPTION

With no operand prints the speed, the line discipline and every setting that differs from `stty sane`. With SETTINGs changes the terminal; **-a** prints everything readably, **-g** prints it in a form that `stty` accepts back as one operand. The terminal is standard input, or DEVICE.

All SETTINGs are checked before the terminal is touched; a bad one changes nothing.

# SETTINGS

The complete list is `stty --help`. In short:

Special characters: `intr quit erase kill eof eol eol2 swtch start stop susp rprnt werase lnext discard` (`flush` is an old name of `discard`) followed by CHAR, which is one literal character, `^c` (control-c), `^?`, `^-` or `undef` (disabled), or a number (decimal, 0x hex, 0 octal).

Numbers: `N` (speed for input and output), `ispeed N`, `ospeed N`, `rows N`, `cols N` (`columns N`), `line N`, `min N`, `time N`; `size` and `speed` print the window size and speed.

Flags, each with a negating `-`: control (`parenb parodd cmspar hupcl cstopb cread clocal crtscts`, `cs5` to `cs8`), input (`ignbrk brkint ignpar parmrk inpck istrip inlcr igncr icrnl ixon ixoff iuclc ixany imaxbel iutf8`), output (`opost olcuc ocrnl onlcr onocr onlret ofill ofdel`, `nl0 nl1 cr0..cr3 tab0..tab3 bs0 bs1 vt0 vt1 ff0 ff1`), local (`isig icanon iexten echo echoe echok echonl noflsh xcase tostop echoprt echoctl echoke flusho extproc`).

Combinations: `evenp oddp parity nl ek sane cooked raw pass8 litout cbreak decctlq tabs lcase LCASE crt dec`.

# OPTIONS

**-a**, **--all**: all settings, human-readable. **-g**, **--save**: settings in stty-readable form. **-F** DEVICE, **--file=**DEVICE: use DEVICE instead of standard input. **--json**: print what **-a** shows as one JSON object on a line (not in GNU): `speed` (a number, or `{"input":N,"output":N}` when they differ), `rows` and `columns` (null when the size is unknown), `line`, `special` (each special character as the text form shows it, such as `"^C"`, null when undefined), `min`, `time`, `flags` (every on/off setting to true or false) and `values` (the settings that are one of a set, such as `cs8`, `nl0`, `ff0`, that are active). It implies **-a**, and is refused, with a diagnostic and status 1, with a SETTING operand (only reading is structured) or with **-g** (the saved form stays text). **--help**, **--version**: print and exit 0.

# OUTPUT

Lines wrap at the terminal width (the terminal on standard output, else $COLUMNS, else 80).

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure: a bad setting, no terminal, or the terminal refused part of the request. |


# ENVIRONMENT

**COLUMNS**
: Width used to wrap **-a** output when standard output is not a terminal (a positive integer); otherwise 80. The terminal's own size wins when standard output is a terminal.

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

# FILES

DEVICE given with **-F**
: Opened non-blocking so a modem line without carrier does not hang stty.

Standard input
: The terminal used when **-F** is absent.

# EXAMPLES

    stty -a
    stty -echo; read -r secret; stty echo
    saved=$(stty -g); stty raw; stty "$saved"
    stty -F /dev/ttyUSB0 115200 cs8 -parenb

Save the state, change it, restore it (run on a terminal; **stty** reports `Inappropriate ioctl for device` otherwise):

    saved=$(stty -g)
    stty -echo
    IFS= read -r secret
    stty "$saved"

Name the terminal explicitly when standard input is a pipe:

    stty -F /dev/tty -a

# DIAGNOSTICS

`stty: 'standard input': Inappropriate ioctl for device`, `stty: invalid argument 'X'`, `stty: missing argument to 'intr'`, `stty: invalid integer argument: 'X'`, `stty: 'standard input': unable to perform all requested operations` (the terminal kept some setting from before; a pseudo-terminal always keeps 8 data bits and no parity).

# SECURITY CONSIDERATIONS

Changing a terminal's settings needs write access to its device. `stty -echo` hides typed input only while it is in effect.

# CONCURRENCY AND ATOMICITY

The settings are applied in one TCSETSW call, after waiting for pending output to drain. The window size is a separate call.

# COMPATIBILITY

Platforms

Linux on architectures with the generic termios layout (x86, arm, arm64, riscv, s390x, loongarch). Tested on a pseudo-terminal on Linux 6.18 (WSL2) against GNU coreutils 9.7.

Standards and references

See docs/compatibility/stty.md. Decision 0006 records why this command is here.

# LIMITATIONS

A speed may be any number of baud (a fraction is rounded). **-g** does not record the number of a rate that has no standard constant. A device named with -F is opened blocking; not tested on a real serial line.

# PERFORMANCE

Dominated by process start-up. Not benchmarked.

# TROUBLESHOOTING

`stty: 'standard input': Inappropriate ioctl for device`
: Standard input is not a terminal (a pipe, a file, /dev/null). Name the terminal: `stty -F /dev/tty -a`, or run stty from an interactive shell.

A setting is refused
: The terminal driver accepted only part of the request; stty reads the settings back and reports `unable to perform all requested operations`, status 1. Check with `stty -a` which setting did not stick (a speed the hardware lacks, a setting the line discipline ignores).

Terminal left broken (no echo, no line breaks)
: Type `stty sane` (press Enter with Ctrl-J if Enter does not work), or restore a saved state with `stty $(cat saved)`, where saved was produced by `stty -g > saved`.

# SEE ALSO

termios(3), tty_ioctl(4), tty(1)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

