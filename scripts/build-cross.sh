#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd "$(dirname "$0")/.."
: "${QNX_HOST:?source ~/qnx800/qnxsdp-env.sh first}"
: "${QNX_TARGET:?source ~/qnx800/qnxsdp-env.sh first}"
root=$PWD

commit=$(./scripts/fetch-upstream.sh)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/piper"
git -C upstream/piper1-gpl archive "$commit" libpiper setup.py | tar -x -C "$work/piper"
for change in patches/piper-*.patch; do
    sed 's/\r$//' "$change" | git -C "$work/piper" apply -
done
sed 's/\r$//' cmake/onnxruntime-group.patch | git -C "$work/piper" apply -
echo "Piper source: $commit"

runtime_repo=https://repo.oss.qnx.com/8.0.5/extra
runtime_version=1.24.4-r0

fetch_package() {
    local arch=$1 package=$2 digest=$3 archive=$4
    curl --fail --silent --show-error --location --retry 2 \
        "$runtime_repo/$arch/$package-$runtime_version.apk" -o "$archive"
    printf '%s  %s\n' "$digest" "$archive" | sha256sum --check --status
}

build_target() (
    local arch=$1 runtime_hash=$2 dev_hash=$3
    local stage=$work/$arch
    local include=$stage/include
    mkdir -p "$include"
    fetch_package "$arch" onnxruntime "$runtime_hash" "$stage/runtime.apk"
    fetch_package "$arch" onnxruntime-dev "$dev_hash" "$stage/dev.apk"
    # The archive has separate gzip members for the signature, control and payload.
    tar --ignore-zeros --warning=no-unknown-keyword -xzf "$stage/dev.apk" \
        -C "$include" --strip-components=3 usr/include/onnxruntime
    echo "$arch runtime package: onnxruntime $runtime_version, hashes verified"

    # The nested eSpeak configuration inherits these settings on its first run.
    export PIPER_QNX_ARCH=$arch
    export CMAKE_TOOLCHAIN_FILE=$root/cmake/qnx-toolchain.cmake
    local build=$stage/build
    cmake -S "$work/piper/libpiper" -B "$build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_PROJECT_INCLUDE="$root/cmake/cross-project.cmake" \
        -DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,defs \
        -DCMAKE_DISABLE_FIND_PACKAGE_onnxruntime=TRUE \
        -DPIPER_ORT_INCLUDE="$include"
    cmake --build "$build" --target espeak_ng_external-download --parallel 2
    local espeak=$build/espeak_ng/src/espeak_ng_external
    for change in "$root"/patches/espeak-*.patch; do
        sed 's/\r$//' "$change" | git -C "$espeak" apply -
    done

    local target=piper
    if [[ $arch == x86_64 ]]; then target=piper_exe; fi
    cmake --build "$build" --target "$target" --parallel 2
)

build_target x86_64 \
    b968a1f3436ae6c4ffa08cfb7bef829cdc54edffe8088c95982a2a4c25195890 \
    199e4245d10faeee928f7bc358207f5cc5b658c522bf39f0dfd3db30acf1ade2
build_target aarch64 \
    151e4cf54ba2fecd6366704ce64ffe4a292de5f971aefc0afe71bc99129be0ae \
    4c635df2d6accf217158c8e68d8c3a7e4bb415d9c159c840fa114a053c6ba741

for arch in x86_64 aarch64; do
    install -Dm755 "$work/$arch/build/libpiper.so" "build/cross/$arch/lib/libpiper.so"
    install -Dm644 "$work/piper/libpiper/include/piper.h" "build/cross/$arch/include/piper.h"
    echo "Built build/cross/$arch/lib/libpiper.so"
done
install -Dm755 "$work/x86_64/build/src/main/piper_exe" build/cross/x86_64/bin/piper_exe
