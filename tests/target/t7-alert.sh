#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../.."
vm=${1:?Usage: t7-alert.sh MACHINE}
if [[ ! $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]]; then
    echo "T7 invalid machine name: $vm" >&2
    exit 2
fi
count=${QV_T7_ATTEMPTS:-1000}
[[ $count =~ ^[1-9][0-9]{0,3}$ ]] || exit 2
busy=${QV_T7_BUSY:-0}
no_priorities=${QV_T7_NO_PRIORITIES:-0}
# Timed busy run (evidence/10-busy-timing/METHOD.md). Off by default: with these unset the
# check builds and prints exactly what it did before.
spin_threads=${QV_T7_SPIN_THREADS:-0}
busy_cpus=${QV_T7_CPUS:-1}
[[ $spin_threads =~ ^[0-8]$ && $busy_cpus =~ ^[12]$ ]] || exit 2
if [[ ( $spin_threads != 0 || $busy_cpus != 1 ) && ( $busy != 1 || ${QV_T7_MEASURE:-0} != 1 ) ]]; then
    echo 'T7 spinning threads and CPU count need the busy test with the alert clock.' >&2
    exit 2
fi
spin_flags=()
if [[ $spin_threads != 0 ]]; then spin_flags=(-DQV_T7_SPIN_THREADS="$spin_threads"); fi
if [[ $busy == 1 && ${QV_T7_DIRECT:-0} == 1 && $spin_threads == 0 ]]; then
    echo 'T7 busy test needs file output.' >&2
    exit 2
fi
if [[ $no_priorities == 1 && ( $busy != 1 || -z ${QV_TEST_SERVICE:-} ) ]]; then
    echo 'T7 priority control needs the busy test and a service built with QV_TEST_NO_PRIORITIES.' >&2
    exit 2
fi
boot=()
mode=()
program=t7-alert.py
if [[ ${QV_T7_DIRECT:-0} == 1 ]]; then
    boot+=(--sound)
    mode+=(direct)
    sound=${QV_SOUND_DIR:-../_shared/sound}
    if [[ -z ${QV_SOUND_DIR:-} && ! -d $sound ]]; then sound=../../_shared/sound; fi
    driver=$sound/x86_64/sndrv-ctrl-virtio_snd.so
    config=$sound/io_snd_virtio.conf
    [[ -s $driver && -s $config ]] || { echo 'T7 sound files missing' >&2; exit 77; }
fi
measure=${QV_T7_MEASURE:-0}
if [[ $measure == 1 && ${#mode[@]} == 0 ]]; then
    echo 'T7 alert measurement needs direct output.' >&2
    exit 2
fi

exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "T7 machine already in use: $vm" >&2
    exit 2
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/qvoice-t7.XXXXXXXX")
booted=0
cleanup() {
    if ((booted)); then "$qvm_tool" down "$vm" >/dev/null; fi
    if [[ -n ${driver_job:-} ]]; then wait "$driver_job" 2>/dev/null || :; fi
    if [[ -n ${measure_job:-} ]]; then
        kill "$measure_job" 2>/dev/null || :
        wait "$measure_job" 2>/dev/null || :
    fi
    rm -f -- "$stage/qvoice" "$stage/t7-engine" "$stage/boot.log" "$stage/driver.log" \
        "$stage/measure.port" "$stage/out.wav" "$stage/t7-capture.so" "$stage/qemu" "$stage/qemu.path" \
        "$stage/busy.c" "$stage/busy.py" "$stage/engine.o"
    rmdir -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
set +u
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u
sdk=(-Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror)
if [[ $busy == 1 ]]; then
    boot+=(--cpus "$busy_cpus")
    program=busy.py
    if [[ $no_priorities == 1 ]]; then
        engine_flags=(-DQV_TEST_NO_PRIORITIES)
    else
        engine_flags=()
    fi
    # Keep the real engine request and sample threads. Replace only voice generation.
    cat >"$stage/busy.c" <<'C'
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/neutrino.h>
#include <unistd.h>
#include "piper_voice.h"
#include "qvoice_msgs.h"

static struct piper_voice {
    bool miss;
    unsigned block;
    float samples[QV_BLOCK_SAMPLES];
} fixture;
static FILE *priorities;
static unsigned busy_attempt;
#ifdef QV_T7_SPIN_THREADS
#include <pthread.h>
#include <time.h>
static pthread_t spinners[QV_T7_SPIN_THREADS];
static int spinning;
static struct timespec spin_start;

static void *spin(void *unused)
{
    (void)unused;
    for (;;)
        for (volatile unsigned work = 0; work < 4096; ++work) {}
    return NULL;
}

/* CPU time of the spinning threads over wall time since they started: 2.0 means both CPUs. */
static void write_load(void)
{
    struct timespec now, used;
    double cpu = 0;
    clock_gettime(CLOCK_MONOTONIC, &now);
    for (int i = 0; i < spinning; ++i) {
        clockid_t clock;
        if (pthread_getcpuclockid(spinners[i], &clock) == 0 && clock_gettime(clock, &used) == 0)
            cpu += used.tv_sec + used.tv_nsec / 1e9;
    }
    double wall = (now.tv_sec - spin_start.tv_sec) + (now.tv_nsec - spin_start.tv_nsec) / 1e9;
    FILE *load = fopen("load.txt", "w");
    if (load) {
        fprintf(load, "Spinning engine threads %d, CPU time %.3f s over %.3f s, load %.2f CPUs\n",
                spinning, cpu, wall, wall > 0 ? cpu / wall : 0);
        fclose(load);
    }
}
#endif

static void record_priority(pid_t pid, int tid, const char *role)
{
    struct sched_param param;
    int policy = SchedGet(pid, tid, &param);
    if (policy == -1) {
        perror(role);
        exit(EXIT_FAILURE);
    }
    fprintf(priorities, "%s %s %d\n", role, policy == SCHED_RR ? "RR" : "other",
            param.sched_priority);
}

struct piper_voice *piper_voice_open(const char *name, const char *models,
                                   const char *language, unsigned rate)
{
    (void)name;
    (void)models;
    (void)language;
    (void)rate;
    priorities = fopen("priorities.txt", "w");
    if (!priorities || fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) == -1)
        return NULL;
    record_priority(0, 0, "Engine requests");
    /* Read the service settings before requests can change its priorities. */
    struct _msg_info peer;
    int service = name_open(QV_SERVER, 0);
    if (service == -1 || ConnectServerInfo(0, service, &peer) != service)
        return NULL;
    record_priority(peer.pid, 1, "Service requests");
    record_priority(peer.pid, 3, "Sound output");
    record_priority(peer.pid, 4, "Engine messages");
    name_close(service);
    if (fflush(priorities) != 0)
        return NULL;
    return &fixture;
}

bool piper_voice_start(struct piper_voice *voice, const char *name,
                       const char *text, unsigned speed)
{
    (void)name;
    (void)speed;
    if (priorities) {
        record_priority(0, 0, "Engine synthesis");
#ifdef QV_T7_SPIN_THREADS
        /* The extra threads take this thread's priority and never block. */
        clock_gettime(CLOCK_MONOTONIC, &spin_start);
        for (int i = 0; i < QV_T7_SPIN_THREADS; ++i)
            if (pthread_create(&spinners[spinning], NULL, spin, NULL) == 0)
                ++spinning;
        if (spinning)
            record_priority(0, (int)spinners[0], "Spinning engine thread");
#endif
        fclose(priorities);
        priorities = NULL;
    }
    voice->miss = strcmp(text, "This alert uses the engine.") == 0;
    voice->block = 0;
    return true;
}

bool piper_voice_next(struct piper_voice *voice, const float **samples,
                      size_t *count, bool *last)
{
    if (voice->block) {
        // Stay runnable until the test releases this job after the alert.
        FILE *ready = fopen("busy.txt", "w");
        if (!ready)
            return false;
        fprintf(ready, "%u\n", ++busy_attempt);
        if (fclose(ready) != 0)
            return false;
        char release;
        ssize_t received;
        do {
            for (volatile unsigned work = 0; work < 4096; ++work) {}
            received = read(STDIN_FILENO, &release, 1);
        } while (received == -1 && (errno == EAGAIN || errno == EINTR));
        if (received != 1 || release != 'x')
            return false;
#ifdef QV_T7_SPIN_THREADS
        write_load();
#endif
    }
    float level = (voice->miss ? 3000 : (voice->block ? 2000 : 1000)) / 32768.0f;
    for (unsigned i = 0; i < QV_BLOCK_SAMPLES; ++i)
        voice->samples[i] = level;
    *samples = voice->samples;
    *count = QV_BLOCK_SAMPLES;
    *last = ++voice->block == 2 || voice->miss;
    return true;
}

int qvoice_engine_main(int argc, char **argv);
int main(void)
{
    char *args[] = {"engine", "en_US-joe-medium", ".", ".", "22050", NULL};
    return qvoice_engine_main(5, args);
}
C
    cat >"$stage/busy.py" <<'PY'
import importlib.util
from pathlib import Path
import sys

spec = importlib.util.spec_from_file_location("alert_test", "t7-alert.py")
alert_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(alert_test)
submit = alert_test.submit
state = alert_test.state
count = int(sys.argv[1])
attempt = 0


def state_after_priority_check():
    try:
        if Path("priorities.txt").stat().st_size:
            alert_test.state = state
            return state()
    except FileNotFoundError:
        pass
    return {}


def wait_for_service_at_startup():
    # A read of the speech device would give the service the caller's priority.
    if Path("/dev/name/local/qvoice.engine").exists():
        alert_test.state = state_after_priority_check
        return {"engine": "0"}
    return {}


def submit_while_busy(device, sentence):
    global attempt
    if device == "alert" and sentence == alert_test.ALERT and attempt < count:
        attempt += 1

        def engine_is_spinning():
            try:
                return Path("busy.txt").read_text() == f"{attempt}\n"
            except FileNotFoundError:
                return False

        alert_test.until(engine_is_spinning, f"busy engine for alert {attempt}")
    return submit(device, sentence)


alert_test.state = wait_for_service_at_startup
alert_test.submit = submit_while_busy
if len(sys.argv) == 4 and sys.argv[2] == "direct":
    # Timed busy run: only the timed alerts. The other checks belong to the gate.
    def timed_alerts(engine, fd, count, clock=None, replies=None):
        assert clock is not None, "timed busy run needs the alert clock"
        for _ in range(count):
            interrupted = submit_while_busy("say", alert_test.NORMAL)
            alert_test.event(fd, 1, interrupted, 0)
            before = alert_test.time.monotonic_ns()
            clock.sendall(b"sync\n")
            assert replies.readline() == b"ok\n", "clock sync reply"
            after = alert_test.time.monotonic_ns()
            requested = alert_test.time.monotonic_ns()
            alert = submit_while_busy("alert", alert_test.ALERT)
            clock.sendall(f"{before} {after} {requested}\n".encode())
            alert_test.event(fd, 2, interrupted, 2)
            alert_test.event(fd, 1, alert, 0)
            alert_test.event(fd, 2, alert, 1)
            alert_test.event(fd, 3, 0, 0)
            engine.stdin.write(b"x")
            engine.stdin.flush()

    alert_test.check_direct = timed_alerts
    alert_test.run(count, True, int(sys.argv[3]))
else:
    alert_test.run(count, False)
assert attempt == count, f"checked {attempt} of {count} busy alert requests"
print(f"PASS engine was busy before each of the {count} alert requests", flush=True)
PY
    includes=(-Iinclude -Isrc/ipc -Isrc/engine)
    qcc "${sdk[@]}" "${includes[@]}" "${engine_flags[@]}" -Dmain=qvoice_engine_main \
        -c src/engine/engine.c -o "$stage/engine.o"
    qcc "${sdk[@]}" "${includes[@]}" "${spin_flags[@]}" "$stage/busy.c" "$stage/engine.o" -lm -o "$stage/t7-engine"
else
    qcc "${sdk[@]}" -Iinclude -Isrc/ipc tests/target/t7-engine.c -o "$stage/t7-engine"
fi
if [[ -n ${QV_TEST_SERVICE:-} ]]; then
    cp -- "$QV_TEST_SERVICE" "$stage/qvoice"
else
    make build/qnx-x86_64/qvoice >/dev/null
    cp -- build/qnx-x86_64/qvoice "$stage/qvoice"
fi
if [[ $measure == 1 ]]; then
    capture=$stage/out.wav
    command -v "${QEMU:-qemu-system-x86_64}" >"$stage/qemu.path"
    cc -Wall -Wextra -Werror -fPIC -shared tests/target/t7-capture.c -ldl -o "$stage/t7-capture.so"
    cat >"$stage/qemu" <<'SH'
#!/usr/bin/env bash
set -eu
stage=$(dirname "$0")
export QV_T7_CAPTURE="$stage/out.wav"
export LD_PRELOAD="$stage/t7-capture.so"
exec "$(cat "$stage/qemu.path")" "$@"
SH
    chmod +x "$stage/qemu"
    boot=(--qemu "$stage/qemu" -- -audiodev "wav,id=snd0,path=$capture,out.format=s16,out.frequency=44100,out.channels=2,timer-period=1000"
        -device virtio-sound-pci,audiodev=snd0)
fi
while :; do
    guests=$("$qvm_tool" list | awk '$2 == "active" && $1 ~ /^(stillwatch|piper-voice-qnx)-/ { ++n } END { print n+0 }')
    if ((guests > 2)); then
        sleep 60
        continue
    fi
    if "$qvm_tool" up "$vm" "${boot[@]}" >"$stage/boot.log" 2>&1; then break; fi
    case $(cat "$stage/boot.log") in
        *"limit reached:"*) sleep 60; continue;;
        *"did not answer ssh"*) booted=1;;
    esac
    sed '/did not answer ssh/s/ after .*$//' "$stage/boot.log" >&2
    exit 1
done
booted=1
guests=$("$qvm_tool" list | awk '$2 == "active" { ++n } END { print n+0 }')
echo "T7 active guests at boot: $guests"
if ((${#mode[@]})); then
    capture=${capture:-$("$qvm_tool" info "$vm" | sed -n 's/^dir=//p')/out.wav}
    "$qvm_tool" put "$vm" "$driver" "$config" /tmp/
    "$qvm_tool" sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
        chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
        exec io-snd -c /tmp/io_snd_virtio.conf </dev/null >/tmp/vsnd-start.log 2>&1' \
        >"$stage/driver.log" 2>&1 &
    driver_job=$!
    "$qvm_tool" ssh "$vm" 'waitfor /dev/snd/controlC0 10'
fi
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-t7.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" put "$vm" "$stage/qvoice" "$stage/t7-engine" tests/target/t7-alert.py "$remote/"
if [[ $busy == 1 ]]; then
    "$qvm_tool" put "$vm" "$stage/busy.py" "$remote/"
fi
if [[ $measure == 1 ]]; then
    python3 -B tests/target/t7-measure.py "$capture" "$stage/measure.port" "$count" &
    measure_job=$!
    for ((i = 0; i < 100; i++)); do
        [[ -s $stage/measure.port ]] && break
        sleep 0.02
    done
    port=$(cat "$stage/measure.port")
    [[ $port =~ ^[0-9]+$ ]]
    mode+=("$port")
fi
guest_status=0
timeout "$([[ $spin_threads != 0 ]] && echo 900s || echo 180s)" "$qvm_tool" sudo "$vm" "cd '$remote' && chmod 755 qvoice t7-engine &&
    python3 -B '$program' '$count' ${mode[*]}" || guest_status=$?
# Show the sound driver's own log lines, which name a failing step.
driver_log=$("$qvm_tool" sudo "$vm" 'slog2info 2>/dev/null | grep -i vsnd | grep -vF " sudo." | tail -20' 2>/dev/null || :)
[[ -z $driver_log ]] || printf 'T7 sound driver log:\n%s\n' "$driver_log"
((guest_status == 0)) || exit "$guest_status"
if [[ $busy == 1 ]]; then
    observed=$("$qvm_tool" ssh "$vm" "cat '$remote/priorities.txt'" | tr -d '\r')
    printf '%s\n' "$observed"
    if [[ $spin_threads != 0 ]]; then
        "$qvm_tool" ssh "$vm" "cat '$remote/load.txt'" | tr -d '\r'
        observed=$(head -n 5 <<<"$observed")
        if [[ $no_priorities == 1 ]]; then observed=; fi
    fi
    expected=$'Engine requests RR 8\nService requests RR 12\nSound output RR 14\nEngine messages RR 12\nEngine synthesis RR 8'
    if [[ $spin_threads != 0 && $no_priorities == 1 ]]; then
        echo 'T7 every role at priority 10 in this run, as asked.'
    elif [[ $observed != "$expected" ]]; then
        echo 'FAIL T7 engine, request and sound priorities differ from the expected order.'
        exit 1
    else
        echo 'PASS T7 engine, request and sound priorities match the expected order.'
    fi
fi
if [[ $measure == 1 ]]; then
    wait "$measure_job"
    measure_job=
fi
if ((${#mode[@]})); then
    "$qvm_tool" down "$vm" >/dev/null
    booted=0
    if [[ $spin_threads == 0 ]]; then python3 tests/target/t7-alert.py capture "$capture" "$count"; fi
fi
