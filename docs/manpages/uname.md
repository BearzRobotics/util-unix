# NAME

uname - print system information

# SYNOPSIS

    uname [OPTION]...

# DESCRIPTION

Prints selected fields of uname(2), always in the order kernel name, node name, release, version, machine, processor, hardware platform, operating system, separated by single spaces. Without options only the kernel name is printed. **-p** and **-i** print the machine name, and **-o** prints "GNU/Linux" on Linux, as GNU 9.7 does here.

# OPTIONS

**-a**, **--all**: all fields.

**-A**, **--all-labeled**: all fields, one to a line, each after its name ("Kernel name: Linux"), as GNU 9.12 does. The later of **-a** and **-A** decides the form.

**-s**, **--kernel-name**; **-n**, **--nodename**; **-r**, **--kernel-release**; **-v**, **--kernel-version**; **-m**, **--machine**; **-p**, **--processor**; **-i**, **--hardware-platform**; **-o**, **--operating-system**.

**--json**: print the selected fields as one JSON object (not in GNU). With no field option, every field is included; with field options, only those. Keys: kernel_name, nodename, kernel_release, kernel_version, machine, processor, hardware_platform, operating_system.

**--help**, **--version**: print and exit 0.

# OPERANDS

None; an operand is an error.

# OUTPUT

One line on standard output; with **-A**, one a field.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | Any failure, including a usage error (an operand, which uname does not take, or an unknown option). |


# ENVIRONMENT

**LC_ALL**, **LC_CTYPE**, **LANG**
: The first of these that is set and not empty decides whether names in messages are written with their printable UTF-8 characters as they are (a locale whose character set is UTF-8) or byte by byte as `\303\251` escapes (any other locale, including C and POSIX).

uname reads no other variable; the values come from uname(2), not from the environment.

# FILES

None; the fields come from the kernel through uname(2). On Redox they come from relibc.

# EXAMPLES

    uname -sr
    uname -a

Select a few fields as JSON for a script (keys are the field names; unselected fields are left out):

    uname --json -sr
    {"kernel_name":"Linux","kernel_release":"7.0.0-48-generic"}

Print every field, one labeled line each:

    uname -A

# DIAGNOSTICS

`uname: extra operand 'X'`.

# SECURITY CONSIDERATIONS

None.

# CONCURRENCY AND ATOMICITY

None.

# COMPATIBILITY

Platforms

Linux. Tested on Linux 6.18 (WSL2) against GNU coreutils 9.7 (getent: glibc 2.43). The executables are static and do not link libc, so musl or glibc matters only for the host's account files. The prebuilt binaries are static x86_64-linux-musl builds. On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh). Other Unix-like systems are not supported yet: only Linux has been exercised; other systems print "unknown" for every field.

Standards and references

See docs/compatibility/uname.md for the references consulted, what is POSIX and what is a GNU extension, and every known deviation.

# LIMITATIONS

See docs/compatibility/uname.md.

# PERFORMANCE

Dominated by process start-up. Measured on 2026-11-07 against GNU uname 9.7 (docs/benchmarks/2026-11-07.md): 0.17 of GNU's cycles, wall 0.81-0.84. The binary is about 7 times larger. One run per case on WSL2; differences within about 20% are noise.

# TROUBLESHOOTING

A field is `unknown`
: `-p` and `-i` have no portable source and print `unknown` on a system that does not give them; **-a** then leaves them out. Ask for them explicitly (`uname -p`) to see the value.

Status 1 after an operand
: uname takes no operands; run `uname --help` for the option list.

# SEE ALSO

uname(2), arch(1)

# COPYRIGHT

Copyright (c) 2026 Dakota Keeler and the util-unix contributors. SPDX-License-Identifier: GPL-2.0-or-later.

# LICENSE

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version. It comes with ABSOLUTELY NO WARRANTY. The full text is in the file LICENSE of the source distribution.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).

