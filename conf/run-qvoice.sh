#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
config=${1:?Usage: run-qvoice.sh CONFIG}
case "$config" in /*) ;; *) config="$PWD/$config" ;; esac
. "$config"
if [ -n "${QV_ALERT_BANK:-}" ]; then export QV_ALERT_BANK; fi
: "${QVOICE_HOME:?}" "${QVOICE_OUTPUT:?}" "${QVOICE_VOICE:?}" "${QVOICE_RATE:?}"
case "${QVOICE_MODE:?}" in
    wav) set -- --wav "$QVOICE_OUTPUT" --rate "$QVOICE_RATE" ;;
    pcm) set -- --pcm "$QVOICE_OUTPUT" ;;
    *) echo 'QVOICE_MODE must be wav or pcm' >&2; exit 2 ;;
esac

cd "$QVOICE_HOME"
if [ -e /dev/speech/ctl ]; then
    echo 'A speech service already owns the device files' >&2
    exit 2
fi
export LD_LIBRARY_PATH="$PWD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
service=
engine=
cleanup() {
    if [ -n "$engine" ]; then kill "$engine" 2>/dev/null || :; fi
    if [ -n "$service" ]; then kill "$service" 2>/dev/null || :; fi
    if [ -n "$engine" ]; then wait "$engine" 2>/dev/null || :; fi
    if [ -n "$service" ]; then wait "$service" 2>/dev/null || :; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
./qvoice "$@" --voice "$QVOICE_VOICE" &
service=$!
attempt=0
until [ -e /dev/name/local/qvoice.engine ] && ./speechctl wait 0 >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 10 ] || ! kill -0 "$service" 2>/dev/null; then
        echo 'Speech service did not become ready' >&2
        exit 1
    fi
    sleep 1
done
./qvoice-engine "$QVOICE_VOICE" "$PWD/models" "$PWD/espeak-ng-data" "$QVOICE_RATE" &
engine=$!
while kill -0 "$service" 2>/dev/null && kill -0 "$engine" 2>/dev/null; do
    sleep 1
done
echo 'A speech process stopped' >&2
exit 1
