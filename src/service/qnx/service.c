/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/iomsg.h>
#include <sys/mman.h>
#include <sys/neutrino.h>
#include <time.h>
#include <unistd.h>
#include "alert.h"
#include "lanes.h"
#include "service.h"

#define NS_PER_MS UINT64_C(1000000)
#define NS_PER_SEC UINT64_C(1000000000)
#define SYNTH_REPLY_MS 500u
#define RING_RECHECK_MS 20u

enum {
    REQUEST_PRIORITY = 12,
    OUTPUT_PRIORITY = 14
};

static void set_priority(const char *role, int priority)
{
#ifdef QV_TEST_NO_PRIORITIES
    (void)role;
    (void)priority;
#else
    struct sched_param param = {.sched_priority = priority};
    int status = pthread_setschedparam(pthread_self(), SCHED_RR, &param);
    if (status != EOK)
        fprintf(stderr, "%s: could not set round robin priority %d: %s\n",
                role, priority, strerror(status));
#endif
}

struct qv_service speech = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
    .output = {.file = -1},
    .settings = {.voice = "en_US-joe-medium", .rate = 100, .volume = 100}
};

/* The service lock covers the session and all queue state. Neither SYNTH nor
 * audio output holds it. The receiver can reply while the output worker waits. */
static struct {
    struct qv_ring *ring;
    struct qv_welcome welcome;
    pid_t pid;
    int chid;
    int scoid;
    unsigned rate;
    uint64_t beat;
    qs_id job;
    uint32_t seen;
    bool short_block;
    bool result_ready;
    struct qv_result result;
} engine;
static uint32_t generation;
static struct qv_alert_bank *alert_bank;
static const struct qv_alert_clip *queued_alerts[QV_ALERT_CAP];
static const struct qv_alert_clip *active_alert;
static size_t alert_read;
static bool fade_alert;

static unsigned alert_rate(void)
{
    return speech.output.file_rate ? speech.output.file_rate : QV_DEFAULT_RATE;
}

int qv_reload_alerts(const char *path)
{
    struct qv_alert_bank *replacement;
    int status = qv_alert_load(path, alert_rate(), &replacement);
    if (status)
        return status;
    pthread_mutex_lock(&speech.lock);
    qv_alert_put(alert_bank);
    alert_bank = replacement;
    pthread_mutex_unlock(&speech.lock);
    return 0;
}

static uint64_t now_ns(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (uint64_t)now.tv_sec * NS_PER_SEC + (uint64_t)now.tv_nsec;
}

bool qv_idle_locked(void)
{
    return !speech.active.id && !speech.queue.count[QV_SAY] && !speech.queue.count[QV_ALERT];
}

static void publish_idle_locked(void)
{
    if (speech.busy && qv_idle_locked()) {
        speech.busy = false;
        fade_alert = false;
        qv_emit_locked(QS_EMPTY, 0, QS_NONE);
    }
}

void qv_end_active_locked(enum qs_end_reason reason)
{
    if (!speech.active.id)
        return;
    bool alert = speech.active.lane == QV_ALERT;
    bool keep_stream = reason == QS_CUT && queued_alerts[speech.queue.head[QV_ALERT]];
    if (reason == QS_CUT)
        speech.end_at_boundary = QS_CUT;
    pthread_mutex_unlock(&speech.lock);
    int status = qv_output_finish(&speech.output, reason, keep_stream, alert);
    pthread_mutex_lock(&speech.lock);
    if (keep_stream && speech.end_at_boundary != QS_CUT) {
        pthread_mutex_unlock(&speech.lock);
        qv_output_finish(&speech.output, QS_STOPPED, false, alert);
        pthread_mutex_lock(&speech.lock);
    }
    if (speech.end_at_boundary != QS_NONE && speech.end_at_boundary != QS_CUT)
        reason = speech.end_at_boundary;
    else if (status < 0)
        reason = QS_FAILED;
    qv_emit_locked(QS_ENDED, speech.active.id, reason);
    if (active_alert) {
        qv_alert_put(active_alert->bank);
        active_alert = NULL;
    }
    fade_alert = reason == QS_CUT && speech.started;
    speech.active.id = 0;
    speech.started = false;
    speech.end_at_boundary = QS_NONE;
    publish_idle_locked();
}

static const struct qv_alert_clip *pop_alert_locked(struct qv_request *request)
{
    unsigned slot = speech.queue.head[QV_ALERT];
    qv_queue_pop(&speech.queue, QV_ALERT, request);
    const struct qv_alert_clip *clip = queued_alerts[slot];
    queued_alerts[slot] = NULL;
    return clip;
}

int qv_admit_locked(const char *line, enum qv_lane lane, qs_id *id)
{
    const struct qv_alert_clip *clip = lane == QV_ALERT ? qv_alert_find(alert_bank, line) : NULL;
    if (!speech.log_only && !speech.engine_up && !clip)
        return ENODEV;
    if (!speech.queue.next_id)
        return EOVERFLOW;
    struct qv_request request = speech.settings;
    request.lane = lane;
    memcpy(request.text, line, strlen(line) + 1);
    unsigned slot = (speech.queue.head[QV_ALERT] + speech.queue.count[QV_ALERT]) % QV_ALERT_CAP;
    int status = qv_queue_push(&speech.queue, &request, id);
    if (status != QS_OK)
        return status == QS_FULL ? ENOSPC : EINVAL;
    if (speech.log_only) {
        qv_queue_pop(&speech.queue, lane, &request);
    } else {
        if (lane == QV_ALERT) {
            qv_alert_keep(clip);
            queued_alerts[slot] = clip;
        }
        speech.busy = true;
        pthread_cond_signal(&speech.work);
    }
    return 0;
}

static void end_say_locked(enum qs_end_reason reason)
{
    struct qv_request request;
    while (qv_queue_pop(&speech.queue, QV_SAY, &request) == QS_OK)
        qv_emit_locked(QS_ENDED, request.id, reason);
}

void qv_stop_locked(void)
{
    while (speech.queue.count[QV_ALERT]) {
        struct qv_request request;
        const struct qv_alert_clip *clip = pop_alert_locked(&request);
        if (clip)
            qv_alert_put(clip->bank);
        qv_emit_locked(QS_ENDED, request.id, QS_STOPPED);
    }
    end_say_locked(QS_STOPPED);
    if (speech.active.id)
        speech.end_at_boundary = QS_STOPPED;
    publish_idle_locked();
    if (!speech.log_only)
        pthread_cond_signal(&speech.work);
}

static void release_ring_locked(void)
{
    if (engine.ring) {
        shm_unlink(engine.welcome.shm_name);
        munmap(engine.ring, sizeof *engine.ring);
        engine.ring = NULL;
    }
}

static void engine_down_locked(void)
{
    if (!speech.engine_up)
        return;
    release_ring_locked();
    speech.engine_up = false;
    qv_emit_locked(QS_ENGINE_DOWN, 0, QS_NONE);
    if (engine.job && speech.active.id == engine.job && speech.end_at_boundary == QS_NONE)
        speech.end_at_boundary = QS_FAILED;
    engine.job = 0;
    end_say_locked(QS_FAILED);
    publish_idle_locked();
    pthread_cond_signal(&speech.work);
}

static int engine_hello_locked(int rid, const struct qv_hello *hello,
                               const struct _msg_info *info)
{
    const unsigned rate = hello->sample_rate;
    if (hello->h.session || hello->chid < 0 || rate < 8000 || rate > 96000 ||
        (speech.output.file_rate && rate != speech.output.file_rate))
        return EINVAL;
    struct _client_info peer;
    if (ConnectClientInfo(info->scoid, &peer, 0) == -1 || peer.cred.euid != geteuid())
        return EACCES;
    if (speech.engine_up)
        return EBUSY;
    int check = ConnectAttach(0, info->pid, hello->chid, _NTO_SIDE_CHANNEL, 0);
    if (check == -1)
        return errno;
    ConnectDetach(check);

    if (++generation == 0)
        ++generation;
    engine.welcome.session = generation;
    snprintf(engine.welcome.shm_name, sizeof engine.welcome.shm_name,
             "/qvoice.%ld.%llu", (long)getpid(), (unsigned long long)now_ns());
    int fd = shm_open(engine.welcome.shm_name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd == -1)
        return errno;
    void *mapping = MAP_FAILED;
    if (ftruncate(fd, sizeof *engine.ring) == 0)
        mapping = mmap(NULL, sizeof *engine.ring, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    int status = errno;
    close(fd);
    if (mapping == MAP_FAILED) {
        shm_unlink(engine.welcome.shm_name);
        return status;
    }
    engine.ring = mapping;
    *engine.ring = (struct qv_ring){.version = QV_PROTOCOL, .session = generation,
                                   .sample_rate = rate};
    if (MsgReply(rid, EOK, &engine.welcome, sizeof engine.welcome) == -1) {
        release_ring_locked();
        return EOK;
    }
    engine.pid = info->pid;
    engine.scoid = info->scoid;
    engine.chid = hello->chid;
    engine.rate = rate;
    engine.beat = now_ns();
    speech.engine_up = true;
    pthread_cond_signal(&speech.work);
    return EOK;
}

union engine_message {
    struct _pulse pulse;
    uint16_t type;
    struct qv_header header;
    struct qv_hello hello;
    struct qv_result result;
};

static void engine_message(int rid, const union engine_message *message,
                           const struct _msg_info *info)
{
    if (info->msglen < (ssize_t)sizeof message->type) {
        MsgError(rid, EBADMSG);
        return;
    }
    if (message->type == _IO_CONNECT) {
        MsgReply(rid, EOK, NULL, 0);
        return;
    }
    size_t size;
    switch (message->type) {
    case QV_HELLO: size = sizeof message->hello; break;
    case QV_HEARTBEAT: size = sizeof message->header; break;
    case QV_DONE:
    case QV_ERROR: size = sizeof message->result; break;
    default: MsgError(rid, ENOSYS); return;
    }
    const struct qv_header *header = &message->header;
    if (info->srcmsglen != (ssize_t)size || info->msglen != (ssize_t)size || header->bytes != size ||
        header->version != QV_PROTOCOL || header->reserved) {
        MsgError(rid, EINVAL);
        return;
    }
    pthread_mutex_lock(&speech.lock);
    int status = EOK;
    if (header->type == QV_HELLO) {
        status = engine_hello_locked(rid, &message->hello, info);
    } else if (!speech.engine_up || header->session != engine.welcome.session) {
        status = ESTALE;
    } else if (info->pid != engine.pid || info->scoid != engine.scoid) {
        status = EACCES;
    } else if (header->type == QV_HEARTBEAT) {
        engine.beat = now_ns();
    } else if (!engine.job || message->result.id != engine.job || engine.result_ready ||
               (header->type == QV_DONE &&
                (message->result.status != QS_OK || !message->result.blocks)) ||
               (header->type == QV_ERROR &&
                (message->result.status >= QS_OK || message->result.status < QS_OVERFLOW))) {
        status = EINVAL;
    } else {
        engine.result = message->result;
        engine.result_ready = true;
    }

    if (status != EOK)
        MsgError(rid, status);
    else if (header->type != QV_HELLO) {
        MsgReply(rid, EOK, NULL, 0);
        pthread_cond_signal(&speech.work);
    }
    pthread_mutex_unlock(&speech.lock);
}

static void engine_pulse(const struct _pulse *pulse)
{
    pthread_mutex_lock(&speech.lock);
    if (speech.engine_up && pulse->scoid == engine.scoid) {
        if (pulse->code == _PULSE_CODE_DISCONNECT)
            engine_down_locked();
        else if (pulse->code == QV_BLOCK_READY &&
                 (uint32_t)pulse->value.sival_int == engine.welcome.session)
            pthread_cond_signal(&speech.work);
    }
    pthread_mutex_unlock(&speech.lock);
    if (pulse->code == _PULSE_CODE_DISCONNECT)
        ConnectDetach(pulse->scoid);
}

static void *receive_engine(void *arg)
{
    name_attach_t *endpoint = arg;
    for (;;) {
        union engine_message message;
        struct _msg_info info;
        int rid = MsgReceive(endpoint->chid, &message, sizeof message, &info);
        if (rid == 0)
            engine_pulse(&message.pulse);
        else if (rid > 0)
            engine_message(rid, &message, &info);
        else if (errno != EINTR) {
            pthread_mutex_lock(&speech.lock);
            engine_down_locked();
            pthread_mutex_unlock(&speech.lock);
            name_detach(endpoint, 0);
            return NULL;
        }
    }
}

static int send_synth(const struct qv_synth *job, pid_t pid, int chid)
{
    int coid = ConnectAttach(0, pid, chid, _NTO_SIDE_CHANNEL, 0);
    if (coid == -1)
        return -1;
    uint64_t timeout = SYNTH_REPLY_MS * NS_PER_MS;
    int status = TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_SEND | _NTO_TIMEOUT_REPLY,
                              NULL, &timeout, NULL);
    if (status != -1)
        status = MsgSend(coid, job, sizeof *job, NULL, 0);
    ConnectDetach(coid);
    return status;
}

static void start_synth_locked(void)
{
    struct qv_synth job = {
        .h = {QV_SYNTH, QV_PROTOCOL, sizeof job, engine.welcome.session, 0},
        .id = speech.active.id, .rate = speech.active.rate,
        .text_bytes = strlen(speech.active.text)
    };
    memcpy(job.voice, speech.active.voice, sizeof job.voice);
    memcpy(job.text, speech.active.text, sizeof job.text);
    engine.job = job.id;
    engine.seen = 0;
    engine.short_block = false;
    engine.result_ready = false;
    pid_t pid = engine.pid;
    int chid = engine.chid;
    pthread_mutex_unlock(&speech.lock);
    int status = send_synth(&job, pid, chid);
    pthread_mutex_lock(&speech.lock);
    if (status != EOK && speech.engine_up && engine.welcome.session == job.h.session)
        engine_down_locked();
}

static bool take_block_locked(struct qv_block *block)
{
    struct qv_ring *ring = engine.ring;
    uint32_t read = __atomic_load_n(&ring->read_idx, __ATOMIC_RELAXED);
    uint32_t write = __atomic_load_n(&ring->write_idx, __ATOMIC_ACQUIRE);
    if (write - read > QV_RING_SLOTS) {
        engine_down_locked();
        return false;
    }
    while (read != write) {
        *block = ring->slot[read % QV_RING_SLOTS];
        __atomic_store_n(&ring->read_idx, ++read, __ATOMIC_RELEASE);
        if (block->id != engine.job)
            continue;
        if (engine.short_block || block->sequence != engine.seen || block->reserved ||
            !block->count || block->count > QV_BLOCK_SAMPLES) {
            engine_down_locked();
            return false;
        }
        engine.short_block = block->count < QV_BLOCK_SAMPLES;
        ++engine.seen;
        if (block->id == speech.active.id)
            return true;
    }
    return false;
}

static void finish_synth_locked(void)
{
    if (engine.result.blocks != engine.seen) {
        engine_down_locked();
        return;
    }
    if (speech.active.id == engine.job)
        qv_end_active_locked(engine.result.status == QS_OK ? QS_COMPLETE : QS_FAILED);
    engine.job = 0;
}

void qv_play_block_locked(const struct qv_block *block, unsigned rate)
{
    bool fade = false;
    if (!speech.started) {
        speech.started = true;
        fade = fade_alert && speech.active.lane == QV_ALERT;
        fade_alert = false;
        qv_emit_locked(QS_STARTED, speech.active.id, QS_NONE);
    }
    unsigned volume = speech.active.volume;
    bool alert = speech.active.lane == QV_ALERT;
    pthread_mutex_unlock(&speech.lock);
    int status = qv_output_write(&speech.output, block, rate, volume, fade, alert);
    pthread_mutex_lock(&speech.lock);
    if (status != 0 && speech.end_at_boundary == QS_NONE)
        speech.end_at_boundary = QS_FAILED;
}

static void play_alert_locked(void)
{
    size_t left = active_alert->count - alert_read;
    struct qv_block block = {.id = speech.active.id,
                             .count = left < QV_BLOCK_SAMPLES ? left : QV_BLOCK_SAMPLES};
    memcpy(block.samples, active_alert->samples + alert_read, block.count * sizeof(int16_t));
    alert_read += block.count;
    qv_play_block_locked(&block, alert_rate());
    if (speech.end_at_boundary == QS_NONE && alert_read == active_alert->count)
        qv_end_active_locked(QS_COMPLETE);
}

static void wait_for_work_locked(void)
{
    if (!speech.engine_up) {
        pthread_cond_wait(&speech.work, &speech.lock);
        return;
    }
    uint64_t deadline = engine.beat + QV_LOST_MS * NS_PER_MS;
    if (engine.job) {
        uint64_t retry = now_ns() + RING_RECHECK_MS * NS_PER_MS;
        if (retry < deadline)
            deadline = retry;
    }
    struct timespec absolute = {.tv_sec = deadline / NS_PER_SEC,
                                .tv_nsec = deadline % NS_PER_SEC};
    pthread_cond_timedwait(&speech.work, &speech.lock, &absolute);
}

static void *playback(void *unused)
{
    (void)unused;
    set_priority("Sound output", OUTPUT_PRIORITY);
    pthread_mutex_lock(&speech.lock);
    for (;;) {
        if (speech.engine_up && now_ns() - engine.beat >= QV_LOST_MS * NS_PER_MS)
            engine_down_locked();
        if (speech.end_at_boundary != QS_NONE)
            qv_end_active_locked(speech.end_at_boundary);

        /* This is the output block boundary. Select the next source here. */
        enum qv_action action = qv_lane_next(&speech.queue,
                                            speech.active.id ? &speech.active : NULL);
        if (action == QV_CUT_TO_ALERT) {
            qv_end_active_locked(QS_CUT);
            continue;
        }
        if (action == QV_START_ALERT &&
            (queued_alerts[speech.queue.head[QV_ALERT]] || !engine.job)) {
            active_alert = pop_alert_locked(&speech.active);
            alert_read = 0;
            if (!active_alert) {
                if (speech.engine_up)
                    start_synth_locked();
                else
                    qv_end_active_locked(QS_FAILED);
            }
            continue;
        }
        if (speech.engine_up && !engine.job && action == QV_START_SAY) {
            qv_queue_pop(&speech.queue, QV_SAY, &speech.active);
            start_synth_locked();
            continue;
        }
        if (speech.engine_up && engine.job) {
            struct qv_block block;
            if (take_block_locked(&block)) {
                qv_play_block_locked(&block, engine.rate);
                continue;
            }
            if (!speech.engine_up)
                continue;
            if (engine.result_ready) {
                finish_synth_locked();
                continue;
            }
        }
        if (active_alert) {
            play_alert_locked();
            continue;
        }
        wait_for_work_locked();
    }
    return NULL;
}

static sigset_t stop_signals;

static void *shutdown_service(void *unused)
{
    (void)unused;
    int signal_number;
    if (sigwait(&stop_signals, &signal_number) == 0) {
        pthread_mutex_lock(&speech.lock);
        release_ring_locked();
        _Exit(EXIT_SUCCESS);
    }
    return NULL;
}

int qv_service_start(void)
{
    pthread_condattr_t attr;
    int status = pthread_condattr_init(&attr);
    if (status)
        return status;
    if ((status = pthread_condattr_setclock(&attr, CLOCK_MONOTONIC)) == 0)
        status = pthread_cond_init(&speech.work, &attr);
    pthread_condattr_destroy(&attr);
    if (status)
        return status;

    sigemptyset(&stop_signals);
    sigaddset(&stop_signals, SIGINT);
    sigaddset(&stop_signals, SIGTERM);
    if ((status = pthread_sigmask(SIG_BLOCK, &stop_signals, NULL)) != 0)
        return status;
    /* New threads inherit this priority. Playback raises its own priority. */
    set_priority("Service requests", REQUEST_PRIORITY);
    pthread_t thread;
    if ((status = pthread_create(&thread, NULL, shutdown_service, NULL)) != 0 ||
        (status = pthread_create(&thread, NULL, playback, NULL)) != 0)
        return status;
    name_attach_t *endpoint = name_attach(NULL, QV_SERVER, 0);
    if (!endpoint)
        return errno;
    status = pthread_create(&thread, NULL, receive_engine, endpoint);
    if (status)
        name_detach(endpoint, 0);
    return status;
}
