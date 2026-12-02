/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/mman.h>
#include <sys/neutrino.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "fixture.h"

extern char **environ;
static pid_t engine_pid;

struct service {
    name_attach_t *channel;
    char shm_name[64];
    struct qv_ring *ring;
    uint32_t session;
    int engine_coid;
};

union incoming {
    struct _pulse pulse;
    struct qv_header h;
    struct qv_hello hello;
    struct qv_result result;
};

static void check(bool ok, const char *problem)
{
    if (!ok) {
        fprintf(stderr, "FAIL: %s (errno %d)\n", problem, errno);
        exit(EXIT_FAILURE);
    }
}

static void stop_engine(void)
{
    if (engine_pid > 0) {
        kill(engine_pid, SIGTERM);
        while (waitpid(engine_pid, NULL, 0) == -1 && errno == EINTR) {}
    }
}

static uint64_t now_ns(void)
{
    struct timespec now;
    check(clock_gettime(CLOCK_MONOTONIC, &now) == 0, "read test clock");
    return (uint64_t)now.tv_sec * 1000000000u + now.tv_nsec;
}

static uint64_t deadline(void)
{
    return now_ns() + 10000000000u;
}

static void arm_timeout(unsigned flags, uint64_t ns)
{
    check(TimerTimeout(CLOCK_MONOTONIC, flags, NULL, &ns, NULL) != -1,
          "set message timeout");
}

static void make_service(struct service *service, uint32_t session)
{
    service->session = session;
    service->engine_coid = -1;
    snprintf(service->shm_name, sizeof service->shm_name, "/qvoice-test-%ld-%u",
             (long)getpid(), session);
    int fd = shm_open(service->shm_name, O_CREAT | O_EXCL | O_RDWR, 0600);
    check(fd != -1, "create test ring");
    check(ftruncate(fd, sizeof *service->ring) == 0, "size test ring");
    service->ring = mmap(NULL, sizeof *service->ring, PROT_READ | PROT_WRITE,
                         MAP_SHARED, fd, 0);
    check(service->ring != MAP_FAILED, "map test ring");
    close(fd);
    *service->ring = (struct qv_ring){
        .version = QV_PROTOCOL, .session = session, .sample_rate = QV_DEFAULT_RATE
    };
    service->channel = name_attach(NULL, QV_SERVER, 0);
    check(service->channel, "attach fake service");
}

static uint16_t receive(struct service *service, union incoming *msg,
                        uint64_t limit)
{
    for (;;) {
        uint64_t now = now_ns();
        check(now < limit, "deadline waiting for engine message");
        arm_timeout(_NTO_TIMEOUT_RECEIVE, limit - now);
        struct _msg_info info;
        *msg = (union incoming){0};
        int rid = MsgReceive(service->channel->chid, msg, sizeof *msg, &info);
        check(rid >= 0, "receive engine message");
        if (rid == 0) {
            if (msg->pulse.code == _PULSE_CODE_DISCONNECT)
                ConnectDetach(msg->pulse.scoid);
            else if (msg->pulse.code == QV_BLOCK_READY) {
                check((uint32_t)msg->pulse.value.sival_int == service->session,
                      "pulse has correct session");
                return QV_BLOCK_READY;
            }
            continue;
        }
        if (msg->h.type == _IO_CONNECT) {
            check(MsgReply(rid, EOK, NULL, 0) == 0, "accept name connection");
            continue;
        }
        check(info.pid == engine_pid && (size_t)info.msglen >= sizeof msg->h &&
              (size_t)info.srcmsglen == msg->h.bytes &&
              msg->h.version == QV_PROTOCOL && !msg->h.reserved,
              "valid engine message header and sender");
        if (msg->h.type == QV_HELLO) {
            check(info.msglen == sizeof msg->hello && !msg->h.session &&
                  msg->hello.sample_rate == QV_DEFAULT_RATE &&
                  service->engine_coid == -1, "valid engine HELLO");
            service->engine_coid = ConnectAttach(0, info.pid, msg->hello.chid,
                                                _NTO_SIDE_CHANNEL, 0);
            check(service->engine_coid != -1, "attach engine request channel");
            struct qv_welcome welcome = {.session = service->session};
            strcpy(welcome.shm_name, service->shm_name);
            check(MsgReply(rid, EOK, &welcome, sizeof welcome) == 0,
                  "reply with session");
            return QV_HELLO;
        }
        check(msg->h.session == service->session, "message has current session");
        switch (msg->h.type) {
        case QV_HEARTBEAT:
            check(info.msglen == sizeof msg->h, "header only heartbeat");
            break;
        case QV_DONE:
        case QV_ERROR:
            check(info.msglen == sizeof msg->result, "full result message");
            break;
        default:
            check(false, "unexpected engine message type");
        }
        check(MsgReply(rid, EOK, NULL, 0) == 0, "acknowledge engine message");
        return msg->h.type;
    }
}

static void send_synth(const struct service *service, uint32_t session,
                       uint64_t id, const char *voice, const char *text,
                       unsigned rate, int expected_errno)
{
    struct qv_synth request = {
        .h = {QV_SYNTH, QV_PROTOCOL, sizeof request, session, 0},
        .id = id, .rate = rate, .text_bytes = strlen(text)
    };
    strcpy(request.voice, voice);
    strcpy(request.text, text);
    arm_timeout(_NTO_TIMEOUT_SEND | _NTO_TIMEOUT_REPLY, 1000000000u);
    int rc = MsgSend(service->engine_coid, &request, sizeof request, NULL, 0);
    check(expected_errno ? rc == -1 && errno == expected_errno : rc == EOK,
          expected_errno ? "reject invalid or busy SYNTH" : "accept SYNTH");
}

static uint32_t pending(const struct qv_ring *ring)
{
    return __atomic_load_n(&ring->write_idx, __ATOMIC_ACQUIRE) -
           __atomic_load_n(&ring->read_idx, __ATOMIC_RELAXED);
}

static void wait_full_heartbeat(struct service *service)
{
    uint64_t limit = deadline();
    bool was_full = false;
    for (;;) {
        uint16_t type = receive(service, &(union incoming){0}, limit);
        check(type != QV_DONE && type != QV_ERROR, "no result while ring is full");
        uint32_t used = pending(service->ring);
        check(used <= QV_RING_SLOTS, "ring never overwrites");
        if (type == QV_HEARTBEAT && was_full && used == QV_RING_SLOTS)
            return;
        was_full = used == QV_RING_SLOTS;
    }
}

static void collect(struct service *service, uint64_t id, unsigned total,
                    int expected_status, FILE *capture)
{
    unsigned samples = 0, blocks = 0;
    bool heard_signal = false, saw_short = false;
    uint64_t limit = deadline();
    union incoming msg;
    for (;;) {
        uint16_t type = receive(service, &msg, limit);
        while (pending(service->ring)) {
            check(pending(service->ring) <= QV_RING_SLOTS, "published ring fits");
            uint32_t index = service->ring->read_idx;
            const struct qv_block *block = &service->ring->slot[index % QV_RING_SLOTS];
            check(block->id == id && block->sequence == blocks &&
                  block->count && block->count <= QV_BLOCK_SAMPLES &&
                  !block->reserved && !saw_short, "block id, sequence and sample count");
            saw_short = block->count < QV_BLOCK_SAMPLES;
            if (!capture) {
                unsigned left = total - samples;
                check(block->count == (left < QV_BLOCK_SAMPLES ? left : QV_BLOCK_SAMPLES),
                      "fixture block count");
            }
            for (unsigned i = 0; i < QV_BLOCK_SAMPLES; ++i) {
                if (i >= block->count)
                    check(block->samples[i] == 0, "unused sample tail is zero");
                else if (!capture)
                    check(block->samples[i] == fixture_sample(samples + i),
                          "fixture sample content and order");
                else
                    heard_signal |= block->samples[i] != 0;
            }
            if (capture)
                check(fwrite(block->samples, sizeof block->samples[0], block->count,
                             capture) == block->count, "write captured samples");
            samples += block->count;
            ++blocks;
            __atomic_store_n(&service->ring->read_idx, index + 1, __ATOMIC_RELEASE);
        }
        if (type == QV_DONE || type == QV_ERROR) {
            check(type == (expected_status ? QV_ERROR : QV_DONE) &&
                  msg.result.id == id && msg.result.blocks == blocks &&
                  msg.result.status == expected_status, "result id, count and status");
            if (capture)
                check(samples > QV_RING_SLOTS * QV_BLOCK_SAMPLES && heard_signal,
                      "Piper returned speech across the ring");
            else
                check(samples == total, "total fixture sample count");
            printf("PASS request %llu: %u %s, %u samples, %s\n",
                   (unsigned long long)id, blocks, blocks == 1 ? "block" : "blocks",
                   samples, expected_status ? "expected error result" : "DONE");
            return;
        }
    }
}

static void drop_service(struct service *service)
{
    check(name_detach(service->channel, 0) == 0, "detach service name");
    check(ConnectDetach(service->engine_coid) == 0, "detach engine channel");
    check(shm_unlink(service->shm_name) == 0, "unlink test ring");
}

int main(int argc, char **argv)
{
    check(argc >= 7, "supply fixture or piper, engine and launch arguments");
    bool real_audio = strcmp(argv[1], "piper") == 0;
    struct service first, second;
    make_service(&first, 5);
    errno = posix_spawn(&engine_pid, argv[2], NULL, NULL, argv + 2, environ);
    check(!errno, "launch speech engine");
    atexit(stop_engine);
    check(receive(&first, &(union incoming){0}, deadline()) == QV_HELLO,
          "engine opens session");

    if (real_audio) {
        FILE *capture = fopen("hello.pcm", "wb");
        check(capture, "open audio capture file");
        send_synth(&first, first.session, 701, argv[argc - 4], "Hello", 100, 0);
        wait_full_heartbeat(&first);
        collect(&first, 701, 0, QS_OK, capture);
        check(fclose(capture) == 0, "close audio capture file");
        drop_service(&first);
        munmap(first.ring, sizeof *first.ring);
        return EXIT_SUCCESS;
    }

    send_synth(&first, first.session, 101, "fixture", "short", 125, 0);
    collect(&first, 101, SHORT_SAMPLES, QS_OK, NULL);
    send_synth(&first, first.session, 202, "fixture", "long", 125, 0);
    wait_full_heartbeat(&first);
    send_synth(&first, first.session, 203, "fixture", "short", 125, EBUSY);
    check(pending(first.ring) == QV_RING_SLOTS, "heartbeat leaves full ring intact");
    puts("PASS heartbeat and busy reply while all eight slots are full");
    collect(&first, 202, LONG_SAMPLES, QS_OK, NULL);
    send_synth(&first, first.session, 303, "fixture", "error", 125, 0);
    collect(&first, 303, QV_BLOCK_SAMPLES, QS_IO, NULL);
    send_synth(&first, first.session, 304, "fixture", "wrong rate", 125, 0);
    collect(&first, 304, 0, QS_IO, NULL);
    send_synth(&first, first.session, 305, "missing", "short", 125, 0);
    collect(&first, 305, 0, QS_IO, NULL);
    send_synth(&first, first.session, 306, "backup", "short", 125, 0);
    collect(&first, 306, SHORT_SAMPLES, QS_OK, NULL);

    send_synth(&first, first.session, 404, "fixture", "long", 125, 0);
    wait_full_heartbeat(&first);
    uint32_t old_index = __atomic_load_n(&first.ring->write_idx, __ATOMIC_ACQUIRE);
    drop_service(&first);
    make_service(&second, 9);
    check(receive(&second, &(union incoming){0}, deadline()) == QV_HELLO,
          "same engine reconnects to fresh session");
    uint32_t old_read = first.ring->read_idx;
    __atomic_store_n(&first.ring->read_idx, old_read + 1, __ATOMIC_RELEASE);

    send_synth(&second, first.session, 501, "fixture", "short", 125, ESTALE);
    send_synth(&second, second.session, 502, "../", "short", 125, EINVAL);
    send_synth(&second, second.session, 505, "fixture", "short", 125, 0);
    collect(&second, 505, SHORT_SAMPLES, QS_OK, NULL);
    check(__atomic_load_n(&first.ring->write_idx, __ATOMIC_ACQUIRE) == old_index,
          "old writer stays stopped after a slot is freed");
    puts("PASS stale session rejected and abandoned ring left intact");

    drop_service(&second);
    munmap(first.ring, sizeof *first.ring);
    munmap(second.ring, sizeof *second.ring);
    return EXIT_SUCCESS;
}
