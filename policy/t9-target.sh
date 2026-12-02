#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu

expect_error() {
    status=0
    output=$("$@" 2>&1) || status=$?
    case "$status:$output" in
        "$expected") ;;
        *) echo "FAIL T9: $* returned $status: $output"; exit 1 ;;
    esac
}

expected='4:speechctl: service unavailable'
expect_error ./speechctl say Absent
echo 'PASS command with service absent'

ln ./t9-client ./qvoice-engine
cat >test.conf <<EOF_CONFIG
QVOICE_HOME='$PWD'
QVOICE_MODE=wav
QVOICE_OUTPUT='$PWD/speech.wav'
QVOICE_VOICE=en_US-joe-medium
QVOICE_RATE=22050
EOF_CONFIG
sh ./run-qvoice.sh ./test.conf >speech.log 2>&1 &
launcher=$!
cleanup() {
    kill "$launcher" 2>/dev/null || :
    wait "$launcher" 2>/dev/null || :
}
trap cleanup EXIT
attempt=0
until ./speechctl wait 0 >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 8 ]; then cat speech.log; exit 1; fi
    sleep 1
done
./t9-client normal
receipt=$(./speechctl say 'Command receipt')
case "$receipt" in
    ''|*[!0-9]*|0) echo "FAIL T9: invalid command receipt '$receipt'"; exit 1 ;;
esac
echo 'PASS command receipt'
./t9-client full
expected='2:speechctl: queue full'
expect_error ./speechctl say Full
echo 'PASS command with full queue'
if [ "$(wc -c <speech.wav)" -le 44 ] ||
    [ "$(dd if=speech.wav bs=4 count=1 2>/dev/null)" != RIFF ]; then
    echo 'FAIL T9: speech file has no audio data'
    exit 1
fi
echo 'PASS file mode startup and speech output'
./speechctl stop
./speechctl wait 2000
if [ "${1:-}" = --client-only ]; then
    echo 'PASS client checks. Alert access was skipped.'
    exit 0
fi
failed=0
./t9-client deny || failed=1
./t9-client alert || failed=1
[ "$failed" -eq 0 ]
echo 'PASS T9 client, command and alert access'
