/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QSPEECH_H
#define QSPEECH_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define QS_TEXT_MAX 512u /* UTF8 bytes before optional final LF. */
#define QS_VOICE_MAX 63u /* ASCII letters, digits, dot, underscore or hyphen. */
#define QS_SAY_PATH "/dev/speech/say"
#define QS_ALERT_PATH "/dev/speech/alert"
#define QS_CTL_PATH "/dev/speech/ctl"
#define QS_EVENTS_PATH "/dev/speech/events"

typedef uint64_t qs_id; /* Service lifetime only. Zero means no request. */
enum qs_result {
    QS_OK = 0, QS_INVALID = -1, QS_FULL = -2, QS_DENIED = -3,
    QS_UNAVAILABLE = -4, QS_TIMEOUT = -5, QS_IO = -6, QS_OVERFLOW = -7
};
enum qs_event_kind {
    QS_STARTED = 1, QS_ENDED = 2, QS_EMPTY = 3, QS_ENGINE_DOWN = 4
};
enum qs_end_reason {
    QS_NONE = 0, QS_COMPLETE = 1, QS_CUT = 2, QS_STOPPED = 3, QS_FAILED = 4
};
struct qs_event {
    qs_id id;        /* Zero for EMPTY and ENGINE_DOWN. */
    uint32_t kind;   /* One qs_event_kind. */
    uint32_t reason; /* One qs_end_reason. NONE except for ENDED. */
};

/* One write submits one nonempty sentence. Reject NUL, CR and interior LF.
 * Open O_RDWR and read the decimal id plus LF on the same open description.
 * Optional id_out is set only on success. Never split or retry a partial write. */
int qs_say(const char *text, qs_id *id_out);
int qs_alert(const char *text, qs_id *id_out);

/* Public operations return a qs_result. Map EINVAL, EILSEQ and EMSGSIZE to
 * INVALID, ENOSPC to FULL, EACCES and EPERM to DENIED, ENOENT, ENODEV and
 * ENOTCONN to UNAVAILABLE, ETIMEDOUT to TIMEOUT and EOVERFLOW to OVERFLOW.
 * Write one LF terminated command to ctl. Settings apply to new requests.
 * Initial settings: configured default voice, rate 100, volume 100.
 * stop cancels both queues and ends current output at the next block edge. */
int qs_stop(void);
int qs_set_voice(const char *name); /* voice NAME */
int qs_set_rate(unsigned percent);  /* rate N, 50 through 200 inclusive */
int qs_set_volume(unsigned percent); /* volume N, 0 through 100 inclusive */

/* Zero polls, minus one waits forever, other negatives are invalid.
 * Idle means both queues empty and the final output block drained. */
int qs_wait_idle(int timeout_ms);
/* Caller owns an O_RDONLY events fd. Open before submitting to see all events.
 * Read one whole record per call. Timeout as above. OVERFLOW means events were
 * lost on this fd. The next read starts with its oldest retained record. */
int qs_read_event(int fd, struct qs_event *event_out, int timeout_ms);

#ifdef __cplusplus
}
#endif

#endif
