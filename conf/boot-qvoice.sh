#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu

home=/opt/qvoice
hook=/system/etc/startup/post_startup.sh
if [ "${1:-}" = --install ]; then
    line='/bin/sh /opt/qvoice/boot-qvoice.sh </dev/null 2>/opt/qvoice/boot.log &'
    install -m 555 "$0" "$home/boot-qvoice.sh"
    if ! grep -Fxq "$line" "$hook"; then
        stage=$(mktemp "$hook.XXXXXXXX")
        trap 'rm -f "$stage"' EXIT
        awk -v line="$line" '
            /^exit 0$/ { print line; ++count }
            { print }
            END { if (count != 1) exit 1 }
        ' "$hook" >"$stage"
        chmod 555 "$stage"
        mv -f "$stage" "$hook"
    fi
    exit 0
fi

config=$home/qvoice.conf
. "$config"
: "${QV_ALERT_BANK:?Set the path to the verified alert bank in qvoice.conf}"
receipt=/dev/shmem/qvoice-ready
stage=$(mktemp /dev/shmem/qvoice-ready.XXXXXXXX)

sh "$home/run-qvoice.sh" "$config" >&2 &
launcher=$!
cleanup() {
    rm -f "$stage"
    kill "$launcher" 2>/dev/null || :
    wait "$launcher" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

waitfor /dev/speech/events 15
attempt=0
until grep -Eq '(^| )engine=1$' /dev/speech/ctl; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 30 ] || ! kill -0 "$launcher" 2>/dev/null; then
        echo 'Speech engine did not become ready' >&2
        exit 1
    fi
    sleep 1
done

request=$(python3 - "$home/speechctl" "$stage" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import time

sentence = "Speech ready"
events = os.open("/dev/speech/events", os.O_RDONLY | os.O_NONBLOCK)
try:
    request = subprocess.check_output([sys.argv[1], "say", sentence], text=True, timeout=5).strip()
    deadline = time.monotonic() + 30
    # Each read returns one event with kind, request ID, and reason.
    expected = [f"1 {request} 0", f"2 {request} 1"]
    matched = []
    while time.monotonic() < deadline and matched != expected:
        try:
            event = os.read(events, 64).decode().strip()
        except BlockingIOError:
            time.sleep(0.05)
            continue
        if event == expected[len(matched)]:
            matched.append(event)
        elif event.startswith(f"2 {request} "):
            break
    if matched != expected:
        raise SystemExit(f"Ready line did not finish for request {request}")
    Path(sys.argv[2]).write_text("\n".join([sentence, request, *matched, ""]))
    print(request)
finally:
    os.close(events)
PY
)
chmod 444 "$stage"
mv -f "$stage" "$receipt"
echo "Speech ready finished, request ID $request"
wait "$launcher"
