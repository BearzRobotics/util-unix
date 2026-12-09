# SPDX-License-Identifier: GPL-3.0-or-later
# Run by test_nscd.sh inside the sandbox, once with the system's programs and
# once with ours: PROGS is the directory that holds them.
# No account here is in /etc/passwd: for those, we read the file first and
# glibc asks the daemon first.
export LC_ALL=C
run() {
    echo "\$ $*"
    prog=$1; shift
    "$PROGS/$prog" "$@" 2>&1 | sed "s#$PROGS/##g"
}
for key in remote 70001 nosuch 70009; do run getent passwd "$key"; done
for key in netgrp 70002 extra 70003 nosuch 70009; do run getent group "$key"; done
run getent initgroups remote
run id remote
run id 70001
run id -nG remote
run id -g remote
run groups remote
run id nosuch
