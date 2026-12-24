# 0012: Accounts outside the files come from the cache daemon

Status: accepted. Date: 2026-12-08. Replaces 0004 for users and groups. Replaced by 0014 for programs linked with glibc.

## Context

0004 read `/etc/passwd` and `/etc/group` and nothing else, so accounts from
LDAP and the like showed as numbers or were refused. Loading NSS modules needs
a dynamically linked glibc, which the static libc-free programs give up.

nscd, nsncd and unscd answer account questions on `/var/run/nscd/socket`, doing
the NSS work themselves.

## Decision

The files are read first, as before. What they do not hold is asked of the
daemon on that socket, if there is one: a user or group by name or id, and the
groups a user is in. This covers `chown`, `chgrp`, `id`, `groups`, `pinky`,
`who`, `getent` with a key, and `~user` in `sh`. `src/lib/nscd.zig` is the
client; no libc, and nothing is read from `nsswitch.conf`.

A daemon that is absent, does not answer within five seconds, or sends
something that does not parse counts as knowing nothing.

## Consequences

- A system with LDAP or SSSD accounts needs one of those daemons running for
  these programs to see them.
- For a name that is in the files, the files answer, where glibc would follow
  the order in `nsswitch.conf` and the daemon's cache.
- Listing a whole database (`getent passwd`) shows the files only: the daemon
  has no request for it.
- Host names are not asked for; `hostname` and `getent hosts` keep to
  `/etc/hosts`.

## Alternatives considered

- Link glibc and call `getpwnam`: loses the static builds.
- systemd-userdbd's interface and SSSD's own socket: each covers one source
  only. Either could be added behind the same lookups.
