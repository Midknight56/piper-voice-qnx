/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/iofunc.h>
#include <sys/dispatch.h>
#include <sys/slog2.h>
#include <unistd.h>
#include "service.h"

#define EVENT_COUNT 64u
#define RECEIPT_SIZE 32u

struct pending_read {
    struct pending_read *next;
    int rid;
    int scoid;
    int coid;
    size_t size;
};

struct speech_ocb {
    iofunc_ocb_t base;
    qs_id receipt;
    uint64_t cursor;
    struct speech_ocb *next_reader;
    struct pending_read *pending;
    iofunc_notify_t notify[3];
};

static iofunc_attr_t say_attr, alert_attr, ctl_attr, events_attr;
static struct speech_ocb *readers;
static struct qs_event events[EVENT_COUNT];
static uint64_t event_tail;
static slog2_buffer_t speech_log;
static const char *alert_path;

static iofunc_ocb_t *alloc_ocb(resmgr_context_t *ctp, iofunc_attr_t *attr)
{
    (void)ctp;
    struct speech_ocb *ocb = calloc(1, sizeof *ocb);
    if (!ocb)
        return NULL;
    if (attr == &events_attr) {
        IOFUNC_NOTIFY_INIT(ocb->notify);
        pthread_mutex_lock(&speech.lock);
        ocb->cursor = event_tail;
        ocb->next_reader = readers;
        readers = ocb;
        pthread_mutex_unlock(&speech.lock);
    }
    return &ocb->base;
}

static void free_ocb(iofunc_ocb_t *base)
{
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    pthread_mutex_lock(&speech.lock);
    struct speech_ocb **link = &readers;
    while (*link && *link != ocb)
        link = &(*link)->next_reader;
    if (*link)
        *link = ocb->next_reader;
    while (ocb->pending) {
        struct pending_read *read = ocb->pending;
        ocb->pending = read->next;
        MsgError(read->rid, EBADF);
        free(read);
    }
    pthread_mutex_unlock(&speech.lock);
    free(ocb);
}

static int read_size(resmgr_context_t *ctp, io_read_t *msg, iofunc_ocb_t *ocb,
                     int *nonblock, size_t *size)
{
    int status = iofunc_read_verify(ctp, msg, ocb, nonblock);
    if (status != EOK)
        return status;
    if (msg->i.xtype != _IO_XTYPE_NONE)
        return ENOSYS;
    *size = _IO_READ_GET_NBYTES(msg);
    return EOK;
}

static int reply_read(resmgr_context_t *ctp, const char *line, size_t len, size_t size)
{
    if (len > size)
        return EMSGSIZE;
    if (len && resmgr_msgwrite(ctp, line, len, 0) != (ssize_t)len)
        return EIO;
    _IO_SET_READ_NBYTES(ctp, len);
    return _RESMGR_NPARTS(0);
}

static int read_line(resmgr_context_t *ctp, io_write_t *msg, iofunc_ocb_t *ocb,
                     char line[QS_TEXT_MAX + 1], size_t *bytes, bool newline_required)
{
    int status = iofunc_write_verify(ctp, msg, ocb, NULL);
    if (status != EOK)
        return status;
    if (msg->i.xtype != _IO_XTYPE_NONE)
        return ENOSYS;
    *bytes = _IO_WRITE_GET_NBYTES(msg);
    if (*bytes > QS_TEXT_MAX + 1)
        return EMSGSIZE;
    char raw[QS_TEXT_MAX + 1];
    ssize_t got = resmgr_msgread(ctp, raw, *bytes, sizeof msg->i);
    if (got < 0)
        return errno;
    if ((size_t)got != *bytes)
        return EBADMSG;
    size_t len = *bytes;
    if (len && raw[len - 1] == '\n')
        --len;
    else if (newline_required)
        return EINVAL;
    if (!len || len > QS_TEXT_MAX || memchr(raw, 0, len) ||
        memchr(raw, '\r', len) || memchr(raw, '\n', len))
        return EINVAL;
    memcpy(line, raw, len);
    line[len] = 0;
    return EOK;
}

static int speech_write(resmgr_context_t *ctp, io_write_t *msg, iofunc_ocb_t *base)
{
    char line[QS_TEXT_MAX + 1];
    size_t bytes;
    int status = read_line(ctp, msg, base, line, &bytes, false);
    if (status != EOK)
        return status;
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    enum qv_lane lane = base->attr == &alert_attr ? QV_ALERT : QV_SAY;
    pthread_mutex_lock(&speech.lock);
    status = qv_admit_locked(line, lane, &ocb->receipt);
    pthread_mutex_unlock(&speech.lock);
    if (status != EOK)
        return status;
    if (speech.log_only && (slog2c(speech_log, 0, SLOG2_INFO, line) == -1 ||
                            puts(line) == EOF || fflush(stdout) == EOF))
        return EIO;
    _IO_SET_WRITE_NBYTES(ctp, bytes);
    return _RESMGR_NPARTS(0);
}

static int speech_read(resmgr_context_t *ctp, io_read_t *msg, iofunc_ocb_t *base)
{
    size_t size;
    int status = read_size(ctp, msg, base, NULL, &size);
    if (status != EOK)
        return status;
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    if (!size || !ocb->receipt)
        return reply_read(ctp, NULL, 0, size);
    char line[RECEIPT_SIZE];
    size_t len = (size_t)snprintf(line, sizeof line, "%" PRIu64 "\n", ocb->receipt);
    status = reply_read(ctp, line, len, size);
    if (status == _RESMGR_NPARTS(0))
        ocb->receipt = 0;
    return status;
}

static bool valid_voice(const char *name)
{
    static const char allowed[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-";
    size_t len = strlen(name);
    return len && len <= QS_VOICE_MAX && strspn(name, allowed) == len &&
           strcmp(name, ".") && strcmp(name, "..");
}

static bool percent(const char *text, unsigned low, unsigned high, unsigned *value)
{
    const char *end = text + strspn(text, "0123456789");
    if (end == text || *end || end - text > 3)
        return false;
    unsigned number = (unsigned)strtoul(text, NULL, 10);
    if (number < low || number > high)
        return false;
    *value = number;
    return true;
}

static int apply_control(const char *line)
{
    if (strcmp(line, "stop") == 0) {
        qv_stop_locked();
    } else if (strncmp(line, "voice ", 6) == 0 && valid_voice(line + 6)) {
        strcpy(speech.settings.voice, line + 6);
    } else if (strncmp(line, "rate ", 5) == 0) {
        return percent(line + 5, 50, 200, &speech.settings.rate) ? EOK : EINVAL;
    } else if (strncmp(line, "volume ", 7) == 0) {
        return percent(line + 7, 0, 100, &speech.settings.volume) ? EOK : EINVAL;
    } else {
        return EINVAL;
    }
    return EOK;
}

static int reload_alerts(resmgr_context_t *ctp)
{
    struct _client_info peer;
    if (ConnectClientInfo(ctp->info.scoid, &peer, 0) == -1 || peer.cred.euid != geteuid())
        return EACCES;
    return qv_reload_alerts(alert_path);
}

static int ctl_write(resmgr_context_t *ctp, io_write_t *msg, iofunc_ocb_t *ocb)
{
    char line[QS_TEXT_MAX + 1];
    size_t bytes;
    int status = read_line(ctp, msg, ocb, line, &bytes, true);
    if (status != EOK)
        return status;
    if (strcmp(line, "reload alerts") == 0) {
        status = reload_alerts(ctp);
    } else {
        pthread_mutex_lock(&speech.lock);
        status = apply_control(line);
        pthread_mutex_unlock(&speech.lock);
    }
    if (status != EOK)
        return status;
    ocb->offset = 0;
    _IO_SET_WRITE_NBYTES(ctp, bytes);
    return _RESMGR_NPARTS(0);
}

static int ctl_read(resmgr_context_t *ctp, io_read_t *msg, iofunc_ocb_t *ocb)
{
    size_t size;
    int status = read_size(ctp, msg, ocb, NULL, &size);
    if (status != EOK)
        return status;
    if (!size || ocb->offset)
        return reply_read(ctp, NULL, 0, size);
    char line[96];
    pthread_mutex_lock(&speech.lock);
    size_t len = (size_t)snprintf(line, sizeof line,
        "idle=%d say=%u alert=%u active=%" PRIu64 " engine=%d\n", qv_idle_locked(),
        speech.queue.count[QV_SAY], speech.queue.count[QV_ALERT],
        speech.active.id, speech.engine_up);
    pthread_mutex_unlock(&speech.lock);
    status = reply_read(ctp, line, len, size);
    if (status == _RESMGR_NPARTS(0))
        ocb->offset = (off_t)len;
    return status;
}

static int ctl_seek(resmgr_context_t *ctp, io_lseek_t *msg, iofunc_ocb_t *ocb)
{
    if (msg->i.whence != SEEK_SET || msg->i.offset)
        return iofunc_lseek_default(ctp, msg, ocb);
    ocb->offset = 0;
    msg->o = 0;
    return _RESMGR_PTR(ctp, &msg->o, sizeof msg->o);
}

static void send_event_locked(struct speech_ocb *ocb, int rid, size_t size)
{
    if (event_tail - ocb->cursor > EVENT_COUNT) {
        if (MsgError(rid, EOVERFLOW) == 0)
            ocb->cursor = event_tail - EVENT_COUNT;
        return;
    }
    const struct qs_event *event = &events[ocb->cursor % EVENT_COUNT];
    char line[64];
    size_t len = (size_t)snprintf(line, sizeof line, "%u %" PRIu64 " %u\n",
                                 event->kind, event->id, event->reason);
    if (size < len)
        MsgError(rid, EMSGSIZE);
    else if (MsgReply(rid, (int)len, line, len) == 0)
        ++ocb->cursor;
}

void qv_emit_locked(enum qs_event_kind kind, qs_id id, enum qs_end_reason reason)
{
    events[event_tail++ % EVENT_COUNT] = (struct qs_event){id, kind, reason};
    for (struct speech_ocb *ocb = readers; ocb; ocb = ocb->next_reader) {
        while (ocb->pending && ocb->cursor != event_tail) {
            struct pending_read *read = ocb->pending;
            ocb->pending = read->next;
            send_event_locked(ocb, read->rid, read->size);
            free(read);
        }
        if (ocb->cursor != event_tail && IOFUNC_NOTIFY_INPUT_CHECK(ocb->notify, 1, 1))
            iofunc_notify_trigger(ocb->notify, 1, IOFUNC_NOTIFY_INPUT);
    }
}

static int events_read(resmgr_context_t *ctp, io_read_t *msg, iofunc_ocb_t *base)
{
    size_t size;
    int nonblock;
    int status = read_size(ctp, msg, base, &nonblock, &size);
    if (status != EOK)
        return status;
    if (!size)
        return reply_read(ctp, NULL, 0, size);
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    pthread_mutex_lock(&speech.lock);
    if (ocb->cursor != event_tail) {
        send_event_locked(ocb, ctp->rcvid, size);
        status = _RESMGR_NOREPLY;
    } else if (nonblock) {
        status = EAGAIN;
    } else {
        struct pending_read *read = malloc(sizeof *read);
        if (!read) {
            status = ENOMEM;
        } else {
            *read = (struct pending_read){NULL, ctp->rcvid, ctp->info.scoid, ctp->info.coid, size};
            struct pending_read **tail = &ocb->pending;
            while (*tail)
                tail = &(*tail)->next;
            *tail = read;
            status = _RESMGR_NOREPLY;
        }
    }
    pthread_mutex_unlock(&speech.lock);
    return status;
}

static int events_notify(resmgr_context_t *ctp, io_notify_t *msg, iofunc_ocb_t *base)
{
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    pthread_mutex_lock(&speech.lock);
    int ready = ocb->cursor == event_tail ? 0 : _NOTIFY_COND_INPUT;
    int status = iofunc_notify(ctp, msg, ocb->notify, ready, NULL, NULL);
    pthread_mutex_unlock(&speech.lock);
    return status;
}

static int events_close_dup(resmgr_context_t *ctp, io_close_t *msg, iofunc_ocb_t *base)
{
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    pthread_mutex_lock(&speech.lock);
    iofunc_notify_trigger_strict(ctp, ocb->notify, INT_MAX, IOFUNC_NOTIFY_INPUT);
    iofunc_notify_remove_strict(ctp, ocb->notify, 3);
    for (struct pending_read **link = &ocb->pending; *link;) {
        struct pending_read *read = *link;
        if (read->scoid != ctp->info.scoid || read->coid != ctp->info.coid) {
            link = &read->next;
            continue;
        }
        *link = read->next;
        MsgError(read->rid, EBADF);
        free(read);
    }
    pthread_mutex_unlock(&speech.lock);
    return iofunc_close_dup_default(ctp, msg, base);
}

static int events_unblock(resmgr_context_t *ctp, io_pulse_t *msg, iofunc_ocb_t *base)
{
    int status = iofunc_unblock_default(ctp, msg, base);
    if (status != _RESMGR_DEFAULT)
        return status;
    struct speech_ocb *ocb = (struct speech_ocb *)base;
    pthread_mutex_lock(&speech.lock);
    struct _msg_info info;
    if (MsgInfo(ctp->rcvid, &info) != -1 && (info.flags & _NTO_MI_UNBLOCK_REQ)) {
        for (struct pending_read **link = &ocb->pending; *link; link = &(*link)->next) {
            struct pending_read *read = *link;
            if (read->rid == ctp->rcvid) {
                *link = read->next;
                MsgError(read->rid, -1);
                free(read);
                break;
            }
        }
    }
    pthread_mutex_unlock(&speech.lock);
    return _RESMGR_NOREPLY;
}

static resmgr_connect_funcs_t connect_funcs;
static iofunc_funcs_t ocb_funcs = {
    .nfuncs = _IOFUNC_NFUNCS, .ocb_calloc = alloc_ocb, .ocb_free = free_ocb
};
static iofunc_mount_t speech_mount = {.funcs = &ocb_funcs};

static int attach(dispatch_t *dispatch, const char *path, mode_t mode,
                  resmgr_io_funcs_t *io, iofunc_attr_t *attr)
{
    iofunc_attr_init(attr, S_IFCHR | mode, NULL, NULL);
    if (attr == &alert_attr)
        attr->uid = geteuid();
    attr->mount = &speech_mount;
    return resmgr_attach(dispatch, NULL, path, _FTYPE_ANY, 0, &connect_funcs, io, attr);
}

static int start_log(void)
{
    slog2_buffer_set_config_t config = {
        .num_buffers = 1, .buffer_set_name = "qvoice",
        .verbosity_level = SLOG2_INFO, .buffer_config = {{ "speech", 2 }}
    };
    return slog2_register(&config, &speech_log, 0);
}

static int configure(int argc, char **argv)
{
    unsigned rate = QV_DEFAULT_RATE;
    bool rate_option = false;
    const char *file = NULL;
    for (int i = 1; i + 1 < argc; i += 2) {
        const char *value = argv[i + 1];
        if (strcmp(argv[i], "--wav") == 0 && *value && !file && !speech.output.device)
            file = value;
        else if (strcmp(argv[i], "--pcm") == 0 && *value && !file && !speech.output.device)
            speech.output.device = value;
        else if (strcmp(argv[i], "--voice") == 0 && valid_voice(value))
            strcpy(speech.settings.voice, value);
        else if (strcmp(argv[i], "--rate") == 0 && !rate_option && *value &&
                 strspn(value, "0123456789") == strlen(value)) {
            unsigned long number = strtoul(value, NULL, 10);
            if (number < 8000 || number > 96000)
                return -1;
            rate = (unsigned)number;
            rate_option = true;
        } else {
            return -1;
        }
    }
    if (!(argc % 2) || (argc > 1 && !file && !speech.output.device) || (rate_option && !file))
        return -1;
    speech.log_only = argc == 1;
    if (file && qv_output_open(&speech.output, file, rate) == -1) {
        perror("open speech file");
        return -1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (configure(argc, argv) == -1) {
        fprintf(stderr, "Usage: qvoice [--wav PATH [--rate HZ] | --pcm DEVICE] [--voice NAME]\n");
        return EXIT_FAILURE;
    }
    qv_queue_init(&speech.queue);
    alert_path = getenv("QV_ALERT_BANK");
    if (alert_path && *alert_path) {
        int status = qv_reload_alerts(alert_path);
        if (status != EOK) {
            fprintf(stderr, "Load alert bank: %s\n", strerror(status));
            qv_output_close(&speech.output);
            return EXIT_FAILURE;
        }
    }
    if (speech.log_only && start_log() == -1) {
        perror("slog2_register");
        return EXIT_FAILURE;
    }
    dispatch_t *dispatch = dispatch_create();
    if (!dispatch) {
        perror("dispatch_create");
        return EXIT_FAILURE;
    }
    resmgr_io_funcs_t say_io, ctl_io, events_io;
    iofunc_func_init(_RESMGR_CONNECT_NFUNCS, &connect_funcs, _RESMGR_IO_NFUNCS, &say_io);
    ctl_io = events_io = say_io;
    say_io.write = speech_write;
    say_io.read = speech_read;
    ctl_io.write = ctl_write;
    ctl_io.read = ctl_read;
    ctl_io.lseek = ctl_seek;
    events_io.read = events_read;
    events_io.notify = events_notify;
    events_io.close_dup = events_close_dup;
    events_io.unblock = events_unblock;
    if (attach(dispatch, QS_CTL_PATH, 0666, &ctl_io, &ctl_attr) == -1 ||
        attach(dispatch, QS_EVENTS_PATH, 0444, &events_io, &events_attr) == -1 ||
        attach(dispatch, QS_ALERT_PATH, 0600, &say_io, &alert_attr) == -1 ||
        attach(dispatch, QS_SAY_PATH, 0666, &say_io, &say_attr) == -1) {
        perror("attach speech devices");
        return EXIT_FAILURE;
    }
    dispatch_context_t *ctx = dispatch_context_alloc(dispatch);
    if (!ctx) {
        perror("dispatch_context_alloc");
        return EXIT_FAILURE;
    }
    if (!speech.log_only) {
        int status = qv_service_start();
        if (status != EOK) {
            fprintf(stderr, "Start speech service: %s\n", strerror(status));
            qv_output_close(&speech.output);
            return EXIT_FAILURE;
        }
    }
    for (;;) {
        dispatch_context_t *next = dispatch_block(ctx);
        if (!next) {
            if (errno == EINTR)
                continue;
            perror("dispatch_block");
            return EXIT_FAILURE;
        }
        ctx = next;
        dispatch_handler(ctx);
    }
}
