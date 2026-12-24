# NAME

util-unix - multicall binary for the util-unix command set

# SYNOPSIS

    util-unix COMMAND [ARGUMENT]...
    util-unix --list
    util-unix --help
    COMMAND [ARGUMENT]...        (through a link named after the command)

# DESCRIPTION

`util-unix` contains every util-unix command in one executable. It runs the command named by its first operand, or by the name it was invoked as: a link or copy named `id` runs `id`.

The commands behave exactly as the standalone executables built with `zig build -Dmode=standalone`; both are the same code behind the same library (`util_unix`). Each command has its own page, for example `id(1)`.

# OPTIONS

`--list`
: Print the names of the commands this binary contains, one per line.

`--help`
: Print a short usage message and exit with status 0.

# EXIT STATUS

| Status | Meaning |
|---|---|
| the command's | The command's own exit status. |
| 127 | `COMMAND` is not one of the enabled commands (the shell's "command not found" status). |
| 2 | No command was given. |

# EXAMPLES

Run a command through the multicall binary:

    util-unix uname -a

Install links so the commands can be used by name:

    for c in $(util-unix --list); do ln -s util-unix "$c"; done

# COMMANDS

| Command | Purpose |
|---|---|
| chmod(1), chown(1), chgrp(1) | change mode, owner, group of files (recursive, `--json-in`) |
| chcon(1), runcon(1) | SELinux file context, run a program in a context |
| id(1), groups(1) | user and group identity |
| who(1), pinky(1) | who is logged in; user information |
| uname(1), hostname(1) | system and host names |
| tty(1), stty(1) | terminal name and settings |
| getent(1) | entries of the administrative databases (passwd, group, hosts, ...) |
| kill(1), uptime(1) | send a signal to a process; how long the system has been up, who is on, the load |
| sh(1) | a POSIX shell, with a script checker and diagnostics catalog |

# DISPATCH

    argv[0] = "util-unix"          argv[0] = "id" (link or copy)
          |                                |
          v                                v
    first operand = COMMAND        COMMAND = basename(argv[0])
          |                                |
          +---------------+----------------+
                          v
         known command? --no--> "util-unix: unknown command 'X'", status 127
                          | yes
                          v
         command(args)  -> its exit status is the multicall binary's

A leading `-` in the name (`-sh`, as login(1) starts a shell) is accepted for `sh` and makes it a login shell.

# COMMON BEHAVIOR

These hold for every command, standalone or multicall.

- `--help` and `--version` print on standard output and exit 0 (hostname: `--help` exits 255, see hostname(1); getent also accepts `-?`, `-V` and `--usage`).
- A long option may be abbreviated to any unambiguous prefix (sh does not accept abbreviations) (`--recur` for `--recursive`); an ambiguous prefix is an error that lists the candidates.
- `--` ends option processing. Unless **POSIXLY_CORRECT** is set, options may follow operands.
- A usage error writes `NAME: message` and `Try 'NAME --help' for more information.` on standard error. The status is 1 for most commands; tty uses 2, getent 1 or 64, hostname 255, runcon 125 and sh 2. Each page has an EXIT STATUS table.
- `--json` (output) and `--json-in` (input) are extensions that GNU does not have; they are documented per command. Diagnostics stay on standard error and are not JSON.
- File names in messages are quoted like GNU; bytes that are not printable are escaped unless the locale (**LC_ALL**, **LC_CTYPE**, **LANG**) is UTF-8.

# ENVIRONMENT

**POSIXLY_CORRECT**
: Stops option parsing at the first operand (chmod, chown, chgrp, chcon, id, groups, pinky) and disables the sh extensions.

**LC_ALL**, **LC_CTYPE**, **LANG**
: Select UTF-8 or byte-wise quoting of names; with **LC_TIME** also the time format of who(1) and pinky(1).

**TZ**
: Time zone of who(1) and pinky(1).

**COLUMNS**
: Output width of stty(1) **-a** when standard output is not a terminal.

sh(1) has more variables of its own.

# PLATFORMS

Linux is the supported and tested platform: the executables are static and use system calls directly, and the prebuilt archive is x86_64 musl. Builds for other targets are compile-checked only. A port to Redox OS goes through relibc instead of raw system calls (`zig build -Dtarget=x86_64-redox -Dlibc=FILE`, where FILE is a Zig libc description for the Redox sysroot); the account databases are then read in the `redox_users` format. The Redox build needs a Zig compiler with the Redox patches for the target tag, and it has not been run in this documentation pass. SELinux commands and utmp-based listings need Linux.

# BUILDING

`zig build -Dmode=multicall` builds only this binary, `-Dmode=standalone` only the per-command executables, and `-Dmode=all` (the default) both. `-Dcommands=a,b,c` limits the commands included. `-Dman=false` leaves out the manual pages (installed as `share/man/man1/NAME.1.md`), `-Dstrip=BOOL` controls debug information (default: stripped unless `-Doptimize=Debug`) and `-Dlibc=FILE` names a Zig libc file for targets that need libc. `zig build test` runs the unit tests.

# SEE ALSO

The page of each command; `docs/decisions/0002-library-first-architecture.md` for the library layout.

# VERSION

This manual describes util-unix 0.10.0 (see build.zig.zon).
