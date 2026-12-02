#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/qvm}
cd "$(dirname "$0")/.."
vm=${1:?usage: run-upstream-tests.sh MACHINE [GUEST_BUILD_DIR]}
remote=${2:-}
if [[ $# -gt 2 || ! $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]]; then
    echo 'Usage: run-upstream-tests.sh MACHINE [GUEST_BUILD_DIR]' >&2
    exit 2
fi
if [[ -n $remote && ! $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]; then
    echo 'Invalid guest build directory.' >&2
    exit 2
fi

mkdir -p "build/upstream-tests/$vm"
log=$(mktemp -d "build/upstream-tests/$vm/run.XXXXXXXX")
echo "T3 logs in $log"
stage='prepare the licensed voices'
trap 'status=$?; if (( status != 0 )); then printf "T3 stopped. Could not %s. Exit %s. Logs in %s.\n" "$stage" "$status" "$log" >&2; fi' EXIT

voice=en_US-joe-medium.onnx
model=${PIPER_TEST_MODEL:-$log/$voice}
base=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05
if [[ -z ${PIPER_TEST_MODEL:-} ]]; then
    curl -fsSL --retry 2 "$base/en/en_US/joe/medium/$voice" -o "$model"
    curl -fsSL --retry 2 "$base/en/en_US/joe/medium/$voice.json" -o "$model.json"
fi
printf '%s  %s\n' \
    abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$model" \
    9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$model.json" \
    | sha256sum --check --status

mkdir -p "$log/fixtures/english" "$log/fixtures/ukrainian" "$log/fixtures/mandarin"
cp -- "$model" "$log/fixtures/english/model.onnx"
# Match the defaults that the upstream English case checks. Leave the Joe files intact.
python3 - "$model.json" "$log/fixtures/english/model.onnx.json" <<'PY'
import json
import sys
from pathlib import Path

config = json.loads(Path(sys.argv[1]).read_text())
config["inference"].update(length_scale=1.0, noise_scale=0.667, noise_w=0.8)
Path(sys.argv[2]).write_text(json.dumps(config))
PY
fetch_voice() {
    local source=$1 destination=$2
    curl -fsSL --retry 2 "$base/$source.onnx" -o "$log/fixtures/$destination/model.onnx"
    curl -fsSL --retry 2 "$base/$source.onnx.json" -o "$log/fixtures/$destination/model.onnx.json"
}
fetch_voice uk/uk_UA/ukrainian_tts/medium/uk_UA-ukrainian_tts-medium ukrainian
fetch_voice zh/zh_CN/chaowen/medium/zh_CN-chaowen-medium mandarin
tar -cf "$log/fixtures.tar" -C "$log" fixtures

if [[ -z $remote ]]; then
    stage='build native Piper'
    PIPER_NATIVE_LOG="$log/native.log" ./scripts/build-native.sh "$vm" >"$log/native-summary.txt" 2>&1
    remote=$(sed -n 's/^Guest work directory: //p' "$log/native-summary.txt")
    [[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
fi

stage='stage the guest tests'
run=$("$qvm_tool" ssh "$vm" "mktemp -d '$remote/t3.XXXXXXXX'")
[[ $run =~ ^/[a-zA-Z0-9_./-]+$ ]]
cat >"$log/test-guest.sh" <<'GUEST'
#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
native=$1
run=$2
cd "$run"
tar -xf fixtures.tar

# Supply just the licensed voice to the upstream test build.
lock="$native/t3.lock"
mkdir "$lock"
download="$native/libpiper/tests/DownloadModel.cmake"
restore() {
    mv "$lock/DownloadModel.cmake" "$download"
    rmdir "$lock"
    cmake -S "$native/libpiper" -B "$native/build" -DPIPER_BUILD_TESTS=OFF \
        -U PIPER_T3_FIXTURE_DIR -U CMAKE_DISABLE_FIND_PACKAGE_GTest
}
cp "$download" "$lock/DownloadModel.cmake"
trap restore EXIT
cat >"$download" <<'CMAKE'
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
function(download_piper_model)
    cmake_parse_arguments(ARG "" "VOICE;OUTPUT_DIR" "" ${ARGN})
    if(ARG_OUTPUT_DIR STREQUAL "EN_MODEL_DIR")
        set(voice english)
    elseif(ARG_OUTPUT_DIR STREQUAL "TEXT_MODEL_DIR")
        set(voice ukrainian)
    elseif(ARG_OUTPUT_DIR STREQUAL "ZH_MODEL_DIR")
        set(voice mandarin)
    else()
        message(FATAL_ERROR "Unexpected Piper test fixture ${ARG_OUTPUT_DIR}")
    endif()
    set(${ARG_OUTPUT_DIR} "${PIPER_T3_FIXTURE_DIR}/${voice}" PARENT_SCOPE)
endfunction()

function(download_g2pw_data)
    cmake_parse_arguments(ARG "" "OUTPUT_DIR" "" ${ARGN})
    set(${ARG_OUTPUT_DIR} "${CMAKE_BINARY_DIR}/unavailable/g2pw" PARENT_SCOPE)
endfunction()
CMAKE

# Reuse the patched dependency and language data from the native build.
cmake -S "$native/libpiper" -B "$native/build" -DPIPER_BUILD_TESTS=ON \
    -DPIPER_T3_FIXTURE_DIR="$run/fixtures" -DCMAKE_DISABLE_FIND_PACKAGE_GTest=ON
cmake --build "$native/build" --target piper_test --parallel 2

mkdir tmp
export TMPDIR="$run/tmp"
export LD_LIBRARY_PATH="$native/build${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
test_bin="$native/build/tests/piper_test"
filter='PinyinTest.HanziMonoFallback:PinyinTest.PolyphonicKnownLimitation:PinyinTest.DataDirG2pwSubdir:PinyinTest.DataDirRootDicts'
"$test_bin" --gtest_list_tests --gtest_filter="$filter" >excluded.txt
exclude=$(printf '%s' "$filter" | sed 's/\./\\./g; s/:/|/g')
status=0
ctest --test-dir "$native/build" -E "^($exclude)$" --no-tests=error \
    --output-junit "$run/results.xml" || status=$?
printf '%s\n' "$status" >test-status.txt
GUEST
"$qvm_tool" put "$vm" "$log/test-guest.sh" "$log/fixtures.tar" "$run/"

stage='build and run the native tests'
guest_status=0
"$qvm_tool" ssh "$vm" "sh '$run/test-guest.sh' '$remote' '$run' >'$run/run.log' 2>&1" || guest_status=$?
"$qvm_tool" get "$vm" "$run/run.log" "$log/"
if (( guest_status != 0 )); then exit "$guest_status"; fi
for file in excluded.txt results.xml test-status.txt; do
    "$qvm_tool" get "$vm" "$run/$file" "$log/"
done

trap - EXIT
python3 - "$log" <<'PY'
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

logs = Path(sys.argv[1])
counts = {"PASS": 0, "FAIL": 0, "SKIP": 0}


def report(result, name, reason=""):
    counts[result] += 1
    print(f"{result} {name}{'. ' + reason if reason else ''}")


for case in ET.parse(logs / "results.xml").iter("testcase"):
    name = case.attrib["name"]
    failure = case.find("failure")
    skipped = case.find("skipped")
    if failure is not None:
        report("FAIL", name, "See results.xml for the assertion.")
    elif skipped is not None:
        reason = skipped.get("message", "").strip()
        report("SKIP", name, reason or "The upstream test skipped this case.")
    elif case.get("status") == "run":
        report("PASS", name)
    else:
        report("SKIP", name, "The upstream test did not run this case.")

for line in (logs / "excluded.txt").read_text().splitlines():
    name = line.strip().split(" #", 1)[0]
    if line.startswith("  "):
        report("SKIP", suite + name, "Needs Mandarin dictionaries. Piper v1.8.0 uses an unpinned branch for them.")
    elif name.endswith("."):
        suite = name

status = int((logs / "test-status.txt").read_text())
print(f"T3: {counts['PASS']} passed, {counts['FAIL']} failed, {counts['SKIP']} skipped.")
sys.exit(0 if counts["PASS"] and not counts["FAIL"] and status == 0 else 1)
PY
