#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/qvm}
cd "$(dirname "$0")/.."
vm=${1:?usage: build-native.sh MACHINE [--unpatched]}
mode=${2:-patched}
case "$mode" in patched|--unpatched) ;; *) exit 2;; esac
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || { echo 'Invalid machine name' >&2; exit 2; }
commit=$(scripts/fetch-upstream.sh)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/piper-build.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
tar -czf "$scratch/source.tgz" -C upstream/piper1-gpl libpiper setup.py
shopt -s nullglob
patches=(patches/*.patch)
if [[ $mode == --unpatched ]]; then patches=(); fi
# A Windows checkout may store text patches with CRLF line endings.
for index in "${!patches[@]}"; do
    file=${patches[index]}
    sed 's/\r$//' "$file" >"$scratch/${file##*/}"
    patches[index]="$scratch/${file##*/}"
done
cat >"$scratch/build-guest.sh" <<'GUEST'
#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -ex
cd "$1"
tar xzf source.tgz
for change in ./*.patch; do
    [ -f "$change" ] || continue
    case "$change" in ./espeak-*) continue;; esac
    git apply "$change"
done
set -- ./espeak-*.patch
if [ -f "$1" ]; then
    echo 'set_property(DIRECTORY PROPERTY EP_STEP_TARGETS download)' >steps.cmake
    cmake -S libpiper -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_PROJECT_INCLUDE="$PWD/steps.cmake"
    cmake --build build --target espeak_ng_external-download
    for change do
        git -C build/espeak_ng/src/espeak_ng_external apply "$PWD/$change"
    done
else
    cmake -S libpiper -B build -DCMAKE_BUILD_TYPE=Release
fi
cmake --build build --target piper_exe --parallel 2
data=build/espeak_ng-install/share
test -s "$data/espeak-ng-data/phontab"
test -s "$data/espeak-ng-data/en_dict"
test -s "$data/espeak-ng-data/lang/gmw/en-US"
tar czf espeak-ng-data.tgz -C "$data" espeak-ng-data
GUEST
"$qvm_tool" put "$vm" "$scratch/source.tgz" "$scratch/build-guest.sh" "${patches[@]}" "$remote/"
log=evidence/native.txt
if [[ $mode == --unpatched ]]; then log=evidence/before.txt; fi
log=${PIPER_NATIVE_LOG:-$log}
mkdir -p "$(dirname -- "$log")"
# Keep the guest log even when the compiler exits with a diagnostic.
set +e
(
    set -e
    echo "Piper $commit"
    echo "Patches: ${#patches[@]}"
    echo "Guest work directory: $remote"
    "$qvm_tool" sudo "$vm" 'apk add onnxruntime=1.24.4-r0 onnxruntime-dev=1.24.4-r0 cmake make'
    "$qvm_tool" ssh "$vm" "apk info -v | grep '^onnxruntime-'"
    if ! "$qvm_tool" ssh "$vm" 'command -v c++ || command -v g++'; then
        "$qvm_tool" sudo "$vm" 'apk add g++'
    fi
    "$qvm_tool" ssh "$vm" "sh '$remote/build-guest.sh' '$remote' >'$remote/build.txt' 2>&1"
) >"$scratch/driver.txt" 2>&1
rc=$?
set -e
cat "$scratch/driver.txt" >"$log"
if (( rc == 0 )) || "$qvm_tool" ssh "$vm" "test -f '$remote/build.txt'"; then
    "$qvm_tool" get "$vm" "$remote/build.txt" "$scratch/" || exit 1
    cat "$scratch/build.txt" >>"$log"
fi
if (( rc == 0 )); then
    artifacts=build/native/$vm
    mkdir -p "$artifacts"
    "$qvm_tool" get "$vm" "$remote/espeak-ng-data.tgz" "$scratch/" || rc=$?
    if (( rc == 0 )); then
        mv -- "$scratch/espeak-ng-data.tgz" "$artifacts/"
        echo "Language data archive: $artifacts/espeak-ng-data.tgz" | tee -a "$log"
        echo "Guest work directory: $remote"
    fi
fi
echo "Build exit: $rc" >>"$log"
echo "Saved $log (exit $rc)"
exit "$rc"
