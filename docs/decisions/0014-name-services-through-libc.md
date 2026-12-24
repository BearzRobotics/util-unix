# 0014: Name services are asked through libc

Status: accepted by the maintainer. Date: 2026-12-24. Request: "Maek dns/nss
follow gnu"; the choice "call glibc NSS" was made over an own resolver.
Replaces the host-name boundary of 0004 and 0006, and 0012 for glibc builds.

## Context

GNU's `getent`, `hostname` and every program that names a user ask glibc, which
loads the modules `/etc/nsswitch.conf` names (files, DNS, mDNS, systemd, LDAP,
SSSD). Only a program linked dynamically with glibc can do that.

## Decision

`chgrp`, `chown`, `getent`, `groups`, `hostname`, `id`, `pinky`, `sh`, `uptime`,
`who` and the multicall binary are linked with libc when the target is Linux
with glibc or musl (`build.zig`, `uses_libc`). `src/lib/nss.zig` is the only
file that calls libc.

- **glibc**: every database goes through NSS: users, groups, `~user`, host
  names, and all of `getent`, including `-s`. These programs are dynamically
  linked. `who --lookup` and `pinky --lookup` resolve.
- **musl** (the release archive): still static. `/etc/hosts` is read first, as
  before, and musl's resolver (DNS) is asked for names it does not hold; musl has no NSS, so accounts stay with the files and
  nscd (0012) and the other `getent` databases with the files.
- The other commands stay static and libc-free.
- The library module does not itself require libc: a dependent that links
  none gets the files and nscd, as before.

This is an exception to `std.Io` (0003): it has no name services beyond its
own host lookup, which reads neither `nsswitch.conf` nor NSS modules.

## Consequences

- A glibc build no longer runs on a system without a compatible glibc. Build
  for `*-linux-musl` to get one static program.
- `sh` is dynamically linked on glibc, as `dash` is.
- NSS modules run inside these programs, with what they load and the
  descriptors they need. A tree walk keeps a few descriptors free for that.

## Alternatives considered

- Stay static with our own DNS client reading `nsswitch.conf`: no mDNS,
  mymachines, LDAP or systemd sources.
- Both, chosen at build time: a second configuration to test. Building for musl
  already gives the static one.
