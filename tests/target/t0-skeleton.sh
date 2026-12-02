#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
cd "$(dirname "$0")/../.."
vm=${1:-helper-lane2-2}
test -s build/qnx-x86_64/qvoice || { echo 'Missing build/qnx-x86_64/qvoice'; exit 1; }
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
exec 8>"${TMPDIR:-/tmp}/qvoice-t0-$vm.lock"
flock -n 8 || { echo "T0 is using $vm" >&2; exit 1; }
if systemctl is-active --quiet "qvm-$vm"; then
    echo "$vm is already in use" >&2
    exit 1
fi
# qvm reports boot duration on success. Keep the gate about speech only.
if ! error=$(qvm up "$vm" 2>&1 >/dev/null); then
    case "$error" in *"did not answer ssh"*) qvm down "$vm";; esac
    printf '%s\n' "$error" >&2
    exit 1
fi
cleanup() {
    qvm down "$vm"
    if [[ -n ${service_job:-} ]]; then wait "$service_job" 2>/dev/null || :; fi
}
trap cleanup EXIT
qvm put "$vm" build/qnx-x86_64/qvoice /tmp/
# Keep startup in an owned connection. Closing the VM ends that connection.
qvm sudo "$vm" 'chmod 755 /tmp/qvoice && exec /tmp/qvoice </dev/null >/tmp/qvoice.txt 2>&1' >/dev/null 2>&1 &
service_job=$!
qvm ssh "$vm" 'waitfor /dev/speech/say 10 && echo hello > /dev/speech/say'
qvm ssh "$vm" 'python3 -c "import errno, os
fd = os.open(\"/dev/speech/say\", os.O_WRONLY)
for data, expected in ((b\"a\" * 514, errno.EMSGSIZE), (b\"a\\nb\", errno.EINVAL)):
    try:
        os.write(fd, data)
    except OSError as err:
        assert err.errno == expected, err
    else:
        raise SystemExit(1)
os.close(fd)"'
qvm sudo "$vm" 'grep -Fx hello /tmp/qvoice.txt'
qvm sudo "$vm" 'slog2info -b qvoice' | grep -E '[[:space:]]hello$' >/dev/null
echo 'PASS hello in stdout and slog2'
