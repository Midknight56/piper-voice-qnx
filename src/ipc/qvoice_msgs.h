/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Copyright 2026 Adrian Ferguson */
#ifndef QVOICE_MSGS_H
#define QVOICE_MSGS_H

#include <stddef.h>
#include <stdint.h>
#include "qspeech.h"

/* Local little endian, identical C layout on x86_64 and aarch64. No pointers
 * cross a process boundary. All reserved bytes must be zero. On receive,
 * check type, version, exact length and session before reading the payload. */
#define QV_PROTOCOL 0x0001u  /* High byte major, low byte minor. Wire version 0.1. */
#define QV_SERVER "qvoice.engine" /* Service name for the engine connection. */
#define QV_BLOCK_SAMPLES 256u /* Signed 16 bit little endian, one channel. */
#define QV_RING_SLOTS 8u      /* Power of two, indexed by unsigned ticket. */
#define QV_DEFAULT_RATE 22050u
#define QV_HEARTBEAT_MS 500u  /* Independent of synthesis and ring space. */
#define QV_LOST_MS 1500u      /* Since last heartbeat, monotonic clock. */
enum qv_msg_type {
    QV_HELLO = 0x5101, QV_SYNTH = 0x5102, QV_DONE = 0x5103,
    QV_ERROR = 0x5104, QV_HEARTBEAT = 0x5105
};
#define QV_BLOCK_READY 1 /* Application pulse code. Value is session token. */

struct qv_header {
    uint16_t type;       /* One qv_msg_type. */
    uint16_t version;    /* QV_PROTOCOL. */
    uint32_t bytes;      /* sizeof complete message including this header. */
    uint32_t session;    /* Service assigned nonzero generation, zero in HELLO. */
    uint32_t reserved;   /* Send zero. */
};
struct qv_hello {
    struct qv_header h;
    int32_t chid;        /* Engine receive channel. Use kernel supplied peer pid. */
    uint32_t sample_rate; /* Selected voice rate in Hz, 8000 through 96000. */
};
struct qv_welcome {
    uint32_t session;    /* Fresh generation. Returned only for accepted HELLO. */
    char shm_name[64];   /* NUL terminated private POSIX shared memory name. */
};
struct qv_synth {
    struct qv_header h;
    uint64_t id;         /* Assigned by service. One outstanding synth per engine. */
    uint32_t rate;       /* Speech speed in percent, independent of sample rate. */
    uint32_t text_bytes; /* 1..QS_TEXT_MAX. UTF8, NUL at text[text_bytes]. */
    char voice[QS_VOICE_MAX + 1]; /* Same sample rate as session. */
    char text[QS_TEXT_MAX + 1];
    uint8_t reserved[7]; /* Pad to 8 byte boundary. Volume stays in service. */
};
struct qv_result {
    struct qv_header h;  /* DONE or ERROR, engine to service. */
    uint64_t id;         /* Matches SYNTH, never zero. */
    uint32_t blocks;     /* Number published for id, also on ERROR. */
    int32_t status;      /* QS_OK for DONE, negative qs_result for ERROR. */
};
/* HEARTBEAT is just qv_header. HELLO returns qv_welcome. Other messages
 * return empty success or a POSIX errno through MsgError. The engine replies
 * to SYNTH before generating samples. Only its worker writes ring slots. */
struct qv_block {
    uint64_t id;         /* Request id, stale requests are consumed and dropped. */
    uint32_t sequence;   /* Zero based within the request, increments by one. */
    uint16_t count;      /* Valid samples, 1..256. Only the last can be short. */
    uint16_t reserved;   /* Send zero. */
    int16_t samples[QV_BLOCK_SAMPLES]; /* Unused tail is zero. */
};
struct qv_ring {
    uint32_t version;    /* QV_PROTOCOL, initialized by service before HELLO reply. */
    uint32_t session;    /* Same as reply. One mapping per engine connection. */
    uint32_t sample_rate; /* Immutable Hz. New rate requires a fresh session. */
    uint32_t reserved;   /* Initialize to zero. */
    uint32_t write_idx;  /* Next slot to publish, initially zero, engine owns. */
    uint32_t read_idx;   /* Next slot to consume, initially zero, service owns. */
    struct qv_block slot[QV_RING_SLOTS];
};
/* Use lock free 32 bit __atomic loads and stores on the shared indexes.
 * A producer acquire loads read_idx. Unsigned write_idx minus read_idx == 8
 * means full: wait without holding a service lock, never overwrite. Write
 * slot[write_idx % 8], release store write_idx + 1, then send BLOCK_READY.
 * Consumer acquire loads write_idx, drains all published blocks, then release
 * stores read_idx after its last access to each slot. Index wrap is unsigned.
 * Pulses are wakeups, never counts. Also drain on DONE, ERROR and HEARTBEAT.
 * On disconnect abandon old mapping. Never reset it under a writer. */
#if defined(__cplusplus)
#define QV_ASSERT static_assert
#else
#define QV_ASSERT _Static_assert
#endif
QV_ASSERT(sizeof(struct qv_header) == 16, "message header");
QV_ASSERT(sizeof(struct qv_hello) == 24, "engine hello");
QV_ASSERT(sizeof(struct qv_welcome) == 68, "service reply");
QV_ASSERT(sizeof(struct qv_synth) == 616, "synthesis request");
QV_ASSERT(sizeof(struct qv_result) == 32, "engine result");
QV_ASSERT(sizeof(struct qv_block) == 528, "audio slot");
QV_ASSERT(offsetof(struct qv_ring, slot) == 24, "ring header");
QV_ASSERT(sizeof(struct qv_ring) == 4248, "ring size");
#undef QV_ASSERT
#endif
