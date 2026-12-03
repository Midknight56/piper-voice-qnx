/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <sched.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/mman.h>
#include <sys/neutrino.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "piper_voice.h"
#include "qvoice_msgs.h"

#define NS_PER_MS UINT64_C(1000000)
#define SEND_TIMEOUT_MS 500u
#define RETRY_MS 250u
#define RING_WAIT_MS 2u
#define WORKER_DONE_PULSE (_PULSE_CODE_MINAVAIL + 1)
#define ENGINE_PRIORITY 8

struct engine_session {
    struct qv_ring *ring;
    struct piper_voice *voice;
    uint32_t token;
    pid_t service_pid;
    int service_coid;
    int chid;
    int wake_coid;
    pthread_t worker;
    bool active; /* Owned by the request thread. */
    bool stop;   /* Written by the request thread, read by the audio worker. */
    bool ready;  /* Published by the audio worker. */
    struct qv_synth job;
    struct qv_result result;
};

static uint64_t monotonic_ns(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint64_t)now.tv_sec * (1000u * NS_PER_MS) + (uint64_t)now.tv_nsec;
}

static void pause_ms(unsigned ms)
{
    struct timespec delay = {
        .tv_sec = ms / 1000u, .tv_nsec = (long)(ms % 1000u) * NS_PER_MS
    };
    nanosleep(&delay, NULL);
}

static int send_service(int coid, const void *message, size_t bytes,
                        void *reply, size_t reply_bytes)
{
    uint64_t duration = SEND_TIMEOUT_MS * NS_PER_MS;
    if (TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_SEND | _NTO_TIMEOUT_REPLY,
                     NULL, &duration, NULL) == -1)
        return -1;
    return MsgSend(coid, message, bytes, reply, reply_bytes);
}

static bool stopped(const struct engine_session *session)
{
    return __atomic_load_n(&session->stop, __ATOMIC_ACQUIRE);
}

static int publish(struct engine_session *session, const struct qv_block *block)
{
    struct qv_ring *ring = session->ring;
    uint32_t write = __atomic_load_n(&ring->write_idx, __ATOMIC_RELAXED);
    for (;;) {
        if (stopped(session))
            return QS_UNAVAILABLE;
        uint32_t read = __atomic_load_n(&ring->read_idx, __ATOMIC_ACQUIRE);
        uint32_t used = write - read;
        if (used < QV_RING_SLOTS)
            break;
        if (used != QV_RING_SLOTS)
            return QS_IO;
        pause_ms(RING_WAIT_MS);
    }
    ring->slot[write % QV_RING_SLOTS] = *block;
    __atomic_store_n(&ring->write_idx, write + 1, __ATOMIC_RELEASE);
    /* A dropped wakeup is safe. The service also drains on control messages. */
    MsgSendPulse(session->service_coid, -1, QV_BLOCK_READY, (int)session->token);
    return QS_OK;
}

static int16_t pcm16(float sample)
{
    if (!isfinite(sample))
        return 0;
    if (sample >= 1.0f)
        return INT16_MAX;
    if (sample <= -1.0f)
        return INT16_MIN;
    return (int16_t)(sample * 32768.0f);
}

static int synthesize(struct engine_session *session, uint32_t *blocks)
{
    const struct qv_synth *job = &session->job;
    if (!piper_voice_start(session->voice, job->voice, job->text, job->rate))
        return QS_IO;

    struct qv_block block = {.id = job->id};
    bool last = false;
    while (!last) {
        if (stopped(session))
            return QS_UNAVAILABLE;
        const float *samples;
        size_t count;
        if (!piper_voice_next(session->voice, &samples, &count, &last))
            return QS_IO;
        for (size_t i = 0; i < count; ++i) {
            block.samples[block.count++] = pcm16(samples[i]);
            if (block.count == QV_BLOCK_SAMPLES) {
                int status = publish(session, &block);
                if (status != QS_OK)
                    return status;
                block = (struct qv_block){.id = job->id, .sequence = ++*blocks};
            }
        }
    }
    if (block.count) {
        int status = publish(session, &block);
        if (status != QS_OK)
            return status;
        ++*blocks;
    }
    return *blocks ? QS_OK : QS_IO;
}

static void finish_job(struct engine_session *session, uint32_t blocks, int status)
{
    session->result = (struct qv_result){
        .h = {status == QS_OK ? QV_DONE : QV_ERROR, QV_PROTOCOL,
              sizeof session->result, session->token, 0},
        .id = session->job.id, .blocks = blocks, .status = status
    };
    __atomic_store_n(&session->ready, true, __ATOMIC_RELEASE);
}

static void *audio_worker(void *arg)
{
    struct engine_session *session = arg;
    uint32_t blocks = 0;
    int status = synthesize(session, &blocks);
    finish_job(session, blocks, status);
    MsgSendPulse(session->wake_coid, -1, WORKER_DONE_PULSE, 0);
    return NULL;
}

static bool valid_voice(const char *name)
{
    static const char allowed[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-";
    const char *end = memchr(name, '\0', QS_VOICE_MAX + 1);
    return end && end != name && strspn(name, allowed) == (size_t)(end - name);
}

static int synth_error(const struct engine_session *session,
                       const struct qv_synth *job, const struct _msg_info *info)
{
    static const uint8_t zero[sizeof job->reserved];
    if (info->pid != session->service_pid)
        return EACCES;
    if (info->srcmsglen != sizeof *job || info->msglen != sizeof *job ||
        job->h.type != QV_SYNTH || job->h.version != QV_PROTOCOL ||
        job->h.bytes != sizeof *job || job->h.reserved)
        return EINVAL;
    if (job->h.session != session->token)
        return ESTALE;
    if (!job->id || job->rate < 50 || job->rate > 200 ||
        !job->text_bytes || job->text_bytes > QS_TEXT_MAX ||
        job->text[job->text_bytes] || memchr(job->text, 0, job->text_bytes) ||
        memchr(job->text, '\r', job->text_bytes) ||
        memchr(job->text, '\n', job->text_bytes) || !valid_voice(job->voice) ||
        memcmp(job->reserved, zero, sizeof zero))
        return EINVAL;
    return session->active ? EBUSY : EOK;
}

static void accept_synth(struct engine_session *session, int rid,
                         const struct qv_synth *job, const struct _msg_info *info)
{
    int error = synth_error(session, job, info);
    if (error != EOK) {
        MsgError(rid, error);
        return;
    }
    if (MsgReply(rid, EOK, NULL, 0) == -1)
        return;
    session->job = *job;
    session->active = pthread_create(&session->worker, NULL, audio_worker, session) == 0;
    if (!session->active)
        finish_job(session, 0, QS_IO);
}

static void join_worker(struct engine_session *session)
{
    if (session->active) {
        pthread_join(session->worker, NULL);
        session->active = false;
    }
}

static void run_session(struct engine_session *session)
{
    const struct qv_header heartbeat = {
        QV_HEARTBEAT, QV_PROTOCOL, sizeof heartbeat, session->token, 0
    };
    uint64_t next_beat = monotonic_ns() + QV_HEARTBEAT_MS * NS_PER_MS;
    for (;;) {
        if (__atomic_load_n(&session->ready, __ATOMIC_ACQUIRE)) {
            join_worker(session);
            __atomic_store_n(&session->ready, false, __ATOMIC_RELAXED);
            if (send_service(session->service_coid, &session->result,
                             sizeof session->result, NULL, 0) != EOK)
                return;
        }
        uint64_t now = monotonic_ns();
        if (now >= next_beat) {
            if (send_service(session->service_coid, &heartbeat, sizeof heartbeat,
                             NULL, 0) != EOK)
                return;
            next_beat = now + QV_HEARTBEAT_MS * NS_PER_MS;
            continue;
        }

        union {
            struct _pulse pulse;
            struct qv_synth job;
        } message;
        struct _msg_info info;
        uint64_t delay = next_beat - now;
        if (TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_RECEIVE, NULL,
                         &delay, NULL) == -1)
            return;
        int rid = MsgReceive(session->chid, &message, sizeof message, &info);
        if (rid > 0)
            accept_synth(session, rid, &message.job, &info);
        else if (rid == -1 && errno != ETIMEDOUT && errno != EINTR)
            return;
    }
}

static struct qv_ring *open_ring(const struct qv_welcome *welcome, unsigned rate)
{
    const char *name = welcome->shm_name;
    if (!welcome->session || !memchr(name, '\0', sizeof welcome->shm_name) ||
        name[0] != '/' || !name[1] || strchr(name + 1, '/'))
        return MAP_FAILED;
    int fd = shm_open(name, O_RDWR, 0);
    if (fd == -1)
        return MAP_FAILED;
    struct stat st;
    struct qv_ring *ring = MAP_FAILED;
    if (fstat(fd, &st) == 0 && st.st_size == sizeof *ring)
        ring = mmap(NULL, sizeof *ring, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (ring == MAP_FAILED)
        return MAP_FAILED;
    if (ring->version != QV_PROTOCOL || ring->session != welcome->session ||
        ring->sample_rate != rate || ring->reserved || ring->write_idx || ring->read_idx) {
        munmap(ring, sizeof *ring);
        return MAP_FAILED;
    }
    return ring;
}

static void connect_service(struct piper_voice *voice, unsigned rate)
{
    struct engine_session session = {
        .ring = MAP_FAILED, .voice = voice, .wake_coid = -1, .chid = -1
    };
    session.service_coid = name_open(QV_SERVER, 0);
    if (session.service_coid == -1)
        return;
    struct _msg_info peer;
    if (ConnectServerInfo(0, session.service_coid, &peer) != session.service_coid)
        goto done;
    session.service_pid = peer.pid;
    session.chid = ChannelCreate(_NTO_CHF_FIXED_PRIORITY);
    if (session.chid == -1)
        goto done;
    session.wake_coid = ConnectAttach(0, 0, session.chid, _NTO_SIDE_CHANNEL, 0);
    if (session.wake_coid == -1)
        goto done;

    const struct qv_hello hello = {
        .h = {QV_HELLO, QV_PROTOCOL, sizeof hello, 0, 0},
        .chid = session.chid, .sample_rate = rate
    };
    struct qv_welcome welcome = {0};
    if (send_service(session.service_coid, &hello, sizeof hello,
                     &welcome, sizeof welcome) != EOK)
        goto done;
    session.ring = open_ring(&welcome, rate);
    if (session.ring != MAP_FAILED) {
        session.token = welcome.session;
        run_session(&session);
        __atomic_store_n(&session.stop, true, __ATOMIC_RELEASE);
        join_worker(&session);
        munmap(session.ring, sizeof *session.ring);
    }

done:
    if (session.wake_coid != -1)
        ConnectDetach(session.wake_coid);
    if (session.chid != -1)
        ChannelDestroy(session.chid);
    name_close(session.service_coid);
}

int main(int argc, char **argv)
{
    char *end = NULL;
    errno = 0;
    unsigned long rate = argc == 5 ? strtoul(argv[4], &end, 10) : 0;
    if (argc != 5 || !valid_voice(argv[1]) || !argv[2][0] || !argv[3][0] ||
        errno || *end || rate < 8000 || rate > 96000) {
        fprintf(stderr, "Usage: qvoice-engine VOICE MODEL_DIR ESPEAK_DATA SAMPLE_RATE\n");
        return EXIT_FAILURE;
    }
#ifndef QV_TEST_NO_PRIORITIES
    /* Synthesis and library threads inherit this priority when created. */
    struct sched_param param = {.sched_priority = ENGINE_PRIORITY};
    int status = pthread_setschedparam(pthread_self(), SCHED_RR, &param);
    if (status != EOK)
        fprintf(stderr, "Speech engine: could not set round robin priority %d: %s\n",
                ENGINE_PRIORITY, strerror(status));
#endif
    struct piper_voice *voice = piper_voice_open(argv[1], argv[2], argv[3], rate);
    if (!voice) {
        fprintf(stderr, "Could not load voice %s at %lu Hz\n", argv[1], rate);
        return EXIT_FAILURE;
    }
    for (;;) {
        connect_service(voice, rate);
        pause_ms(RETRY_MS);
    }
}
