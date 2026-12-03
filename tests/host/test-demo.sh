#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

if [[ ! -f scripts/demo.sh ]]; then
    echo 'FAIL demo entry point is missing' >&2
    exit 1
fi

mkdir -p build
fixture=$(mktemp -d "$PWD/build/demo-test.XXXXXXXX")
trap 'rm -r -- "$fixture"' EXIT
mkdir "$fixture/scripts"
cp scripts/demo.sh "$fixture/scripts/"
export TMPDIR="$fixture" QVM_TOOL="$fixture/qvm"
export QV_TEST_SERVICE="$fixture/qvoice" QV_TEST_PIPER="$fixture"
export CALLS="$fixture/calls" ACTIVE="$fixture/active"
vm=piper-voice-qnx-g51
for file in qvoice qvoice-engine libpiper.so espeak-ng-data.tgz \
    en_US-joe-medium.onnx en_US-joe-medium.onnx.json; do
    echo fixture >"$fixture/$file"
done

cat >"$QVM_TOOL" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s %s\n' "$1" "${2:-}" >>"$CALLS"
case "$1" in
    list) if [[ -f $ACTIVE ]]; then echo 'piper-voice-qnx-g51 active 22200'; fi ;;
    up) touch "$ACTIVE"
        if [[ ${FAIL_AT:-} == up ]]; then
            echo 'Guest did not answer ssh' >&2
            exit 4
        fi ;;
    down) rm -- "$ACTIVE" ;;
    ssh|put) ;;
    sudo) if [[ ${FAIL_AT:-} == sudo ]]; then exit 7; fi ;;
    get) printf 'RIFF fixture\n' >"$4/speech.wav" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$QVM_TOOL"

try_demo() {
    local expected=$1 status=0
    shift
    : >"$CALLS"
    bash "$fixture/scripts/demo.sh" "$@" >"$fixture/output" 2>&1 || status=$?
    if [[ $status != "$expected" ]]; then
        cat "$fixture/output" >&2
        printf 'FAIL expected exit %s, got %s\n' "$expected" "$status" >&2
        exit 1
    fi
}

try_demo 0 --help
grep -Fq 'Usage:' "$fixture/output"
[[ ! -s $CALLS ]]
try_demo 2 unexpected
grep -Fq 'Usage:' "$fixture/output"
[[ ! -s $CALLS ]]

touch "$ACTIVE"
try_demo 2
[[ -f $ACTIVE ]]
if grep -Eq '^(up|down) ' "$CALLS"; then
    echo 'FAIL demo tried to change a guest already in use' >&2
    exit 1
fi
rm -- "$ACTIVE"

FAIL_AT=up try_demo 4
[[ ! -e $ACTIVE ]]
grep -Fxq "down $vm" "$CALLS"
FAIL_AT=sudo try_demo 7
[[ ! -e $ACTIVE ]]
grep -Fxq "down $vm" "$CALLS"
try_demo 0
[[ ! -e $ACTIVE ]]
grep -Fxq "down $vm" "$CALLS"
grep -Eq '^WAV: /.*/speech\.wav$' "$fixture/output"
echo 'PASS demo arguments, guest ownership, cleanup and WAV path'
