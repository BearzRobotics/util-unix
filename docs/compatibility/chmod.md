# chmod: compatibility record

Status: implemented; 278 differential cases pass against GNU chmod 9.7 in individual and multicall mode. Date: 2026-11-07. Ownership: decision 0005.

## References

- POSIX.1-2024 (IEEE Std 1003.1-2024), `chmod`: https://pubs.opengroup.org/onlinepubs/9799919799/utilities/chmod.html (cited; the page was not re-read when this record was written, so the table below follows the GNU manual and marks only what is certain).
- GNU coreutils 9.7 manual, node "chmod invocation" (`info '(coreutils) chmod invocation'`) and `chmod --help`, as installed on the development machine (`chmod (GNU coreutils) 9.7`).
- GNU coreutils 9.7 `src/chmod.c`, read from https://raw.githubusercontent.com/coreutils/coreutils/v9.7/src/chmod.c on 2026-11-07 to settle two wording and behaviour questions (below). The library was rewritten on 2026-12-08 from POSIX, the manual and observed behaviour, without that file.
- Behaviour was verified by running both binaries (`sh test/test_chmod.sh`),
  not by reading alone. The upstream source of the reference implementation was
  not consulted for this record; the implementation is independent.

## What is POSIX and what is an extension

| Feature | Source |
|---|---|
| MODE operand (octal, symbolic `[ugoa][-+=][rwxXst]`, comma lists), `-R` | POSIX |
| `-c`, `-f`, `-v`, `-h`/`--no-dereference`, `--dereference`, `--reference`, `--preserve-root`, `--no-preserve-root`, `-H`, `-L`, `-P`, long-option abbreviation, options after operands | GNU manual; whether POSIX.1-2024 also specifies `-H`/`-L`/`-P` was not checked |

## Supported

All options of GNU chmod 9.7. Differential-tested: octal and symbolic modes (including `X`, `s`, `t`, copy-from-class `u`/`g`/`o`), umask interplay for five umasks, `-c`/`-v`/`-f`, `--reference`, `-R` with `-H`/`-L`/`-P`/`-h`, dangling and directory links, `--preserve-root`, mode-looking words such as `-w` taken as MODE, and GNU's quoting of names with spaces and quotes, in the C locale and in a UTF-8 locale (taken from LC_ALL, LC_CTYPE or LANG). In a UTF-8 locale every valid character is written as it is except C0, DEL, C1 and U+2028/U+2029; GNU also escapes code points its C library does not consider printable, such as unassigned ones.

## Deliberate deviations and gaps

1. **No SELinux, ACL or xattr handling.** Only the mode bits are set.
2. **`read_failed` trigger.** If reading a directory fails part-way, we print `chmod: fts_read failed: CAUSE`. The wording matches GNU 9.7 (`error (0, errno, _("fts_read failed"))` in `main`). Which failures GNU reports this way and which through its per-entry `cannot read directory` message depends on fts internals that were not read, and no test can trigger a mid-walk read error, so this path is untested.
3. **Unchanged modes** are set anyway; GNU 9.7 calls `fchmodat` unconditionally too (verified in `process_file`).
4. **Umask is read once at start-up** by setting it to 0 and restoring it (the syscall has no query form). A concurrent file creation by another thread in that instant would see the wrong mask; chmod is single-threaded.
5. **A symbolic link that is not followed** is left alone, as in GNU, since Linux cannot change a link's own mode; `-v` reports it. `-h` does not stop `-R` walking through a link to a directory where `-H` or `-L` says to.
6. **`-P` without `-R` is ignored**, like `-H` and `-L`. GNU 9.7 instead reads the mode of the symbolic link itself (0777), computes the new mode from that and applies it to the target, so `chmod -P u+x l` leaves a 0666 target at 0777 (observed with strace, 2026-11-25). We compute the new mode from the target.

## Extensions

- Diagnostic (decision 0008): when MODE was given where options go (`-r`, `-w`, ...) and an operand does not exist, a second line `chmod: note: '-r' was read as a MODE, not as an option (for recursion use -R)` follows the `cannot access` line (the `-R` hint only for `-r`). It is not printed with `-f`. stdout and exit status are GNU's. `norm_err` in `test/testlib.sh` drops the line before comparing with GNU; `test/test_chmod.sh` ("Note" section) checks the wording. Also in the man page, DIFFERENCES FROM GNU.

## Platforms

Linux only so far (tested on 6.18, WSL2, against the reference binary named
above). The executable is static and does not link libc, so musl and glibc
differ only in the host's account files. Built with `-Dtarget=x86_64-linux-musl`, the
unit tests and the full differential suite (748 cases) passed on a glibc host
(2026-11-07). On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh).
Other Unix-like systems are not supported: `proc.zig` and `fsown.zig` return
neutral values or `error.Unsupported` there (decision 0003).
