#!/usr/bin/env bash
set -euo pipefail

image_dir=$(realpath -- "$1")
case "$image_dir" in
    "$HOME"/qsti-c6/*) ;;
    *) echo 'Use a private image under ~/qsti-c6.' >&2; exit 2 ;;
esac
port=23206
run_dir=$(mktemp -d "$HOME/qsti-c6/guest.XXXXXX")
qemu_pid=
cleanup() {
    if [[ -n $qemu_pid ]]; then
        kill "$qemu_pid" 2>/dev/null || true
        wait "$qemu_pid" || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

qemu-system-x86_64 -smp 2 -enable-kvm -cpu host -m 2G \
    -snapshot -drive "file=$image_dir/disk-qemu,if=ide,id=drv0,format=raw" \
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$port-:22" \
    -device virtio-net-pci,netdev=net0 \
    -kernel "$image_dir/ifs.bin" -serial "file:$run_dir/console.log" \
    -object rng-random,filename=/dev/urandom,id=rng0 -device virtio-rng-pci,rng=rng0 \
    -vga none -device virtio-vga -display none -monitor none -audiodev none,id=silent &
qemu_pid=$!

ssh_guest=(sshpass -e ssh -n -p "$port" -o ConnectTimeout=3 -o LogLevel=ERROR
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null qnxuser@127.0.0.1)
for attempt in $(seq 1 60); do
    if ! kill -0 "$qemu_pid" 2>/dev/null; then
        echo 'The probe guest process stopped.' >&2
        exit 2
    fi
    if "${ssh_guest[@]}" true 2>/dev/null; then
        break
    fi
    if [[ $attempt == 60 ]]; then
        echo "The probe could not log in. Console: $run_dir/console.log" >&2
        exit 2
    fi
    sleep 2
done

echo 'Guest login OK'
"${ssh_guest[@]}" '
    result=0
    check() {
        if [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; then
            printf "PASS %s: " "$1"
            cat "$1"
        else
            printf "FAIL %s: expected marker is missing or differs\n" "$1"
            result=1
        fi
    }
    check /proc/boot/e10c6-boot.txt "E10 C6 boot marker"
    check /data/e10c6-disk.txt "E10 C6 disk marker"
    exit "$result"
'
