#!/bin/sh
set -eu
cd "$(dirname "$0")"
rm -f ./ort_probe
gcc -std=c11 -Wall -Wextra -Werror ort_probe.c -o ort_probe $(pkg-config --cflags --libs libonnxruntime)
output=$(./ort_probe)
printf '%s\n' "$output"
printf '%s\n' "$output" | grep -Eq '^ORT_API_VERSION=[0-9]+$'
printf '%s\n' "$output" | grep -Eq '^runtime_version=[0-9]+\.[0-9]+\.[0-9]+.*$'
printf '%s\n' "$output" | grep -qx 'environment_and_session_options=ok'
