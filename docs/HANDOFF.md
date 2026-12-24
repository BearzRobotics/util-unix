# Handoff

Where the project stands, for whoever picks it up next. Keep it current and delete
what is no longer true; history belongs in `CHANGELOG.md`, `git log` and
`docs/decisions/`.

Last updated: 2026-12-24.

## State

- 0.10.0 is released, with two Linux x86_64 archives: static musl, and glibc 2.28 or
  later (`docs/release.md`).
- No GitHub issues are open.
- Planned work: `docs/roadmap.md`.

## Open gaps

- CI runs the behaviour suites on the static musl build only. The glibc build, which asks
  NSS (decision 0014), gets unit tests in CI; its suites have to be run locally.
- The NSS paths have not been tried against an LDAP or SSSD server.
- `stty -F` has not been tried on a modem line.
- The shell's speed on very large scripts, compared with dash, has not been measured.
- `getent hosts localhost` prints `::1` from the glibc build, as GNU does, and `127.0.0.1`
  from the musl build.
- Shell corpus bugs still open are listed in `test/sh_corpora/known-bugs.txt`.

## Working here

- Read `AGENTS.md` first. New `std.Io` exceptions need the maintainer's approval
  (`docs/std-io-gaps.md`).
- Build and unit tests: `zig build`, `zig build test`.
- Suites: `zig build -Doptimize=ReleaseSafe && sh test/contain.sh sh test/run_all_tests.sh`.
  Run anything that runs our shell through `test/contain.sh`, with a time limit.
- What CI's suite job does: build for `x86_64-linux-musl`, then `scripts/ci-suites.sh` in
  an Ubuntu 26.04 container. It catches differences a desktop does not, such as a host
  with no IPv6 address.
- Real musl: `scripts/ci-musl.sh` in an Alpine container.
- VM tests: `test/vm/run.sh`; set `KERNEL=` when `/boot` is readable by root only.
