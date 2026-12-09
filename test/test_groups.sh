#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# groups: differential tests against GNU groups 9.7 (C locale).
UTIL="groups"
. "$(dirname "$0")/testlib.sh"
ME="$(/usr/bin/id -un)"
run_cmp "groups"
for u in $ME root nobody daemon bin www-data nosuchuser_xyz 0 1000; do
    run_cmp "groups $u"    "$u"
done
run_cmp "two users"        root nobody
run_cmp "user, bad, user"  root nosuchuser_xyz nobody
run_cmp "-x"               -x
run_cmp "--bogus"          --bogus
run_cmp "--help takes no value"    --help=x
run_cmp "--version takes no value" --vers=
run_cmp "--"               -- root
run_full "full disk" root
POSIXLY_CORRECT=1; export POSIXLY_CORRECT
run_cmp "POSIXLY_CORRECT: no options after an operand" root --help
unset POSIXLY_CORRECT
print_summary
