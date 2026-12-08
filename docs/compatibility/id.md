# id: compatibility record

Status: implemented; 190 differential cases pass against GNU id 9.7 in individual and multicall mode. Date: 2026-11-07. Ownership: decision 0005.

## References

- POSIX.1-2024 (IEEE Std 1003.1-2024), `id`: https://pubs.opengroup.org/onlinepubs/9799919799/utilities/id.html (cited; the page was not re-read when this record was written, so the table below follows the GNU manual and marks only what is certain).
- GNU coreutils 9.7 manual, node "id invocation" (`info '(coreutils) id invocation'`) and `id --help`, as installed on the development machine (`id (GNU coreutils) 9.7`).
- getgroups(2), Linux man-pages.
- Behaviour was verified by running both binaries (`sh test/test_id.sh`),
  not by reading alone. The upstream source of the reference implementation was
  not consulted for this record; the implementation is independent.

## What is POSIX and what is an extension

| Feature | Source |
|---|---|
| `-u`, `-g`, `-G`, `-n`, `-r`, default format | POSIX |
| `-z`/`--zero`, `-a` (ignored), `-Z`/`--context`, several USERs, numeric USER fallback, long options | GNU |

## Supported

All options of GNU id 9.7. `-Z` and the `context=` of the default format are written from the GNU behaviour and have not been run on a SELinux system. Differential-tested for the invoking user and a set of system users and ids: every format flag combination, error and warning paths, options after operands, and `--` handling.

## Deliberate deviations and gaps

1. **Account lookup** (decision 0012): the files, then nscd if it runs. With no such daemon an account known only to another NSS source appears as a bare number.
2. **Many groups.** The VM test (`test/vm/run.sh`, 2026-11-07) runs `id -G` and `groups` in a process with 1503 supplementary groups and compares the count with busybox. It first exposed a bug in this port (a fixed 1024-entry buffer made getgroups(2) fail and none were printed); the library now asks the kernel for the count first, and the test passes.
3a. **Real and effective ids that differ** (a set-user-ID process) are covered only by a unit test of the output format; the VM test could not create such a process with busybox alone.
4. For a named USER, the group list is the primary group plus every group whose member list names the user, in file order (as getgrouplist does for the files backend).

## Extensions

- Diagnostic (decision 0008): an unknown numeric user ID reports `no such user` without GNU's stale-errno suffix `: No such file or directory`. stdout and exit status are unchanged. Covered by the normalisation in `norm_err` (test/testlib.sh), which strips only that suffix, and by the man page section DIFFERENCES FROM GNU.

## Platforms

Linux only so far (tested on 6.18, WSL2, against the reference binary named
above). The executable is static and does not link libc, so musl and glibc
differ only in the host's account files. Built with `-Dtarget=x86_64-linux-musl`, the
unit tests and the full differential suite (748 cases) passed on a glibc host
(2026-11-07). On 2026-11-26 the build, the unit tests and the comparison suite also passed natively on Alpine 3.22 (musl), against its GNU coreutils 9.7; CI repeats this (scripts/ci-musl.sh).
Other Unix-like systems are not supported: `proc.zig` and `fsown.zig` return
neutral values or `error.Unsupported` there (decision 0003).
