/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/mman.h>
#include <sys/neutrino.h>
#include <time.h>
#include <unistd.h>
#include "qvoice_msgs.h"

static int service;
static uint32_t session;
static struct qv_ring *ring;

static void check(int ok, const char *step)
{
    if (!ok) {
        fprintf(stderr, "T7 fixture: %s (errno %d)\n", step, errno);
        exit(EXIT_FAILURE);
    }
}

static void heartbeat(void)
{
    struct qv_header beat = {QV_HEARTBEAT, QV_PROTOCOL, sizeof beat, session, 0};
    check(MsgSend(service, &beat, sizeof beat, NULL, 0) == EOK, "send heartbeat");
}

static void publish(qs_id id, uint32_t sequence, int16_t sample)
{
    const struct timespec pause = {.tv_nsec = 1000000};
    uint32_t write = __atomic_load_n(&ring->write_idx, __ATOMIC_RELAXED);
    while (write - __atomic_load_n(&ring->read_idx, __ATOMIC_ACQUIRE) >= QV_RING_SLOTS)
        nanosleep(&pause, NULL);
    struct qv_block *block = &ring->slot[write % QV_RING_SLOTS];
    *block = (struct qv_block){.id = id, .sequence = sequence, .count = QV_BLOCK_SAMPLES};
    for (unsigned i = 0; i < QV_BLOCK_SAMPLES; ++i)
        block->samples[i] = sample;
    __atomic_store_n(&ring->write_idx, write + 1, __ATOMIC_RELEASE);
    check(MsgSendPulse(service, -1, QV_BLOCK_READY, (int)session) == EOK, "publish block");
}

static void wait_release(void)
{
    struct pollfd gate = {.fd = STDIN_FILENO, .events = POLLIN};
    for (;;) {
        int ready = poll(&gate, 1, QV_HEARTBEAT_MS / 2);
        if (ready > 0) {
            char byte;
            check(read(gate.fd, &byte, 1) == 1 && byte == 'x', "read release");
            return;
        }
        check(ready == 0 || errno == EINTR, "wait for release");
        heartbeat();
    }
}

static void synth(int channel)
{
    uint64_t timeout = UINT64_C(250000000);
    struct qv_synth job;
    check(TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_RECEIVE, NULL, &timeout, NULL) != -1,
          "set receive limit");
    int rid = MsgReceive(channel, &job, sizeof job, NULL);
    if (rid == -1 && (errno == ETIMEDOUT || errno == EINTR)) {
        heartbeat();
        return;
    }
    check(rid > 0 && job.h.type == QV_SYNTH && job.h.session == session, "receive synth");
    check(MsgReply(rid, EOK, NULL, 0) == EOK, "accept synth");
    unsigned blocks = 1;
    if (strcmp(job.text, "This alert uses the engine.") == 0) {
        publish(job.id, 0, 3000);
    } else {
        // Hold a long job at a known edge while its alert arrives.
        publish(job.id, 0, 1000);
        wait_release();
        for (; blocks < 64; ++blocks)
            publish(job.id, blocks, 2000);
    }
    struct qv_result done = {
        .h = {QV_DONE, QV_PROTOCOL, sizeof done, session, 0},
        .id = job.id, .blocks = blocks, .status = QS_OK
    };
    check(MsgSend(service, &done, sizeof done, NULL, 0) == EOK, "finish synth");
}

int main(void)
{
    int channel = ChannelCreate(_NTO_CHF_FIXED_PRIORITY);
    check(channel != -1, "open engine channel");
    service = name_open(QV_SERVER, 0);
    check(service != -1, "open speech service");
    const struct qv_hello hello = {
        .h = {QV_HELLO, QV_PROTOCOL, sizeof hello, 0, 0},
        .chid = channel, .sample_rate = QV_DEFAULT_RATE
    };
    struct qv_welcome reply;
    check(MsgSend(service, &hello, sizeof hello, &reply, sizeof reply) == EOK, "join service");
    session = reply.session;
    int fd = shm_open(reply.shm_name, O_RDWR, 0);
    check(fd != -1, "open sample ring");
    ring = mmap(NULL, sizeof *ring, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    check(ring != MAP_FAILED && ring->session == session, "map sample ring");
    close(fd);
    for (;;)
        synth(channel);
}
